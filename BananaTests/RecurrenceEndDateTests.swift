import XCTest

final class RecurrenceEndDateTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private func date(_ iso: String) -> Date {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "America/New_York")
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)!
    }

    func testTheChosenDayIsIncluded() {
        let chosen = date("2026-09-25T07:30:00-04:00")
        let last = RecurrenceEndDate.lastIncludedInstant(lastDayIncluded: chosen, calendar: calendar)
        XCTAssertGreaterThan(last, chosen, "the 25th's own occurrence has to fall inside the end")
    }

    func testTheFollowingDayIsExcluded() {
        let chosen = date("2026-09-25T07:30:00-04:00")
        let firstExcluded = RecurrenceEndDate.firstExcludedInstant(lastDayIncluded: chosen, calendar: calendar)
        let saturdayMorning = date("2026-09-26T07:30:00-04:00")
        XCTAssertLessThan(firstExcluded, saturdayMorning, "Saturday must not be generated")
        XCTAssertEqual(firstExcluded, date("2026-09-26T00:00:00-04:00"))
    }

    func testTheTwoEndpointsAreOneSecondApart() {
        let chosen = date("2026-09-25T15:00:00-04:00")
        let last = RecurrenceEndDate.lastIncludedInstant(lastDayIncluded: chosen, calendar: calendar)
        let firstExcluded = RecurrenceEndDate.firstExcludedInstant(lastDayIncluded: chosen, calendar: calendar)
        XCTAssertEqual(firstExcluded.timeIntervalSince(last), 1)
    }

    func testTheTimeOfDayDoesNotAffectTheBoundary() {
        let early = RecurrenceEndDate.firstExcludedInstant(
            lastDayIncluded: date("2026-09-25T00:05:00-04:00"), calendar: calendar)
        let late = RecurrenceEndDate.firstExcludedInstant(
            lastDayIncluded: date("2026-09-25T23:55:00-04:00"), calendar: calendar)
        XCTAssertEqual(early, late)
    }

    func testADaylightSavingBoundaryDoesNotShiftTheEnd() {
        let chosen = date("2026-11-01T09:00:00-05:00")
        let firstExcluded = RecurrenceEndDate.firstExcludedInstant(lastDayIncluded: chosen, calendar: calendar)
        let components = calendar.dateComponents([.year, .month, .day, .hour], from: firstExcluded)
        XCTAssertEqual(components.day, 2)
        XCTAssertEqual(components.hour, 0, "must be midnight local, not shifted by the extra hour")
    }

    func testGoogleAndEventKitEndpointsDescribeTheSameBoundary() {
        let chosen = date("2026-09-25T07:30:00-04:00")
        let firstExcluded = RecurrenceEndDate.firstExcludedInstant(lastDayIncluded: chosen, calendar: calendar)
        let rule = GoogleRecurrenceRule.truncated(["RRULE:FREQ=DAILY"], before: firstExcluded)[0]
        let last = RecurrenceEndDate.lastIncludedInstant(lastDayIncluded: chosen, calendar: calendar)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        XCTAssertTrue(rule.hasSuffix("UNTIL=\(formatter.string(from: last))"))
    }
}
