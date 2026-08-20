// ios/FoodStompers/FoodStompers/Views/SettingsView.swift
import SwiftUI
import FoodStompersCore

struct SettingsView: View {
    @EnvironmentObject var authService: AuthService
    @ObservedObject var outbox: FoodLogOutbox
    @State private var signOutBlockedMessage: String?

    var body: some View {
        Form {
            Button("Sign Out") {
                // Gated on hasUnsyncedEntries, not hasPendingSync: a
                // `.failed` entry only exists locally, so signing out
                // would destroy it. Reopening Today retries it.
                if outbox.hasUnsyncedEntries {
                    signOutBlockedMessage = "You have an item that hasn't synced yet — wait a moment and try again."
                } else {
                    Task { try? await authService.signOut() }
                }
            }
            if let signOutBlockedMessage {
                Text(signOutBlockedMessage).foregroundStyle(.red)
            }
        }
    }
}
