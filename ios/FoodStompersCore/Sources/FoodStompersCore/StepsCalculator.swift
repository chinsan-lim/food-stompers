import Foundation

public enum StepsCalculator {
    /// Approximate calories burned per step per kilogram of body weight.
    /// Derived from the commonly cited estimate that a ~70kg adult burns
    /// roughly 100 calories per 2,000 steps (~0.05 cal/step at 70kg).
    /// A playful approximation, not a clinical figure — matches the
    /// spec's "fun, not clinical" framing.
    private static let caloriesPerStepPerKg = 0.05 / 70.0

    public static func caloriesBurnedPerStep(weightKg: Double) -> Double {
        weightKg * caloriesPerStepPerKg
    }

    /// Steps needed to burn off the given calories at the given canonical
    /// weight (kg). Returns 0 for non-positive calories or weight.
    public static func stepsToBurn(calories: Double, weightKg: Double) -> Int {
        guard calories > 0, weightKg > 0 else { return 0 }
        let perStep = caloriesBurnedPerStep(weightKg: weightKg)
        return Int((calories / perStep).rounded())
    }
}
