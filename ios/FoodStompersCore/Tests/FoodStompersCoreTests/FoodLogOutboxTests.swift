import Combine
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

    func testHasUnsyncedEntriesCoversPendingAndFailedNotSynced() {
        let outbox = FoodLogOutbox()
        let pending = FoodLogEntry(foodName: "Latte", calories: 190, source: .nutritionix, stepsCalculated: 3800)
        let willFail = FoodLogEntry(foodName: "Donut", calories: 250, source: .manual, stepsCalculated: 5000)
        outbox.addPending(pending)
        outbox.addPending(willFail)

        XCTAssertTrue(outbox.hasUnsyncedEntries, "a pending entry is unsynced")

        outbox.markFailed(id: willFail.id)
        XCTAssertTrue(outbox.hasUnsyncedEntries, "a failed entry is still unsynced")

        outbox.markSynced(id: pending.id)
        XCTAssertFalse(outbox.hasPendingSync, "nothing is pending any more…")
        XCTAssertTrue(outbox.hasUnsyncedEntries, "…but the failed entry must still block sign-out")
        XCTAssertEqual(outbox.failedEntries.map(\.id), [willFail.id])

        outbox.markSynced(id: willFail.id)
        XCTAssertFalse(outbox.hasUnsyncedEntries, "only all-synced clears it")
        XCTAssertTrue(outbox.failedEntries.isEmpty)
    }

    func testEntriesMutationNotifiesObservers() {
        let outbox = FoodLogOutbox()
        let entry = FoodLogEntry(foodName: "Bagel", calories: 300, source: .manual, stepsCalculated: 6000)
        outbox.addPending(entry)

        var notifications = 0
        let cancellable = outbox.objectWillChange.sink { _ in notifications += 1 }
        defer { cancellable.cancel() }

        outbox.markSynced(id: entry.id)

        XCTAssertEqual(notifications, 1, "in-place sync-state changes must publish, or the UI never updates")
    }

    func testTotalStepsNeededSumsAcrossMultipleEntries() {
        let outbox = FoodLogOutbox()
        outbox.addPending(FoodLogEntry(foodName: "A", calories: 100, source: .manual, stepsCalculated: 2000))
        outbox.addPending(FoodLogEntry(foodName: "B", calories: 200, source: .nutritionix, stepsCalculated: 4000))

        XCTAssertEqual(outbox.totalStepsNeeded(), 6000)
    }
}
