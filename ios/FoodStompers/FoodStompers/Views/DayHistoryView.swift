// ios/FoodStompers/FoodStompers/Views/DayHistoryView.swift
import SwiftUI
import FoodStompersCore

/// A `DailyStepsSummary` row (from `daily_steps`) merged with the
/// steps-needed total for that day, derived by summing `food_logs
/// .steps_calculated` — `daily_steps` itself has no such column, the same
/// way `TodayViewModel.stepsNeededToday` derives today's total from the
/// log rather than a stored value.
private struct DayHistoryRow: Identifiable, Hashable {
    let date: String
    let realSteps: Int?
    let evenMarkAt: String?
    let stepsNeeded: Int

    var id: String { date }
}

struct DayHistoryView: View {
    @EnvironmentObject var authService: AuthService
    @State private var rows: [DayHistoryRow] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Guards against `.onAppear` re-running the load on the very first
    /// appearance, when `.task` is already handling it. Set once `.task`'s
    /// initial load finishes; every appearance after that (tab revisited,
    /// or popping back from `DayDetailView`) triggers a fresh reload
    /// instead — see `body`'s `.onAppear`.
    @State private var hasLoadedOnce = false

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Text(errorMessage)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.red)
                        Button("Try Again") { Task { await loadSummaries() } }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else if rows.isEmpty {
                    Text("No days logged yet.").foregroundStyle(.secondary)
                } else {
                    List(rows) { row in
                        NavigationLink(value: row) {
                            HStack {
                                Text(row.date)
                                if row.evenMarkAt != nil {
                                    Image(systemName: "trophy.fill").foregroundStyle(.yellow)
                                }
                                Spacer()
                                VStack(alignment: .trailing) {
                                    Text("\(row.stepsNeeded) steps needed")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let realSteps = row.realSteps {
                                        Text("\(realSteps) steps walked")
                                    } else {
                                        Text("not tracked").foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .refreshable { await loadSummaries() }
                }
            }
            .navigationTitle("Day History")
            .navigationDestination(for: DayHistoryRow.self) { row in
                DayDetailView(date: row.date, stepsNeeded: row.stepsNeeded, realSteps: row.realSteps)
            }
        }
        .task {
            await loadSummaries()
            hasLoadedOnce = true
        }
        .onAppear {
            // `.task` fires once per view identity, and `TabView` keeps a
            // visited tab mounted — so without this, logging food on Today
            // and switching back here would keep showing a stale (often
            // zero) steps-needed for today until the app relaunched. Guard
            // on `hasLoadedOnce` so this doesn't double-fire alongside
            // `.task` on the very first appearance.
            if hasLoadedOnce {
                Task { await loadSummaries() }
            }
        }
        .onChange(of: authService.sessionExpired) { wasExpired, isExpired in
            // Same reasoning as `TodayView`: `.task` fires once per view
            // identity and this view stays mounted across a session-expiry
            // cover, so a stale error from before re-auth (or a history
            // that grew on another device while this one was signed out)
            // would otherwise sit on screen until the tab was torn down.
            guard wasExpired && !isExpired else { return }
            Task { await loadSummaries() }
        }
    }

    private struct StepsCalculatedRow: Decodable {
        let logged_at: String
        let steps_calculated: Int
    }

    /// A failed load is not an empty history. The previous `try? ... ?? []`
    /// rendered a dropped connection, an expired session and a decode error
    /// identically to "No days logged yet" — the one case where the user is
    /// meant to conclude nothing is wrong. Keep them distinct, and offer an
    /// explicit retry: `.task` fires once per view identity, and TabView
    /// keeps this tab mounted after its first visit, so simply switching
    /// tabs would never re-run the load.
    private func loadSummaries() async {
        // Only show the full-screen spinner on the very first load, when
        // there's no existing content to show instead. Setting this
        // unconditionally would swap out the `List` (and the `.refreshable`
        // it's carrying) for a `ProgressView` on every reload — tearing
        // down a user's own pull-to-refresh mid-gesture, and flashing the
        // list to blank and back on every tab-revisit auto-reload. Once
        // there's data on screen, keep showing it while the reload runs in
        // the background and updates in place when it completes.
        if rows.isEmpty {
            isLoading = true
        }
        do {
            // Bounded to the last 90 days: at this app's (friends/family
            // beta) scale, Day History has no real need to display or
            // compute steps-needed for a day from a year ago, and bounding
            // the window keeps this query's cost independent of how much
            // history has accumulated. Also mandatory correctness-wise, not
            // just an optimization: the `food_logs` fetch below is bounded
            // to the same cutoff, and any day displayed here that isn't
            // covered by that fetch would silently show a hard-coded `0`
            // steps-needed (from `stepsNeededByDate[...] ?? 0`) —
            // indistinguishable from a day the user genuinely ate nothing.
            // Both queries must share the same cutoff so every row shown
            // here is backed by real steps-needed data.
            let ninetyDaysAgo = Date().addingTimeInterval(-90 * 24 * 60 * 60)
            let summaries: [DailyStepsSummary] = try await authService.supabase
                .from("daily_steps")
                .select()
                .gte("date", value: DayBucketing.localDateKey(for: ninetyDaysAgo))
                .order("date", ascending: false)
                .execute()
                .value

            // Steps-needed isn't a stored column — derive it the same way
            // `TodayViewModel.stepsNeededToday` does for today, by summing
            // `food_logs.steps_calculated`, just bucketed across every past
            // day instead of only today's. Fetched separately (RLS already
            // scopes this to the signed-in user, same as `TodayViewModel`)
            // and grouped locally by the same local-calendar-day key used
            // to write `daily_steps.date`, so the two line up.
            //
            // Bounded and ordered deliberately, mirroring
            // `TodayViewModel.loadRecentEntries`: PostgREST caps response
            // rows (1000 by default), and past that cap, which rows get
            // dropped is nondeterministic without an explicit `.order()`.
            // Order descending (newest first) so that if truncation ever
            // does happen, it's the OLDEST days that lose steps-needed data
            // — not today or the recent days a user is actually looking at
            // in this list. `lowerBound` further narrows the cutoff (never
            // widens it past `ninetyDaysAgo`, since `summaries` above is
            // already capped to that window) when the actual history is
            // shorter than 90 days, so this query doesn't reach back
            // further than the summaries it needs to match up with.
            var lowerBound = ninetyDaysAgo
            if let oldestDate = summaries.map(\.date).min(),
               let oldestRange = DayBucketing.localDayRange(for: oldestDate) {
                lowerBound = max(oldestRange.start, ninetyDaysAgo)
            }
            let isoFormatter = ISO8601DateFormatter()
            let logsQuery = authService.supabase
                .from("food_logs")
                .select("logged_at, steps_calculated")
                .gte("logged_at", value: isoFormatter.string(from: lowerBound))
            let logRows: [StepsCalculatedRow] = try await logsQuery
                .order("logged_at", ascending: false)
                .execute()
                .value

            var stepsNeededByDate: [String: Int] = [:]
            for row in logRows {
                guard let loggedAt = TodayViewModel.parseTimestamp(row.logged_at) else { continue }
                let key = DayBucketing.localDateKey(for: loggedAt)
                stepsNeededByDate[key, default: 0] += row.steps_calculated
            }

            rows = summaries.map { summary in
                DayHistoryRow(
                    date: summary.date,
                    realSteps: summary.real_steps,
                    evenMarkAt: summary.even_mark_at,
                    stepsNeeded: stepsNeededByDate[summary.date] ?? 0
                )
            }
            errorMessage = nil
        } catch {
            rows = []
            errorMessage = "Couldn't load your history — check your connection."
        }
        isLoading = false
    }
}
