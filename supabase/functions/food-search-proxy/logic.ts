// supabase/functions/food-search-proxy/logic.ts

/** USDA FoodData Central's nutrient id for calorie energy (kcal). */
const ENERGY_NUTRIENT_ID = 1008;

export interface FdcNutrient {
  nutrientId?: number;
  nutrientName?: string;
  value?: number;
}

export interface FdcFoodItem {
  description?: string;
  dataType?: string;
  foodNutrients?: FdcNutrient[];
}

export interface FdcSearchResponse {
  foods?: FdcFoodItem[];
}

export interface MappedResult {
  food_name: string;
  calories: number;
}

function extractCalories(nutrients: FdcNutrient[] | undefined): number | null {
  if (!nutrients) return null;
  const energy = nutrients.find(
    (n) => n.nutrientId === ENERGY_NUTRIENT_ID || n.nutrientName === "Energy",
  );
  if (!energy || typeof energy.value !== "number") return null;
  return Math.round(energy.value);
}

/**
 * Maps USDA FoodData Central's /v1/foods/search response to this app's own
 * contract. FDC nests calories inside each item's `foodNutrients` array
 * (looked up by nutrient id 1008 / name "Energy") rather than exposing a
 * flat calories field, so this does the lookup once here instead of the
 * client parsing FDC's raw shape.
 *
 * The request already asks for `dataType=Branded`, but that's only a query
 * parameter — unlike Nutritionix (which physically separated branded/common
 * items into different response keys), FDC has no response-shape guarantee
 * backing the filter. Re-checking `dataType` here means a non-Branded item
 * slipping past the request filter still gets dropped rather than silently
 * shown to the user.
 */
export function mapFdcResponse(raw: FdcSearchResponse): MappedResult[] {
  const items = raw.foods ?? [];
  return items
    .map((item) => {
      if (item.dataType !== undefined && item.dataType !== "Branded") return null;
      const calories = extractCalories(item.foodNutrients);
      if (typeof item.description !== "string" || calories === null) return null;
      return { food_name: item.description, calories };
    })
    .filter((item): item is MappedResult => item !== null);
}

export type ErrorClassification = "rate_limited" | "upstream_failure" | "unexpected";

export function classifyError(
  fdcStatus: number | null,
  isRateLimited: boolean,
  isUpstreamUnreachable = false,
): ErrorClassification {
  if (isRateLimited) return "rate_limited";
  if (isUpstreamUnreachable) return "upstream_failure";
  if (fdcStatus !== null && fdcStatus >= 400) return "upstream_failure";
  return "unexpected";
}

export function statusForClassification(classification: ErrorClassification): number {
  switch (classification) {
    case "rate_limited":
      return 429;
    case "upstream_failure":
      return 502;
    case "unexpected":
      return 500;
  }
}

/** Per-user-per-minute request budget for the search endpoint. */
const RATE_LIMIT_MAX_REQUESTS = 30;

export function isOverRateLimit(requestCountInWindow: number): boolean {
  return requestCountInWindow > RATE_LIMIT_MAX_REQUESTS;
}
