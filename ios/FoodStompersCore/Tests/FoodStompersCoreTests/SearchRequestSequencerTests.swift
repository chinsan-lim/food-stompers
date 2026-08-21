import XCTest
@testable import FoodStompersCore

final class SearchRequestSequencerTests: XCTestCase {
    func testFirstResponseIsCurrentWhenNoNewerRequestIssued() {
        let sequencer = SearchRequestSequencer()
        let seq = sequencer.nextSequence()
        XCTAssertTrue(sequencer.isCurrent(sequence: seq))
    }

    func testStaleResponseIsNotCurrentAfterANewerRequestIsIssued() {
        let sequencer = SearchRequestSequencer()
        let staleSeq = sequencer.nextSequence()
        _ = sequencer.nextSequence()

        XCTAssertFalse(sequencer.isCurrent(sequence: staleSeq))
    }

    func testLatestResponseIsCurrentEvenIfItArrivesFirst() {
        let sequencer = SearchRequestSequencer()
        _ = sequencer.nextSequence()
        let latestSeq = sequencer.nextSequence()

        XCTAssertTrue(sequencer.isCurrent(sequence: latestSeq))
    }
}
