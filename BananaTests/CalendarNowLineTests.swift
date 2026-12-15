import XCTest

final class CalendarNowLineTests: XCTestCase {
    private let minute = Date(timeIntervalSinceReferenceDate: 800_000_040)

    func testTheLineStaysPutWithinAMinuteAndMovesWithTheNext() {
        for seconds in [0, 0.001, 12.5, 59.999] {
            XCTAssertEqual(CalendarNowLine.minute(of: minute.addingTimeInterval(seconds)), minute)
        }
        XCTAssertEqual(CalendarNowLine.minute(of: minute.addingTimeInterval(60)), minute.addingTimeInterval(60))
    }

    func testDatesBeforeTheReferenceDateRoundDownToo() {
        XCTAssertEqual(CalendarNowLine.minute(of: Date(timeIntervalSinceReferenceDate: -1)), Date(timeIntervalSinceReferenceDate: -60))
    }
}
