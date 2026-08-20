import XCTest
@testable import FoodStompersCore

final class FoodLogOutboxTests: XCTestCase {
    func testAddPendingAppearsImmediatelyAndCountsTowardTotal() {
        let outbox = FoodLogOutbox()
        let entry = FoodLogEntry(foodName: "Big Mac", calories: 563, source: .nutritionix, stepsCalculated: 11260)

        outbox.addPending(entry)

        XCTAssertEqual(outbox.entries.count, 1)
        XCTAssertEqual(outbox.totalStepsNeeded(), 11260)
        XCTAssertTrue(outbox.hasPendingSync)
    }

    func testMarkSyncedClearsHasPendingSync() {
        let outbox = FoodLogOutbox()
        let entry = FoodLogEntry(foodName: "Fries", calories: 320, source: .nutritionix, stepsCalculated: 6400)
        outbox.addPending(entry)

        outbox.markSynced(id: entry.id)

        XCTAssertFalse(outbox.hasPendingSync)
        XCTAssertEqual(outbox.entries.first?.syncState, .synced)
    }

    func testMarkFailedKeepsEntryVisibleRatherThanRemovingIt() {
        let outbox = FoodLogOutbox()
        let entry = FoodLogEntry(foodName: "Home-cooked chili", calories: 450, source: .manual, stepsCalculated: 9000)
        outbox.addPending(entry)

        outbox.markFailed(id: entry.id)

        XCTAssertEqual(outbox.entries.count, 1, "a failed sync must never silently remove the item from the log")
        XCTAssertEqual(outbox.entries.first?.syncState, .failed)
    }

    func testTotalStepsNeededSumsAcrossMultipleEntries() {
        let outbox = FoodLogOutbox()
        outbox.addPending(FoodLogEntry(foodName: "A", calories: 100, source: .manual, stepsCalculated: 2000))
        outbox.addPending(FoodLogEntry(foodName: "B", calories: 200, source: .nutritionix, stepsCalculated: 4000))

        XCTAssertEqual(outbox.totalStepsNeeded(), 6000)
    }
}
