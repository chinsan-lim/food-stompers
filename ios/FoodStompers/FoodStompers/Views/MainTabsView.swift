// ios/FoodStompers/FoodStompers/Views/MainTabsView.swift
import SwiftUI
import Supabase

struct MainTabsView: View {
    @StateObject private var todayViewModel: TodayViewModel

    init(userId: UUID, weightKg: Double, supabase: SupabaseClient) {
        _todayViewModel = StateObject(wrappedValue: TodayViewModel(
            nutritionix: NutritionixService(supabase: supabase),
            supabase: supabase,
            userId: userId,
            weightKg: weightKg
        ))
    }

    var body: some View {
        TabView {
            TodayView(viewModel: todayViewModel)
                .tabItem { Label("Today", systemImage: "figure.walk") }
            DayHistoryView()
                .tabItem { Label("History", systemImage: "calendar") }
            SettingsView(
                outbox: todayViewModel.outbox,
                onRetry: { await todayViewModel.retryFailedEntries() },
                onWeightUpdated: { newWeightKg in todayViewModel.updateWeightKg(newWeightKg) }
            )
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
