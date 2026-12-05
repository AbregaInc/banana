import XCTest

final class EventAlertPlanTests: XCTestCase {

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testCalendarMuteKeepsOtherCalendarsAndMergedInvitationsAudible() throws {
        let wife = GoogleCalendarIDs.calendarInfoID("wife@example.com")
        let mine = GoogleCalendarIDs.calendarInfoID("me@example.com")
        let filter = EventAlertPlan.CalendarMuteFilter(muted: ["wife@example.com"])
        XCTAssertFalse(filter.allows(calendarID: wife))
        XCTAssertFalse(EventAlertPlan.CalendarMuteFilter(muted: [wife]).allows(calendarID: wife))
        XCTAssertTrue(filter.allows(calendarID: mine))
        XCTAssertTrue(filter.allows(calendarID: wife, alsoOn: [mine]))
        XCTAssertFalse(EventAlertPlan.CalendarMuteFilter(muted: [wife, mine]).allows(calendarID: wife, alsoOn: [mine]))
        XCTAssertTrue(filter.allows(calendarID: nil))
        XCTAssertFalse(filter.allows(calendarID: nil, alsoOn: [wife]))
        XCTAssertTrue(EventAlertPlan.CalendarMuteFilter(muted: []).allows(calendarID: wife))
        var settings = SmartScheduleSettings()
        settings.mutedCalendarIDs = ["wife@example.com"]
        let copy = try JSONDecoder().decode(SmartScheduleSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(copy.mutedCalendarIDs, settings.mutedCalendarIDs)
        XCTAssertTrue(copy.excludedCalendarIDs.isEmpty, "Muting must keep events and busy time")
        XCTAssertTrue(try JSONDecoder().decode(SmartScheduleSettings.self, from: Data("{}".utf8)).mutedCalendarIDs.isEmpty)
    }

    private func event(_ id: String, inMinutes: Double) -> EventAlertPlan.Candidate {
        EventAlertPlan.Candidate(id: id, title: "Event \(id)",
                                 start: now.addingTimeInterval(inMinutes * 60))
    }

    func testFiresTheChosenLeadTimeBeforeTheStart() {
        let items = EventAlertPlan.items(from: [event("a", inMinutes: 60)], leads: [15], now: now)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].fireAt, now.addingTimeInterval(45 * 60))
    }

    func testEventsAlreadyStartedAreSkipped() {
        let items = EventAlertPlan.items(from: [event("past", inMinutes: -5)], leads: [10], now: now)
        XCTAssertTrue(items.isEmpty)
    }

    func testAnImminentEventStillFiresRatherThanBeingDropped() {
        let items = EventAlertPlan.items(from: [event("soon", inMinutes: 5)], leads: [30], now: now)
        XCTAssertEqual(items.count, 1)
        XCTAssertGreaterThan(items[0].fireAt, now)
        XCTAssertLessThan(items[0].fireAt, items[0].start)
    }

    func testEventsBeyondTheHorizonAreSkipped() {
        let items = EventAlertPlan.items(from: [event("far", inMinutes: 60 * 24 * 30)],
                                         leads: [10], now: now)
        XCTAssertTrue(items.isEmpty)
    }

    func testThePendingCountIsCapped() {
        let many = (0..<200).map { event("e\($0)", inMinutes: Double($0 + 1) * 10) }
        let items = EventAlertPlan.items(from: many, leads: [5], now: now)
        XCTAssertEqual(items.count, EventAlertPlan.maximumPending)
    }

    func testTheCapKeepsTheSoonestEvents() {
        let many = (0..<200).map { event("e\($0)", inMinutes: Double($0 + 1) * 10) }
        let items = EventAlertPlan.items(from: many, leads: [5], now: now)
        XCTAssertTrue(items.first?.id.hasPrefix("e0#") == true)
        XCTAssertEqual(items, items.sorted { $0.fireAt < $1.fireAt })
    }

    func testPreviewMatchesFirstScheduledAlertAcrossTiesAndPassedLeads() {
        let candidates = [event("past", inMinutes: -2), event("tie-first", inMinutes: 45),
                          event("tie-second", inMinutes: 45), event("soon", inMinutes: 2),
                          event("soon", inMinutes: 1), event("far", inMinutes: 12_000)]
        for leads in [[], [0], [5, 15, 5], [0, 30], [-1]] {
            for rows in [candidates, Array(candidates.reversed())] {
                let scheduled = EventAlertPlan.items(from: rows, leads: leads, now: now)
                XCTAssertEqual(EventAlertPlan.items(from: rows, leads: leads, now: now, limit: 1),
                               Array(scheduled.prefix(1)))
            }
        }
    }

    func testDuplicateEventIDsProduceOneSetOfAlerts() {
        let items = EventAlertPlan.items(from: [event("a", inMinutes: 30), event("a", inMinutes: 30)],
                                         leads: [5], now: now)
        XCTAssertEqual(items.count, 1)
    }

    func testTheDefaultGivesTwoAlertsPerEvent() {
        let items = EventAlertPlan.items(from: [event("a", inMinutes: 60)],
                                         leads: EventAlertPlan.defaultLeads, now: now)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map(\.fireAt), [now.addingTimeInterval(55 * 60),
                                            now.addingTimeInterval(60 * 60)])
        XCTAssertEqual(Set(items.map(\.id)).count, 2, "each alert needs its own identifier")
    }

    func testAPassedLeadDoesNotAddAnExtraAlertWhenAnotherStillFires() {
        let items = EventAlertPlan.items(from: [event("a", inMinutes: 3)],
                                         leads: EventAlertPlan.defaultLeads, now: now)
        XCTAssertEqual(items.count, 1, "only the at-the-start alert is still ahead of us")
        XCTAssertEqual(items[0].fireAt, now.addingTimeInterval(3 * 60))
    }

    func testAnEventWithEveryLeadPassedIsStillAnnounced() {
        let items = EventAlertPlan.items(from: [event("a", inMinutes: 2)], leads: [30, 15], now: now)
        XCTAssertEqual(items.count, 1)
        XCTAssertGreaterThan(items[0].fireAt, now)
        XCTAssertLessThan(items[0].fireAt, items[0].start)
    }

    func testTurningEveryLeadOffMeansNoAlerts() {
        XCTAssertTrue(EventAlertPlan.items(from: [event("a", inMinutes: 60)], leads: [], now: now).isEmpty)
    }

    func testTheCapCountsNotificationsAcrossLeads() {
        let many = (0..<200).map { event("e\($0)", inMinutes: Double($0 + 1) * 10) }
        let items = EventAlertPlan.items(from: many, leads: EventAlertPlan.defaultLeads, now: now)
        XCTAssertEqual(items.count, EventAlertPlan.maximumPending)
        XCTAssertEqual(items, items.sorted { $0.fireAt < $1.fireAt })
        XCTAssertTrue(items.first?.id.hasPrefix("e0#") == true)
    }

    func testEveryEventIsAnnouncedRegardlessOfWhatElseMight() {
        let items = EventAlertPlan.items(from: [event("a", inMinutes: 60), event("b", inMinutes: 90)],
                                         leads: [10], now: now)
        XCTAssertEqual(items.map(\.id).sorted(), ["a#10", "b#10"])
    }

    func testBodyNamesTheStartTime() {
        let item = EventAlertPlan.Item(id: "a", title: "Standup",
                                       start: now.addingTimeInterval(600), fireAt: now)
        let formatter = DateFormatter(); formatter.timeStyle = .short; formatter.dateStyle = .none
        XCTAssertTrue(EventAlertPlan.body(for: item, now: now, formatter: formatter).contains("10 minutes"))
    }

    func testCalendarMuteFilterMatchesSingleCallSemanticsAndFitsBatchBudget() throws {
        let rawCalendars = (0..<12).map { "calendar-\($0)@plan.example" }
        let infoCalendars = rawCalendars.map { GoogleCalendarIDs.calendarInfoID($0) }
        let muted = Set(infoCalendars.prefix(6))
        let uncached: (String?, [String], Set<String>) -> Bool = { cal, alsoOn, muted in
            let calendars = ([cal].compactMap { $0 } + alsoOn)
                .map { GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0 }
            let quiet = Set(muted.map { GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0 })
            return calendars.isEmpty || calendars.contains { !quiet.contains($0) }
        }

        let sampleInputs: [(String?, [String], Set<String>)] = [
            (nil, [], muted),
            (infoCalendars[0], [], []),
            (infoCalendars[0], [], muted),
            (infoCalendars[0], [], [rawCalendars[0]]),
            (infoCalendars[7], [], muted),
            (infoCalendars[0], [infoCalendars[8]], muted),
            (infoCalendars[0], [infoCalendars[1]], muted),
            (rawCalendars[0], [rawCalendars[1]], Set(rawCalendars.prefix(2))),
        ]
        for (cal, alsoOn, muteSet) in sampleInputs {
            let expected = uncached(cal, alsoOn, muteSet)
            XCTAssertEqual(EventAlertPlan.allows(calendarID: cal, alsoOn: alsoOn, muted: muteSet), expected)
            var cache: [String: String] = [:]
            XCTAssertEqual(
                EventAlertPlan.CalendarMuteFilter(muted: muteSet).allows(calendarID: cal, alsoOn: alsoOn, cache: &cache),
                expected
            )
        }

        let workload: [(cal: String?, alsoOn: [String])] = (0..<10_000).map { i in
            let primary = infoCalendars[i % infoCalendars.count]
            let secondary = i.isMultiple(of: 5) ? [infoCalendars[(i + 1) % infoCalendars.count]] : []
            return (i.isMultiple(of: 97) ? nil : primary, secondary)
        }

        var baselineResults: [Bool] = []
        baselineResults.reserveCapacity(workload.count)
        let baselineStart = DispatchTime.now().uptimeNanoseconds
        for row in workload {
            baselineResults.append(uncached(row.cal, row.alsoOn, muted))
        }
        let baselineMs = Double(DispatchTime.now().uptimeNanoseconds - baselineStart) / 1_000_000

        var filterResults: [Bool] = []
        filterResults.reserveCapacity(workload.count)
        let filterStart = DispatchTime.now().uptimeNanoseconds
        let filter = EventAlertPlan.CalendarMuteFilter(muted: muted)
        var decodedIDs: [String: String] = [:]
        for row in workload {
            filterResults.append(filter.allows(calendarID: row.cal, alsoOn: row.alsoOn, cache: &decodedIDs))
        }
        let filterMs = Double(DispatchTime.now().uptimeNanoseconds - filterStart) / 1_000_000

        XCTAssertEqual(filterResults, baselineResults)
        print(String(format: "EventAlertPlan 10k scan: uncached=%.2fms cached=%.2fms", baselineMs, filterMs))
        let budget = CostBudget(self)
        budget.expect(filterMs, below: 50, orEqual: true, "EventAlertPlan batch mute scan exceeded 50 ms budget")
        try budget.finish()
    }
}
