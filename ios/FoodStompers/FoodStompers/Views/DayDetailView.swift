// ios/FoodStompers/FoodStompers/Views/DayDetailView.swift
import SwiftUI
import FoodStompersCore

/// Read-only drill-in from `DayHistoryView`: the full food log for one past
/// day, in the same list layout as `TodayView`'s log — but no search bar,
/// no manual-entry affordance, and no tap-to-flip, since none of those
/// make sense for a day that's already over.
struct DayDetailView: View {
    @EnvironmentObject var authService: AuthService
    /// `yyyy-MM-dd`, as shown in `DayHistoryView` and stored in
    /// `daily_steps.date`.
    let date: String
    /// The same steps-needed/real-steps totals `DayHistoryView`'s row
    /// already computed for this day — passed straight through rather
    /// than re-derived here, so the detail view matches the row it was
    /// opened from exactly. Read-only: no tap-to-flip, since that's a
    /// Today-only interaction.
    let stepsNeeded: Int
    let realSteps: Int?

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
        VStack(spacing: 0) {
            // Same totals `DayHistoryView`'s row shows, matching Today's
            // layout — read-only, no tap-to-flip.
            HStack {
                Text("\(stepsNeeded) steps needed")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if let realSteps {
                    Text("\(realSteps) steps walked")
                        .font(.subheadline)
                } else {
                    Text("not tracked")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()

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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(date)
        .task { await load() }
        .onChange(of: authService.sessionExpired) { wasExpired, isExpired in
            // Same reasoning as `TodayView`/`DayHistoryView`: this view can
            // stay mounted (under `DayHistoryView`'s `NavigationStack`,
            // itself kept alive across the session-expiry cover — see
            // `ContentView.routedUserId`) while a session expires and
            // re-auth happens over the top. `.task` fires once per view
            // identity and never re-fires on that cover's dismissal, so
            // without this, "Sign in to view this day" (set by `load()`'s
            // `currentUserId == nil` guard while expired) would sit on
            // screen after a successful re-auth with only the manual "Try
            // Again" button as a way out.
            guard wasExpired && !isExpired else { return }
            Task { await load() }
        }
    }

    private func load() async {
        isLoading = true
        guard let userId = authService.currentUserId else {
            errorMessage = "Sign in to view this day."
            isLoading = false
            return
        }
        guard let range = DayBucketing.localDayRange(for: date) else {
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
