import XCTest
@testable import FoodStompersCore

final class WeightUnitTests: XCTestCase {
    func testToCanonicalKgFromKgIsIdentity() {
        let result = WeightCanonicalizer.toCanonicalKg(value: 70, unit: .kg)
        XCTAssertEqual(result, 70, accuracy: 0.0001)
    }

    func testToCanonicalKgFromLbConverts() {
        let result = WeightCanonicalizer.toCanonicalKg(value: 154, unit: .lb)
        XCTAssertEqual(result, 69.85, accuracy: 0.01)
    }

    func testRoundTripLbToKgToLbPreservesValue() {
        let kg = WeightCanonicalizer.toCanonicalKg(value: 200, unit: .lb)
        let backToLb = WeightCanonicalizer.fromCanonicalKg(kg: kg, unit: .lb)
        XCTAssertEqual(backToLb, 200, accuracy: 0.001)
    }
}
