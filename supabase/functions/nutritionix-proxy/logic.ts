// supabase/functions/nutritionix-proxy/logic.ts

export interface NutritionixBrandedItem {
  food_name: string;
  nf_calories: number;
}

export interface NutritionixInstantResponse {
  branded?: NutritionixBrandedItem[];
}

export interface MappedResult {
  food_name: string;
  calories: number;
}

/**
 * Maps Nutritionix's /v2/search/instant response to this app's own
 * contract. Scoped to `branded` items only — they include `nf_calories`
 * directly (no second network call needed), and this app's whole concept
 * centers on branded/fast-food items anyway.
 */
export function mapNutritionixResponse(raw: NutritionixInstantResponse): MappedResult[] {
  const items = raw.branded ?? [];
  return items
    .filter((item) => typeof item.food_name === "string" && typeof item.nf_calories === "number")
    .map((item) => ({
      food_name: item.food_name,
      calories: Math.round(item.nf_calories),
    }));
}

export type ErrorClassification = "rate_limited" | "upstream_failure" | "unexpected";

export function classifyError(
  nutritionixStatus: number | null,
  isRateLimited: boolean,
  isUpstreamUnreachable = false,
): ErrorClassification {
  if (isRateLimited) return "rate_limited";
  if (isUpstreamUnreachable) return "upstream_failure";
  if (nutritionixStatus !== null && nutritionixStatus >= 400) return "upstream_failure";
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
