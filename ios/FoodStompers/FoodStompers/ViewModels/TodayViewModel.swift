// ios/FoodStompers/FoodStompers/ViewModels/TodayViewModel.swift
import Combine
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
    @Published var loadErrorMessage: String?

    private let sequencer = SearchRequestSequencer()
    private let nutritionix: NutritionixService
    private let supabase: SupabaseClient
    private let userId: UUID
    private var weightKg: Double
    private var lastKnownRealSteps: Int = 0
    private var outboxObserver: AnyCancellable?
    private var didLoadRecentEntries = false

    /// Produces the `daily_steps.date` upsert key, so it must emit a
    /// literal ASCII `yyyy-MM-dd` for every user. A fixed `dateFormat`
    /// alone doesn't guarantee that: under a locale whose default
    /// numbering system isn't Latin (e.g. `ar_SA` with `-u-nu-arab`),
    /// `DateFormatter` renders the digits in that system and Postgres
    /// rejects the string — silently corrupting that user's day bucketing.
    /// `en_US_POSIX` pins numbering, calendar, and separators.
    private static let dateOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    init(nutritionix: NutritionixService, supabase: SupabaseClient, userId: UUID, weightKg: Double) {
        self.nutritionix = nutritionix
        self.supabase = supabase
        self.userId = userId
        self.weightKg = weightKg

        // A nested ObservableObject does not propagate on its own:
        // `@Published var outbox` fires only when the *property* is
        // reassigned, never when the outbox mutates one of its entries.
        // Forward the outbox's own change notifications so the row-level
        // "pending sync"/"sync failed" labels actually re-render.
        outboxObserver = outbox.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
    }

    var todaysEntries: [FoodLogEntry] {
        DayBucketing.itemsForToday(items: outbox.entries, loggedAt: { $0.loggedAt })
    }

    var stepsNeededToday: Int {
        todaysEntries.reduce(0) { $0 + $1.stepsCalculated }
    }

    /// - Parameter allowPercentage: False when HealthKit read access looks
    ///   denied. `realStepsWalked` is then a fabricated zero rather than a
    ///   measurement, so a percentage of it would be a confident-looking
    ///   lie; the caller also hides the tap-to-flip affordance. Gating here
    ///   rather than in `DailyProgress` keeps the pure core unaware of
    ///   HealthKit, and leaves `showingPercentage` untouched so the
    ///   preference is restored if access is later granted.
    func display(realStepsWalked: Int, allowPercentage: Bool = true) -> ProgressDisplay {
        DailyProgress.display(
            showingPercentage: showingPercentage && allowPercentage,
            realStepsWalked: realStepsWalked,
            stepsNeeded: stepsNeededToday
        )
    }

    func toggleDisplay() {
        showingPercentage.toggle()
    }

    /// Called from Settings after a successful weight edit. Only future
    /// `stepsToBurn` calculations (new food logged from this point on) pick
    /// up the new weight — entries already logged keep the
    /// `stepsCalculated` they were computed with, same as changing weight
    /// mid-day would organically produce. No `@Published`/UI refresh is
    /// needed here: `weightKg` isn't itself displayed, only consumed by
    /// `logFoundItem`/`logManualEntry`.
    func updateWeightKg(_ newWeightKg: Double) {
        weightKg = newWeightKg
    }

    /// Formats `date` into local device-calendar `yyyy-MM-dd`, matching the
    /// key used for `daily_steps.date`. Exposed statically so
    /// `DayHistoryView` can group `food_logs` entries into the same day
    /// buckets when computing steps-needed for a past day.
    static func localDateKey(for date: Date) -> String {
        dateOnlyFormatter.string(from: date)
    }

    /// The inverse of `localDateKey(for:)`: turns a `yyyy-MM-dd` day key
    /// back into the local-day `[start, end)` `Date` range it represents,
    /// for scoping a `food_logs` query to exactly that day (used by the Day
    /// History drill-in).
    static func localDayRange(for dateKey: String, calendar: Calendar = .current) -> (start: Date, end: Date)? {
        guard let start = dateOnlyFormatter.date(from: dateKey) else { return nil }
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        return (start, end)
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
        guard calories > 0, calories < 20000 else { return }
        let steps = StepsCalculator.stepsToBurn(calories: calories, weightKg: weightKg)
        let entry = FoodLogEntry(foodName: foodName, calories: calories, source: .manual, stepsCalculated: steps)
        logEntry(entry)
    }

    private func logEntry(_ entry: FoodLogEntry) {
        outbox.addPending(entry)
        Task {
            await syncEntry(entry)
            // Logging can push stepsNeeded below an already-elevated real
            // step count (e.g. the user walked 15,000 steps before
            // logging anything) — re-check immediately rather than
            // waiting for the next HealthKit callback.
            await syncRealStepsAndCheckEvenMark(realStepsWalked: lastKnownRealSteps)
        }
    }

    /// Upserts one entry. Safe to call repeatedly for the same entry:
    /// the `id` is client-generated and `onConflict: "id"` makes the
    /// write idempotent, which is what lets `retryFailedEntries` exist.
    private func syncEntry(_ entry: FoodLogEntry) async {
        do {
            try await supabase.from("food_logs").upsert([
                "id": AnyJSON.string(entry.id.uuidString),
                "user_id": AnyJSON.string(userId.uuidString),
                "food_name": AnyJSON.string(entry.foodName),
                "calories": AnyJSON.double(entry.calories),
                "source": AnyJSON.string(entry.source.rawValue),
                "steps_calculated": AnyJSON.integer(entry.stepsCalculated),
                "logged_at": AnyJSON.string(ISO8601DateFormatter().string(from: entry.loggedAt)),
            ] as [String: AnyJSON], onConflict: "id").execute()
            outbox.markSynced(id: entry.id)
        } catch {
            outbox.markFailed(id: entry.id)
        }
    }

    /// Gives every previously-failed entry one more attempt. Called on
    /// app open so a sync that died with the network doesn't stay stuck
    /// forever (and so sign-out stops being blocked by it).
    func retryFailedEntries() async {
        let failed = outbox.failedEntries
        guard !failed.isEmpty else { return }
        for entry in failed {
            await syncEntry(entry)
        }
        // Only re-check once HealthKit has actually reported: writing a
        // real_steps of 0 at launch would turn today's "not tracked"
        // (null) into a recorded zero in Day History.
        if lastKnownRealSteps > 0 {
            await syncRealStepsAndCheckEvenMark(realStepsWalked: lastKnownRealSteps)
        }
    }

    private struct FoodLogRow: Decodable {
        let id: UUID
        let food_name: String
        let calories: Double
        let source: String
        let steps_calculated: Int
        let logged_at: String
    }

    /// Seeds the outbox from Supabase so today's total survives a
    /// relaunch. Without this the outbox starts empty on every launch —
    /// the daily total reads zero and the even mark can never fire.
    ///
    /// Deliberately queries a wide (48h) window rather than "today":
    /// `DayBucketing` decides what counts as today in the *device's*
    /// calendar, so the query must not do local/UTC bucketing of its own.
    ///
    /// - Parameter force: Bypasses the "already loaded once" guard. Used
    ///   after a session-expiry re-auth to pick up anything that synced
    ///   from elsewhere while this device's session was down — without it,
    ///   a load that already succeeded once this launch would silently
    ///   no-op forever.
    func loadRecentEntries(force: Bool = false) async {
        guard force || !didLoadRecentEntries else { return }

        let cutoff = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-48 * 60 * 60))
        let rows: [FoodLogRow]
        do {
            rows = try await supabase
                .from("food_logs")
                .select()
                .eq("user_id", value: userId.uuidString)
                .gte("logged_at", value: cutoff)
                .order("logged_at", ascending: true)
                .execute()
                .value
        } catch {
            // Leave the flag unset so the next appear retries; the outbox
            // keeps whatever this session already logged. Surface the
            // failure so a stale-looking zero total isn't mistaken for
            // "nothing logged yet."
            loadErrorMessage = "Couldn't load today's log — check your connection and reopen this tab to retry."
            return
        }
        loadErrorMessage = nil
        didLoadRecentEntries = true

        for row in rows {
            // A row that came back from the server is, by definition,
            // synced — including one this session thought had failed.
            guard !outbox.contains(id: row.id) else {
                outbox.markSynced(id: row.id)
                continue
            }
            guard let loggedAt = Self.parseTimestamp(row.logged_at) else { continue }
            let entry = FoodLogEntry(
                id: row.id,
                foodName: row.food_name,
                calories: row.calories,
                source: FoodLogSource(rawValue: row.source) ?? .manual,
                stepsCalculated: row.steps_calculated,
                loggedAt: loggedAt,
                syncState: .synced
            )
            outbox.addPending(entry)
            outbox.markSynced(id: entry.id)
        }

        // Loading raises stepsNeededToday from zero, so an already-known
        // step count may now clear the even mark. Skipped when HealthKit
        // hasn't reported yet — writing real_steps 0 would turn today's
        // "not tracked" (null) into a recorded zero in Day History.
        if lastKnownRealSteps > 0 {
            await syncRealStepsAndCheckEvenMark(realStepsWalked: lastKnownRealSteps)
        }
    }

    /// PostgREST renders `timestamptz` with a variable number of
    /// fractional-second digits (or none at all), and Postgres can emit
    /// more than the three `ISO8601DateFormatter` accepts — so try the
    /// fractional form, the plain form, then the string with its
    /// fractional part stripped.
    static func parseTimestamp(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: raw) { return date }

        if let dot = raw.firstIndex(of: ".") {
            let remainder = raw[raw.index(after: dot)...].drop(while: \.isNumber)
            if let date = plain.date(from: String(raw[raw.startIndex..<dot]) + String(remainder)) {
                return date
            }
        }
        return nil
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
        let today = Self.dateOnlyFormatter.string(from: Date())

        try? await supabase.from("daily_steps").upsert([
            "user_id": AnyJSON.string(userId.uuidString),
            "date": AnyJSON.string(today),
            "real_steps": AnyJSON.integer(realStepsWalked),
        ] as [String: AnyJSON], onConflict: "user_id,date").execute()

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
        // double-fire the badge. Verified against the pinned
        // supabase-swift version's PostgREST filter API:
        // `public func is(_ column: String, value: Bool?) -> PostgrestFilterBuilder`.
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
