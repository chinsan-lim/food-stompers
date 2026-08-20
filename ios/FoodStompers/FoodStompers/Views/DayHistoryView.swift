// ios/FoodStompers/FoodStompers/Views/DayHistoryView.swift
import SwiftUI

struct DayHistoryView: View {
    @EnvironmentObject var authService: AuthService
    @State private var summaries: [DailyStepsSummary] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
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
            summaries = try await authService.supabase
                .from("daily_steps")
                .select()
                .order("date", ascending: false)
                .execute()
                .value
            errorMessage = nil
        } catch {
            summaries = []
            errorMessage = "Couldn't load your history — check your connection."
        }
        isLoading = false
    }
}
