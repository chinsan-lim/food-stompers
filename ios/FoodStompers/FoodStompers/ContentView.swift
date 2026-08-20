// ios/FoodStompers/FoodStompers/ContentView.swift
import SwiftUI

struct ContentView: View {
    @StateObject private var authService = AuthService()
    @StateObject private var healthKitService = HealthKitService()
    @State private var hasProfile = false
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if authService.currentUserId == nil {
                SignInView()
            } else if !hasProfile {
                // First-ever onboarding: full flow, weight entry included.
                OnboardingView(onComplete: { hasProfile = true })
            } else if !healthKitService.hasRequestedOnThisDevice {
                // Existing account, new device: weight is already known,
                // but this device has never been asked for HealthKit access.
                OnboardingView(onComplete: {}, startAtHealthKitOnly: true)
            } else {
                TodayView()
            }
        }
        .environmentObject(authService)
        .environmentObject(healthKitService)
        .task {
            await authService.restoreSession()
            if let userId = authService.currentUserId {
                hasProfile = (try? await authService.supabase
                    .from("profiles")
                    .select("user_id")
                    .eq("user_id", value: userId.uuidString)
                    .single()
                    .execute()) != nil
            }
            isLoading = false
        }
    }
}

#Preview {
    ContentView()
}
