// ios/FoodStompers/FoodStompers/Services/AuthService.swift
import Foundation
import UIKit
import Supabase
import GoogleSignIn

@MainActor
final class AuthService: ObservableObject {
    @Published var currentUserId: UUID?

    let supabase: SupabaseClient

    init() {
        supabase = SupabaseClient(supabaseURL: SupabaseConfig.projectURL, supabaseKey: SupabaseConfig.anonKey)
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: GoogleSignInConfig.clientID)
    }

    func restoreSession() async {
        if let session = try? await supabase.auth.session {
            currentUserId = session.user.id
        }
    }

    func signInWithGoogle() async throws {
        guard let rootViewController = await UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
            .first?.rootViewController
        else {
            throw AuthServiceError.noPresentingViewController
        }

        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: rootViewController)
        guard let idToken = result.user.idToken?.tokenString else {
            throw AuthServiceError.missingIDToken
        }

        let session = try await supabase.auth.signInWithIdToken(
            credentials: .init(provider: .google, idToken: idToken)
        )
        currentUserId = session.user.id
    }

    func signOut() async throws {
        try await supabase.auth.signOut()
        GIDSignIn.sharedInstance.signOut()
        currentUserId = nil
    }
}

enum AuthServiceError: Error {
    case noPresentingViewController
    case missingIDToken
}
