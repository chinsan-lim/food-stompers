// supabase/functions/nutritionix-proxy/index.ts
import { serve } from "https://deno.land/std@0.224.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.0";
import {
  classifyError,
  isOverRateLimit,
  mapNutritionixResponse,
  statusForClassification,
} from "./logic.ts";

const NUTRITIONIX_APP_ID = Deno.env.get("NUTRITIONIX_APP_ID")!;
const NUTRITIONIX_APP_KEY = Deno.env.get("NUTRITIONIX_APP_KEY")!;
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
    return new Response(JSON.stringify({ error: "invalid_token" }), { status: 401 });
  }
  const userId = userData.user.id;

  // Per-user-per-minute rate limiting (see logic.ts for the threshold).
  const windowStart = new Date();
  windowStart.setSeconds(0, 0);
  const { data: rateLimitRow } = await supabase
    .from("rate_limits")
    .select("request_count")
    .eq("user_id", userId)
    .eq("window_start", windowStart.toISOString())
    .maybeSingle();

  const currentCount = rateLimitRow?.request_count ?? 0;
  if (isOverRateLimit(currentCount)) {
    return new Response(JSON.stringify({ error: "rate_limited" }), {
      status: statusForClassification("rate_limited"),
    });
  }

  await supabase.from("rate_limits").upsert(
    { user_id: userId, window_start: windowStart.toISOString(), request_count: currentCount + 1 },
    { onConflict: "user_id,window_start" },
  );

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

  // NOTE FOR IMPLEMENTER: verify these query parameters against
  // Nutritionix's current /v2/search/instant docs before shipping —
  // third-party API details can drift after this plan was written.
  let nutritionixStatus: number | null = null;
  try {
    const nutritionixRes = await fetch(
      `https://trackapi.nutritionix.com/v2/search/instant?query=${encodeURIComponent(query)}&branded=true&common=false`,
      {
        headers: {
          "x-app-id": NUTRITIONIX_APP_ID,
          "x-app-key": NUTRITIONIX_APP_KEY,
        },
      },
    );
    nutritionixStatus = nutritionixRes.status;

    if (!nutritionixRes.ok) {
      const classification = classifyError(nutritionixStatus, false);
      return new Response(JSON.stringify({ error: classification }), {
        status: statusForClassification(classification),
      });
    }

    const raw = await nutritionixRes.json();
    const results = mapNutritionixResponse(raw);
    return new Response(JSON.stringify({ results }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  } catch {
    const classification = classifyError(nutritionixStatus, false);
    return new Response(JSON.stringify({ error: classification }), {
      status: statusForClassification(classification),
    });
  }
});
