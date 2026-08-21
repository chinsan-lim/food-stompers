// supabase/functions/food-search-proxy/logic.test.ts
import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  mapFdcResponse,
  classifyError,
  statusForClassification,
  isOverRateLimit,
} from "./logic.ts";

Deno.test("mapFdcResponse maps foods to food_name and rounded calories from the Energy nutrient", () => {
  const raw = {
    foods: [
      {
        description: "Big Mac",
        foodNutrients: [{ nutrientId: 1008, nutrientName: "Energy", value: 563.2 }],
      },
      {
        description: "Fries (Medium)",
        foodNutrients: [{ nutrientId: 1008, nutrientName: "Energy", value: 320 }],
      },
    ],
  };
  const result = mapFdcResponse(raw);
  assertEquals(result, [
    { food_name: "Big Mac", calories: 563 },
    { food_name: "Fries (Medium)", calories: 320 },
  ]);
});

Deno.test("mapFdcResponse finds Energy regardless of its position among other nutrients", () => {
  const raw = {
    foods: [
      {
        description: "Big Mac",
        foodNutrients: [
          { nutrientId: 1003, nutrientName: "Protein", value: 25 },
          { nutrientId: 1004, nutrientName: "Total lipid (fat)", value: 33 },
          { nutrientId: 1008, nutrientName: "Energy", value: 563 },
        ],
      },
    ],
  };
  assertEquals(mapFdcResponse(raw), [{ food_name: "Big Mac", calories: 563 }]);
});

Deno.test("mapFdcResponse drops items whose dataType isn't Branded", () => {
  const raw = {
    foods: [
      {
        description: "Big Mac",
        dataType: "Branded",
        foodNutrients: [{ nutrientId: 1008, nutrientName: "Energy", value: 563 }],
      },
      {
        description: "Apple, raw",
        dataType: "Foundation",
        foodNutrients: [{ nutrientId: 1008, nutrientName: "Energy", value: 52 }],
      },
    ],
  };
  assertEquals(mapFdcResponse(raw), [{ food_name: "Big Mac", calories: 563 }]);
});

Deno.test("mapFdcResponse falls back to matching by nutrientName when nutrientId is absent", () => {
  const raw = {
    foods: [
      {
        description: "Latte",
        foodNutrients: [{ nutrientName: "Energy", value: 190 }],
      },
    ],
  };
  assertEquals(mapFdcResponse(raw), [{ food_name: "Latte", calories: 190 }]);
});

Deno.test("mapFdcResponse returns empty array when foods is missing", () => {
  assertEquals(mapFdcResponse({}), []);
});

Deno.test("mapFdcResponse filters out items with no description or no Energy nutrient", () => {
  const raw = {
    foods: [
      {
        description: "Big Mac",
        foodNutrients: [{ nutrientId: 1008, nutrientName: "Energy", value: 563 }],
      },
      {
        description: "Missing Calories",
        foodNutrients: [{ nutrientId: 1003, nutrientName: "Protein", value: 12 }],
      },
      {
        foodNutrients: [{ nutrientId: 1008, nutrientName: "Energy", value: 100 }],
        // deno-lint-ignore no-explicit-any
      } as any,
    ],
  };
  assertEquals(mapFdcResponse(raw), [{ food_name: "Big Mac", calories: 563 }]);
});

Deno.test("classifyError returns rate_limited when isRateLimited is true", () => {
  assertEquals(classifyError(null, true), "rate_limited");
});

Deno.test("classifyError returns upstream_failure for a 4xx/5xx FDC status", () => {
  assertEquals(classifyError(500, false), "upstream_failure");
  assertEquals(classifyError(404, false), "upstream_failure");
});

Deno.test("classifyError returns unexpected when no status is known", () => {
  assertEquals(classifyError(null, false), "unexpected");
});

Deno.test("classifyError returns upstream_failure when the upstream fetch itself was unreachable", () => {
  // fetch() throwing (DNS failure, connection refused, timeout) never
  // produces an HTTP status, but it's still an FDC outage — it should be
  // classified the same as a 5xx, not lumped in with genuinely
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
