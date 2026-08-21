// ios/FoodStompers/FoodStompers/Views/SettingsView.swift
import SwiftUI
import FoodStompersCore
import Supabase

struct SettingsView: View {
    @EnvironmentObject var authService: AuthService
    @ObservedObject var outbox: FoodLogOutbox
    let onRetry: () async -> Void
    /// Lets `MainTabsView` propagate a saved weight change to the already
    /// -constructed `TodayViewModel` (owned above this view in the
    /// hierarchy) so steps calculated for food logged *after* the edit use
    /// the corrected weight without an app restart. Mirrors the `onRetry`
    /// closure-down pattern already used here.
    let onWeightUpdated: (Double) -> Void

    @State private var signOutBlockedMessage: String?
    @State private var isRetrying = false

    @State private var isLoadingWeight = true
    @State private var weightLoadErrorMessage: String?
    @State private var weightInput: String = ""
    @State private var weightUnit: WeightUnit = .lb
    @State private var weightErrorMessage: String?
    @State private var weightSavedMessage: String?
    @State private var isSavingWeight = false
    /// Distinguishes `loadWeight()` programmatically assigning `weightUnit`
    /// (to the stored unit) from the user tapping the picker. Armed only
    /// when the load is actually about to change `weightUnit`, so it's
    /// guaranteed to be consumed (and cleared) by the `.onChange` fire that
    /// assignment triggers — see the note on `.onChange(of: weightUnit)`
    /// below for why it's cleared there rather than right after the
    /// assignment in `loadWeight()`.
    @State private var isApplyingLoadedWeight = false

    var body: some View {
        Form {
            Section("Weight") {
                if isLoadingWeight {
                    ProgressView()
                } else if let weightLoadErrorMessage {
                    Text(weightLoadErrorMessage).foregroundStyle(.red)
                    Button("Try Again") { Task { await loadWeight() } }
                } else {
                    HStack {
                        TextField("Weight", text: $weightInput)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                        Picker("Unit", selection: $weightUnit) {
                            Text("lb").tag(WeightUnit.lb)
                            Text("kg").tag(WeightUnit.kg)
                        }
                        .pickerStyle(.segmented)
                    }
                    if let weightErrorMessage {
                        Text(weightErrorMessage).foregroundStyle(.red)
                    }
                    if let weightSavedMessage {
                        Text(weightSavedMessage).foregroundStyle(.secondary)
                    }
                    Button("Save Weight") { saveWeight() }
                        .disabled(isSavingWeight)
                }
            }
            .onChange(of: weightUnit) { oldUnit, newUnit in
                // `loadWeight()` sets `weightUnit` to the stored unit
                // programmatically, in the same synchronous block where it
                // also sets `weightInput` to the already-correct display
                // value for that unit. That assignment fires this
                // `.onChange` too (SwiftUI can't tell a programmatic set
                // apart from a picker tap) — and without this guard, it
                // would reinterpret the already-correct value as if it were
                // still in the old unit and reconvert it again, corrupting
                // it (e.g. ~2.2x too low for a kg user, since the default
                // unit before loading is lb).
                //
                // `isApplyingLoadedWeight` is consumed (cleared) *here*,
                // not right after the assignment in `loadWeight()`: SwiftUI
                // coalesces @State writes that happen within the same
                // synchronous span into a single deferred update, and this
                // closure reads `isApplyingLoadedWeight`'s *live* value at
                // the time it actually runs (not a snapshot from when
                // `weightUnit` changed). Set-then-immediately-unset in the
                // same synchronous block in `loadWeight()` would already
                // be back to `false` by the time this closure fires,
                // silently defeating the guard. Clearing it here instead —
                // exactly when it's consumed — is what makes it reliable.
                if isApplyingLoadedWeight {
                    isApplyingLoadedWeight = false
                    return
                }
                // Without this, flipping the segmented picker leaves the
                // displayed number unchanged but reinterprets it in the new
                // unit — e.g. a pre-filled "154.3" (lb, from a stored 70kg)
                // becomes "154.3 kg" the instant "kg" is tapped, silently
                // saving a ~2.2x wrong weight if the user doesn't also edit
                // the text. Re-convert through canonical kg so the number
                // always represents the same real weight as before the tap.
                guard oldUnit != newUnit, let value = Double(weightInput) else { return }
                let kg = WeightCanonicalizer.toCanonicalKg(value: value, unit: oldUnit)
                let converted = WeightCanonicalizer.fromCanonicalKg(kg: kg, unit: newUnit)
                weightInput = Self.trimmedWeightString(converted)
            }

            Section {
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
        .task { await loadWeight() }
        .onChange(of: authService.sessionExpired) { wasExpired, isExpired in
            // Same reasoning as `TodayView`/`DayHistoryView`/`DayDetailView`:
            // `SettingsView` stays mounted under `MainTabsView`'s `TabView`
            // (which itself survives a session expiry by design — see
            // `ContentView.routedUserId`), so `.task`'s one-shot
            // `loadWeight()` never re-fires when the expired-session cover
            // dismisses. Without this, "Sign in to edit your weight" (set
            // by `loadWeight()`'s `currentUserId == nil` guard while
            // expired) would sit on screen after a successful re-auth with
            // only the manual "Try Again" button as a way out.
            guard wasExpired && !isExpired else { return }
            // Clear stale save/error messages from before the expiry, same
            // as `TodayView`'s equivalent handler clears `loadErrorMessage`.
            weightErrorMessage = nil
            weightSavedMessage = nil
            Task { await loadWeight() }
        }
    }

    private struct ProfileWeightRow: Decodable {
        let weight_kg: Double
        let weight_unit: String
    }

    /// Pre-fills the field with the weight already on file, so opening
    /// Settings doesn't present a blank form the user has to guess at.
    private func loadWeight() async {
        guard let userId = authService.currentUserId else {
            weightLoadErrorMessage = "Sign in to edit your weight."
            isLoadingWeight = false
            return
        }
        isLoadingWeight = true
        do {
            let row: ProfileWeightRow? = try await authService.supabase
                .from("profiles")
                .select("weight_kg, weight_unit")
                .eq("user_id", value: userId.uuidString)
                .maybeSingle()
                .execute()
                .value
            if let row {
                // Only overwrite what's on screen when there's an actual
                // reason to: the field is empty (nothing loaded/typed yet)
                // or the previous load errored. Without this guard, a
                // reload triggered by expiry-recovery
                // (`.onChange(of: authService.sessionExpired)` below) would
                // unconditionally clobber a not-yet-saved weight the user
                // was mid-typing when the expiry hit, silently replacing it
                // with the old stored value.
                if weightInput.isEmpty || weightLoadErrorMessage != nil {
                    let unit = WeightUnit(rawValue: row.weight_unit) ?? .lb
                    // Arm the guard only when this assignment will actually
                    // change `weightUnit` (default `.lb` vs. a stored `.kg`,
                    // or vice versa on a future reload) — that's exactly when
                    // `.onChange(of: weightUnit)` will fire and needs to be
                    // told to skip. If the stored unit already matches the
                    // current `weightUnit`, no `.onChange` fires, so there's
                    // nothing to guard and the flag is left untouched.
                    if unit != weightUnit {
                        isApplyingLoadedWeight = true
                    }
                    weightUnit = unit
                    let displayValue = WeightCanonicalizer.fromCanonicalKg(kg: row.weight_kg, unit: unit)
                    weightInput = Self.trimmedWeightString(displayValue)
                }
            }
            weightLoadErrorMessage = nil
        } catch {
            weightLoadErrorMessage = "Couldn't load your current weight — check your connection."
        }
        isLoadingWeight = false
    }

    /// Same validation as `OnboardingView.submitWeight()`: a positive
    /// entered value that canonicalizes to a sane human weight range.
    private func saveWeight() {
        weightSavedMessage = nil
        guard let value = Double(weightInput), value > 0 else {
            weightErrorMessage = "Enter a valid weight."
            return
        }
        let kg = WeightCanonicalizer.toCanonicalKg(value: value, unit: weightUnit)
        guard kg > 20, kg < 300 else {
            weightErrorMessage = "That doesn't look like a valid weight."
            return
        }
        weightErrorMessage = nil
        isSavingWeight = true
        Task {
            guard let userId = authService.currentUserId else {
                weightErrorMessage = "Sign in to edit your weight."
                isSavingWeight = false
                return
            }
            do {
                try await authService.supabase
                    .from("profiles")
                    .upsert([
                        "user_id": AnyJSON.string(userId.uuidString),
                        "weight_kg": AnyJSON.double(kg),
                        "weight_unit": AnyJSON.string(weightUnit.rawValue),
                    ] as [String: AnyJSON])
                    .execute()
                onWeightUpdated(kg)
                weightSavedMessage = "Saved."
            } catch {
                weightErrorMessage = "Couldn't save your weight — check your connection and try again."
            }
            isSavingWeight = false
        }
    }

    private static func trimmedWeightString(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(rounded)
    }
}
