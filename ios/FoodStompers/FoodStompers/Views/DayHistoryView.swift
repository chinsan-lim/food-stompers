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
