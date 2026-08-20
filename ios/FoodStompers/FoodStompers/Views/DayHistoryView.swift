// ios/FoodStompers/FoodStompers/Views/DayHistoryView.swift
import SwiftUI

/// A `DailyStepsSummary` row (from `daily_steps`) merged with the
/// steps-needed total for that day, derived by summing `food_logs
/// .steps_calculated` — `daily_steps` itself has no such column, the same
/// way `TodayViewModel.stepsNeededToday` derives today's total from the
/// log rather than a stored value.
private struct DayHistoryRow: Identifiable {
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
                        NavigationLink(value: row.date) {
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
                }
            }
            .navigationTitle("Day History")
            .navigationDestination(for: String.self) { date in
                DayDetailView(date: date)
            }
        }
        .task { await loadSummaries() }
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
        isLoading = true
        do {
            let summaries: [DailyStepsSummary] = try await authService.supabase
                .from("daily_steps")
                .select()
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
            let logRows: [StepsCalculatedRow] = try await authService.supabase
                .from("food_logs")
                .select("logged_at, steps_calculated")
                .execute()
                .value

            var stepsNeededByDate: [String: Int] = [:]
            for row in logRows {
                guard let loggedAt = TodayViewModel.parseTimestamp(row.logged_at) else { continue }
                let key = TodayViewModel.localDateKey(for: loggedAt)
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
