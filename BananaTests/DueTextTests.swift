import XCTest

final class DueTextTests: XCTestCase {
    private let eight = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testInItsFirstMinuteItIsDueNow() {
        XCTAssertEqual(ActionItems.dueText(since: eight, now: eight), "Due now")
        XCTAssertEqual(ActionItems.dueText(since: eight, now: eight.addingTimeInterval(59)), "Due now")
    }

    func testAfterThatItSaysSinceWhen() {
        let text = ActionItems.dueText(since: eight, now: eight.addingTimeInterval(45 * 60))
        XCTAssertEqual(text, "Due since \(eight.formatted(date: .omitted, time: .shortened))")
    }
}
