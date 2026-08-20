// ios/FoodStompers/FoodStompers/Views/SettingsView.swift
import SwiftUI
import FoodStompersCore

struct SettingsView: View {
    @EnvironmentObject var authService: AuthService
    @ObservedObject var outbox: FoodLogOutbox
    let onRetry: () async -> Void
    @State private var signOutBlockedMessage: String?
    @State private var isRetrying = false

    var body: some View {
        Form {
            Button("Sign Out") {
                // Gated on hasUnsyncedEntries, not hasPendingSync: a
                // `.failed` entry only exists locally, so signing out
                // would destroy it. Reopening Today retries it.
                if outbox.hasUnsyncedEntries {
                    signOutBlockedMessage = "You have an item that failed to sync — tap Retry, or try again once you're back online."
                } else {
                    Task { try? await authService.signOut() }
                }
            }
            if let signOutBlockedMessage {
                Text(signOutBlockedMessage).foregroundStyle(.red)
                Button("Retry") {
                    isRetrying = true
                    Task {
                        await onRetry()
                        isRetrying = false
                        if !outbox.hasUnsyncedEntries {
                            self.signOutBlockedMessage = nil
                        }
                    }
                }
                .disabled(isRetrying)
            }
        }
    }
}
