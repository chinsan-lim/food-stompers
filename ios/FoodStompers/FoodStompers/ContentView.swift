// ios/FoodStompers/FoodStompers/ContentView.swift
import SwiftUI

struct ContentView: View {
    @StateObject private var authService = AuthService()
    @StateObject private var healthKitService = HealthKitService()
    @State private var hasProfile = false
    @State private var weightKg: Double?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if authService.currentUserId == nil {
                SignInView()
            } else if !hasProfile || weightKg == nil {
                // First-ever onboarding: full flow, weight entry included.
                // Re-run loadInitialState() (rather than just flipping
                // hasProfile) so weightKg — upserted to `profiles` during
                // the flow but never known to this view otherwise — gets
                // populated too; without it the routing condition above
                // never clears and onboarding never hands off to
                // MainTabsView.
                OnboardingView(onComplete: { Task { await loadInitialState() } })
            } else if !healthKitService.hasRequestedOnThisDevice {
                // Existing account (weight already known), but this
                // device has never been asked for HealthKit access —
                // carried over from Task 17's resume-flow fix.
                OnboardingView(onComplete: {}, startAtHealthKitOnly: true)
            } else if let userId = authService.currentUserId, let weightKg {
                MainTabsView(userId: userId, weightKg: weightKg, supabase: authService.supabase)
            }
        }
        .environmentObject(authService)
        .environmentObject(healthKitService)
        .task { await loadInitialState() }
    }

    private func loadInitialState() async {
        await authService.restoreSession()
        if let userId = authService.currentUserId {
            struct ProfileRow: Decodable { let weight_kg: Double }
            let row: ProfileRow? = try? await authService.supabase
                .from("profiles")
                .select("weight_kg")
                .eq("user_id", value: userId.uuidString)
                .single()
                .execute()
                .value
            hasProfile = row != nil
            weightKg = row?.weight_kg
        }
        isLoading = false
    }
}

#Preview {
    ContentView()
}
