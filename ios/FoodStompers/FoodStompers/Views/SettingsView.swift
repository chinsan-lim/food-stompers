// ios/FoodStompers/FoodStompers/Views/SettingsView.swift
import SwiftUI
import FoodStompersCore

struct SettingsView: View {
    @EnvironmentObject var authService: AuthService
    let outbox: FoodLogOutbox
    @State private var signOutBlockedMessage: String?

    var body: some View {
        Form {
            Button("Sign Out") {
                if outbox.hasPendingSync {
                    signOutBlockedMessage = "You have an item still syncing — wait a moment and try again."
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
