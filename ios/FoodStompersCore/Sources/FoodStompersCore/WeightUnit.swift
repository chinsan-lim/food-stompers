import Foundation

public enum WeightUnit: String, Codable, Sendable {
    case lb
    case kg
}

public enum WeightCanonicalizer {
    private static let kgPerLb = 0.45359237

    /// Converts a user-entered weight to the canonical storage unit (kg),
    /// so the steps calculation never mixes lb and kg.
    public static func toCanonicalKg(value: Double, unit: WeightUnit) -> Double {
        switch unit {
        case .kg: return value
        case .lb: return value * kgPerLb
        }
    }

    /// Converts a canonical kg value back to the given display unit.
    public static func fromCanonicalKg(kg: Double, unit: WeightUnit) -> Double {
        switch unit {
        case .kg: return kg
        case .lb: return kg / kgPerLb
        }
    }
}
