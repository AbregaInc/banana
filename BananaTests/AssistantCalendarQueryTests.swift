import XCTest

final class AssistantCalendarQueryTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    func testNamedPeriodResolution() throws {
        let now = try date(2026, 11, 28, 9, 30)

        let thisWeek = try AssistantCalendarQuery.Request.parse(["period": "thisWeek"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(thisWeek.window.startKey, "2026-11-22")
        XCTAssertEqual(thisWeek.window.endKey, "2026-11-28")

        let nextWeek = try AssistantCalendarQuery.Request.parse(["period": "nextWeek"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(nextWeek.window.startKey, "2026-11-29")
        XCTAssertEqual(nextWeek.window.endKey, "2026-12-05")

        let lastWeek = try AssistantCalendarQuery.Request.parse(["period": "lastWeek"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(lastWeek.window.startKey, "2026-11-15")
        XCTAssertEqual(lastWeek.window.endKey, "2026-11-21")

        let next7 = try AssistantCalendarQuery.Request.parse(["period": "next7days"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(next7.window.startKey, "2026-11-28")
        XCTAssertEqual(next7.window.endKey, "2026-12-04")

        let next14 = try AssistantCalendarQuery.Request.parse(["period": "next14days"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(next14.window.startKey, "2026-11-28")
        XCTAssertEqual(next14.window.endKey, "2026-12-11")

        let next30 = try AssistantCalendarQuery.Request.parse(["period": "next30days"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(next30.window.startKey, "2026-11-28")
        XCTAssertEqual(next30.window.endKey, "2026-12-27")

        let thisMonth = try AssistantCalendarQuery.Request.parse(["period": "thisMonth"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(thisMonth.window.startKey, "2026-11-01")
        XCTAssertEqual(thisMonth.window.endKey, "2026-11-30")

        let nextMonth = try AssistantCalendarQuery.Request.parse(["period": "nextMonth"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(nextMonth.window.startKey, "2026-12-01")
        XCTAssertEqual(nextMonth.window.endKey, "2026-12-31")

        let lastMonth = try AssistantCalendarQuery.Request.parse(["period": "lastMonth"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(lastMonth.window.startKey, "2026-10-01")
        XCTAssertEqual(lastMonth.window.endKey, "2026-10-31")

        let pastYear = try AssistantCalendarQuery.Request.parse(["period": "pastYear", "query": "Noor"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(pastYear.window.startKey, "2025-11-28")
        XCTAssertEqual(pastYear.window.endKey, "2026-11-28")
        XCTAssertEqual(calendar.dateComponents([.day], from: pastYear.window.start, to: pastYear.window.endExclusive).day, 366)

        let leapPastYear = try AssistantCalendarQuery.Request.parse(["period": "pastYear"], now: try date(2028, 3, 1, 8), horizonDays: 90, calendar: calendar)
        XCTAssertEqual(leapPastYear.window.startKey, "2027-03-02")
        XCTAssertEqual(leapPastYear.window.endKey, "2028-03-01")

        let upcoming = try AssistantCalendarQuery.Request.parse(["period": "upcoming"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(upcoming.window.startKey, "2026-11-28")
        XCTAssertEqual(upcoming.window.endKey, "2027-02-25")

        let defaultWithQuery = try AssistantCalendarQuery.Request.parse(["query": "PT"], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(defaultWithQuery.window, upcoming.window)

        let defaultWithoutQuery = try AssistantCalendarQuery.Request.parse([:], now: now, horizonDays: 90, calendar: calendar)
        XCTAssertEqual(defaultWithoutQuery.window, next7.window)
    }

    func testExplicitDateWordsOverridePeriodAndRejectInvalidRanges() throws {
        let now = try date(2026, 11, 28, 9, 30)

        let relative = try AssistantCalendarQuery.Request.parse(
            ["period": "nextMonth", "startDate": "tomorrow", "endDate": "thursday"],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(relative.window.startKey, "2026-11-29")
        XCTAssertEqual(relative.window.endKey, "2026-12-03")

        let singleExplicit = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-15"],
            now: now,
            calendar: calendar
        )
        XCTAssertEqual(singleExplicit.window.startKey, "2026-12-15")
        XCTAssertEqual(singleExplicit.window.endKey, "2026-12-15")

        XCTAssertThrowsError(try AssistantCalendarQuery.Request.parse(["startDate": "2026-12-10", "endDate": "2026-12-03"], now: now, calendar: calendar))
        XCTAssertThrowsError(try AssistantCalendarQuery.Request.parse(["startDate": "2026-02-30"], now: now, calendar: calendar))
        XCTAssertThrowsError(try AssistantCalendarQuery.Request.parse(["period": "nextDecade"], now: now, calendar: calendar))
        XCTAssertThrowsError(try AssistantCalendarQuery.Request.parse(["startDate": "2026-01-01", "endDate": "2027-01-02"], now: now, calendar: calendar))
        XCTAssertThrowsError(try AssistantCalendarQuery.Request.parse(["limit": 51], now: now, calendar: calendar))
        XCTAssertThrowsError(try AssistantCalendarQuery.Request.parse(["limit": 0], now: now, calendar: calendar))
    }

    func testQueryMatchingAndFormattingOmitInternalIDs() throws {
        let now = try date(2026, 11, 28, 9, 30)
        let req = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-01", "endDate": "2026-12-20", "query": "PT with Sam"],
            now: now,
            calendar: calendar
        )

        let events: [AssistantCalendarQuery.EventRecord] = [
            .init(id: "ev-1", title: "PT - Sam", start: try date(2026, 12, 3, 15, 45), end: try date(2026, 12, 3, 16, 45), calendarTitle: "Health", location: "West Clinic"),
            .init(id: "ev-1", title: "PT - Sam", start: try date(2026, 12, 3, 15, 45), end: try date(2026, 12, 3, 16, 45), calendarTitle: "Health"),
            .init(id: nil, title: "Sam PT", start: try date(2026, 12, 8, 11, 10), end: try date(2026, 12, 8, 12, 0), calendarTitle: "Personal"),
            .init(id: nil, title: "Sam PT", start: try date(2026, 12, 8, 11, 10), end: try date(2026, 12, 8, 12, 0), calendarTitle: "Personal"),
            .init(id: "ev-details", title: "Physical Therapy", start: try date(2026, 12, 17, 11, 10), end: try date(2026, 12, 17, 12, 0), calendarTitle: "Sam Care", details: "PT follow-up", skipped: true),
            .init(id: "ev-other", title: "Team Lunch", start: try date(2026, 12, 8, 13, 0), end: try date(2026, 12, 8, 14, 0), calendarTitle: "Work"),
        ]

        let rawJSON = try AssistantCalendarQuery.buildJSON(
            events: events,
            request: req,
            source: .localHorizon,
            isComplete: false,
            coverageNote: "Some Google calendars couldn’t be refreshed; results may be incomplete.",
            calendar: calendar
        )
        let parsed = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(rawJSON.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["totalCount"] as? Int, 3)
        XCTAssertEqual(parsed["returnedCount"] as? Int, 3)
        XCTAssertEqual(parsed["hasMore"] as? Bool, false)
        XCTAssertNil(parsed["hint"])
        XCTAssertNil(parsed["nextCursor"])

        let window = try XCTUnwrap(parsed["window"] as? [String: Any])
        XCTAssertEqual(window["isComplete"] as? Bool, false)
        XCTAssertEqual(window["source"] as? String, "local-horizon")
        XCTAssertEqual(window["timeZone"] as? String, "America/New_York")
        XCTAssertNotNil(window["coverageNote"])

        let items = try XCTUnwrap(parsed["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0]["title"] as? String, "PT - Sam")
        XCTAssertEqual(items[0]["date"] as? String, "2026-12-03")
        XCTAssertEqual(items[0]["weekday"] as? String, "Thu")
        XCTAssertEqual(items[0]["start"] as? String, "15:45")
        XCTAssertEqual(items[0]["end"] as? String, "16:45")
        XCTAssertEqual(items[0]["time"] as? String, "3:45 PM–4:45 PM")
        XCTAssertNil(items[0]["endDate"])
        XCTAssertEqual(items[0]["location"] as? String, "West Clinic")
        XCTAssertNil(items[0]["id"], "Internal event IDs must never be exposed")
        XCTAssertEqual(items[2]["skipped"] as? Bool, true)
    }

    func testAllDayOvernightSortOrderAndZeroMatchHint() throws {
        let now = try date(2026, 11, 28, 9, 30)
        let reqAll = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-03", "endDate": "2026-12-06"],
            now: now,
            calendar: calendar
        )

        let events: [AssistantCalendarQuery.EventRecord] = [
            .init(id: "overnight", title: "Red-eye", start: try date(2026, 12, 3, 22, 0), end: try date(2026, 12, 4, 6, 30)),
            .init(id: "timed", title: "Morning Sync", start: try date(2026, 12, 3, 0, 0), end: try date(2026, 12, 3, 1, 0)),
            .init(id: "multi-allday", title: "Conference", start: try date(2026, 12, 3, 0, 0), end: try date(2026, 12, 6, 0, 0), isAllDay: true),
            .init(id: "single-allday", title: "Holiday", start: try date(2026, 12, 4, 0, 0), end: try date(2026, 12, 5, 0, 0), isAllDay: true),
        ]

        let page = AssistantCalendarQuery.buildPage(events: events, request: reqAll, source: .googleLive, isComplete: true, calendar: calendar)
        XCTAssertEqual(page.items.map(\.title), ["Conference", "Morning Sync", "Red-eye", "Holiday"])
        XCTAssertNil(page.items[0].start)
        XCTAssertNil(page.items[0].end)
        XCTAssertNil(page.items[0].time)
        XCTAssertEqual(page.items[0].endDate, "2026-12-05")
        XCTAssertEqual(page.items[1].time, "12:00 AM–1:00 AM")
        XCTAssertEqual(page.items[2].endDate, "2026-12-04")
        XCTAssertNil(page.items[3].endDate)
        XCTAssertNil(page.hint)

        let reqMiss = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-03", "endDate": "2026-12-06", "query": "Dentist"],
            now: now,
            calendar: calendar
        )
        let missed = AssistantCalendarQuery.buildPage(events: events, request: reqMiss, source: .googleLive, isComplete: true, calendar: calendar)
        XCTAssertEqual(missed.totalCount, 0)
        XCTAssertNotNil(missed.hint)
    }

    func testPaginationCursorsAndNotesPagination() throws {
        let now = try date(2026, 12, 1, 8, 0)
        let events = try (0..<45).map { idx in
            AssistantCalendarQuery.EventRecord(
                id: "e-\(idx)",
                title: "Event \(idx)",
                start: try date(2026, 12, 1 + (idx / 2), 9 + (idx % 2), 0),
                end: try date(2026, 12, 1 + (idx / 2), 10 + (idx % 2), 0)
            )
        }

        let p1Req = try AssistantCalendarQuery.Request.parse(["period": "thisMonth", "limit": 20], now: now, calendar: calendar)
        let p1 = AssistantCalendarQuery.buildPage(events: events, request: p1Req, source: .localHorizon, isComplete: true, calendar: calendar)
        XCTAssertEqual(p1.totalCount, 45)
        XCTAssertEqual(p1.returnedCount, 20)
        XCTAssertTrue(p1.hasMore)
        XCTAssertEqual(p1.nextCursor, "20")
        XCTAssertEqual(p1.items.first?.title, "Event 0")
        XCTAssertEqual(p1.items.last?.title, "Event 19")
        XCTAssertTrue(p1.pagination?.contains("1–20 of 45") == true)

        let p2Req = try AssistantCalendarQuery.Request.parse(["period": "thisMonth", "limit": 20, "cursor": "20"], now: now, calendar: calendar)
        let p2 = AssistantCalendarQuery.buildPage(events: events, request: p2Req, source: .localHorizon, isComplete: true, calendar: calendar)
        XCTAssertEqual(p2.returnedCount, 20)
        XCTAssertTrue(p2.hasMore)
        XCTAssertEqual(p2.nextCursor, "40")

        let p3Req = try AssistantCalendarQuery.Request.parse(["period": "thisMonth", "limit": 20, "cursor": "40"], now: now, calendar: calendar)
        let p3 = AssistantCalendarQuery.buildPage(events: events, request: p3Req, source: .localHorizon, isComplete: true, calendar: calendar)
        XCTAssertEqual(p3.returnedCount, 5)
        XCTAssertFalse(p3.hasMore)
        XCTAssertNil(p3.nextCursor)
        XCTAssertNil(p3.pagination)

        let pastReq = try AssistantCalendarQuery.Request.parse(["period": "thisMonth", "limit": 20, "cursor": "100"], now: now, calendar: calendar)
        let past = AssistantCalendarQuery.buildPage(events: events, request: pastReq, source: .localHorizon, isComplete: true, calendar: calendar)
        XCTAssertEqual(past.returnedCount, 0)
        XCTAssertEqual(past.totalCount, 45)
        XCTAssertFalse(past.hasMore)
        XCTAssertNil(past.nextCursor)

        XCTAssertThrowsError(try AssistantCalendarQuery.parseCursor("-1"))
        XCTAssertThrowsError(try AssistantCalendarQuery.parseCursor("abc"))
        XCTAssertThrowsError(try AssistantCalendarQuery.parseCursor(20))
        XCTAssertEqual(try AssistantCalendarQuery.parseCursor(nil), 0)
        XCTAssertEqual(try AssistantCalendarQuery.parseCursor(" "), 0)

        let notesPage1 = AssistantCalendarQuery.notesPagination(totalCount: 12, offset: 0, returnedCount: 5)
        XCTAssertTrue(notesPage1.hasMore)
        XCTAssertEqual(notesPage1.nextCursor, "5")
        XCTAssertTrue(notesPage1.pagination?.contains("1–5 of 12") == true)

        let notesLast = AssistantCalendarQuery.notesPagination(totalCount: 12, offset: 10, returnedCount: 2)
        XCTAssertFalse(notesLast.hasMore)
        XCTAssertNil(notesLast.nextCursor)
        XCTAssertNil(notesLast.pagination)
    }

    func testOverlapsCalendarFilterAndEnrichedMetadata() throws {
        let now = try date(2026, 12, 3, 8, 0)
        let events: [AssistantCalendarQuery.EventRecord] = [
            .init(
                id: "ev-standup",
                title: "Morning Standup",
                start: try date(2026, 12, 3, 9, 0),
                end: try date(2026, 12, 3, 9, 45),
                calendarTitle: "Work",
                isRecurring: true,
                myResponse: "accepted",
                joinURL: "https://meet.example.com/standup",
                alsoOnCalendars: ["Engineering"]
            ),
            .init(
                id: "ev-dentist",
                title: "Dentist",
                start: try date(2026, 12, 3, 9, 30),
                end: try date(2026, 12, 3, 10, 15),
                calendarTitle: "Family",
                myResponse: "tentative",
                othersAllDeclined: true
            ),
            .init(
                id: "ev-hold",
                title: "Flight Hold",
                start: try date(2026, 12, 3, 9, 0),
                end: try date(2026, 12, 3, 11, 0),
                calendarTitle: "Work",
                showsAsFree: true
            ),
            .init(
                id: "ev-allday",
                title: "Offsite Day",
                start: try date(2026, 12, 3, 0, 0),
                end: try date(2026, 12, 4, 0, 0),
                isAllDay: true,
                calendarTitle: "Work"
            ),
            .init(
                id: "ev-skipped",
                title: "Skipped Checkin",
                start: try date(2026, 12, 3, 9, 15),
                end: try date(2026, 12, 3, 10, 0),
                calendarTitle: "Work",
                skipped: true
            ),
        ]

        let allReq = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-03", "endDate": "2026-12-03"],
            now: now,
            calendar: calendar
        )
        let pageAll = AssistantCalendarQuery.buildPage(events: events, request: allReq, source: .googleLive, isComplete: true, calendar: calendar)
        XCTAssertEqual(pageAll.overlaps.count, 1)
        XCTAssertEqual(pageAll.overlaps[0].firstTitle, "Morning Standup")
        XCTAssertEqual(pageAll.overlaps[0].secondTitle, "Dentist")
        XCTAssertEqual(pageAll.overlaps[0].date, "2026-12-03")
        XCTAssertEqual(pageAll.overlaps[0].start, "09:30")
        XCTAssertEqual(pageAll.overlaps[0].end, "09:45")
        XCTAssertEqual(pageAll.overlaps[0].durationMinutes, 15)
        XCTAssertFalse(pageAll.hasMoreOverlaps)

        let rawJSON = try AssistantCalendarQuery.buildJSON(events: events, request: allReq, source: .googleLive, isComplete: true, calendar: calendar)
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(rawJSON.utf8)) as? [String: Any])
        let items = try XCTUnwrap(decoded["items"] as? [[String: Any]])
        let standup = try XCTUnwrap(items.first { ($0["title"] as? String) == "Morning Standup" })
        XCTAssertEqual(standup["isRecurring"] as? Bool, true)
        XCTAssertEqual(standup["myResponse"] as? String, "accepted")
        XCTAssertEqual(standup["joinURL"] as? String, "https://meet.example.com/standup")
        XCTAssertEqual(standup["alsoOnCalendars"] as? [String], ["Engineering"])
        let dentist = try XCTUnwrap(items.first { ($0["title"] as? String) == "Dentist" })
        XCTAssertEqual(dentist["othersAllDeclined"] as? Bool, true)
        XCTAssertEqual(dentist["myResponse"] as? String, "tentative")

        let engReq = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-03", "endDate": "2026-12-03", "calendar": "Engineering"],
            now: now,
            calendar: calendar
        )
        let engPage = AssistantCalendarQuery.buildPage(events: events, request: engReq, source: .googleLive, isComplete: true, calendar: calendar)
        XCTAssertEqual(engPage.totalCount, 1)
        XCTAssertEqual(engPage.items.first?.title, "Morning Standup")
        XCTAssertEqual(engPage.calendar, "Engineering")
        XCTAssertEqual(engPage.overlaps.count, 1)
        XCTAssertEqual(engPage.overlaps.first?.firstTitle, "Morning Standup")
        XCTAssertEqual(engPage.overlaps.first?.secondTitle, "Dentist")
        XCTAssertEqual(engPage.overlaps.first?.start, "09:30")
        XCTAssertEqual(engPage.overlaps.first?.end, "09:45")

        let queryReq = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-03", "endDate": "2026-12-03", "query": "Morning Standup"],
            now: now,
            calendar: calendar
        )
        let queryPage = AssistantCalendarQuery.buildPage(events: events, request: queryReq, source: .googleLive, isComplete: true, calendar: calendar)
        XCTAssertEqual(queryPage.totalCount, 1)
        XCTAssertEqual(queryPage.items.map(\.title), ["Morning Standup"])
        XCTAssertEqual(queryPage.overlaps.count, 1)
        XCTAssertEqual(queryPage.overlaps.first?.firstTitle, "Morning Standup")
        XCTAssertEqual(queryPage.overlaps.first?.secondTitle, "Dentist")

        let missReq = try AssistantCalendarQuery.Request.parse(
            ["startDate": "2026-12-03", "endDate": "2026-12-03", "query": "Nonexistent"],
            now: now,
            calendar: calendar
        )
        let missPage = AssistantCalendarQuery.buildPage(events: events, request: missReq, source: .googleLive, isComplete: true, calendar: calendar)
        XCTAssertEqual(missPage.totalCount, 0)
        XCTAssertTrue(missPage.overlaps.isEmpty)
    }
}
