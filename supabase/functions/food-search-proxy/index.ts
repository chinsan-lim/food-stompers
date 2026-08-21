// supabase/functions/food-search-proxy/index.ts
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.0";
import {
  classifyError,
  isOverRateLimit,
  mapFdcResponse,
  statusForClassification,
} from "./logic.ts";

const FDC_API_KEY = Deno.env.get("FDC_API_KEY")!;
const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

serve(async (req) => {
  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "method_not_allowed" }), { status: 405 });
  }

  const authHeader = req.headers.get("Authorization");
  if (!authHeader) {
    return new Response(JSON.stringify({ error: "missing_authorization" }), { status: 401 });
  }

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);
  const jwt = authHeader.replace("Bearer ", "");
  const { data: userData, error: authError } = await supabase.auth.getUser(jwt);

  if (authError || !userData?.user) {
    console.error("food-search-proxy: auth failure", authError?.message ?? "no user on session");
    return new Response(JSON.stringify({ error: "invalid_token" }), { status: 401 });
  }
  const userId = userData.user.id;

  // Per-user-per-minute rate limiting (see logic.ts for the threshold).
  const windowStart = new Date();
  windowStart.setSeconds(0, 0);
  const { data: newCount, error: rateLimitError } = await supabase.rpc("increment_rate_limit", {
    p_user_id: userId,
    p_window_start: windowStart.toISOString(),
  });

  if (rateLimitError) {
    console.error("food-search-proxy: rate-limit-check failure", rateLimitError.message);
    const classification = classifyError(null, false);
    return new Response(JSON.stringify({ error: classification }), {
      status: statusForClassification(classification),
    });
  }

  if (isOverRateLimit(newCount)) {
    return new Response(JSON.stringify({ error: "rate_limited" }), {
      status: statusForClassification("rate_limited"),
    });
  }

  let body: { query?: string };
  try {
    body = await req.json();
  } catch {
    return new Response(JSON.stringify({ error: "invalid_body" }), { status: 400 });
  }

  const query = body.query?.trim();
  if (!query) {
    return new Response(JSON.stringify({ error: "missing_query" }), { status: 400 });
  }

  // NOTE FOR IMPLEMENTER: verify these query parameters against USDA FDC's
  // current /v1/foods/search docs before shipping — third-party API
  // details can drift after this plan was written.
  let fdcStatus: number | null = null;
  try {
    const fdcRes = await fetch(
      `https://api.nal.usda.gov/fdc/v1/foods/search?api_key=${encodeURIComponent(FDC_API_KEY)}` +
        `&query=${encodeURIComponent(query)}&dataType=Branded&pageSize=25`,
    );
    fdcStatus = fdcRes.status;

    if (!fdcRes.ok) {
      console.error("food-search-proxy: FDC returned an error status", fdcStatus);
      const classification = classifyError(fdcStatus, false);
      return new Response(JSON.stringify({ error: classification }), {
        status: statusForClassification(classification),
      });
    }

    const raw = await fdcRes.json();
    const results = mapFdcResponse(raw);
    return new Response(JSON.stringify({ results }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  } catch (err) {
    // fdcStatus is still null here when fetch() itself threw (DNS failure,
    // connection refused, timeout, etc.) rather than the fetch resolving
    // with a non-2xx response — that's an upstream-unreachable failure,
    // not an unclassified one.
    const isUpstreamUnreachable = fdcStatus === null;
    console.error(
      "food-search-proxy: FDC fetch failure",
      isUpstreamUnreachable ? "(network-level, no HTTP status)" : "(after receiving a status)",
      err instanceof Error ? err.message : String(err),
    );
    const classification = classifyError(fdcStatus, false, isUpstreamUnreachable);
    return new Response(JSON.stringify({ error: classification }), {
      status: statusForClassification(classification),
    });
  }
});
