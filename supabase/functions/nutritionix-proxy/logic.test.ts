// supabase/functions/nutritionix-proxy/logic.test.ts
import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  mapNutritionixResponse,
  classifyError,
  statusForClassification,
  isOverRateLimit,
} from "./logic.ts";

Deno.test("mapNutritionixResponse maps branded items to food_name and rounded calories", () => {
  const raw = {
    branded: [
      { food_name: "Big Mac", nf_calories: 563.2 },
      { food_name: "Fries (Medium)", nf_calories: 320 },
    ],
  };
  const result = mapNutritionixResponse(raw);
  assertEquals(result, [
    { food_name: "Big Mac", calories: 563 },
    { food_name: "Fries (Medium)", calories: 320 },
  ]);
});

Deno.test("mapNutritionixResponse returns empty array when branded is missing", () => {
  assertEquals(mapNutritionixResponse({}), []);
});

Deno.test("mapNutritionixResponse filters out malformed items", () => {
  const raw = {
    branded: [
      { food_name: "Big Mac", nf_calories: 563 },
      { food_name: 123, nf_calories: "bad" },
    ],
    // deno-lint-ignore no-explicit-any
  } as any;
  assertEquals(mapNutritionixResponse(raw), [{ food_name: "Big Mac", calories: 563 }]);
});

Deno.test("classifyError returns rate_limited when isRateLimited is true", () => {
  assertEquals(classifyError(null, true), "rate_limited");
});

Deno.test("classifyError returns upstream_failure for a 4xx/5xx Nutritionix status", () => {
  assertEquals(classifyError(500, false), "upstream_failure");
  assertEquals(classifyError(404, false), "upstream_failure");
});

Deno.test("classifyError returns unexpected when no status is known", () => {
  assertEquals(classifyError(null, false), "unexpected");
});

Deno.test("classifyError returns upstream_failure when the upstream fetch itself was unreachable", () => {
  // fetch() throwing (DNS failure, connection refused, timeout) never
  // produces an HTTP status, but it's still a Nutritionix outage — it
  // should be classified the same as a 5xx, not lumped in with genuinely
  // unanticipated errors.
  assertEquals(classifyError(null, false, true), "upstream_failure");
});

Deno.test("classifyError prioritizes rate limiting over an unreachable upstream", () => {
  assertEquals(classifyError(null, true, true), "rate_limited");
});

Deno.test("statusForClassification maps to the spec'd HTTP codes", () => {
  assertEquals(statusForClassification("rate_limited"), 429);
  assertEquals(statusForClassification("upstream_failure"), 502);
  assertEquals(statusForClassification("unexpected"), 500);
});

Deno.test("isOverRateLimit allows up to 30 requests per window", () => {
  assertEquals(isOverRateLimit(30), false);
  assertEquals(isOverRateLimit(31), true);
});
