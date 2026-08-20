// ios/FoodStompers/FoodStompers/Services/AuthService.swift
import Foundation
import UIKit
import Supabase
import GoogleSignIn

@MainActor
final class AuthService: ObservableObject {
    @Published var currentUserId: UUID?

    /// True when the session ended *without* the user asking — expired,
    /// revoked server-side, or a token refresh that failed. Distinct from a
    /// deliberate `signOut()` because the two route differently: a sign-out
    /// replaces the UI outright (and is already gated on nothing being
    /// unsynced), whereas an expiry has to re-present Sign-in *over* the
    /// running hierarchy so today's not-yet-synced outbox survives.
    @Published private(set) var sessionExpired = false

    let supabase: SupabaseClient

    private var authStateTask: Task<Void, Never>?

    init() {
        supabase = SupabaseClient(supabaseURL: SupabaseConfig.projectURL, supabaseKey: SupabaseConfig.anonKey)
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: GoogleSignInConfig.clientID)
        observeAuthStateChanges()
    }

    /// Subscribes once, for the app's lifetime, to Supabase's auth state
    /// stream — the only place a session ending on its own becomes
    /// observable. Without it `currentUserId` was cleared exclusively by
    /// `signOut()`, so an expiry left the app pointed at a dead session,
    /// every request failing with no route back to Sign-in.
    ///
    /// Verified against the pinned supabase-swift 2.55.1:
    /// `nonisolated public var authStateChanges: AsyncStream<(event: AuthChangeEvent, session: Session?)>`,
    /// which always emits `.initialSession` on subscribe. `.signedOut` is
    /// emitted both by `AuthClient.signOut()` and by the session-cleanup
    /// path in `APIClient` (a request whose JWT no longer maps to a row in
    /// `sessions`) — i.e. exactly the spec's "detected on the next API
    /// call". The two therefore can't be told apart from the event alone;
    /// `signOut()` below disambiguates by clearing `currentUserId` first.
    private func observeAuthStateChanges() {
        let changes = supabase.auth.authStateChanges
        authStateTask = Task { [weak self] in
            for await (event, session) in changes {
                guard let self else { return }
                self.apply(event: event, session: session)
            }
        }
    }

    private func apply(event: AuthChangeEvent, session: Session?) {
        switch event {
        case .signedIn, .tokenRefreshed, .userUpdated, .mfaChallengeVerified, .passwordRecovery:
            guard let session else { return }
            currentUserId = session.user.id
            sessionExpired = false

        case .initialSession:
            // Always emitted on subscribe. A nil session here only means
            // "nobody is signed in yet at launch", never an expiry, so it
            // must not raise `sessionExpired`.
            guard let session else { return }
            currentUserId = session.user.id

        case .signedOut, .userDeleted:
            // Only an end-of-session we didn't ask for counts as an expiry.
            // `signOut()` nils `currentUserId` *before* awaiting Supabase,
            // so by the time its own `.signedOut` lands this reads nil and
            // the flag stays down — no ordering race on a transient flag.
            sessionExpired = currentUserId != nil
            currentUserId = nil
        }
    }

    /// Restores a persisted session at cold launch. `AuthError.sessionMissing`
    /// is thrown by `supabase.auth.session` exactly when no session was ever
    /// stored locally — the expected state for a first-time or fully
    /// signed-out user — so it's swallowed here same as before. Anything
    /// else (a network failure while validating or refreshing an
    /// otherwise-still-valid session) is rethrown rather than swallowed by a
    /// bare `try?`: that used to leave `currentUserId` silently nil, routing
    /// an established user to Sign-in with no explanation. The caller
    /// surfaces the rethrow as a distinguishable error instead.
    func restoreSession() async throws {
        do {
            let session = try await supabase.auth.session
            currentUserId = session.user.id
            sessionExpired = false
        } catch AuthError.sessionMissing {
            // Expected: no persisted session. Leave currentUserId nil.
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
        sessionExpired = false
    }

    func signOut() async throws {
        // Cleared before the await, not after: `supabase.auth.signOut()`
        // emits `.signedOut` internally, and the listener above treats that
        // event as an expiry only when a user is still on record. Nilling
        // first makes this deliberate sign-out unambiguous no matter when
        // the listener task gets scheduled. Supabase drops the local
        // session before its network call too, so there's nothing to
        // restore if the /logout request itself throws.
        currentUserId = nil
        sessionExpired = false
        try await supabase.auth.signOut()
        GIDSignIn.sharedInstance.signOut()
    }
}

enum AuthServiceError: Error {
    case noPresentingViewController
    case missingIDToken
}
