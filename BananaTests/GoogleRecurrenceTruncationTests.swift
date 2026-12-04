import XCTest

final class GoogleRecurrenceTruncationTests: XCTestCase {
    private typealias G = GoogleRecurrenceRule

    private let cutoff = ISO8601DateFormatter().date(from: "2026-09-26T11:30:00Z")!

    func testAnUntilIsAppendedOneSecondBeforeTheCutoff() {
        let result = G.truncated(["RRULE:FREQ=DAILY"], before: cutoff)
        XCTAssertEqual(result, ["RRULE:FREQ=DAILY;UNTIL=20260926T112959Z"])
    }

    func testTheCutoffIsExclusiveOfTheOccurrenceBeingRemoved() {
        let until = G.truncated(["RRULE:FREQ=DAILY"], before: cutoff)[0]
        XCTAssertTrue(until.hasSuffix("UNTIL=20260926T112959Z"))
        XCTAssertFalse(until.contains("20260926T113000Z"), "would keep the occurrence being deleted")
    }

    func testAnExistingUntilIsReplacedNotDuplicated() {
        let result = G.truncated(["RRULE:FREQ=DAILY;UNTIL=20271231T000000Z"], before: cutoff)
        XCTAssertEqual(result, ["RRULE:FREQ=DAILY;UNTIL=20260926T112959Z"])
    }

    func testAnExistingCountIsDropped() {
        let result = G.truncated(["RRULE:FREQ=WEEKLY;COUNT=52;BYDAY=MO"], before: cutoff)
        XCTAssertEqual(result, ["RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20260926T112959Z"])
    }

    func testOtherRulePartsAreKept() {
        let result = G.truncated(["RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH"], before: cutoff)
        XCTAssertEqual(result, ["RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH;UNTIL=20260926T112959Z"])
    }

    func testNonRuleLinesArePassedThrough() {
        let result = G.truncated(
            ["RRULE:FREQ=DAILY", "EXDATE;TZID=America/New_York:20260924T073000"],
            before: cutoff)
        XCTAssertEqual(result[1], "EXDATE;TZID=America/New_York:20260924T073000")
        XCTAssertTrue(result[0].hasSuffix("UNTIL=20260926T112959Z"))
    }

    func testTheUntilIsUTCBasicFormat() {
        let until = G.truncated(["RRULE:FREQ=DAILY"], before: cutoff)[0]
        XCTAssertNotNil(until.range(of: #"UNTIL=\d{8}T\d{6}Z$"#, options: .regularExpression))
    }
}
