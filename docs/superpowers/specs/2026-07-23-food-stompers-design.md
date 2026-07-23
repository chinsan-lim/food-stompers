# food-stompers — Design Spec

## Purpose

A playful, low-UI iOS app that answers one question: "I just ate a Big Mac — how many steps will it take to burn that off?" — and keeps a running daily total of that across everything eaten and drunk in a day. The goal is fun and immediacy, not clinical calorie tracking or fitness coaching.

## Goals

- Search a real food database and get an accurate calorie count for common items (including branded/fast-food and drinks)
- Convert calories into a personalized "steps to burn it off" number, based on the user's weight
- Keep a running **daily total** of calories eaten/drunk and the cumulative steps needed to burn it off, resetting each calendar day (local timezone)
- Show a log of everything eaten/drunk that day, and let users browse **past days** as distinct daily summaries
- Let users toggle the daily total between **raw steps needed** and **percentage of an automatically-calculated daily steps-equivalent goal** (derived from the user's estimated daily calorie budget — not a manually typed-in number), with a small celebration the first time that percentage crosses 100% for the day (the "even mark")
- Keep the UI minimal and playful — one core interaction (search food/drink → see running total), not a dashboard
- Store weight profile and food log history per user, synced via Supabase so it survives reinstalls/device changes
- Ship to a small friends/family audience via TestFlight

## Non-Goals (v1)

- No HealthKit integration / real step tracking (deferred, see below)
- No user-facing activity-level selection or pace-adjusted calculations — steps-only; the TDEE calorie-budget estimate uses a single fixed default activity multiplier internally rather than asking the user to pick one
- No manual/photo-based calorie estimation (deferred, see below)
- No public App Store release, no marketing site, no monetization
- No social features, streaks, or friend-vs-friend gamification (deferred, see below) beyond the solo "even mark" celebration

## Architecture

- **iOS app**: SwiftUI, native, targets latest iOS. No backend logic embedded — API keys never ship in the client.
- **Auth**: Supabase Auth, with both Sign in with Apple and Sign in with Google as options.
  - *Rationale*: native, no password management, no lost-account risk on reinstall; supporting both covers users without an Apple ID preference.
- **Backend**: Supabase (Postgres + Auth + Edge Functions).
  - *Rationale*: user explicitly wants a Supabase-based backend; Edge Functions let the app call a proxy endpoint instead of embedding the food API key directly, which matters since this is a TestFlight build that could be decompiled.
- **Food data**: Nutritionix API, called only from a Supabase Edge Function (key held server-side, never in the app bundle).
  - *Rationale*: free-tier coverage is strong for exactly the branded/fast-food lookups this app is built around (Big Mac, etc.).
- **Calculation**: two related but distinct pieces of math, both pure client-side, no network call needed:
  - **Per-item steps**: `steps_to_burn = calories / calories_burned_per_step(weight)` — used for each logged food/drink and for the running daily total.
  - **Daily steps-equivalent goal**: computed automatically from the user's estimated daily calorie budget (TDEE), not manually entered.
    1. BMR via Mifflin-St Jeor, using weight, height, age, and sex from the profile.
    2. `daily_calorie_budget = BMR * fixed_activity_multiplier` (a single hardcoded constant, e.g. "lightly active" ≈ 1.375 — no user-facing activity-level picker).
    3. `daily_steps_goal = daily_calorie_budget / calories_burned_per_step(weight)`.
    4. `percentage_today = sum(steps_calculated today) / daily_steps_goal * 100`; crossing 100% for the first time that day triggers the "even mark" celebration.
  - *Rationale*: user wants the per-item burn calculation to stay steps-only and weight-based with no activity/pace complexity, but wants the daily "goal" itself to be derived from caloric need rather than an arbitrary manually-set number — a standard TDEE estimate is the natural way to compute that without inventing a made-up target.

## Data Model

**`profiles`**
| column | type | notes |
|---|---|---|
| user_id | uuid (FK to auth.users) | primary key |
| weight | numeric | user-entered, editable |
| weight_unit | text | lb or kg |
| height | numeric | user-entered, editable |
| height_unit | text | in or cm |
| age | integer | user-entered, editable |
| sex | text | biological sex, used only for the Mifflin-St Jeor BMR term; user-entered, editable |
| created_at | timestamptz | |

No `daily_step_goal` column — the steps-equivalent goal is derived at read time from weight/height/age/sex via the TDEE calculation above, not stored.

**`food_logs`**
| column | type | notes |
|---|---|---|
| id | uuid | primary key |
| user_id | uuid (FK) | |
| food_name | text | from Nutritionix result (food or drink — unified, no type distinction) |
| calories | numeric | from Nutritionix result |
| steps_calculated | integer | computed at log time using weight at that time |
| logged_at | timestamptz | used both for chronological log order and for grouping into daily totals via `date(logged_at)` in the user's local timezone |

Daily totals and the day-browsing view are **not** stored redundantly — they're computed on read via `SUM(calories)` / `SUM(steps_calculated)` grouped by day. No new tables needed.

## Core Flow / Screens

1. **Sign-in** — Apple/Google buttons, shown once per install
2. **Onboarding** — enter weight, height, age, and sex (one-time; all editable later in Settings) — the minimum inputs needed for the TDEE-based daily goal
3. **Home/Today screen** — search bar for food or drink (queries Nutritionix via Edge Function); logging an item adds it to today's log and updates a prominent running **daily total** shown at the top, with a toggle to switch that total between **raw steps needed** and **percentage of the automatically-calculated daily steps goal**; crossing 100% for the first time that day triggers a small celebration (animation/toast); below the total, a chronological log of everything logged today
4. **Day History** — list of previous days, each shown as a summary (date, total calories, total steps); tapping a day drills into that day's full log (same layout as Today, read-only)
5. **Settings** — edit weight/height/age/sex, sign out

## Error Handling

- Food search with no results → friendly empty state ("Couldn't find that one — try another search")
- Edge Function / Nutritionix API failure → retryable error toast, no crash
- Profile incomplete (missing weight, height, age, or sex) → block the steps/goal calculation and route back into onboarding

## Testing

- Unit test the steps-calculation formula (calories + weight → steps) — the one piece of real business logic in the app
- Unit test the daily-total aggregation logic (grouping log entries into calendar days, summing calories/steps), including a day-boundary edge case (entries near local midnight)
- Unit test the TDEE/BMR calculation (Mifflin-St Jeor + fixed activity multiplier → daily calorie budget → daily steps goal) against known reference values
- Unit test the percentage-of-goal calculation and the "crossed 100% for the first time today" trigger logic (should fire once per day, not re-fire on every subsequent log after crossing)
- Manual verification of the UI flow via iOS Simulator (per the App Build Runbook's Step 8), rather than a full automated UI test suite, given the app's small scope

## Distribution

- TestFlight beta, friends/family audience only
- No firm timeline or budget constraint; free-tier Supabase and Nutritionix are assumed sufficient for beta-scale usage

## Deferred (explicitly out of scope for v1)

- **HealthKit integration** — pull real daily step counts to show progress against the burn goal (e.g. "you've already walked off 40% of that Big Mac today"); once available, could also let the "even mark" evolve from a manual-goal comparison to a true real-steps-walked comparison
- **Manual calorie estimator** — when a food isn't found via Nutritionix, let the user enter a food name and get an estimated calorie count (likely LLM-based or heuristic fallback)
- **Photo-based food recognition** — snap a photo, app guesses the food and estimates calories automatically
- **Friend leaderboard / step contest** — gamify across a friend group to see who gets the most steps; likely needs a "friends" concept in Supabase (mutual follow or invite codes) and a shared leaderboard view

## Standing Rules for This Build

Per Chinsan's App Build Runbook:
- Never push or open a PR without asking first
- Maintain a living build log (`docs/BUILD_LOG.md`), updated via a hook on `gh pr create`
- Correctness over speed
- Ship (commit/push/PR) only on explicit word, with an exact stated commit message; `git status`/`git diff --stat` checked against what was discussed before staging — no blanket `git add -A`
