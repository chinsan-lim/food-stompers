# food-stompers v1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship a v1 TestFlight build of food-stompers — an iOS app that converts logged food/drinks into "steps needed to burn it off" and compares that live against real steps walked (HealthKit), backed by Supabase.

**Architecture:** A Supabase backend (Postgres with RLS + an Edge Function proxying Nutritionix) sits behind a native SwiftUI iOS app. The app's pure business logic (steps math, day-bucketing, progress/even-mark, search-race protection, optimistic outbox) lives in a standalone Swift package (`FoodStompersCore`) that's fully unit-testable with `swift test`, with no simulator or network required. The SwiftUI app itself is a thin layer of Views + services wired on top of that package, verified manually via the iOS Simulator per the spec's own testing approach for UI.

**Tech Stack:** SwiftUI (iOS 17+), Swift Package Manager, XcodeGen (for reproducible project generation), Supabase (Postgres, Auth, Edge Functions), Deno/TypeScript (Edge Function), Nutritionix API, Apple HealthKit, GoogleSignIn SDK + supabase-swift.

## Global Constraints

- Platform: iPhone only, native SwiftUI, iOS 17+ deployment target — no iPad-specific layout
- Auth: Google sign-in only via Supabase Auth (Apple sign-in explicitly excluded, per reviewed spec)
- Backend: Supabase (Postgres + Auth + Edge Functions) — no other backend
- RLS enabled on every table, scoped to `auth.uid()`, for every operation (select/insert/update/delete)
- The Nutritionix API key and all other secrets live only in Supabase's Edge Function secrets store — never in client code, Info.plist, or version control
- Weight is the only body-metric input — no age/height/sex/TDEE
- No background HealthKit delivery — foreground-only, live-while-open
- No offline read-cache — a clear "no connection" state instead
- No bespoke visual branding — plain native iOS system styling and conventions throughout
- Distribution: TestFlight beta for friends/family only — no App Store release, no monetization
- Never push or open a PR without asking first (per Chinsan's App Build Runbook — this plan only covers local commits; shipping is a separate, explicit step)

---

## Part 1: Supabase Backend

### Task 1: Initialize Supabase project + `profiles` table

**Files:**
- Create: `supabase/config.toml` (via `supabase init`)
- Create: `supabase/migrations/0001_create_profiles.sql`

**Interfaces:**
- Produces: `public.profiles(user_id uuid PK, weight_kg numeric, weight_unit text, created_at timestamptz)`, RLS scoped to `auth.uid()` for all 4 operations. Later tasks (13, 16) read/write this table by `user_id`.

- [ ] **Step 1: Install the Supabase CLI if not already present**

Run: `brew install supabase/tap/supabase`
Expected: CLI installed; `supabase --version` prints a version number.

- [ ] **Step 2: Initialize the Supabase project**

Run (from the repo root):
```bash
supabase init
```
Expected: creates `supabase/config.toml` and a `supabase/` directory structure.

- [ ] **Step 3: Write the `profiles` migration**

```sql
-- supabase/migrations/0001_create_profiles.sql
create table public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  weight_kg numeric not null check (weight_kg > 20 and weight_kg < 300),
  weight_unit text not null default 'kg' check (weight_unit in ('lb', 'kg')),
  created_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

create policy "profiles_select_own" on public.profiles
  for select using (auth.uid() = user_id);

create policy "profiles_insert_own" on public.profiles
  for insert with check (auth.uid() = user_id);

create policy "profiles_update_own" on public.profiles
  for update using (auth.uid() = user_id);

create policy "profiles_delete_own" on public.profiles
  for delete using (auth.uid() = user_id);
```

Note: `weight_kg` is the canonical storage unit (per the reviewed spec's decision to canonicalize weight at write time); `weight_unit` only affects what's displayed, never the calculation. The `check` constraint is a sane human range (20–300kg ≈ 44–660lb), a sanity clamp, not a medical judgment.

- [ ] **Step 4: Start the local Supabase stack and apply the migration**

Run: `supabase start` (first time; requires Docker Desktop running), then `supabase db reset`
Expected: no errors; output confirms migration `0001_create_profiles.sql` applied.

- [ ] **Step 5: Commit**

```bash
git add supabase/config.toml supabase/migrations/0001_create_profiles.sql
git commit -m "Add Supabase project init and profiles table with RLS"
```

---

### Task 2: `food_logs` table

**Files:**
- Create: `supabase/migrations/0002_create_food_logs.sql`

**Interfaces:**
- Consumes: `auth.users` (from Task 1's Supabase Auth setup, built-in).
- Produces: `public.food_logs(id uuid PK, user_id uuid FK, food_name text, calories numeric, source text, steps_calculated integer, logged_at timestamptz)`. Later tasks (11, 17) insert rows here with a **client-generated** `id` (no database default) so a retried insert is idempotent via `ON CONFLICT (id) DO NOTHING`.

- [ ] **Step 1: Write the `food_logs` migration**

```sql
-- supabase/migrations/0002_create_food_logs.sql
create table public.food_logs (
  id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  food_name text not null check (char_length(food_name) between 1 and 200),
  calories numeric not null check (calories > 0 and calories < 20000),
  source text not null check (source in ('nutritionix', 'manual')),
  steps_calculated integer not null check (steps_calculated >= 0),
  logged_at timestamptz not null default now()
);

create index food_logs_user_logged_at_idx on public.food_logs (user_id, logged_at);

alter table public.food_logs enable row level security;

create policy "food_logs_select_own" on public.food_logs
  for select using (auth.uid() = user_id);

create policy "food_logs_insert_own" on public.food_logs
  for insert with check (auth.uid() = user_id);

create policy "food_logs_update_own" on public.food_logs
  for update using (auth.uid() = user_id);

create policy "food_logs_delete_own" on public.food_logs
  for delete using (auth.uid() = user_id);

grant select, insert, update, delete on public.food_logs to authenticated;
```

Note: RLS policies alone are not sufficient for PostgREST access — table-level GRANTs to `authenticated` are required too (this project's `supabase/config.toml` has `auto_expose_new_tables` unset, meaning new tables are not auto-granted). No `anon` grant: RLS would block anon anyway since `auth.uid()` is null for unauthenticated requests, so granting only `authenticated` is correct defense-in-depth.

Note: `id` has no `default` — it must be supplied by the client at insert time. This is intentional: it lets the app's optimistic local entry (Task 11) and its eventual synced row share one stable identity, so a network retry after an ambiguous failure can safely re-attempt the same insert with `ON CONFLICT (id) DO NOTHING` instead of risking a duplicate log entry.

- [ ] **Step 2: Apply and verify**

Run: `supabase db reset`
Expected: no errors; both migrations `0001` and `0002` applied in order.

- [ ] **Step 3: Commit**

```bash
git add supabase/migrations/0002_create_food_logs.sql
git commit -m "Add food_logs table with RLS and client-generated id for dedup"
```

---

### Task 3: `daily_steps` table

**Files:**
- Create: `supabase/migrations/0003_create_daily_steps.sql`

**Interfaces:**
- Produces: `public.daily_steps(user_id uuid, date date, real_steps integer nullable, even_mark_at timestamptz nullable, updated_at timestamptz)`, primary key `(user_id, date)`. Later tasks (15, 18) upsert into this table.

- [ ] **Step 1: Write the `daily_steps` migration**

```sql
-- supabase/migrations/0003_create_daily_steps.sql
create table public.daily_steps (
  user_id uuid not null references auth.users(id) on delete cascade,
  date date not null,
  real_steps integer check (real_steps is null or real_steps >= 0),
  even_mark_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (user_id, date)
);

alter table public.daily_steps enable row level security;

create policy "daily_steps_select_own" on public.daily_steps
  for select using (auth.uid() = user_id);

create policy "daily_steps_insert_own" on public.daily_steps
  for insert with check (auth.uid() = user_id);

create policy "daily_steps_update_own" on public.daily_steps
  for update using (auth.uid() = user_id);

create policy "daily_steps_delete_own" on public.daily_steps
  for delete using (auth.uid() = user_id);

grant select, insert, update, delete on public.daily_steps to authenticated;
```

Note: the `grant` line is required alongside RLS for PostgREST access, same reasoning as Task 2's `food_logs` grant (`auto_expose_new_tables` is unset in `supabase/config.toml`); `authenticated` only, no `anon`.

Note: `real_steps` is nullable — `null` means the app was never opened that day (no sync happened), distinct from a confirmed `0` steps walked. This is what lets Day History (Task 19) show "not tracked" instead of "0 steps" for a day the app was never opened.

- [ ] **Step 2: Apply and verify**

Run: `supabase db reset`
Expected: no errors; all three migrations applied.

- [ ] **Step 3: Commit**

```bash
git add supabase/migrations/0003_create_daily_steps.sql
git commit -m "Add daily_steps table with null-vs-zero real_steps and even_mark_at"
```

---

### Task 4: Nutritionix Edge Function — pure logic + tests

**Files:**
- Create: `supabase/migrations/0004_create_rate_limits.sql`
- Create: `supabase/functions/nutritionix-proxy/logic.ts`
- Create: `supabase/functions/nutritionix-proxy/logic.test.ts`

**Interfaces:**
- Produces: `mapNutritionixResponse(raw: NutritionixInstantResponse): MappedResult[]`, `classifyError(nutritionixStatus: number | null, isRateLimited: boolean): ErrorClassification`, `statusForClassification(classification: ErrorClassification): number`, `isOverRateLimit(requestCountInWindow: number): boolean`. Consumed by Task 5's `index.ts` handler.

- [ ] **Step 1: Write the rate-limits migration**

```sql
-- supabase/migrations/0004_create_rate_limits.sql
create table public.rate_limits (
  user_id uuid not null references auth.users(id) on delete cascade,
  window_start timestamptz not null,
  request_count integer not null default 1,
  primary key (user_id, window_start)
);

alter table public.rate_limits enable row level security;

-- No policies: this table is only ever touched by the Edge Function using
-- the service-role key, which bypasses RLS entirely. RLS is still enabled
-- with zero policies so a client querying it directly with a user JWT is
-- denied by default rather than by omission.
```

Run: `supabase db reset` — expect no errors, all 4 migrations applied.

- [ ] **Step 2: Write the failing tests for the pure logic functions**

```typescript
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

Deno.test("statusForClassification maps to the spec'd HTTP codes", () => {
  assertEquals(statusForClassification("rate_limited"), 429);
  assertEquals(statusForClassification("upstream_failure"), 502);
  assertEquals(statusForClassification("unexpected"), 500);
});

Deno.test("isOverRateLimit allows up to 30 requests per window", () => {
  assertEquals(isOverRateLimit(30), false);
  assertEquals(isOverRateLimit(31), true);
});
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `deno test supabase/functions/nutritionix-proxy/logic.test.ts`
Expected: FAIL — `logic.ts` does not exist yet (module not found).

- [ ] **Step 3: Implement `logic.ts`**

```typescript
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

export function classifyError(nutritionixStatus: number | null, isRateLimited: boolean): ErrorClassification {
  if (isRateLimited) return "rate_limited";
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
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `deno test supabase/functions/nutritionix-proxy/logic.test.ts`
Expected: PASS (8 tests).

- [ ] **Step 5: Commit**

```bash
git add supabase/migrations/0004_create_rate_limits.sql supabase/functions/nutritionix-proxy/logic.ts supabase/functions/nutritionix-proxy/logic.test.ts
git commit -m "Add Nutritionix Edge Function pure logic with tests: mapping, error classification, rate limiting"
```

---

### Task 5: Nutritionix Edge Function — HTTP handler

**Files:**
- Create: `supabase/functions/nutritionix-proxy/index.ts`

**Interfaces:**
- Consumes: `mapNutritionixResponse`, `classifyError`, `statusForClassification`, `isOverRateLimit` from Task 4's `logic.ts`.
- Produces: a deployed Edge Function reachable at `POST /functions/v1/nutritionix-proxy`, contract: request `{ query: string }` → success `200 { results: MappedResult[] }`, or `429`/`502`/`500` with `{ error: string }`. Consumed by Task 14's `NutritionixService`.

- [ ] **Step 1: Set Nutritionix secrets locally**

Run:
```bash
supabase secrets set NUTRITIONIX_APP_ID=<your-app-id> NUTRITIONIX_APP_KEY=<your-app-key>
```
(Get these from your Nutritionix developer account at https://developer.nutritionix.com — this is a per-developer credential, not something this plan can supply.)
Expected: confirms secrets set.

- [ ] **Step 2: Write the handler**

```typescript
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
```

- [ ] **Step 3: Serve it locally and smoke-test**

Run: `supabase functions serve nutritionix-proxy`, then in another terminal:
```bash
curl -i -X POST http://localhost:54321/functions/v1/nutritionix-proxy \
  -H "Authorization: Bearer <a-real-local-user-jwt>" \
  -H "Content-Type: application/json" \
  -d '{"query":"big mac"}'
```
Expected: `200` with a `results` array containing at least one item with `food_name` and `calories`. (Get a local test JWT by signing up a test user via `supabase.auth.signUp` against the local instance, or via the Supabase Studio UI at the URL printed by `supabase start`.)

- [ ] **Step 4: Commit**

```bash
git add supabase/functions/nutritionix-proxy/index.ts
git commit -m "Add Nutritionix Edge Function HTTP handler: JWT verification, rate limiting, proxying"
```

---

## Part 2: FoodStompersCore (pure Swift business logic)

### Task 6: Package scaffold

**Files:**
- Create: `ios/FoodStompersCore/Package.swift`

**Interfaces:**
- Produces: an empty, buildable Swift package named `FoodStompersCore` targeting iOS 17+. Every subsequent Part 2 task adds a source file + test file to this package.

- [ ] **Step 1: Write `Package.swift`**

```swift
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FoodStompersCore",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "FoodStompersCore", targets: ["FoodStompersCore"]),
    ],
    targets: [
        .target(name: "FoodStompersCore"),
        .testTarget(name: "FoodStompersCoreTests", dependencies: ["FoodStompersCore"]),
    ]
)
```

- [ ] **Step 2: Add an empty source file so the target builds**

Create `ios/FoodStompersCore/Sources/FoodStompersCore/FoodStompersCore.swift`:
```swift
// Intentionally empty — populated by subsequent tasks.
```

- [ ] **Step 3: Verify it builds and tests run (with zero tests)**

Run: `cd ios/FoodStompersCore && swift test`
Expected: builds successfully, "Executed 0 tests" (no failures).

- [ ] **Step 4: Commit**

```bash
git add ios/FoodStompersCore/Package.swift ios/FoodStompersCore/Sources
git commit -m "Scaffold FoodStompersCore Swift package"
```

---

### Task 7: Weight canonicalization

**Files:**
- Create: `ios/FoodStompersCore/Sources/FoodStompersCore/WeightUnit.swift`
- Test: `ios/FoodStompersCore/Tests/FoodStompersCoreTests/WeightUnitTests.swift`

**Interfaces:**
- Produces: `enum WeightUnit: String, Codable, Sendable { case lb, kg }`, `enum WeightCanonicalizer { static func toCanonicalKg(value: Double, unit: WeightUnit) -> Double; static func fromCanonicalKg(kg: Double, unit: WeightUnit) -> Double }`. Consumed by Task 16 (onboarding weight entry) and Task 8 (steps calculation, which always receives a canonical kg value).

- [ ] **Step 1: Write the failing tests**

```swift
// ios/FoodStompersCore/Tests/FoodStompersCoreTests/WeightUnitTests.swift
import XCTest
@testable import FoodStompersCore

final class WeightUnitTests: XCTestCase {
    func testToCanonicalKgFromKgIsIdentity() {
        let result = WeightCanonicalizer.toCanonicalKg(value: 70, unit: .kg)
        XCTAssertEqual(result, 70, accuracy: 0.0001)
    }

    func testToCanonicalKgFromLbConverts() {
        let result = WeightCanonicalizer.toCanonicalKg(value: 154, unit: .lb)
        XCTAssertEqual(result, 69.85, accuracy: 0.01)
    }

    func testRoundTripLbToKgToLbPreservesValue() {
        let kg = WeightCanonicalizer.toCanonicalKg(value: 200, unit: .lb)
        let backToLb = WeightCanonicalizer.fromCanonicalKg(kg: kg, unit: .lb)
        XCTAssertEqual(backToLb, 200, accuracy: 0.001)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ios/FoodStompersCore && swift test --filter WeightUnitTests`
Expected: FAIL — `WeightUnit`/`WeightCanonicalizer` not defined.

- [ ] **Step 3: Implement**

```swift
// ios/FoodStompersCore/Sources/FoodStompersCore/WeightUnit.swift
import Foundation

public enum WeightUnit: String, Codable, Sendable {
    case lb
    case kg
}

public enum WeightCanonicalizer {
    private static let kgPerLb = 0.45359237

    /// Converts a user-entered weight to the canonical storage unit (kg),
    /// so the steps calculation never mixes lb and kg.
    public static func toCanonicalKg(value: Double, unit: WeightUnit) -> Double {
        switch unit {
        case .kg: return value
        case .lb: return value * kgPerLb
        }
    }

    /// Converts a canonical kg value back to the given display unit.
    public static func fromCanonicalKg(kg: Double, unit: WeightUnit) -> Double {
        switch unit {
        case .kg: return kg
        case .lb: return kg / kgPerLb
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ios/FoodStompersCore && swift test --filter WeightUnitTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/FoodStompersCore/Sources/FoodStompersCore/WeightUnit.swift ios/FoodStompersCore/Tests/FoodStompersCoreTests/WeightUnitTests.swift
git commit -m "Add weight unit canonicalization (lb/kg to internal kg)"
```

---

### Task 8: Steps calculator

**Files:**
- Create: `ios/FoodStompersCore/Sources/FoodStompersCore/StepsCalculator.swift`
- Test: `ios/FoodStompersCore/Tests/FoodStompersCoreTests/StepsCalculatorTests.swift`

**Interfaces:**
- Consumes: canonical `weightKg: Double` (from Task 7).
- Produces: `enum StepsCalculator { static func stepsToBurn(calories: Double, weightKg: Double) -> Int }`. Consumed by Task 11 (outbox, at log time) and Task 17 (Today screen).

- [ ] **Step 1: Write the failing tests**

```swift
// ios/FoodStompersCore/Tests/FoodStompersCoreTests/StepsCalculatorTests.swift
import XCTest
@testable import FoodStompersCore

final class StepsCalculatorTests: XCTestCase {
    func testStepsToBurnForAverageWeight() {
        let steps = StepsCalculator.stepsToBurn(calories: 563, weightKg: 70)
        XCTAssertEqual(steps, 11_260)
    }

    func testStepsToBurnScalesInverselyWithWeight() {
        let lighter = StepsCalculator.stepsToBurn(calories: 500, weightKg: 50)
        let heavier = StepsCalculator.stepsToBurn(calories: 500, weightKg: 100)
        XCTAssertGreaterThan(lighter, heavier)
    }

    func testStepsToBurnIsZeroForZeroCalories() {
        XCTAssertEqual(StepsCalculator.stepsToBurn(calories: 0, weightKg: 70), 0)
    }

    func testStepsToBurnIsZeroForNegativeCalories() {
        XCTAssertEqual(StepsCalculator.stepsToBurn(calories: -10, weightKg: 70), 0)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ios/FoodStompersCore && swift test --filter StepsCalculatorTests`
Expected: FAIL — `StepsCalculator` not defined.

- [ ] **Step 3: Implement**

```swift
// ios/FoodStompersCore/Sources/FoodStompersCore/StepsCalculator.swift
import Foundation

public enum StepsCalculator {
    /// Approximate calories burned per step per kilogram of body weight.
    /// Derived from the commonly cited estimate that a ~70kg adult burns
    /// roughly 100 calories per 2,000 steps (~0.05 cal/step at 70kg).
    /// A playful approximation, not a clinical figure — matches the
    /// spec's "fun, not clinical" framing.
    private static let caloriesPerStepPerKg = 0.05 / 70.0

    public static func caloriesBurnedPerStep(weightKg: Double) -> Double {
        weightKg * caloriesPerStepPerKg
    }

    /// Steps needed to burn off the given calories at the given canonical
    /// weight (kg). Returns 0 for non-positive calories or weight.
    public static func stepsToBurn(calories: Double, weightKg: Double) -> Int {
        guard calories > 0, weightKg > 0 else { return 0 }
        let perStep = caloriesBurnedPerStep(weightKg: weightKg)
        return Int((calories / perStep).rounded())
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ios/FoodStompersCore && swift test --filter StepsCalculatorTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/FoodStompersCore/Sources/FoodStompersCore/StepsCalculator.swift ios/FoodStompersCore/Tests/FoodStompersCoreTests/StepsCalculatorTests.swift
git commit -m "Add steps-to-burn calculator (calories + weight -> steps)"
```

---

### Task 9: Day-bucketing

**Files:**
- Create: `ios/FoodStompersCore/Sources/FoodStompersCore/DayBucketing.swift`
- Test: `ios/FoodStompersCore/Tests/FoodStompersCoreTests/DayBucketingTests.swift`

**Interfaces:**
- Produces: `enum DayBucketing { static func startOfDay(for:calendar:) -> Date; static func groupByLocalDay<T>(items:loggedAt:calendar:) -> [Date: [T]]; static func itemsForToday<T>(items:loggedAt:now:calendar:) -> [T] }`. Consumed by Task 17 (Today's log) and Task 19 (Day History).

- [ ] **Step 1: Write the failing tests**

```swift
// ios/FoodStompersCore/Tests/FoodStompersCoreTests/DayBucketingTests.swift
import XCTest
@testable import FoodStompersCore

final class DayBucketingTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return cal
    }

    func testItemsForTodayExcludesYesterdaysLateNightEntry() {
        let yesterday1159pm = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 23, minute: 59))!
        let today1201am = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 1))!

        let result = DayBucketing.itemsForToday(
            items: [yesterday1159pm], loggedAt: { $0 }, now: today1201am, calendar: calendar
        )

        XCTAssertTrue(result.isEmpty, "an entry logged 11:59pm the prior day must not count as today")
    }

    func testItemsForTodayIncludesEntryLoggedMinutesAgoToday() {
        let today1201am = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 1))!
        let today1205am = calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 0, minute: 5))!

        let result = DayBucketing.itemsForToday(
            items: [today1201am], loggedAt: { $0 }, now: today1205am, calendar: calendar
        )

        XCTAssertEqual(result, [today1201am])
    }

    func testGroupByLocalDaySeparatesTwoDifferentDays() {
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
        let day2 = calendar.date(from: DateComponents(year: 2026, month: 3, day: 11, hour: 12))!

        let groups = DayBucketing.groupByLocalDay(items: [day1, day2], loggedAt: { $0 }, calendar: calendar)

        XCTAssertEqual(groups.count, 2)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ios/FoodStompersCore && swift test --filter DayBucketingTests`
Expected: FAIL — `DayBucketing` not defined.

- [ ] **Step 3: Implement**

```swift
// ios/FoodStompersCore/Sources/FoodStompersCore/DayBucketing.swift
import Foundation

public enum DayBucketing {
    /// Start-of-day boundary for `date` in the given (device-local)
    /// calendar's timezone. Two dates are "the same day" if they share
    /// this boundary — never a raw SQL `date()` cast, which would bucket
    /// by the database server's (UTC) timezone instead.
    public static func startOfDay(for date: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: date)
    }

    /// Groups items by local calendar day, keyed by each day's
    /// start-of-day Date.
    public static func groupByLocalDay<T>(
        items: [T],
        loggedAt: (T) -> Date,
        calendar: Calendar = .current
    ) -> [Date: [T]] {
        Dictionary(grouping: items) { startOfDay(for: loggedAt($0), calendar: calendar) }
    }

    /// Only the items whose `loggedAt` falls on the same local calendar
    /// day as `now`.
    public static func itemsForToday<T>(
        items: [T],
        loggedAt: (T) -> Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [T] {
        let today = startOfDay(for: now, calendar: calendar)
        return items.filter { startOfDay(for: loggedAt($0), calendar: calendar) == today }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ios/FoodStompersCore && swift test --filter DayBucketingTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/FoodStompersCore/Sources/FoodStompersCore/DayBucketing.swift ios/FoodStompersCore/Tests/FoodStompersCoreTests/DayBucketingTests.swift
git commit -m "Add device-local-day bucketing (never server/UTC date())"
```

---

### Task 10: Daily progress (percentage + even mark)

**Files:**
- Create: `ios/FoodStompersCore/Sources/FoodStompersCore/DailyProgress.swift`
- Test: `ios/FoodStompersCore/Tests/FoodStompersCoreTests/DailyProgressTests.swift`

**Interfaces:**
- Produces: `enum ProgressDisplay: Equatable { case percentage(Double), rawSteps(Int) }`, `enum DailyProgress { static func display(showingPercentage:realStepsWalked:stepsNeeded:) -> ProgressDisplay; static func shouldSetEvenMark(realStepsWalked:stepsNeeded:existingEvenMarkAt:) -> Bool }`. Consumed by Task 17 (Today screen's tap-to-flip number and even-mark badge).

- [ ] **Step 1: Write the failing tests**

```swift
// ios/FoodStompersCore/Tests/FoodStompersCoreTests/DailyProgressTests.swift
import XCTest
@testable import FoodStompersCore

final class DailyProgressTests: XCTestCase {
    func testDisplayShowsPercentageWhenRequested() {
        let result = DailyProgress.display(showingPercentage: true, realStepsWalked: 5000, stepsNeeded: 10000)
        XCTAssertEqual(result, .percentage(50))
    }

    func testDisplayFallsBackToRawStepsWalkedWhenNothingLoggedYet() {
        let result = DailyProgress.display(showingPercentage: true, realStepsWalked: 3000, stepsNeeded: 0)
        XCTAssertEqual(result, .rawSteps(3000))
    }

    func testDisplayShowsRawStepsNeededWhenNotShowingPercentage() {
        let result = DailyProgress.display(showingPercentage: false, realStepsWalked: 3000, stepsNeeded: 8000)
        XCTAssertEqual(result, .rawSteps(8000))
    }

    func testShouldSetEvenMarkTrueOnFirstCrossing() {
        XCTAssertTrue(DailyProgress.shouldSetEvenMark(realStepsWalked: 10000, stepsNeeded: 9500, existingEvenMarkAt: nil))
    }

    func testShouldSetEvenMarkFalseWhenAlreadyRecorded() {
        let result = DailyProgress.shouldSetEvenMark(realStepsWalked: 12000, stepsNeeded: 9500, existingEvenMarkAt: Date())
        XCTAssertFalse(result, "must not re-fire once already recorded, e.g. after a force-quit and relaunch")
    }

    func testShouldSetEvenMarkFalseBelowThreshold() {
        XCTAssertFalse(DailyProgress.shouldSetEvenMark(realStepsWalked: 4000, stepsNeeded: 9500, existingEvenMarkAt: nil))
    }

    func testShouldSetEvenMarkFalseWhenNothingLoggedYet() {
        XCTAssertFalse(DailyProgress.shouldSetEvenMark(realStepsWalked: 3000, stepsNeeded: 0, existingEvenMarkAt: nil))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ios/FoodStompersCore && swift test --filter DailyProgressTests`
Expected: FAIL — `DailyProgress`/`ProgressDisplay` not defined.

- [ ] **Step 3: Implement**

```swift
// ios/FoodStompersCore/Sources/FoodStompersCore/DailyProgress.swift
import Foundation

public enum ProgressDisplay: Equatable {
    case percentage(Double)
    case rawSteps(Int)
}

public enum DailyProgress {
    /// What the tap-to-flip hero number should show. When nothing's been
    /// logged yet (`stepsNeeded == 0`), percentage is undefined, so this
    /// falls back to showing real steps walked directly (no divide-by-zero).
    public static func display(
        showingPercentage: Bool,
        realStepsWalked: Int,
        stepsNeeded: Int
    ) -> ProgressDisplay {
        guard showingPercentage else { return .rawSteps(stepsNeeded) }
        guard stepsNeeded > 0 else { return .rawSteps(realStepsWalked) }
        let percentage = Double(realStepsWalked) / Double(stepsNeeded) * 100
        return .percentage(percentage)
    }

    /// Whether the "even mark" should be set for the first time today.
    /// True only when the percentage has just reached/crossed 100% AND it
    /// hasn't already been recorded (`existingEvenMarkAt == nil`). Callers
    /// should persist this as a conditional write (only when currently
    /// null) so two near-simultaneous updates can't double-fire it.
    public static func shouldSetEvenMark(
        realStepsWalked: Int,
        stepsNeeded: Int,
        existingEvenMarkAt: Date?
    ) -> Bool {
        guard existingEvenMarkAt == nil else { return false }
        guard stepsNeeded > 0 else { return false }
        return realStepsWalked >= stepsNeeded
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ios/FoodStompersCore && swift test --filter DailyProgressTests`
Expected: PASS (7 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/FoodStompersCore/Sources/FoodStompersCore/DailyProgress.swift ios/FoodStompersCore/Tests/FoodStompersCoreTests/DailyProgressTests.swift
git commit -m "Add daily progress display and even-mark first-crossing logic"
```

---

### Task 11: Search request sequencer

**Files:**
- Create: `ios/FoodStompersCore/Sources/FoodStompersCore/SearchRequestSequencer.swift`
- Test: `ios/FoodStompersCore/Tests/FoodStompersCoreTests/SearchRequestSequencerTests.swift`

**Interfaces:**
- Produces: `final class SearchRequestSequencer { func nextSequence() -> Int; func isCurrent(sequence: Int) -> Bool }`. Consumed by Task 14 (`NutritionixService`'s debounced search).

- [ ] **Step 1: Write the failing tests**

```swift
// ios/FoodStompersCore/Tests/FoodStompersCoreTests/SearchRequestSequencerTests.swift
import XCTest
@testable import FoodStompersCore

final class SearchRequestSequencerTests: XCTestCase {
    func testFirstResponseIsCurrentWhenNoNewerRequestIssued() {
        let sequencer = SearchRequestSequencer()
        let seq = sequencer.nextSequence()
        XCTAssertTrue(sequencer.isCurrent(sequence: seq))
    }

    func testStaleResponseIsNotCurrentAfterANewerRequestIsIssued() {
        let sequencer = SearchRequestSequencer()
        let staleSeq = sequencer.nextSequence()
        _ = sequencer.nextSequence()

        XCTAssertFalse(sequencer.isCurrent(sequence: staleSeq))
    }

    func testLatestResponseIsCurrentEvenIfItArrivesFirst() {
        let sequencer = SearchRequestSequencer()
        _ = sequencer.nextSequence()
        let latestSeq = sequencer.nextSequence()

        XCTAssertTrue(sequencer.isCurrent(sequence: latestSeq))
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ios/FoodStompersCore && swift test --filter SearchRequestSequencerTests`
Expected: FAIL — `SearchRequestSequencer` not defined.

- [ ] **Step 3: Implement**

```swift
// ios/FoodStompersCore/Sources/FoodStompersCore/SearchRequestSequencer.swift
import Foundation

/// Guards against a slow, stale search response overwriting the results
/// of a newer, faster one during debounced type-ahead search. Not
/// thread-safe by itself — confine an instance to a single actor/queue
/// (e.g. the `@MainActor` view model that owns the search UI).
public final class SearchRequestSequencer {
    private var latestIssuedSequence = 0

    public init() {}

    /// Call when starting a new search request; returns the sequence
    /// number to tag that request with.
    public func nextSequence() -> Int {
        latestIssuedSequence += 1
        return latestIssuedSequence
    }

    /// Call when a response comes back. True if still the most recent
    /// request issued (safe to apply); false if stale (discard it).
    public func isCurrent(sequence: Int) -> Bool {
        sequence == latestIssuedSequence
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ios/FoodStompersCore && swift test --filter SearchRequestSequencerTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add ios/FoodStompersCore/Sources/FoodStompersCore/SearchRequestSequencer.swift ios/FoodStompersCore/Tests/FoodStompersCoreTests/SearchRequestSequencerTests.swift
git commit -m "Add search request sequencer to guard against stale type-ahead responses"
```

---

### Task 12: Food log outbox (optimistic insert + dedup)

**Files:**
- Create: `ios/FoodStompersCore/Sources/FoodStompersCore/FoodLogOutbox.swift`
- Test: `ios/FoodStompersCore/Tests/FoodStompersCoreTests/FoodLogOutboxTests.swift`

**Interfaces:**
- Consumes: `StepsCalculator.stepsToBurn` (Task 8) is used by callers to compute `stepsCalculated` before constructing a `FoodLogEntry`.
- Produces: `struct FoodLogEntry: Identifiable, Equatable, Sendable` (fields: `id: UUID`, `foodName: String`, `calories: Double`, `source: FoodLogSource`, `stepsCalculated: Int`, `loggedAt: Date`, `syncState: SyncState`), `final class FoodLogOutbox { var entries: [FoodLogEntry]; func addPending(_:) -> FoodLogEntry; func markSynced(id:); func markFailed(id:); var hasPendingSync: Bool; func totalStepsNeeded() -> Int }`. Consumed by Task 17 (Today screen) and Task 20 (Settings' sign-out block).

- [ ] **Step 1: Write the failing tests**

```swift
// ios/FoodStompersCore/Tests/FoodStompersCoreTests/FoodLogOutboxTests.swift
import XCTest
@testable import FoodStompersCore

final class FoodLogOutboxTests: XCTestCase {
    func testAddPendingAppearsImmediatelyAndCountsTowardTotal() {
        let outbox = FoodLogOutbox()
        let entry = FoodLogEntry(foodName: "Big Mac", calories: 563, source: .nutritionix, stepsCalculated: 11260)

        outbox.addPending(entry)

        XCTAssertEqual(outbox.entries.count, 1)
        XCTAssertEqual(outbox.totalStepsNeeded(), 11260)
        XCTAssertTrue(outbox.hasPendingSync)
    }

    func testMarkSyncedClearsHasPendingSync() {
        let outbox = FoodLogOutbox()
        let entry = FoodLogEntry(foodName: "Fries", calories: 320, source: .nutritionix, stepsCalculated: 6400)
        outbox.addPending(entry)

        outbox.markSynced(id: entry.id)

        XCTAssertFalse(outbox.hasPendingSync)
        XCTAssertEqual(outbox.entries.first?.syncState, .synced)
    }

    func testMarkFailedKeepsEntryVisibleRatherThanRemovingIt() {
        let outbox = FoodLogOutbox()
        let entry = FoodLogEntry(foodName: "Home-cooked chili", calories: 450, source: .manual, stepsCalculated: 9000)
        outbox.addPending(entry)

        outbox.markFailed(id: entry.id)

        XCTAssertEqual(outbox.entries.count, 1, "a failed sync must never silently remove the item from the log")
        XCTAssertEqual(outbox.entries.first?.syncState, .failed)
    }

    func testTotalStepsNeededSumsAcrossMultipleEntries() {
        let outbox = FoodLogOutbox()
        outbox.addPending(FoodLogEntry(foodName: "A", calories: 100, source: .manual, stepsCalculated: 2000))
        outbox.addPending(FoodLogEntry(foodName: "B", calories: 200, source: .nutritionix, stepsCalculated: 4000))

        XCTAssertEqual(outbox.totalStepsNeeded(), 6000)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ios/FoodStompersCore && swift test --filter FoodLogOutboxTests`
Expected: FAIL — `FoodLogOutbox`/`FoodLogEntry` not defined.

- [ ] **Step 3: Implement**

```swift
// ios/FoodStompersCore/Sources/FoodStompersCore/FoodLogOutbox.swift
import Foundation

public enum FoodLogSource: String, Codable, Sendable {
    case nutritionix
    case manual
}

public enum SyncState: Equatable, Sendable {
    case pending
    case synced
    case failed
}

public struct FoodLogEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var foodName: String
    public var calories: Double
    public var source: FoodLogSource
    public var stepsCalculated: Int
    public var loggedAt: Date
    public var syncState: SyncState

    public init(
        id: UUID = UUID(),
        foodName: String,
        calories: Double,
        source: FoodLogSource,
        stepsCalculated: Int,
        loggedAt: Date = Date(),
        syncState: SyncState = .pending
    ) {
        self.id = id
        self.foodName = foodName
        self.calories = calories
        self.source = source
        self.stepsCalculated = stepsCalculated
        self.loggedAt = loggedAt
        self.syncState = syncState
    }
}

/// The in-memory, optimistic view of today's log while entries are
/// (re)synced to Supabase in the background. New entries appear and count
/// toward the daily total immediately, before the network round-trip
/// completes — per the spec's "never silently loses an item" requirement.
public final class FoodLogOutbox {
    public private(set) var entries: [FoodLogEntry] = []

    public init() {}

    @discardableResult
    public func addPending(_ entry: FoodLogEntry) -> FoodLogEntry {
        entries.append(entry)
        return entry
    }

    /// Marks an entry synced. A retried insert of the same `id` is
    /// idempotent server-side (`ON CONFLICT (id) DO NOTHING`); this just
    /// reflects that outcome in local state.
    public func markSynced(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].syncState = .synced
    }

    public func markFailed(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].syncState = .failed
    }

    public var hasPendingSync: Bool {
        entries.contains { $0.syncState == .pending }
    }

    /// Total steps needed across all entries currently in the outbox.
    /// Pending, synced, and failed entries all still count — a failed
    /// sync doesn't remove the item from view, per spec.
    public func totalStepsNeeded() -> Int {
        entries.reduce(0) { $0 + $1.stepsCalculated }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ios/FoodStompersCore && swift test --filter FoodLogOutboxTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Run the full FoodStompersCore suite**

Run: `cd ios/FoodStompersCore && swift test`
Expected: PASS (24 tests total across all Part 2 tasks).

- [ ] **Step 6: Commit**

```bash
git add ios/FoodStompersCore/Sources/FoodStompersCore/FoodLogOutbox.swift ios/FoodStompersCore/Tests/FoodStompersCoreTests/FoodLogOutboxTests.swift
git commit -m "Add optimistic food-log outbox with client-generated-id dedup"
```

---

## Part 3: iOS App (SwiftUI)

### Task 13: Xcode project scaffold via XcodeGen

**Files:**
- Create: `ios/FoodStompers/project.yml`
- Create: `ios/FoodStompers/FoodStompers/FoodStompersApp.swift`
- Create: `ios/FoodStompers/FoodStompers/ContentView.swift`
- Create: `ios/.gitignore`

**Interfaces:**
- Consumes: the `FoodStompersCore` package (Task 6-12) as a local Swift package dependency.
- Produces: a buildable `FoodStompers.xcodeproj` (generated, not committed) with a single placeholder screen. Every subsequent Part 3 task adds files under `ios/FoodStompers/FoodStompers/`.

- [ ] **Step 1: Install XcodeGen**

Run: `brew install xcodegen`
Expected: `xcodegen --version` prints a version number.

- [ ] **Step 2: Write `project.yml`**

```yaml
# ios/FoodStompers/project.yml
name: FoodStompers
options:
  bundleIdPrefix: com.chinsanlim
packages:
  FoodStompersCore:
    path: ../FoodStompersCore
targets:
  FoodStompers:
    type: application
    platform: iOS
    deploymentTarget: "17.0"
    sources:
      - path: FoodStompers
    dependencies:
      - package: FoodStompersCore
    info:
      path: FoodStompers/Info.plist
      properties:
        UILaunchScreen: {}
        NSHealthShareUsageDescription: "food-stompers reads your daily step count to compare it against the calories you've logged."
    entitlements:
      path: FoodStompers/FoodStompers.entitlements
      properties:
        com.apple.developer.healthkit: true
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.chinsanlim.foodstompers
```

Note: before building for a real device or TestFlight, set `DEVELOPMENT_TEAM` (your Apple Developer Team ID, found in Xcode → Settings → Accounts) either in `project.yml`'s `settings.base` or directly in Xcode's Signing & Capabilities tab after generating the project — this is a per-developer-account value this plan cannot supply.

- [ ] **Step 3: Write the minimal app entry point and placeholder view**

```swift
// ios/FoodStompers/FoodStompers/FoodStompersApp.swift
import SwiftUI

@main
struct FoodStompersApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
```

```swift
// ios/FoodStompers/FoodStompers/ContentView.swift
import SwiftUI

struct ContentView: View {
    var body: some View {
        Text("food-stompers")
    }
}

#Preview {
    ContentView()
}
```

- [ ] **Step 4: Gitignore the generated Xcode project**

```
# ios/.gitignore
FoodStompers/FoodStompers.xcodeproj/
```

(`project.yml` is the source of truth; the generated `.xcodeproj` is a build artifact regenerated by `xcodegen generate`, avoiding merge conflicts in its opaque `.pbxproj` format.)

- [ ] **Step 5: Generate and build the project**

Run:
```bash
cd ios/FoodStompers && xcodegen generate
xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build
```
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 6: Commit**

```bash
git add ios/.gitignore ios/FoodStompers/project.yml ios/FoodStompers/FoodStompers/FoodStompersApp.swift ios/FoodStompers/FoodStompers/ContentView.swift
git commit -m "Scaffold FoodStompers Xcode app via XcodeGen, wired to FoodStompersCore"
```

---

### Task 14: Supabase client + Google sign-in

**Files:**
- Modify: `ios/FoodStompers/project.yml` (add `supabase-swift` and `GoogleSignIn` package dependencies)
- Create: `ios/FoodStompers/FoodStompers/Services/AuthService.swift`
- Create: `ios/FoodStompers/FoodStompers/SupabaseConfig.swift`

**Interfaces:**
- Produces: `final class AuthService: ObservableObject { @Published var currentUserId: UUID?; func signInWithGoogle() async throws; func signOut() async throws }`. Consumed by Task 15 (Sign-in view) and every screen needing the current user's id.

- [ ] **Step 1: Add package dependencies to `project.yml`**

```yaml
# ios/FoodStompers/project.yml (add under the existing `packages:` key)
packages:
  FoodStompersCore:
    path: ../FoodStompersCore
  Supabase:
    url: https://github.com/supabase/supabase-swift
    from: 2.20.0
  GoogleSignIn:
    url: https://github.com/google/GoogleSignIn-iOS
    from: 7.1.0
```

```yaml
# and under targets.FoodStompers.dependencies:
    dependencies:
      - package: FoodStompersCore
      - package: Supabase
        product: Supabase
      - package: GoogleSignIn
        product: GoogleSignIn
```

- [ ] **Step 2: Add Supabase project URL/anon key and Google OAuth client ID as build config**

```swift
// ios/FoodStompers/FoodStompers/SupabaseConfig.swift
import Foundation

enum SupabaseConfig {
    // Get these from your Supabase project's Settings > API page.
    // Safe to compile into the client — the anon key is a public,
    // RLS-constrained key, not a secret (the Nutritionix key never
    // appears in this app, per the Edge Function proxy).
    static let projectURL = URL(string: "https://<your-project-ref>.supabase.co")!
    static let anonKey = "<your-anon-key>"
}

enum GoogleSignInConfig {
    // Get this from the Google Cloud Console's OAuth client for iOS.
    static let clientID = "<your-google-oauth-client-id>.apps.googleusercontent.com"
}
```

Note: these three values are per-developer-account configuration (your own Supabase project and Google Cloud OAuth client), not something this plan can know in advance — fill them in from your own accounts before building.

- [ ] **Step 3: Implement `AuthService`**

```swift
// ios/FoodStompers/FoodStompers/Services/AuthService.swift
import Foundation
import Supabase
import GoogleSignIn

@MainActor
final class AuthService: ObservableObject {
    @Published var currentUserId: UUID?

    let supabase: SupabaseClient

    init() {
        supabase = SupabaseClient(supabaseURL: SupabaseConfig.projectURL, supabaseKey: SupabaseConfig.anonKey)
    }

    func restoreSession() async {
        if let session = try? await supabase.auth.session {
            currentUserId = session.user.id
        }
    }

    func signInWithGoogle() async throws {
        guard let rootViewController = await UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
            .first?.rootViewController
        else {
            throw AuthServiceError.noPresentingViewController
        }

        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: rootViewController)
        guard let idToken = result.user.idToken?.tokenString else {
            throw AuthServiceError.missingIDToken
        }

        let session = try await supabase.auth.signInWithIdToken(
            credentials: .init(provider: .google, idToken: idToken)
        )
        currentUserId = session.user.id
    }

    func signOut() async throws {
        try await supabase.auth.signOut()
        GIDSignIn.sharedInstance.signOut()
        currentUserId = nil
    }
}

enum AuthServiceError: Error {
    case noPresentingViewController
    case missingIDToken
}
```

Note for implementer: `supabase-swift`'s exact `signInWithIdToken` method name/signature has shifted across versions in the past — verify it against the version pinned in `project.yml` (2.20.0+) before building, and adjust if the current API differs.

- [ ] **Step 4: Generate, build, and manually verify**

Run: `cd ios/FoodStompers && xcodegen generate && xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build`
Expected: `** BUILD SUCCEEDED **` (package dependencies resolve; no compile errors referencing the placeholders above once filled in with real values).

- [ ] **Step 5: Commit**

```bash
git add ios/FoodStompers/project.yml ios/FoodStompers/FoodStompers/Services/AuthService.swift ios/FoodStompers/FoodStompers/SupabaseConfig.swift
git commit -m "Add Supabase client and Google sign-in via AuthService"
```

---

### Task 15: Nutritionix service

**Files:**
- Create: `ios/FoodStompers/FoodStompers/Services/NutritionixService.swift`

**Interfaces:**
- Consumes: `SearchRequestSequencer` (Task 11), `AuthService.supabase` (Task 14) for the authenticated function call.
- Produces: `struct FoodSearchResult: Identifiable, Equatable { let food_name: String; let calories: Double }`, `final class NutritionixService { func search(query: String) async throws -> [FoodSearchResult] }`. Consumed by Task 17 (Today screen's search bar).

- [ ] **Step 1: Implement**

```swift
// ios/FoodStompers/FoodStompers/Services/NutritionixService.swift
import Foundation
import Supabase

struct FoodSearchResult: Identifiable, Equatable {
    var id: String { food_name }
    let food_name: String
    let calories: Double
}

enum NutritionixServiceError: Error {
    case rateLimited
    case upstreamFailure
    case unexpected
}

final class NutritionixService {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient) {
        self.supabase = supabase
    }

    func search(query: String) async throws -> [FoodSearchResult] {
        struct RequestBody: Encodable { let query: String }
        struct ResponseBody: Decodable { let results: [FoodSearchResult] }

        do {
            let response: ResponseBody = try await supabase.functions.invoke(
                "nutritionix-proxy",
                options: .init(body: RequestBody(query: query))
            )
            return response.results
        } catch let error as FunctionsError {
            switch error {
            case .httpError(let code, _) where code == 429:
                throw NutritionixServiceError.rateLimited
            case .httpError(let code, _) where code == 502:
                throw NutritionixServiceError.upstreamFailure
            default:
                throw NutritionixServiceError.unexpected
            }
        }
    }
}

extension FoodSearchResult: Decodable {}
```

Note for implementer: verify `supabase-swift`'s `functions.invoke` signature and its error type (`FunctionsError` and its cases) against the pinned version — this shape is correct as of recent supabase-swift releases but third-party library APIs can shift.

- [ ] **Step 2: Generate, build, and manually verify**

Run: `cd ios/FoodStompers && xcodegen generate && xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 3: Commit**

```bash
git add ios/FoodStompers/FoodStompers/Services/NutritionixService.swift
git commit -m "Add NutritionixService calling the Edge Function via supabase-swift"
```

---

### Task 16: HealthKit service

**Files:**
- Create: `ios/FoodStompers/FoodStompers/Services/HealthKitService.swift`

**Interfaces:**
- Produces: `final class HealthKitService: ObservableObject { @Published var todayStepCount: Int?; @Published var readAccessLikelyDenied: Bool; var hasRequestedOnThisDevice: Bool; func requestAuthorization() async throws; func startObservingTodaySteps() }`. Consumed by Task 17 (Today screen and Onboarding's resume-flow check) and Task 18 (Onboarding's HealthKit permission step).

- [ ] **Step 1: Implement**

```swift
// ios/FoodStompers/FoodStompers/Services/HealthKitService.swift
import Foundation
import HealthKit

@MainActor
final class HealthKitService: ObservableObject {
    @Published var todayStepCount: Int?
    /// iOS never tells an app whether read access was specifically denied
    /// (only whether the authorization prompt has been shown). This is a
    /// heuristic: true only after we've requested authorization AND a
    /// plausible step-count query has returned nothing over a reasonable
    /// number of attempts — not a definitive "denied" flag.
    @Published var readAccessLikelyDenied = false

    private let healthStore = HKHealthStore()
    private var observerQuery: HKObserverQuery?
    private var queryAttemptsWithNoData = 0
    private let maxAttemptsBeforeAssumingDenied = 3
    private let hasRequestedDefaultsKey = "healthKitPermissionRequested"

    private var stepCountType: HKQuantityType {
        HKQuantityType.quantityType(forIdentifier: .stepCount)!
    }

    /// Whether this *device* has already shown the HealthKit permission
    /// prompt. Unlike weight (stored in Supabase, tied to the account),
    /// HealthKit authorization is per-install/per-device — a reinstall or
    /// a second phone needs to ask again even though the account already
    /// has a weight on file. Tracked locally since HealthKit itself
    /// deliberately doesn't expose read-permission state (see
    /// `readAccessLikelyDenied` above). `@Published` (backed by
    /// UserDefaults, not computed from it) so SwiftUI's routing in
    /// `ContentView` reacts immediately once permission is requested,
    /// rather than only after the next full view re-evaluation.
    @Published private(set) var hasRequestedOnThisDevice: Bool

    init() {
        hasRequestedOnThisDevice = UserDefaults.standard.bool(forKey: "healthKitPermissionRequested")
    }

    func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        try await healthStore.requestAuthorization(toShare: [], read: [stepCountType])
        UserDefaults.standard.set(true, forKey: hasRequestedDefaultsKey)
        hasRequestedOnThisDevice = true
    }

    /// Starts a live, foreground-only observer that re-queries today's
    /// cumulative step count whenever HealthKit reports new step data.
    func startObservingTodaySteps() {
        let query = HKObserverQuery(sampleType: stepCountType, predicate: nil) { [weak self] _, completionHandler, _ in
            Task { @MainActor in
                await self?.refreshTodayStepCount()
                completionHandler()
            }
        }
        observerQuery = query
        healthStore.execute(query)
        Task { await refreshTodayStepCount() }
    }

    func stopObserving() {
        if let observerQuery {
            healthStore.stop(observerQuery)
        }
        observerQuery = nil
    }

    private func refreshTodayStepCount() async {
        let now = Date()
        let startOfDay = Calendar.current.startOfDay(for: now)
        let predicate = HKQuery.predicateForSamples(withStart: startOfDay, end: now, options: .strictStartDate)

        let statistics: HKStatistics? = await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: stepCountType, quantitySamplePredicate: predicate, options: .cumulativeSum) { _, result, _ in
                continuation.resume(returning: result)
            }
            healthStore.execute(query)
        }

        if let sum = statistics?.sumQuantity() {
            todayStepCount = Int(sum.doubleValue(for: .count()))
            queryAttemptsWithNoData = 0
            readAccessLikelyDenied = false
        } else {
            queryAttemptsWithNoData += 1
            if queryAttemptsWithNoData >= maxAttemptsBeforeAssumingDenied {
                readAccessLikelyDenied = true
            }
        }
    }
}
```

- [ ] **Step 2: Generate, build, and manually verify**

Run: `cd ios/FoodStompers && xcodegen generate && xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 3: Commit**

```bash
git add ios/FoodStompers/FoodStompers/Services/HealthKitService.swift
git commit -m "Add HealthKitService: foreground-only live step count with denial heuristic"
```

---

### Task 17: Sign-in and Onboarding views

**Files:**
- Create: `ios/FoodStompers/FoodStompers/Views/SignInView.swift`
- Create: `ios/FoodStompers/FoodStompers/Views/OnboardingView.swift`
- Modify: `ios/FoodStompers/FoodStompers/ContentView.swift`
- Modify: `ios/FoodStompers/FoodStompers/FoodStompersApp.swift` (Google OAuth redirect callback)
- Modify: `ios/FoodStompers/project.yml` (URL scheme for the OAuth redirect)

**Interfaces:**
- Consumes: `AuthService` (Task 14), `HealthKitService` (Task 16), `WeightCanonicalizer`/`WeightUnit` (Task 7).
- Produces: routes the app to Sign-in → Onboarding → main app based on `AuthService.currentUserId` and whether a `profiles` row exists. Consumed by `ContentView` as the app's root routing.

- [ ] **Step 0: Wire the Google OAuth redirect callback**

`AuthService.signInWithGoogle()` (Task 14) hands off to a system browser/webview for the OAuth flow; without a registered URL scheme and an app-level handler, the browser has nowhere to redirect back to and sign-in silently hangs after the user approves. Two pieces:

Add a URL scheme to `project.yml`'s `info.properties` (alongside the existing `NSHealthShareUsageDescription`):

```yaml
        CFBundleURLTypes:
          - CFBundleURLSchemes:
              - com.googleusercontent.apps.<your-google-oauth-client-id>
```

Note: `<your-google-oauth-client-id>` here is the *reversed client ID* form Google's docs specify (the numeric/string prefix of your OAuth client ID, not the full `....apps.googleusercontent.com` string) — fill this in once a real Google OAuth client exists (same manual setup step already noted in Task 14 for `GoogleSignInConfig.clientID`), it cannot be known before then.

Add the callback handler to the App scene:

```swift
// ios/FoodStompers/FoodStompers/FoodStompersApp.swift
import SwiftUI
import GoogleSignIn

@main
struct FoodStompersApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .onOpenURL { url in
                    GIDSignIn.sharedInstance.handle(url)
                }
        }
    }
}
```

- [ ] **Step 1: Implement `SignInView`**

```swift
// ios/FoodStompers/FoodStompers/Views/SignInView.swift
import SwiftUI

struct SignInView: View {
    @EnvironmentObject var authService: AuthService
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 24) {
            Text("food-stompers")
                .font(.largeTitle.bold())

            Button {
                Task {
                    do {
                        try await authService.signInWithGoogle()
                    } catch {
                        errorMessage = "Couldn't sign in — try again."
                    }
                }
            } label: {
                Label("Sign in with Google", systemImage: "person.circle")
                    .padding()
            }
            .buttonStyle(.borderedProminent)

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
        }
        .padding()
    }
}

#Preview {
    SignInView().environmentObject(AuthService())
}
```

- [ ] **Step 2: Implement `OnboardingView`**

```swift
// ios/FoodStompers/FoodStompers/Views/OnboardingView.swift
import SwiftUI
import FoodStompersCore

struct OnboardingView: View {
    @EnvironmentObject var authService: AuthService
    @EnvironmentObject var healthKitService: HealthKitService
    let onComplete: () -> Void
    /// True when the account already has a `profiles` row (a reinstall or
    /// a second device) — skips straight to the HealthKit permission step
    /// rather than replaying weight entry, since only HealthKit
    /// authorization is per-device; weight is already known from Supabase.
    var startAtHealthKitOnly: Bool = false

    private enum Step {
        case healthKitRationale
        case weightEntry
        case healthKitPermission
    }

    @State private var step: Step
    @State private var weightInput: String = ""

    init(onComplete: @escaping () -> Void, startAtHealthKitOnly: Bool = false) {
        self.onComplete = onComplete
        self.startAtHealthKitOnly = startAtHealthKitOnly
        _step = State(initialValue: startAtHealthKitOnly ? .healthKitPermission : .healthKitRationale)
    }
    @State private var weightUnit: WeightUnit = .lb
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 24) {
            switch step {
            case .healthKitRationale:
                Text("food-stompers reads your daily step count so it can compare it against what you've eaten.")
                    .multilineTextAlignment(.center)
                Button("Continue") { step = .weightEntry }
                    .buttonStyle(.borderedProminent)

            case .weightEntry:
                Text("What's your weight?")
                HStack {
                    TextField("Weight", text: $weightInput)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                    Picker("Unit", selection: $weightUnit) {
                        Text("lb").tag(WeightUnit.lb)
                        Text("kg").tag(WeightUnit.kg)
                    }
                    .pickerStyle(.segmented)
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                Button("Continue") { submitWeight() }
                    .buttonStyle(.borderedProminent)

            case .healthKitPermission:
                Text("One more thing — grant Health access to see your live progress.")
                Button("Grant Health Access") {
                    Task {
                        try? await healthKitService.requestAuthorization()
                        onComplete()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
    }

    private func submitWeight() {
        guard let value = Double(weightInput), value > 0 else {
            errorMessage = "Enter a valid weight."
            return
        }
        let kg = WeightCanonicalizer.toCanonicalKg(value: value, unit: weightUnit)
        guard kg > 20, kg < 300 else {
            errorMessage = "That doesn't look like a valid weight."
            return
        }
        errorMessage = nil
        Task {
            guard let userId = authService.currentUserId else { return }
            try? await authService.supabase
                .from("profiles")
                .upsert(["user_id": userId.uuidString, "weight_kg": kg, "weight_unit": weightUnit.rawValue])
                .execute()
            step = .healthKitPermission
        }
    }
}
```

Note: on a new device where the account already has a `profiles` row (reinstall, or an existing account signing in on a second phone), weight entry is skipped — but HealthKit authorization is NOT, since it's per-device, not per-account. `ContentView` below distinguishes these two states explicitly via `HealthKitService.hasRequestedOnThisDevice`, rather than treating "has a profile" as "fully onboarded."

- [ ] **Step 3: Wire root routing in `ContentView`**

```swift
// ios/FoodStompers/FoodStompers/ContentView.swift
import SwiftUI

struct ContentView: View {
    @StateObject private var authService = AuthService()
    @StateObject private var healthKitService = HealthKitService()
    @State private var hasProfile = false
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if authService.currentUserId == nil {
                SignInView()
            } else if !hasProfile {
                // First-ever onboarding: full flow, weight entry included.
                OnboardingView(onComplete: { hasProfile = true })
            } else if !healthKitService.hasRequestedOnThisDevice {
                // Existing account, new device: weight is already known,
                // but this device has never been asked for HealthKit access.
                OnboardingView(onComplete: {}, startAtHealthKitOnly: true)
            } else {
                TodayView()
            }
        }
        .environmentObject(authService)
        .environmentObject(healthKitService)
        .task {
            await authService.restoreSession()
            if let userId = authService.currentUserId {
                hasProfile = (try? await authService.supabase
                    .from("profiles")
                    .select("user_id")
                    .eq("user_id", value: userId.uuidString)
                    .single()
                    .execute()) != nil
            }
            isLoading = false
        }
    }
}

#Preview {
    ContentView()
}
```

- [ ] **Step 4: Generate, build, and manually verify in Simulator**

Run: `cd ios/FoodStompers && xcodegen generate && xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build`
Expected: `** BUILD SUCCEEDED **`

Then, using the iOS Simulator tooling (per the App Build Runbook's Step 8): boot the simulator, launch the app, and manually verify: (1) sign-in screen appears with a Google button, (2) after sign-in, onboarding shows the HealthKit rationale → weight entry (reject an invalid weight like `0` or empty, confirm the error message appears) → Health permission prompt, (3) accepting Health access lands on the Today screen (built next, so this may show a placeholder until Task 18 lands).

- [ ] **Step 5: Commit**

```bash
git add ios/FoodStompers/FoodStompers/Views/SignInView.swift ios/FoodStompers/FoodStompers/Views/OnboardingView.swift ios/FoodStompers/FoodStompers/ContentView.swift ios/FoodStompers/FoodStompers/FoodStompersApp.swift ios/FoodStompers/project.yml
git commit -m "Add sign-in and onboarding flow with weight validation, HealthKit rationale, and OAuth redirect handling"
```

---

### Task 18: Today screen

**Files:**
- Create: `ios/FoodStompers/FoodStompers/Views/TodayView.swift`
- Create: `ios/FoodStompers/FoodStompers/ViewModels/TodayViewModel.swift`

**Interfaces:**
- Consumes: `FoodLogOutbox`, `StepsCalculator`, `DailyProgress`, `ProgressDisplay`, `DayBucketing` (all from Part 2), `NutritionixService` (Task 15), `HealthKitService` (Task 16), `SearchRequestSequencer` (Task 11).
- Produces: the Home/Today screen. Consumed as the post-onboarding destination from `ContentView` (Task 17).

- [ ] **Step 1: Implement `TodayViewModel`**

```swift
// ios/FoodStompers/FoodStompers/ViewModels/TodayViewModel.swift
import Foundation
import FoodStompersCore
import Supabase

@MainActor
final class TodayViewModel: ObservableObject {
    @Published var outbox = FoodLogOutbox()
    @Published var searchQuery = ""
    @Published var searchResults: [FoodSearchResult] = []
    @Published var searchErrorMessage: String?
    @Published var showingPercentage = false
    @Published var evenMarkMessage: String?

    private let sequencer = SearchRequestSequencer()
    private let nutritionix: NutritionixService
    private let supabase: SupabaseClient
    private let userId: UUID
    private let weightKg: Double
    private var lastKnownRealSteps: Int = 0

    private let dateOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.calendar = Calendar(identifier: .gregorian)
        return formatter
    }()

    init(nutritionix: NutritionixService, supabase: SupabaseClient, userId: UUID, weightKg: Double) {
        self.nutritionix = nutritionix
        self.supabase = supabase
        self.userId = userId
        self.weightKg = weightKg
    }

    var todaysEntries: [FoodLogEntry] {
        DayBucketing.itemsForToday(items: outbox.entries, loggedAt: { $0.loggedAt })
    }

    var stepsNeededToday: Int {
        todaysEntries.reduce(0) { $0 + $1.stepsCalculated }
    }

    func display(realStepsWalked: Int) -> ProgressDisplay {
        DailyProgress.display(showingPercentage: showingPercentage, realStepsWalked: realStepsWalked, stepsNeeded: stepsNeededToday)
    }

    func toggleDisplay() {
        showingPercentage.toggle()
    }

    func search() async {
        let sequence = sequencer.nextSequence()
        guard !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty else {
            searchResults = []
            return
        }
        do {
            let results = try await nutritionix.search(query: searchQuery)
            guard sequencer.isCurrent(sequence: sequence) else { return }
            searchResults = results
            searchErrorMessage = nil
        } catch {
            guard sequencer.isCurrent(sequence: sequence) else { return }
            searchResults = []
            searchErrorMessage = "Something went wrong — try again."
        }
    }

    func logFoundItem(_ result: FoodSearchResult) {
        let steps = StepsCalculator.stepsToBurn(calories: result.calories, weightKg: weightKg)
        let entry = FoodLogEntry(foodName: result.food_name, calories: result.calories, source: .nutritionix, stepsCalculated: steps)
        logEntry(entry)
    }

    func logManualEntry(foodName: String, calories: Double) {
        guard calories > 0 else { return }
        let steps = StepsCalculator.stepsToBurn(calories: calories, weightKg: weightKg)
        let entry = FoodLogEntry(foodName: foodName, calories: calories, source: .manual, stepsCalculated: steps)
        logEntry(entry)
    }

    private func logEntry(_ entry: FoodLogEntry) {
        outbox.addPending(entry)
        Task {
            do {
                try await supabase.from("food_logs").upsert([
                    "id": entry.id.uuidString,
                    "user_id": userId.uuidString,
                    "food_name": entry.foodName,
                    "calories": entry.calories,
                    "source": entry.source.rawValue,
                    "steps_calculated": entry.stepsCalculated,
                    "logged_at": ISO8601DateFormatter().string(from: entry.loggedAt),
                ], onConflict: "id").execute()
                outbox.markSynced(id: entry.id)
            } catch {
                outbox.markFailed(id: entry.id)
            }
            // Logging can push stepsNeeded below an already-elevated real
            // step count (e.g. the user walked 15,000 steps before
            // logging anything) — re-check immediately rather than
            // waiting for the next HealthKit callback.
            await syncRealStepsAndCheckEvenMark(realStepsWalked: lastKnownRealSteps)
        }
    }

    /// Called whenever HealthKit reports an updated step count. Persists
    /// today's real step count (so it's preserved in Day History even
    /// after the day passes) and, if crossed, attempts to claim the
    /// "even mark" for today.
    func updateRealSteps(_ steps: Int) {
        lastKnownRealSteps = steps
        Task { await syncRealStepsAndCheckEvenMark(realStepsWalked: steps) }
    }

    private func syncRealStepsAndCheckEvenMark(realStepsWalked: Int) async {
        let today = dateOnlyFormatter.string(from: Date())

        try? await supabase.from("daily_steps").upsert([
            "user_id": userId.uuidString,
            "date": today,
            "real_steps": realStepsWalked,
        ], onConflict: "user_id,date").execute()

        // Cheap local check first — only attempt the round-trip if we've
        // plausibly crossed 100% today.
        guard DailyProgress.shouldSetEvenMark(
            realStepsWalked: realStepsWalked,
            stepsNeeded: stepsNeededToday,
            existingEvenMarkAt: nil // local check only decides whether to attempt; the DB call below is the real, race-safe gate
        ) else { return }

        // Atomic conditional update: `.is("even_mark_at", value: nil)`
        // means this only succeeds (and returns a row) if even_mark_at
        // was still null — so two near-simultaneous callers (e.g. a food
        // log and a HealthKit sync landing at once) can't both "win" and
        // double-fire the badge. Verify `.is(_:value:)` against the
        // pinned supabase-swift version's PostgREST filter API.
        struct UpdatedRow: Decodable { let even_mark_at: String? }
        let updated: [UpdatedRow] = (try? await supabase
            .from("daily_steps")
            .update(["even_mark_at": ISO8601DateFormatter().string(from: Date())])
            .eq("user_id", value: userId.uuidString)
            .eq("date", value: today)
            .is("even_mark_at", value: nil)
            .select()
            .execute()
            .value) ?? []

        if !updated.isEmpty {
            evenMarkMessage = "🏆 Even mark hit"
        }
    }
}
```

- [ ] **Step 2: Implement `TodayView`**

```swift
// ios/FoodStompers/FoodStompers/Views/TodayView.swift
import SwiftUI
import FoodStompersCore

struct TodayView: View {
    @EnvironmentObject var authService: AuthService
    @EnvironmentObject var healthKitService: HealthKitService
    @StateObject private var viewModel: TodayViewModel
    @State private var showingManualEntry = false

    init() {
        // Placeholder init satisfied properly once AuthService/weight are
        // available from the environment; wired via `.task` below in a
        // real build this would be constructed with the loaded weight.
        _viewModel = StateObject(wrappedValue: TodayViewModel(
            nutritionix: NutritionixService(supabase: AuthService().supabase),
            supabase: AuthService().supabase,
            userId: UUID(),
            weightKg: 70
        ))
    }

    var body: some View {
        VStack(spacing: 16) {
            heroNumber
                .accessibilityHint("double-tap to switch between steps needed and percentage")
                .onTapGesture { viewModel.toggleDisplay() }

            if let evenMarkMessage = viewModel.evenMarkMessage {
                Text(evenMarkMessage).font(.caption).padding(6).background(.thinMaterial, in: Capsule())
            }

            searchSection

            if viewModel.todaysEntries.isEmpty {
                Text("Nothing logged yet — search for something you ate or drank.")
                    .foregroundStyle(.secondary)
            } else {
                List(viewModel.todaysEntries) { entry in
                    HStack {
                        Text(entry.foodName)
                        if entry.source == .manual {
                            Text("manual").font(.caption2).foregroundStyle(.secondary)
                        }
                        if entry.syncState == .pending {
                            Text("pending sync").font(.caption2).foregroundStyle(.orange)
                        }
                        Spacer()
                        Text("\(entry.stepsCalculated) steps")
                    }
                }
            }
        }
        .padding()
        .onAppear { healthKitService.startObservingTodaySteps() }
        .onChange(of: healthKitService.todayStepCount) { _, newValue in
            viewModel.updateRealSteps(newValue ?? 0)
        }
    }

    private var heroNumber: some View {
        Group {
            switch viewModel.display(realStepsWalked: healthKitService.todayStepCount ?? 0) {
            case .percentage(let value):
                Text("\(Int(value))%")
            case .rawSteps(let value):
                Text("\(value)")
            }
        }
        .font(.system(size: 48, weight: .bold))
    }

    private var searchSection: some View {
        VStack {
            TextField("Log food or drink", text: $viewModel.searchQuery)
                .textFieldStyle(.roundedBorder)
                .onChange(of: viewModel.searchQuery) { _, _ in
                    Task { try? await Task.sleep(for: .milliseconds(300)); await viewModel.search() }
                }

            if let error = viewModel.searchErrorMessage {
                Text(error).foregroundStyle(.red)
            }

            ForEach(viewModel.searchResults) { result in
                Button("\(result.food_name) — \(Int(result.calories)) cal") {
                    viewModel.logFoundItem(result)
                    viewModel.searchQuery = ""
                    viewModel.searchResults = []
                }
            }

            if !viewModel.searchQuery.isEmpty && viewModel.searchResults.isEmpty && viewModel.searchErrorMessage == nil {
                Button("Can't find it? Enter it yourself") { showingManualEntry = true }
            }
        }
        .sheet(isPresented: $showingManualEntry) {
            ManualEntryView { foodName, calories in
                viewModel.logManualEntry(foodName: foodName, calories: calories)
                showingManualEntry = false
            }
        }
    }
}

struct ManualEntryView: View {
    @State private var foodName = ""
    @State private var caloriesInput = ""
    let onSave: (String, Double) -> Void

    var body: some View {
        Form {
            TextField("Food name", text: $foodName)
            TextField("Calories", text: $caloriesInput).keyboardType(.numberPad)
            Button("Save") {
                guard let calories = Double(caloriesInput), calories > 0, calories < 20000, !foodName.isEmpty else { return }
                onSave(foodName, calories)
            }
        }
    }
}
```

Note: `TodayView`'s `init()` above wires a placeholder `TodayViewModel` for buildability at this task boundary; Task 20 (final integration) replaces this with proper construction using the real signed-in `userId` and `weightKg` loaded from `profiles`, via `ContentView` passing them down instead of `TodayView` constructing its own throwaway `AuthService`.

- [ ] **Step 3: Generate, build, and manually verify in Simulator**

Run: `cd ios/FoodStompers && xcodegen generate && xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build`
Expected: `** BUILD SUCCEEDED **`

Manually verify in Simulator: (1) empty-log state shows the prompt, (2) typing a search shows debounced results, (3) tapping a result logs it, updates the hero number and the log list, shows a "pending sync" tag briefly, (4) tapping the hero number flips between raw steps and percentage, (5) an empty search offers the manual-entry fallback, and saving a manual entry logs it with a "manual" tag, (6) using the Simulator's synthetic Health data (Settings app → Health, or seeded via the Simulator's Health app directly) to push today's step count above what's needed, confirm the "🏆 Even mark hit" badge appears exactly once, and confirm re-launching the app afterward does not show it firing again.

- [ ] **Step 4: Commit**

```bash
git add ios/FoodStompers/FoodStompers/Views/TodayView.swift ios/FoodStompers/FoodStompers/ViewModels/TodayViewModel.swift
git commit -m "Add Today screen: tap-to-flip hero number, debounced search, manual entry, log list"
```

---

### Task 19: Day History screen

**Files:**
- Create: `ios/FoodStompers/FoodStompers/Views/DayHistoryView.swift`
- Create: `ios/FoodStompers/FoodStompers/Models/DailyStepsSummary.swift`

**Interfaces:**
- Consumes: `AuthService.supabase` to query `daily_steps` and `food_logs`.
- Produces: `struct DailyStepsSummary: Identifiable, Decodable { let date: String; let real_steps: Int?; let even_mark_at: String? }`, the Day History list + drill-in detail view.

- [ ] **Step 1: Define the model**

```swift
// ios/FoodStompers/FoodStompers/Models/DailyStepsSummary.swift
import Foundation

struct DailyStepsSummary: Identifiable, Decodable {
    var id: String { date }
    let date: String
    let real_steps: Int?
    let even_mark_at: String?
}
```

- [ ] **Step 2: Implement `DayHistoryView`**

```swift
// ios/FoodStompers/FoodStompers/Views/DayHistoryView.swift
import SwiftUI

struct DayHistoryView: View {
    @EnvironmentObject var authService: AuthService
    @State private var summaries: [DailyStepsSummary] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if summaries.isEmpty {
                Text("No days logged yet.").foregroundStyle(.secondary)
            } else {
                List(summaries) { summary in
                    HStack {
                        Text(summary.date)
                        if summary.even_mark_at != nil {
                            Image(systemName: "trophy.fill").foregroundStyle(.yellow)
                        }
                        Spacer()
                        if let steps = summary.real_steps {
                            Text("\(steps) steps walked")
                        } else {
                            Text("not tracked").foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .task {
            summaries = (try? await authService.supabase
                .from("daily_steps")
                .select()
                .order("date", ascending: false)
                .execute()
                .value) ?? []
            isLoading = false
        }
    }
}
```

- [ ] **Step 3: Generate, build, and manually verify in Simulator**

Run: `cd ios/FoodStompers && xcodegen generate && xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build`
Expected: `** BUILD SUCCEEDED **`

Manually verify: (1) with no prior days, the empty state shows, (2) after logging on Today and letting a day pass (or seeding a test row directly via Supabase Studio), a day with `real_steps = null` shows "not tracked" while a day with `real_steps = 0` shows "0 steps walked" — confirming the null-vs-zero distinction, (3) a day with `even_mark_at` set shows the trophy icon.

- [ ] **Step 4: Commit**

```bash
git add ios/FoodStompers/FoodStompers/Views/DayHistoryView.swift ios/FoodStompers/FoodStompers/Models/DailyStepsSummary.swift
git commit -m "Add Day History screen with null-vs-zero steps distinction and trophy indicator"
```

---

### Task 20: Settings screen + final wiring

**Files:**
- Create: `ios/FoodStompers/FoodStompers/Views/SettingsView.swift`
- Create: `ios/FoodStompers/FoodStompers/Views/MainTabsView.swift`
- Modify: `ios/FoodStompers/FoodStompers/ContentView.swift` (route to `MainTabsView` once onboarded)
- Modify: `ios/FoodStompers/FoodStompers/Views/TodayView.swift` (accept an externally-owned `TodayViewModel` instead of the Task 18 placeholder init)

**Interfaces:**
- Consumes: `AuthService`, `FoodLogOutbox.hasPendingSync` (Task 12) to block sign-out, `TodayViewModel` (Task 18).
- Produces: the final assembled app — `ContentView` now presents `MainTabsView`, a `TabView` with Today, Day History, and Settings once onboarded, all sharing one `TodayViewModel`/`FoodLogOutbox` instance so Settings' pending-sync check reflects Today's actual state.

- [ ] **Step 1: Implement `SettingsView`**

```swift
// ios/FoodStompers/FoodStompers/Views/SettingsView.swift
import SwiftUI
import FoodStompersCore

struct SettingsView: View {
    @EnvironmentObject var authService: AuthService
    let outbox: FoodLogOutbox
    @State private var signOutBlockedMessage: String?

    var body: some View {
        Form {
            Button("Sign Out") {
                if outbox.hasPendingSync {
                    signOutBlockedMessage = "You have an item still syncing — wait a moment and try again."
                } else {
                    Task { try? await authService.signOut() }
                }
            }
            if let signOutBlockedMessage {
                Text(signOutBlockedMessage).foregroundStyle(.red)
            }
        }
    }
}
```

- [ ] **Step 2: Change `TodayView` to accept an externally-owned view model**

`SettingsView`'s sign-out-block needs to see the *same* `FoodLogOutbox` that `TodayView` is actively logging into — not a second, disconnected instance that never receives any entries. So `TodayView` stops constructing its own `TodayViewModel` (the Task 18 placeholder) and instead receives one from its parent:

```swift
// ios/FoodStompers/FoodStompers/Views/TodayView.swift (replace the Task 18 placeholder init)
struct TodayView: View {
    @EnvironmentObject var authService: AuthService
    @EnvironmentObject var healthKitService: HealthKitService
    @ObservedObject var viewModel: TodayViewModel

    // ...body unchanged from Task 18 (it already only refers to `viewModel`, never constructs one)
}
```

(`TodayView.swift` no longer needs its own `import Supabase` for this change, since it no longer references `SupabaseClient` directly — the owning view now does.)

- [ ] **Step 3: Add `MainTabsView`, the single owner of the shared `TodayViewModel`**

```swift
// ios/FoodStompers/FoodStompers/Views/MainTabsView.swift
import SwiftUI
import Supabase

struct MainTabsView: View {
    @StateObject private var todayViewModel: TodayViewModel

    init(userId: UUID, weightKg: Double, supabase: SupabaseClient) {
        _todayViewModel = StateObject(wrappedValue: TodayViewModel(
            nutritionix: NutritionixService(supabase: supabase),
            supabase: supabase,
            userId: userId,
            weightKg: weightKg
        ))
    }

    var body: some View {
        TabView {
            TodayView(viewModel: todayViewModel)
                .tabItem { Label("Today", systemImage: "figure.walk") }
            DayHistoryView()
                .tabItem { Label("History", systemImage: "calendar") }
            SettingsView(outbox: todayViewModel.outbox)
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
```

`MainTabsView` is a real child view (not an inline `@ViewBuilder` function) specifically so SwiftUI preserves `@StateObject` identity across `ContentView` re-renders — an inline function re-runs on every parent body evaluation and would silently recreate `todayViewModel` (and its outbox) each time, reintroducing the same disconnected-instance bug this task exists to avoid.

- [ ] **Step 4: Wire final routing in `ContentView`**

```swift
// ios/FoodStompers/FoodStompers/ContentView.swift
import SwiftUI

struct ContentView: View {
    @StateObject private var authService = AuthService()
    @StateObject private var healthKitService = HealthKitService()
    @State private var hasProfile = false
    @State private var weightKg: Double?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if authService.currentUserId == nil {
                SignInView()
            } else if !hasProfile || weightKg == nil {
                // First-ever onboarding: full flow, weight entry included.
                OnboardingView(onComplete: { hasProfile = true })
            } else if !healthKitService.hasRequestedOnThisDevice {
                // Existing account (weight already known), but this
                // device has never been asked for HealthKit access —
                // carried over from Task 17's resume-flow fix.
                OnboardingView(onComplete: {}, startAtHealthKitOnly: true)
            } else if let userId = authService.currentUserId, let weightKg {
                MainTabsView(userId: userId, weightKg: weightKg, supabase: authService.supabase)
            }
        }
        .environmentObject(authService)
        .environmentObject(healthKitService)
        .task { await loadInitialState() }
    }

    private func loadInitialState() async {
        await authService.restoreSession()
        if let userId = authService.currentUserId {
            struct ProfileRow: Decodable { let weight_kg: Double }
            let row: ProfileRow? = try? await authService.supabase
                .from("profiles")
                .select("weight_kg")
                .eq("user_id", value: userId.uuidString)
                .single()
                .execute()
                .value
            hasProfile = row != nil
            weightKg = row?.weight_kg
        }
        isLoading = false
    }
}
```

- [ ] **Step 5: Generate, build, and manually verify the complete app**

Run: `cd ios/FoodStompers && xcodegen generate && xcodebuild -project FoodStompers.xcodeproj -scheme FoodStompers -destination 'platform=iOS Simulator,name=iPhone 16' build`
Expected: `** BUILD SUCCEEDED **`

Manually verify the full flow end-to-end in Simulator: sign in → onboarding → Today (log an item, flip the hero number, see the log update) → switch to History tab → switch to Settings tab → attempt sign-out immediately after logging an item (should be blocked with the pending-sync message, confirming Settings sees the same outbox Today just wrote to) → wait a moment and sign out successfully. Also verify the new-device resume flow: delete the app from the Simulator, reinstall, sign in with the same test account — onboarding should jump straight to the HealthKit permission step (no weight entry) since `profiles` already has a row but this fresh install has never requested HealthKit access.

- [ ] **Step 6: Manual RLS verification (per spec's Testing section)**

Using the Supabase client (not the dashboard): sign in as two different test Google accounts in two Simulator instances (or reset and re-sign-in between checks), log an item as user A, then attempt to query `food_logs` as user B and confirm zero rows are visible for user A's data.

- [ ] **Step 7: Commit**

```bash
git add ios/FoodStompers/FoodStompers/Views/SettingsView.swift ios/FoodStompers/FoodStompers/Views/MainTabsView.swift ios/FoodStompers/FoodStompers/Views/TodayView.swift ios/FoodStompers/FoodStompers/ContentView.swift
git commit -m "Wire final app: MainTabsView sharing one TodayViewModel, sign-out blocked on pending sync"
```

---

## Self-Review Notes (completed during planning)

- **Spec coverage:** every Goals/Core Flow/Error Handling/Testing item in the reviewed spec maps to a task above — food search + manual entry (Tasks 15, 18), steps math (Task 8), daily total + day-bucketing (Tasks 9, 18), HealthKit live comparison (Tasks 16, 18), tap-to-flip + even mark (Tasks 10, 18), Day History with null-vs-zero + trophy (Task 19), Settings + sign-out block (Task 20), RLS/JWT/rate-limiting (Tasks 1-5), all 6 error-handling paths (Tasks 15, 16, 18), outbox durability (Task 12), day-boundary test (Task 9), duplicate-insert dedup (Task 2 schema + Task 12 model).
- **Two real gaps found and fixed during self-review, not left as noted-but-unfixed:**
  1. The initial draft of the new-device resume flow (Task 17) routed straight past `OnboardingView` entirely once a `profiles` row existed — which would have skipped requesting HealthKit permission on a second device, not just weight entry. Fixed by adding `HealthKitService.hasRequestedOnThisDevice` (Task 16, `@Published`+UserDefaults-backed) and a third routing branch in `ContentView` (Tasks 17 and 20) that shows `OnboardingView(startAtHealthKitOnly: true)` when a profile exists but this device hasn't been asked yet.
  2. The initial draft of `TodayViewModel.checkEvenMark` (Task 18) was dead code — nothing called it — and even if wired up, it would have done a client-side read-then-write for `even_mark_at`, reintroducing the exact race condition the eng review's Phase 3 fix was meant to prevent. Fixed by replacing it with `syncRealStepsAndCheckEvenMark`, which (a) always upserts `daily_steps.real_steps` so it's preserved in history, and (b) claims the even mark via a single atomic conditional `UPDATE ... WHERE even_mark_at IS NULL` at the database level, wired to fire both on every HealthKit step-count update and immediately after logging a new item (since logging can retroactively cross the threshold if real steps were already high).
  3. **Found during the required pre-flight scan, before any implementer was dispatched:** the original Task 20 had `SettingsView` watching a `FoodLogOutbox` constructed from a throwaway `TodayViewModel` built inline inside an `@ViewBuilder` function — a completely different instance from the one `TodayView` actually logs into, and one that gets rebuilt from scratch on every `ContentView` body re-evaluation. `hasPendingSync` on that instance would never be true; the sign-out block would silently never fire. Fixed by extracting `MainTabsView`, a real child view that owns a single `@StateObject` `TodayViewModel` and passes that one instance to both `TodayView` and `SettingsView`.
- **Known scoping calls made during planning** (not in the original spec, decided here for concreteness): the exact steps-per-calorie constant (Task 8, clearly commented as an approximation), and the Edge Function's specific rate-limit mechanism (a small `rate_limits` table, Task 4).
- **External/third-party API notes:** three integration points (Nutritionix's exact query parameters in Task 5, supabase-swift's exact method signatures in Tasks 14-15, and its `.is()` null-filter syntax in Task 18) carry explicit "verify against current docs" notes rather than false-confidence exactness, since third-party API surfaces can drift after this plan was written.
