// ios/FoodStompers/FoodStompers/Views/OnboardingView.swift
import SwiftUI
import FoodStompersCore
import Supabase

struct OnboardingView: View {
    @EnvironmentObject var authService: AuthService
    @EnvironmentObject var healthKitService: HealthKitService
    let onComplete: () -> Void
    /// True when the account already has a `profiles` row (a reinstall or
    /// a second device) — skips straight to the HealthKit permission step
    /// rather than replaying weight entry, since only HealthKit
    /// authorization is per-device; weight is already known from Supabase.
    var startAtHealthKitOnly: Bool = false

    private enum Step {
        case healthKitRationale
        case weightEntry
        case healthKitPermission
    }

    @State private var step: Step
    @State private var weightInput: String = ""

    init(onComplete: @escaping () -> Void, startAtHealthKitOnly: Bool = false) {
        self.onComplete = onComplete
        self.startAtHealthKitOnly = startAtHealthKitOnly
        _step = State(initialValue: startAtHealthKitOnly ? .healthKitPermission : .healthKitRationale)
    }
    @State private var weightUnit: WeightUnit = .lb
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 24) {
            switch step {
            case .healthKitRationale:
                Text("food-stompers reads your daily step count so it can compare it against what you've eaten.")
                    .multilineTextAlignment(.center)
                Button("Continue") { step = .weightEntry }
                    .buttonStyle(.borderedProminent)

            case .weightEntry:
                Text("What's your weight?")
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
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
                Button("Continue") { submitWeight() }
                    .buttonStyle(.borderedProminent)

            case .healthKitPermission:
                Text("One more thing — grant Health access to see your live progress.")
                Button("Grant Health Access") {
                    Task {
                        try? await healthKitService.requestAuthorization()
                        onComplete()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
    }

    private func submitWeight() {
        guard let value = Double(weightInput), value > 0 else {
            errorMessage = "Enter a valid weight."
            return
        }
        let kg = WeightCanonicalizer.toCanonicalKg(value: value, unit: weightUnit)
        guard kg > 20, kg < 300 else {
            errorMessage = "That doesn't look like a valid weight."
            return
        }
        errorMessage = nil
        Task {
            guard let userId = authService.currentUserId else { return }
            do {
                try await authService.supabase
                    .from("profiles")
                    .upsert([
                        "user_id": AnyJSON.string(userId.uuidString),
                        "weight_kg": AnyJSON.double(kg),
                        "weight_unit": AnyJSON.string(weightUnit.rawValue),
                    ] as [String: AnyJSON])
                    .execute()
                step = .healthKitPermission
            } catch {
                errorMessage = "Couldn't save your weight — check your connection and try again."
            }
        }
    }
}
