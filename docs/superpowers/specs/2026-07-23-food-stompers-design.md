<!-- /autoplan restore point: /Users/chinsan/.gstack/projects/chinsan-lim-food-stompers/main-autoplan-restore-20260723-153817.md -->
# food-stompers — Design Spec

## Purpose

A playful, low-UI iOS app that answers one question, live: "I just ate a Big Mac — how many of my actual steps today have gone toward burning that off?" The core mechanic is a real-time comparison between **steps needed to burn everything logged today** and **real steps walked today (via HealthKit)** — not clinical calorie tracking or fitness coaching.

## Goals

- Search a real food database and get an accurate calorie count for common items (including branded/fast-food and drinks); if a food isn't found, allow bare manual entry (type a food name + type a calorie number yourself, no estimation) so the core loop still works on home-cooked/regional food the database doesn't cover
- Convert calories into a personalized "steps to burn it off" number, based on the user's weight
- Keep a running **daily total** of steps needed to burn everything eaten/drunk that day, resetting each calendar day (local timezone)
- Pull **real steps walked today** live from Apple HealthKit
- Let users toggle the daily view between **raw steps needed** and **percentage** (real steps walked ÷ steps needed), with a small celebration the first time that percentage crosses 100% for the day (the "even mark" — you've physically walked off everything you've eaten)
- Show a log of everything eaten/drunk that day, and let users browse **past days** as distinct daily summaries (steps needed vs. real steps walked, for that day)
- Keep the UI minimal and playful — one core interaction (search food/drink → see live progress), not a dashboard
- Store weight profile and food log history per user, synced via Supabase so it survives reinstalls/device changes
- Ship to a small friends/family audience via TestFlight

## Non-Goals (v1)

- No TDEE/BMR calculation, no age/height/sex inputs — dropped once real HealthKit step data made a synthetic "baseline" unnecessary; weight is the only body-metric input
- No user-facing activity-level selection or pace-adjusted calculations — steps-only
- No estimated calorie entry (LLM/heuristic guess from a food name alone) or photo-based recognition (deferred, see below) — bare manual entry (user types their own calorie number) is in v1, but the app never guesses a calorie count on the user's behalf
- No background HealthKit delivery (steps update live while the app is open/foregrounded; syncing while the app is closed is deferred, see below)
- No offline read-cache (Today/Day History require a connection) and no travel-proof day-bucketing beyond "device's current local time" — both accepted v1 limitations, not oversights
- No public App Store release, no marketing site, no monetization
- No social features, streaks, or friend-vs-friend gamification (deferred, see below) beyond the solo "even mark" celebration

## Architecture

- **iOS app**: SwiftUI, native, targets latest iOS. No backend logic embedded — API keys never ship in the client.
- **Auth**: Supabase Auth, Google sign-in only.
  - *Rationale*: native, no password management, no lost-account risk on reinstall. Apple sign-in was dropped rather than kept alongside Google: supporting both would let the same person end up with two separate accounts (one per provider), which looks like data loss (their weight/history "disappears") — a real bug class for zero benefit at this audience size. Google-only sidesteps it entirely rather than mitigating it.
- **Backend**: Supabase (Postgres + Auth + Edge Functions). Row Level Security is enabled on all three tables (`profiles`, `food_logs`, `daily_steps`) for every operation (select/insert/update/delete), scoped to `auth.uid()`, so one user's data is never readable or writable by another. The USDA FoodData Central API key and any other secrets live in Supabase's encrypted Edge Function secrets store, never in client code or version control. The Edge Function applies basic per-user rate limiting on top of JWT verification, so a compromised or buggy client can't hammer the shared FDC quota.
  - *Rationale*: user explicitly wants a Supabase-based backend; Edge Functions let the app call a proxy endpoint instead of embedding the food API key directly, which matters since this is a TestFlight build that could be decompiled. RLS is a correctness requirement, not a scale concern — it's the same cost to add greenfield as to bolt on later, and skipping it would mean one tester could read or overwrite another's logs.
- **Food data**: USDA FoodData Central (FDC) API, called only from a Supabase Edge Function (key held server-side, never in the app bundle). The Edge Function verifies the caller's Supabase JWT before proxying any request to FDC.
  - *Rationale*: switched from Nutritionix after it discontinued its free tier (2026-08); FDC is a free, government-run food database with strong branded/fast-food coverage (via its `Branded` data type) for exactly the lookups this app is built around (Big Mac, etc.), with no sales process or paid tier required.
  - **Edge Function contract**: request is `{ query: string }` (the search text); success response is `{ results: [{ food_name, calories }] }`, passing through only the two fields this app actually uses rather than FDC's full payload (each FDC result nests calories inside a `foodNutrients` array, keyed by nutrient name/id, e.g. "Energy" / nutrient id 1008 — the Edge Function extracts that single value rather than the client parsing FDC's raw shape). Error responses are distinguished by type, not collapsed into one bucket: `429` for this app's own rate limit, `502` for an FDC-side failure/outage, and a generic `500` for anything else — so a log line six months from now (or a future contributor) can tell "we throttled them" from "FDC was down" from "something we didn't anticipate," instead of one undifferentiated "API failure."
- **HealthKit**: app requests read-only access to step count (`HKQuantityTypeIdentifier.stepCount`) during onboarding. While the app is foregrounded, an `HKObserverQuery` + `HKStatisticsQuery` pulls today's cumulative step count and updates it live as new step data arrives. This is on-device only — HealthKit data is not sent to Supabase directly; only the resulting daily step total is synced (see Data Model) so that day's number is preserved in history.
  - *Rationale*: this comparison — real steps vs. steps needed — is the actual point of the app, per explicit direction. Foreground-only live queries avoid the added complexity/entitlements of background delivery, which is deferred rather than dropped.
- **Calculation**: pure client-side math, no network call needed beyond the food lookup:
  - **"Today" and day-bucketing**: entirely a client-side concept, based on the device's current local calendar day — never a raw SQL `date(logged_at)`, which would bucket by the database server's (UTC) timezone and silently misgroup entries every evening for most users, not just travelers. If a tester travels across timezones mid-day, "today" simply follows their device's current local time at the moment they open the app; a day boundary can shift slightly around a timezone change. This is an accepted, documented limitation for v1, not a bug to fix further.
  - **Per-item steps**: `steps_to_burn = calories / calories_burned_per_step(weight)` — used for each logged food/drink and summed into the running daily total. Weight is canonicalized to a single internal unit (e.g. kg) at write time regardless of which unit the user entered in, so the calculation never mixes lb and kg; `weight_unit` only affects what's displayed.
  - **Live progress**: `percentage_today = real_steps_walked_today / steps_needed_today * 100`, where `steps_needed_today` is the sum of per-item steps for everything logged today, and `real_steps_walked_today` comes from HealthKit. When `steps_needed_today` is zero (nothing logged yet — the default state every morning), the percentage view is undefined and the screen falls back to showing raw **real steps walked** instead of a percentage, with no divide-by-zero.
  - **"Even mark"**: triggers a one-time, quiet badge (e.g. "🏆 Even mark hit") the first time `percentage_today` crosses 100% on a given day. Setting `daily_steps.even_mark_at` is a conditional write (only when it's currently null) rather than a read-then-write, so it can't double-fire from two near-simultaneous updates (e.g. a food log and a HealthKit sync landing at the same moment); a force-quit and relaunch after crossing 100% also does not re-fire it, since the persisted value is checked before showing the badge. No animation — kept low-key per design review. Since background HealthKit delivery is deferred, the badge is typically discovered the next time the app is opened rather than the instant the real-world crossing happens — accepted as fine per design review, since the quiet/badge (not animation) treatment already fits a retroactive discovery.
  - *Rationale*: keeps the food→steps math weight-only and simple (per earlier direction), while the "goal" side of the comparison is now real data instead of a synthetic estimate.

## Data Model

**`profiles`**
| column | type | notes |
|---|---|---|
| user_id | uuid (FK to auth.users) | primary key |
| weight | numeric | user-entered, editable, canonicalized to one internal unit at write time; `CHECK` constraint enforces a sane human weight range |
| weight_unit | text | lb or kg — display preference only, doesn't affect the stored/calculated value |
| created_at | timestamptz | |

**`food_logs`**
| column | type | notes |
|---|---|---|
| id | uuid | primary key, generated client-side at the moment of logging (not by the database) — lets the optimistic local entry and its eventual synced row share one stable identity, so a retried insert can't create a duplicate |
| user_id | uuid (FK) | |
| food_name | text | from the FDC search result, or user-typed if manually entered (food or drink — unified, no type distinction) |
| calories | numeric | from the FDC search result, or user-typed if manually entered; `CHECK` constraint clamps to a sane positive range in both cases (an API glitch or a fat-fingered manual entry can't produce a nonsense value) |
| source | text | `fdc` or `manual` — lets the log/UI show a small indicator that a calorie count was self-reported rather than looked up |
| steps_calculated | integer | computed at log time using weight at that time |
| logged_at | timestamptz | used both for chronological log order and for grouping into daily totals. Day-grouping is always done client-side against the device's local calendar day (see Calculation) — never a raw SQL `date(logged_at)`, which would bucket by server/UTC time |

Daily steps-needed totals and the day-browsing view are **not** stored redundantly — they're computed on read via `SUM(steps_calculated)` grouped by day.

**`daily_steps`**
| column | type | notes |
|---|---|---|
| user_id | uuid (FK) | |
| date | date | local calendar date |
| real_steps | integer, nullable | last-known HealthKit step count synced for that date; `null` means the app was never opened that day (no sync happened), distinct from a confirmed `0` |
| even_mark_at | timestamptz, nullable | set once, the first time `percentage_today` crosses 100% that date; prevents the badge from re-firing on relaunch and lets Day History show a trophy indicator on days it was hit |
| updated_at | timestamptz | |

- Primary key: (`user_id`, `date`). Upserted whenever the app reads a fresh step count from HealthKit, so a day's real-step total is preserved in Supabase even after that day passes (needed for the Day History view, since HealthKit itself only lives on-device).

## Core Flow / Screens

1. **Sign-in** — a single Google sign-in button, shown once per install
2. **Onboarding** — a brief rationale screen explains why the app wants HealthKit access (before the system permission dialog, since a bare system prompt with no context has a worse acceptance rate) → enter weight (one-time; editable later in Settings, validated to a sane human range) → request HealthKit step-count read permission. On a new device (reinstall, or an existing account signing in on a second phone), onboarding detects the account already has a weight on file and skips straight to the HealthKit permission step rather than replaying the whole flow.
3. **Home/Today screen** — top to bottom: (a) the tap-to-flip hero number (steps needed / percentage), (b) search bar for food or drink, (c) chronological log of everything logged today. Search queries USDA FoodData Central via Edge Function with debounced type-ahead (results update as the user types, not only on submit); each request carries a sequence number so a slow, stale response can't overwrite the results of a newer, faster one if the user keeps typing. If a search comes up empty, a "can't find it? enter it yourself" fallback lets the user type a food name and a calorie number directly (validated to a sane positive range, marked `source: manual` in the log). Logging an item adds it to today's log immediately from local state (see Error Handling) and updates the running **steps needed** total; real steps walked today (live from HealthKit) are compared against that total. The hero number switches between raw **steps needed** and **percentage** (real ÷ needed) on tap (falls back to showing real steps walked when nothing's logged yet, see Calculation). Crossing 100% for the first time that day surfaces a small, quiet badge/pill ("🏆 Even mark hit") rather than an animation — low-key, never intrusive, and does not re-fire on relaunch (see Data Model). The log shows a small indicator on manually-entered items. First-ever day (empty log) shows a friendly empty state rather than a blank list, prompting the first search.
4. **Day History** — list of previous days, each shown as a summary (date, steps needed, real steps walked that day), with a small trophy indicator on days the even mark was hit. A day with real_steps = 0 because the app was never opened that day is shown distinctly (e.g. "not tracked" rather than "0 steps") from a day genuinely walked zero steps. First-ever use of this screen (no prior days yet) shows a friendly empty state. Tapping a day drills into that day's full log (same layout as Today, read-only)
5. **Settings** — edit weight, sign out (blocked with an explanatory message if there's a still-pending, not-yet-synced item, so signing out can't silently lose it)

Visual language: no bespoke branding, illustration style, or "stomping" motif for v1 — plain native iOS system styling and conventions throughout, consistent with the "low UI" goal. Platform target is iPhone only (no iPad-specific layout). The hero number supports Dynamic Type and meets standard contrast minimums. Accessibility: since the tap-to-flip number has no visible affordance, it carries a VoiceOver hint (e.g. "double-tap to switch between steps needed and percentage") so the interaction isn't undiscoverable for screen-reader users; sighted users get no visible coachmark for it (an intentional trade-off already made when choosing tap-to-flip's minimalism over a visible toggle). Food search and log-fetch show a brief loading state rather than an empty screen while waiting on the network.

## Error Handling

- Food search with no results → friendly empty state ("Couldn't find that one — try another search") with a manual-entry fallback (see Core Flow)
- Edge Function / USDA FDC API failure → retryable error toast, no crash (the underlying error type — rate-limited, FDC outage, or unexpected — is distinguished server-side per the Edge Function contract above, primarily for logging/debugging; the user-facing message stays a single simple retry prompt either way)
- Weight not set yet → block the steps calculation and route back into onboarding
- HealthKit read access not granted → app still works for logging food and shows raw **steps needed**, but the percentage toggle and "even mark" are disabled with a message explaining Health access is needed for that part, plus a way to deep-link to Settings. Note: iOS deliberately never tells an app whether read access was specifically denied (only whether the authorization prompt has been shown) — so this state is detected heuristically (no step data ever comes back from a query that should plausibly have some), not from a definitive "denied" flag
- No network connection → Today and Day History show a clear "no connection" message rather than attempting to render stale or partial data; no offline read-cache in v1
- Food/manual-entry log insert to Supabase fails → the item appears in the log and counts toward the daily total immediately (optimistic, from local state) with a small "pending sync" indicator; a background retry keeps trying, and if it ultimately fails the user sees a clear retryable error rather than the item silently vanishing or silently never having synced
- Supabase session expires while the app is open → detected on the next API call, user is routed back to Sign-in with today's not-yet-synced local state preserved so nothing already logged is lost

## Testing

- Unit test the steps-calculation formula (calories + weight → steps) — the one piece of pure business logic in the app
- Unit test the daily-total aggregation logic (grouping log entries into calendar days, summing calories/steps), including a day-boundary edge case (entries near local midnight)
- Unit test the percentage calculation and the "crossed 100% for the first time today" trigger logic (should fire once per day, not re-fire on every subsequent step update after crossing, and not re-fire after a force-quit and relaunch given `even_mark_at` is already set) — using a mocked/injected step count rather than live HealthKit calls
- Manual verification of the UI flow via iOS Simulator (per the App Build Runbook's Step 8); HealthKit itself needs a real device or Simulator's synthetic health data, since the Simulator has no real step sensor
- Manual/RLS verification: confirm one test account cannot read or write another test account's `profiles`/`food_logs`/`daily_steps` rows (via the Supabase client, not just the dashboard)
- Basic error logging (e.g. Supabase log drain or a lightweight crash/error reporting tool) so Edge Function and insert failures are visible post-launch, not just assumed silent-and-fine
- Named test coverage (not just generic manual verification) for each of the 6 Error Handling paths above, and for the Day History screen specifically (its null-vs-zero `real_steps` distinction and trophy indicator are easy to silently regress)
- Unit test day-bucketing against the device's local calendar day specifically at a day boundary (e.g. an entry logged at 11:59pm vs. 12:01am local time lands in the correct, different day)
- Test that a retried/duplicate insert (same client-generated `id`) doesn't create a duplicate log entry

## Distribution

- TestFlight beta, friends/family audience only
- No firm timeline or budget constraint; free-tier Supabase and USDA FoodData Central (also free) are assumed sufficient for beta-scale usage

## Deferred (explicitly out of scope for v1)

- **Background HealthKit delivery** — updating the step count / "even mark" even while the app isn't open, via background delivery entitlements
- **LLM/heuristic calorie estimation** — guessing a calorie count from just a food name when the food database has no match (v1 instead uses bare manual entry — the user types their own calorie number; see Goals/Core Flow)
- **Photo-based food recognition** — snap a photo, app guesses the food and estimates calories automatically
- **Friend leaderboard / step contest** — gamify across a friend group to see who gets the most steps; likely needs a "friends" concept in Supabase (mutual follow or invite codes) and a shared leaderboard view

## Standing Rules for This Build

Per Chinsan's App Build Runbook:
- Never push or open a PR without asking first
- Maintain a living build log (`docs/BUILD_LOG.md`), updated via a hook on `gh pr create`
- Correctness over speed
- Ship (commit/push/PR) only on explicit word, with an exact stated commit message; `git status`/`git diff --stat` checked against what was discussed before staging — no blanket `git add -A`
