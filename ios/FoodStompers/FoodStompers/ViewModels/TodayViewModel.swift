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
        guard calories > 0, calories < 20000 else { return }
        let steps = StepsCalculator.stepsToBurn(calories: calories, weightKg: weightKg)
        let entry = FoodLogEntry(foodName: foodName, calories: calories, source: .manual, stepsCalculated: steps)
        logEntry(entry)
    }

    private func logEntry(_ entry: FoodLogEntry) {
        outbox.addPending(entry)
        Task {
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
