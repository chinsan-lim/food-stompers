// ios/FoodStompers/FoodStompers/Views/DayDetailView.swift
import SwiftUI

/// Read-only drill-in from `DayHistoryView`: the full food log for one past
/// day, in the same list layout as `TodayView`'s log — but no search bar,
/// no manual-entry affordance, and no tap-to-flip, since none of those
/// make sense for a day that's already over.
struct DayDetailView: View {
    @EnvironmentObject var authService: AuthService
    /// `yyyy-MM-dd`, as shown in `DayHistoryView` and stored in
    /// `daily_steps.date`.
    let date: String

    @State private var entries: [DayLogEntry] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    private struct DayLogEntry: Identifiable, Decodable {
        let id: UUID
        let food_name: String
        let source: String
        let steps_calculated: Int
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Text(errorMessage)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.red)
                    Button("Try Again") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            } else if entries.isEmpty {
                Text("Nothing logged this day.").foregroundStyle(.secondary)
            } else {
                List(entries) { entry in
                    HStack {
                        Text(entry.food_name)
                        if entry.source == "manual" {
                            Text("manual").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(entry.steps_calculated) steps")
                    }
                }
            }
        }
        .navigationTitle(date)
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        guard let userId = authService.currentUserId else {
            errorMessage = "Sign in to view this day."
            isLoading = false
            return
        }
        guard let range = TodayViewModel.localDayRange(for: date) else {
            errorMessage = "Couldn't determine that day's range."
            isLoading = false
            return
        }
        let isoFormatter = ISO8601DateFormatter()
        do {
            entries = try await authService.supabase
                .from("food_logs")
                .select()
                .eq("user_id", value: userId.uuidString)
                .gte("logged_at", value: isoFormatter.string(from: range.start))
                .lt("logged_at", value: isoFormatter.string(from: range.end))
                .order("logged_at", ascending: true)
                .execute()
                .value
            errorMessage = nil
        } catch {
            entries = []
            errorMessage = "Couldn't load this day's log — check your connection."
        }
        isLoading = false
    }
}
