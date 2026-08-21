import XCTest
@testable import FoodStompersCore

final class StepsCalculatorTests: XCTestCase {
    func testStepsToBurnForAverageWeight() {
        let steps = StepsCalculator.stepsToBurn(calories: 563, weightKg: 70)
        XCTAssertEqual(steps, 11_260)
    }

    func testStepsToBurnScalesInverselyWithWeight() {
        let lighter = StepsCalculator.stepsToBurn(calories: 500, weightKg: 50)
        let heavier = StepsCalculator.stepsToBurn(calories: 500, weightKg: 100)
        XCTAssertGreaterThan(lighter, heavier)
    }

    func testStepsToBurnIsZeroForZeroCalories() {
        XCTAssertEqual(StepsCalculator.stepsToBurn(calories: 0, weightKg: 70), 0)
    }

    func testStepsToBurnIsZeroForNegativeCalories() {
        XCTAssertEqual(StepsCalculator.stepsToBurn(calories: -10, weightKg: 70), 0)
    }
}
