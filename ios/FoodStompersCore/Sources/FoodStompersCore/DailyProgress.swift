import Foundation

public enum ProgressDisplay: Equatable {
    case percentage(Double)
    case rawSteps(Int)
}

public enum DailyProgress {
    /// What the tap-to-flip hero number should show. When nothing's been
    /// logged yet (`stepsNeeded == 0`), percentage is undefined, so this
    /// falls back to showing real steps walked directly (no divide-by-zero).
    public static func display(
        showingPercentage: Bool,
        realStepsWalked: Int,
        stepsNeeded: Int
    ) -> ProgressDisplay {
        guard showingPercentage else { return .rawSteps(stepsNeeded) }
        guard stepsNeeded > 0 else { return .rawSteps(realStepsWalked) }
        let percentage = Double(realStepsWalked) / Double(stepsNeeded) * 100
        return .percentage(percentage)
    }

    /// Whether the "even mark" should be set for the first time today.
    /// True only when the percentage has just reached/crossed 100% AND it
    /// hasn't already been recorded (`existingEvenMarkAt == nil`). Callers
    /// should persist this as a conditional write (only when currently
    /// null) so two near-simultaneous updates can't double-fire it.
    public static func shouldSetEvenMark(
        realStepsWalked: Int,
        stepsNeeded: Int,
        existingEvenMarkAt: Date?
    ) -> Bool {
        guard existingEvenMarkAt == nil else { return false }
        guard stepsNeeded > 0 else { return false }
        return realStepsWalked >= stepsNeeded
    }
}
