import XCTest

final class GoogleRequestRoutingTests: XCTestCase {
    private typealias R = GoogleRequestRouting

    private func url(_ string: String) -> URL { URL(string: string)! }

    func testTheCalendarIsReadFromAPerCalendarEndpoint() {
        XCTAssertEqual(
            R.calendarID(fromRequestURL: url(
                "https://www.googleapis.com/calendar/v3/calendars/bo@zeta.example/events")),
            "bo@zeta.example")
    }

    func testAPercentEncodedCalendarIdIsDecoded() {
        XCTAssertEqual(
            R.calendarID(fromRequestURL: url(
                "https://www.googleapis.com/calendar/v3/calendars/abc%40group.calendar.google.com/events/xyz")),
            "abc@group.calendar.google.com")
    }

    func testAnEventPathStillResolvesToItsCalendar() {
        XCTAssertEqual(
            R.calendarID(fromRequestURL: url(
                "https://www.googleapis.com/calendar/v3/calendars/bbaker%40gmail.example/events/evt123?sendUpdates=all")),
            "bbaker@gmail.example")
    }

    func testTheCalendarListEndpointHasNoCalendar() {
        XCTAssertNil(R.calendarID(fromRequestURL: url(
            "https://www.googleapis.com/calendar/v3/users/me/calendarList")))
        XCTAssertNil(R.calendarID(fromRequestURL: url(
            "https://www.googleapis.com/calendar/v3/users/me/calendarList?pageToken=abc")))
    }

    func testAnUnrelatedURLYieldsNothing() {
        XCTAssertNil(R.calendarID(fromRequestURL: url("https://oauth2.googleapis.com/token")))
        XCTAssertNil(R.calendarID(fromRequestURL: url("https://www.googleapis.com/calendar/v3/calendars")))
    }
}
