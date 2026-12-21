import XCTest

final class CalendarViewportMembershipEditsTests: XCTestCase {
    func testOverlappingInsertionAndDeletionKeepRelativeOrderWithoutMoves() {
        let edits = CalendarViewportMembershipEdits.diff(from: ["a", "b", "c"], to: ["a", "c", "d"])
        XCTAssertEqual(edits, CalendarViewportMembershipEdits(
            removed: [IndexPath(indexes: [0, 1])],
            inserted: [IndexPath(indexes: [0, 2])],
            moved: []
        ))
    }

    func testOverlappingReorderComputesExactMoves() {
        let edits = CalendarViewportMembershipEdits.diff(from: ["a", "b", "c"], to: ["b", "a", "c"])
        XCTAssertEqual(edits, CalendarViewportMembershipEdits(
            removed: [],
            inserted: [],
            moved: [
                .init(from: IndexPath(indexes: [0, 0]), to: IndexPath(indexes: [0, 1])),
                .init(from: IndexPath(indexes: [0, 1]), to: IndexPath(indexes: [0, 0]))
            ]
        ))
    }

    func testCombinedDeletionInsertionAndReorderComputesAllEdits() {
        let edits = CalendarViewportMembershipEdits.diff(from: ["a", "b", "c", "d"], to: ["c", "e", "a"])
        XCTAssertEqual(edits, CalendarViewportMembershipEdits(
            removed: [IndexPath(indexes: [0, 1]), IndexPath(indexes: [0, 3])],
            inserted: [IndexPath(indexes: [0, 1])],
            moved: [
                .init(from: IndexPath(indexes: [0, 0]), to: IndexPath(indexes: [0, 2])),
                .init(from: IndexPath(indexes: [0, 2]), to: IndexPath(indexes: [0, 0]))
            ]
        ))
    }

    func testDisjointAndEmptySetsReturnNil() {
        XCTAssertNil(CalendarViewportMembershipEdits.diff(from: ["a", "b"], to: ["c", "d"]))
        XCTAssertNil(CalendarViewportMembershipEdits.diff(from: [], to: ["a"]))
        XCTAssertNil(CalendarViewportMembershipEdits.diff(from: ["a"], to: []))
        XCTAssertNil(CalendarViewportMembershipEdits.diff(from: [], to: []))
    }

    func testDuplicateIDsInOldOrNewReturnNil() {
        XCTAssertNil(CalendarViewportMembershipEdits.diff(from: ["a", "a", "b"], to: ["a", "b"]))
        XCTAssertNil(CalendarViewportMembershipEdits.diff(from: ["a", "b"], to: ["a", "b", "b"]))
    }
}
