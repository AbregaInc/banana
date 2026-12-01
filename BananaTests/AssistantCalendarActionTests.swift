import XCTest
import Foundation

final class AssistantCalendarActionTests: XCTestCase {
    private var nyCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        cal.firstWeekday = 1
        return cal
    }

    private func nyDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 9, _ minute: Int = 0) -> Date {
        nyCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    func testRecurrenceParsePresetsIntervalsUntilAndValidation() throws {
        let cal = nyCalendar
        let now = nyDate(2026, 12, 1, 8, 0)
        let start = nyDate(2026, 12, 2, 7, 0) // Wednesday

        XCTAssertNil(try AssistantCalendarRecurrence.parse([:], start: start, isAllDay: false, now: now, calendar: cal))
        XCTAssertNil(try AssistantCalendarRecurrence.parse(["recurrence": "none"], start: start, isAllDay: false, now: now, calendar: cal))

        let daily = try AssistantCalendarRecurrence.parse(["recurrence": "daily", "recurrenceInterval": 2], start: start, isAllDay: false, now: now, calendar: cal)
        XCTAssertEqual(daily?.rrule, "RRULE:FREQ=DAILY;INTERVAL=2")
        XCTAssertEqual(daily?.summary, "Every 2 days")

        let weekdays = try AssistantCalendarRecurrence.parse(["recurrence": "weekdays"], start: start, isAllDay: false, now: now, calendar: cal)
        XCTAssertEqual(weekdays?.rrule, "RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR")
        XCTAssertEqual(weekdays?.summary, "Every weekday")

        let weekly = try AssistantCalendarRecurrence.parse([
            "recurrence": "weekly",
            "recurrenceWeekdays": ["Wednesday", "MO"],
            "recurrenceInterval": 2,
            "recurrenceCount": 6,
        ], start: start, isAllDay: false, now: now, calendar: cal)
        XCTAssertEqual(weekly?.rrule, "RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE;COUNT=6")
        XCTAssertEqual(weekly?.summary, "Every 2 weeks on Mon, Wed · 6 times")

        let monthlyAllDay = try AssistantCalendarRecurrence.parse([
            "recurrence": "monthly",
            "recurrenceUntil": "2026-12-31",
        ], start: start, isAllDay: true, now: now, calendar: cal)
        XCTAssertEqual(monthlyAllDay?.rrule, "RRULE:FREQ=MONTHLY;UNTIL=20261231")

        let yearlyTimed = try AssistantCalendarRecurrence.parse([
            "recurrence": "yearly",
            "recurrenceUntil": "2026-12-31",
        ], start: start, isAllDay: false, now: now, calendar: cal)
        XCTAssertEqual(yearlyTimed?.rrule, "RRULE:FREQ=YEARLY;UNTIL=20270101T045959Z")

        XCTAssertThrowsError(try AssistantCalendarRecurrence.parse(["recurrence": "hourly"], start: start, isAllDay: false, now: now, calendar: cal))
        XCTAssertThrowsError(try AssistantCalendarRecurrence.parse(["recurrence": "weekdays", "recurrenceInterval": 2], start: start, isAllDay: false, now: now, calendar: cal))
        XCTAssertThrowsError(try AssistantCalendarRecurrence.parse(["recurrence": "weekly", "recurrenceCount": 3, "recurrenceUntil": "2026-12-31"], start: start, isAllDay: false, now: now, calendar: cal))
        XCTAssertThrowsError(try AssistantCalendarRecurrence.parse(["recurrence": "weekly", "recurrenceUntil": "2026-11-30"], start: start, isAllDay: false, now: now, calendar: cal))
        XCTAssertThrowsError(try AssistantCalendarRecurrence.parse(["recurrence": "none", "recurrenceCount": 3], start: start, isAllDay: false, now: now, calendar: cal))
    }

    func testEventKeyAttendeesFormattingAndResolution() throws {
        let cal = nyCalendar
        let now = nyDate(2026, 12, 1, 8, 0)

        let k1 = AssistantCalendarQuery.eventKey(for: "work:evt-1")
        let k1Repeat = AssistantCalendarQuery.eventKey(for: "work:evt-1")
        let k2 = AssistantCalendarQuery.eventKey(for: "work:evt-2")
        XCTAssertEqual(k1, k1Repeat)
        XCTAssertNotEqual(k1, k2)
        XCTAssertTrue(k1.hasPrefix("ev_"))
        XCTAssertEqual(k1.count, 19)

        let ptWed = AssistantCalendarQuery.EventRecord(
            id: "personal:pt-wed",
            title: "PT with Kyle",
            start: nyDate(2026, 12, 2, 10, 0),
            end: nyDate(2026, 12, 2, 11, 0),
            calendarTitle: "Personal",
            attendees: [
                .init(name: "Kyle Patel", email: "kyle@plan.example", status: "accepted", isOrganizer: true),
                .init(name: "Noor Haddad", email: "noor@plan.example", status: "accepted", isCurrentUser: true),
            ]
        )
        let ptFri = AssistantCalendarQuery.EventRecord(
            id: "personal:pt-fri",
            title: "PT with Kyle",
            start: nyDate(2026, 12, 4, 10, 0),
            end: nyDate(2026, 12, 4, 11, 0),
            calendarTitle: "Personal"
        )
        let designSync = AssistantCalendarQuery.EventRecord(
            id: "work:design-sync",
            title: "Design Review",
            start: nyDate(2026, 12, 3, 15, 0),
            end: nyDate(2026, 12, 3, 16, 0),
            calendarTitle: "Work Calendar",
            attendees: [
                .init(name: "Sam Rivera", email: "sam@plan.example", status: "needsAction"),
            ]
        )

        XCTAssertTrue(AssistantCalendarQuery.matchesQuery(designSync, query: "sam@plan.example"))
        XCTAssertTrue(AssistantCalendarQuery.matchesQuery(ptWed, query: "Patel"))

        let req = try AssistantCalendarQuery.Request.parse(["startDate": "2026-12-02", "endDate": "2026-12-05"], now: now, calendar: cal)
        let json = try AssistantCalendarQuery.buildJSON(
            events: [ptWed, ptFri, designSync],
            request: req,
            source: .localHorizon,
            isComplete: true,
            calendar: cal
        )
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let items = try XCTUnwrap(payload["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 3)
        XCTAssertNil(items[0]["id"])
        XCTAssertEqual(items[0]["eventKey"] as? String, AssistantCalendarQuery.eventKey(for: "personal:pt-wed"))
        let attendees = try XCTUnwrap(items[0]["attendees"] as? [[String: Any]])
        XCTAssertEqual(attendees.count, 2)
        XCTAssertEqual(attendees[0]["email"] as? String, "kyle@plan.example")

        let cals = [(id: "c1", title: "Work Calendar"), (id: "c2", title: "Personal")]
        XCTAssertEqual(AssistantCalendarQuery.resolveCalendar(named: "work calendar", in: cals)?.id, "c1")
        XCTAssertEqual(AssistantCalendarQuery.resolveCalendar(named: "Work", in: cals)?.id, "c1")
        XCTAssertNil(AssistantCalendarQuery.resolveCalendar(named: "Family", in: cals))

        XCTAssertEqual(
            AssistantCalendarQuery.resolveEventTarget(
                eventKey: AssistantCalendarQuery.eventKey(for: "personal:pt-wed"),
                eventTitle: nil,
                eventDay: nil,
                in: [ptWed, ptFri, designSync],
                now: now,
                calendar: cal
            ),
            .unique(ptWed)
        )
        XCTAssertEqual(
            AssistantCalendarQuery.resolveEventTarget(
                eventKey: nil,
                eventTitle: "PT with Kyle",
                eventDay: "2026-12-04",
                in: [ptWed, ptFri],
                now: now,
                calendar: cal
            ),
            .unique(ptFri)
        )
        XCTAssertEqual(
            AssistantCalendarQuery.resolveEventTarget(
                eventKey: nil,
                eventTitle: "PT with Kyle",
                eventDay: nil,
                in: [ptWed, ptFri],
                now: now,
                calendar: cal
            ),
            .ambiguous([ptWed, ptFri])
        )
        XCTAssertEqual(
            AssistantCalendarQuery.resolveEventTarget(
                eventKey: nil,
                eventTitle: "Nonexistent",
                eventDay: nil,
                in: [ptWed, ptFri],
                now: now,
                calendar: cal
            ),
            .notFound
        )
    }
}
