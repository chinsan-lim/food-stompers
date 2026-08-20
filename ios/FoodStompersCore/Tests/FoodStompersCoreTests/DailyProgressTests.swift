import XCTest
@testable import FoodStompersCore

final class DailyProgressTests: XCTestCase {
    func testDisplayShowsPercentageWhenRequested() {
        let result = DailyProgress.display(showingPercentage: true, realStepsWalked: 5000, stepsNeeded: 10000)
        XCTAssertEqual(result, .percentage(50))
    }

    func testDisplayFallsBackToRawStepsWalkedWhenNothingLoggedYet() {
        let result = DailyProgress.display(showingPercentage: true, realStepsWalked: 3000, stepsNeeded: 0)
        XCTAssertEqual(result, .rawSteps(3000))
    }

    func testDisplayShowsRawStepsNeededWhenNotShowingPercentage() {
        let result = DailyProgress.display(showingPercentage: false, realStepsWalked: 3000, stepsNeeded: 8000)
        XCTAssertEqual(result, .rawSteps(8000))
    }

    func testShouldSetEvenMarkTrueOnFirstCrossing() {
        XCTAssertTrue(DailyProgress.shouldSetEvenMark(realStepsWalked: 10000, stepsNeeded: 9500, existingEvenMarkAt: nil))
    }

    func testShouldSetEvenMarkFalseWhenAlreadyRecorded() {
        let result = DailyProgress.shouldSetEvenMark(realStepsWalked: 12000, stepsNeeded: 9500, existingEvenMarkAt: Date())
        XCTAssertFalse(result, "must not re-fire once already recorded, e.g. after a force-quit and relaunch")
    }

    func testShouldSetEvenMarkFalseBelowThreshold() {
        XCTAssertFalse(DailyProgress.shouldSetEvenMark(realStepsWalked: 4000, stepsNeeded: 9500, existingEvenMarkAt: nil))
    }

    func testShouldSetEvenMarkFalseWhenNothingLoggedYet() {
        XCTAssertFalse(DailyProgress.shouldSetEvenMark(realStepsWalked: 3000, stepsNeeded: 0, existingEvenMarkAt: nil))
    }
}
