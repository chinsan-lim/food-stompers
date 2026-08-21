// ios/FoodStompers/FoodStompers/ContentView.swift
import SwiftUI

struct ContentView: View {
    @StateObject private var authService = AuthService()
    @StateObject private var healthKitService = HealthKitService()
    @State private var hasProfile = false
    @State private var weightKg: Double?
    @State private var isLoading = true
    @State private var loadErrorMessage: String?
    /// Last user the UI was built for. Kept so an *expired* session — which
    /// nils `authService.currentUserId` — doesn't change what's mounted;
    /// see `routedUserId`.
    @State private var lastSignedInUserId: UUID?

    /// The user the view hierarchy routes on. During an expiry this keeps
    /// returning the last known id even though there's no live session, so
    /// MainTabsView (and with it the `TodayViewModel` holding today's
    /// not-yet-synced outbox) stays mounted while Sign-in is presented over
    /// the top. Routing on `currentUserId` directly would swap in
    /// `SignInView`, destroying the `@StateObject` and losing exactly the
    /// local state the spec says an expiry must preserve. A deliberate
    /// sign-out doesn't set `sessionExpired`, so it still tears the
    /// hierarchy down as before.
    private var routedUserId: UUID? {
        if let currentUserId = authService.currentUserId { return currentUserId }
        return authService.sessionExpired ? lastSignedInUserId : nil
    }

    /// True only while a live session is missing *and* the reason is expiry.
    private var isShowingExpiredSessionSignIn: Bool {
        authService.sessionExpired && authService.currentUserId == nil
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
            } else if let loadErrorMessage {
                // A profile we failed to *read* is not a profile that
                // doesn't exist. Offer a retry instead of falling through
                // to onboarding, which would send an established user back
                // to square one over a momentary blip.
                VStack(spacing: 16) {
                    Text(loadErrorMessage)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.red)
                    Button("Try Again") { Task { await loadInitialState() } }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
            } else if routedUserId == nil {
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
            } else if let userId = routedUserId, let weightKg {
                MainTabsView(
                    userId: userId,
                    weightKg: weightKg,
                    supabase: authService.supabase,
                    // Keeps this view's own `weightKg` in sync with a weight
                    // saved in Settings. `MainTabsView` already forwards the
                    // edit to `TodayViewModel`; without also routing it back
                    // up here, this `@State` would stay stale for the rest
                    // of the session (it's only ever read at construction).
                    onWeightUpdated: { newWeightKg in self.weightKg = newWeightKg }
                )
                    // Rebuild only when the *account* changes. `routedUserId`
                    // is deliberately stable across an expiry, so this does
                    // not fire there — which is the whole point.
                    .id(userId)
            }
        }
        .environmentObject(authService)
        .environmentObject(healthKitService)
        .fullScreenCover(isPresented: Binding(
            get: { isShowingExpiredSessionSignIn },
            // Read-only: the cover is dismissed by signing back in (which
            // flips the condition), never by the user waving it away —
            // there is nothing usable behind it without a session.
            set: { _ in }
        )) {
            SignInView()
                .environmentObject(authService)
                .environmentObject(healthKitService)
        }
        .task { await loadInitialState() }
        .onChange(of: authService.currentUserId) { _, newValue in
            // A *different* account signing in needs its own profile read;
            // the same account signing back in after an expiry must not
            // reload, or the reload's spinner would unmount the tabs and
            // discard the outbox we just went to lengths to keep.
            guard let newValue else {
                // `currentUserId` went nil: either a deliberate sign-out or
                // a session expiry (see `AuthService.apply`, which sets
                // `sessionExpired` synchronously *before* nilling
                // `currentUserId` for an expiry, and synchronously to
                // `false` before nilling it for `signOut()` — so this read
                // is never racing the assignment). An expiry needs
                // `lastSignedInUserId` to survive so `routedUserId` keeps
                // routing to the mounted `MainTabsView`/outbox while
                // Sign-in is presented over the top. A deliberate sign-out
                // has no such need — and must clear it: otherwise, signing
                // back in as the *same* account would hit the
                // `newValue != lastSignedInUserId` guard below, skip
                // `loadInitialState()`, and leave this view's own
                // `weightKg` (and anything else loaded at sign-in) stale —
                // e.g. silently reverting a weight edited in Settings
                // during the previous session, since that edit only ever
                // updated `TodayViewModel.weightKg`, never this `@State`.
                if !authService.sessionExpired {
                    lastSignedInUserId = nil
                }
                return
            }
            guard newValue != lastSignedInUserId else { return }
            lastSignedInUserId = newValue
            Task { await loadInitialState() }
        }
    }

    private func loadInitialState() async {
        isLoading = true
        loadErrorMessage = nil
        do {
            try await authService.restoreSession()
        } catch {
            // A network failure while validating/refreshing an
            // otherwise-still-valid session is not the same as "not signed
            // in" — don't drop an established user on Sign-in with no
            // explanation. Reuses the same error-message mechanism as the
            // profile-load failure below.
            loadErrorMessage = "Couldn't check your sign-in status — check your connection and try again."
            isLoading = false
            return
        }
        if let userId = authService.currentUserId {
            lastSignedInUserId = userId
            struct ProfileRow: Decodable { let weight_kg: Double }
            do {
                // `maybeSingle()`, not `single()`, is what separates the two
                // outcomes `try?` used to collapse into `hasProfile = false`:
                // a genuine zero-row match — the expected first-time user —
                // decodes to nil, while a network failure, an expired
                // session or a decode error still throws. Verified against
                // the pinned supabase-swift 2.55.1, whose `PostgrestBuilder`
                // converts only the zero-row variant of `PGRST116` into a
                // nil value and rethrows everything else (including the
                // multiple-rows variant of the same code).
                let row: ProfileRow? = try await authService.supabase
                    .from("profiles")
                    .select("weight_kg")
                    .eq("user_id", value: userId.uuidString)
                    .maybeSingle()
                    .execute()
                    .value
                hasProfile = row != nil
                weightKg = row?.weight_kg
            } catch {
                loadErrorMessage = "Couldn't reach the server — check your connection and try again."
                isLoading = false
                return
            }
        }
        isLoading = false
    }
}

#Preview {
    ContentView()
}
