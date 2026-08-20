// ios/FoodStompers/FoodStompers/Views/MainTabsView.swift
import SwiftUI
import Supabase

struct MainTabsView: View {
    @StateObject private var todayViewModel: TodayViewModel
    /// Lets `ContentView` keep its own `@State weightKg` (the value it used
    /// to construct this view) in sync with a weight edited in Settings.
    /// Without this, only `todayViewModel.weightKg` would update — leaving
    /// `ContentView`'s copy stale for the rest of the session.
    let onWeightUpdated: (Double) -> Void

    init(userId: UUID, weightKg: Double, supabase: SupabaseClient, onWeightUpdated: @escaping (Double) -> Void) {
        _todayViewModel = StateObject(wrappedValue: TodayViewModel(
            nutritionix: NutritionixService(supabase: supabase),
            supabase: supabase,
            userId: userId,
            weightKg: weightKg
        ))
        self.onWeightUpdated = onWeightUpdated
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
                onWeightUpdated: { newWeightKg in
                    todayViewModel.updateWeightKg(newWeightKg)
                    onWeightUpdated(newWeightKg)
                }
            )
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
