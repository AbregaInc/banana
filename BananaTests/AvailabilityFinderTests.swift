import XCTest

final class AvailabilityFinderTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }()

    private func monday(_ hour: Int, _ minute: Int = 0, plusDays: Int = 0) -> Date {
        let base = calendar.date(from: DateComponents(year: 2026, month: 9, day: 28, hour: hour, minute: minute))!
        return calendar.date(byAdding: .day, value: plusDays, to: base)!
    }

    private func busy(_ from: Date, _ to: Date) -> DateInterval { DateInterval(start: from, end: to) }

    func testInvitationTimesRequireKnownDatesAndBoundedCoverage() throws {
        func window(_ start: Date, _ end: Date?, allDay: Bool = false, uncertain: Bool = false) -> InvitationWindow? {
            InvitationWindow(start: start, end: end, allDay: allDay, uncertain: uncertain, calendar: calendar)
        }
        XCTAssertNil(window(monday(10), nil))
        XCTAssertNil(window(monday(10), monday(11), uncertain: true))
        XCTAssertNil(window(monday(10), monday(9), allDay: true))
        XCTAssertNil(window(monday(0), monday(0, plusDays: 32), allDay: true))
        XCTAssertNotNil(window(monday(0), monday(0, plusDays: 31), allDay: true))
        let midnight = monday(0, plusDays: 1)
        XCTAssertEqual(window(monday(22), midnight)?.range, busy(monday(0), midnight))
        XCTAssertEqual(window(monday(22), midnight.addingTimeInterval(1))?.range, busy(monday(0), monday(0, plusDays: 2)))
        for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
            let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let invite = try XCTUnwrap(window(date, nil, allDay: true))
            XCTAssertEqual(invite.span, invite.range)
            XCTAssertEqual(invite.span.duration, TimeInterval(hours * 3600))
        }
    }

    func testBusyPeriodsIdentifyTheirDayAndUseExclusiveAllDayEnds() {
        let locale = Locale(identifier: "en_US")
        func text(_ start: Date, _ end: Date, _ allDay: Bool = false, dates: Bool = true) -> String {
            AvailabilityTimeText.period(start: start, end: end, allDay: allDay, day: dates ? .abbreviated : .asNeeded, calendar: calendar, locale: locale)
        }
        XCTAssertNotEqual(text(monday(9), monday(10)), text(monday(9, plusDays: 1), monday(10, plusDays: 1)))
        let twoDays = text(monday(0), monday(0, plusDays: 2), true)
        XCTAssertTrue(twoDays.contains("28") && twoDays.contains("29") && !twoDays.contains("30"))
        XCTAssertEqual(text(monday(0), monday(0, plusDays: 1), true, dates: false), "All day")
        let midnight = text(monday(23), monday(0, plusDays: 1), dates: false)
        XCTAssertTrue(midnight.contains("28") && midnight.contains("29"))
    }

    func testInvitationLabelsAvoidRepeatingIdenticalClocksAndShowShiftedDates() throws {
        let local = calendar
        let locale = Locale(identifier: "en_US")
        let start = monday(23)
        let end = monday(23, 30)
        let name = AvailabilityTimeText.period(start: start, end: end, allDay: false, day: .weekday, calendar: local, locale: locale)
        XCTAssertTrue(name.contains("Mon") && name.contains("28") && name.contains("11–11:30 PM"))
        XCTAssertNil(AvailabilityTimeText.sourceTime(start: start, end: end, in: local.timeZone, local: local, locale: locale))
        let equal = try XCTUnwrap(TimeZone(identifier: "America/Toronto"))
        XCTAssertEqual(AvailabilityTimeText.sourceTime(start: start, end: end, in: equal, local: local, locale: locale),
                       TripTimeZone.displayName(equal, at: start, locale: locale))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let nextDay = try XCTUnwrap(AvailabilityTimeText.sourceTime(start: start, end: end, in: london, local: local, locale: locale))
        XCTAssertTrue(nextDay.contains("29") && nextDay.contains("4–4:30 AM") && nextDay.contains("London"))
        XCTAssertFalse(nextDay.contains("/"))
        let pacific = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let west = try XCTUnwrap(AvailabilityTimeText.sourceTime(start: start, end: end, in: pacific, local: local, locale: locale))
        XCTAssertTrue(west.contains("Los Angeles") && west.contains("8–8:30 PM"))
        XCTAssertFalse(west.contains("_"))
    }

    func testRepeatedHourOnAnInvitationShowsBothOffsets() throws {
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let first = midnight.addingTimeInterval(90 * 60)
        let second = first.addingTimeInterval(60 * 60)
        let text = AvailabilityTimeText.period(start: first, end: second, allDay: false,
                                           calendar: calendar, locale: Locale(identifier: "en_US"))
        let daylight = try XCTUnwrap(calendar.timeZone.abbreviation(for: first))
        let standard = try XCTUnwrap(calendar.timeZone.abbreviation(for: second))
        XCTAssertNotEqual(daylight, standard)
        XCTAssertTrue(text.contains(daylight))
        XCTAssertTrue(text.contains(standard))
    }

    func testOnlyOfferChoicesWithDifferentOffsetsNeedIndividualZones() throws {
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let first = DateInterval(start: midnight.addingTimeInterval(90 * 60), duration: 900)
        let second = DateInterval(start: first.start.addingTimeInterval(3600), duration: 900)
        let crossing = DateInterval(start: first.start, end: second.end)
        let zone = calendar.timeZone
        XCTAssertFalse(AvailabilityTimeText.needsZonePerSlot([], in: zone))
        XCTAssertFalse(AvailabilityTimeText.needsZonePerSlot([first], in: zone))
        XCTAssertTrue(AvailabilityTimeText.needsZonePerSlot([first, second], in: zone))
        XCTAssertTrue(AvailabilityTimeText.needsZonePerSlot([crossing], in: zone))
        let titles = [first, second].map {
            AvailabilityTimeText.period(start: $0.start, end: nil, allDay: false, includeZone: true, calendar: calendar)
        }
        XCTAssertNotEqual(titles[0], titles[1])
    }

    func testOffersOnlyExactChosenSlotsAndRefusesAStaleSelection() throws {
        let request = AvailabilityRequest(dayStartMinutes: 9 * 60, dayEndMinutes: 11 * 60, dayCount: 1, buffer: 900)
        let read = try XCTUnwrap(AvailabilityFinder.readRange(for: request, now: monday(8), calendar: calendar))
        XCTAssertEqual(read, busy(monday(8, 45), monday(11, 15)))
        let taken = busy(monday(9, 45), monday(10))
        let choices = AvailabilityFinder.choices(busy: [taken], request: request, now: monday(8), calendar: calendar)
        XCTAssertEqual(choices, [busy(monday(9), monday(9, 30)), busy(monday(10, 15), monday(10, 45)),
                                 busy(monday(10, 30), monday(11))])
        let selected: Set = [choices[2], choices[0]]
        let text = try XCTUnwrap(AvailabilityFinder.offer(selected, among: choices, calendar: calendar,
                                                         locale: Locale(identifier: "en_US")))
        XCTAssertEqual(text.split(separator: "\n").count, 2)
        XCTAssertTrue(text.contains(calendar.timeZone.identifier))
        XCTAssertFalse(text.contains("10:15"))
        XCTAssertNil(AvailabilityFinder.offer([], among: choices, calendar: calendar))
        XCTAssertNil(AvailabilityFinder.offer(selected, among: Array(choices.dropFirst()), calendar: calendar))
    }

    func testRefreshKeepsPreviewUntilAChosenTimeOrItsZoneChanges() throws {
        let request = AvailabilityRequest(dayStartMinutes: 540, dayEndMinutes: 660, dayCount: 1)
        let coverage = try XCTUnwrap(AvailabilityFinder.readRange(for: request, now: monday(8), calendar: calendar))
        let choices = try XCTUnwrap(AvailabilityFinder.checkedChoices(busy: [], coverage: coverage,
                                                                     request: request, now: monday(8), calendar: calendar))
        var selection = AvailabilitySelection()
        selection.toggle(choices[0])
        selection.toggle(choices[2])
        XCTAssertNil(selection.verified(among: choices, calendar: calendar))
        selection.review(among: choices, calendar: calendar)
        let text = try XCTUnwrap(selection.preview)
        XCTAssertTrue(selection.reconcile(with: Array(choices.dropLast()), calendar: calendar))
        XCTAssertEqual(selection.verified(among: choices, calendar: calendar), text)
        var elsewhere = calendar
        elsewhere.timeZone = TimeZone(identifier: "Europe/London")!
        XCTAssertNil(selection.verified(among: choices, calendar: elsewhere))
        let remaining = Array(choices.dropFirst())
        XCTAssertNil(selection.verified(among: remaining, calendar: calendar))
        XCTAssertFalse(selection.reconcile(with: remaining, calendar: calendar))
        XCTAssertNil(selection.preview)
        XCTAssertEqual(selection.slots, [choices[2]])
        XCTAssertNil(selection.verified(among: remaining, calendar: calendar))
        XCTAssertNil(AvailabilityFinder.checkedChoices(busy: [], coverage: coverage, request: request,
                                                        now: monday(11), calendar: calendar))
    }

    func testIntervalsAreClippedMergedAndComparedWithExclusiveEnds() {
        let day = busy(monday(0), monday(0, plusDays: 1))
        let periods = AvailabilityFinder.busyPeriods([
            busy(monday(9), monday(10)), busy(monday(9, 45), monday(11)),
            busy(monday(23, plusDays: -1), monday(1)), busy(monday(23), monday(2, plusDays: 1))
        ], in: day)
        XCTAssertEqual(periods, [busy(day.start, monday(1)), busy(monday(9), monday(11)), busy(monday(23), day.end)])
        XCTAssertEqual(AvailabilityFinder.splitBusyPeriods(periods, around: day).conflicts, periods)
        let adjacent = AvailabilityFinder.splitBusyPeriods(periods, around: busy(monday(1), monday(9)))
        XCTAssertTrue(adjacent.conflicts.isEmpty)
        XCTAssertEqual(adjacent.nearby, periods)
        let overlap = AvailabilityFinder.splitBusyPeriods(periods, around: busy(monday(1), monday(9, 1)))
        XCTAssertEqual(overlap.conflicts, [periods[1]])
        XCTAssertEqual(overlap.nearby, [periods[0], periods[2]])
    }

    func testEachOfferedDateUsesItsOwnDaylightSavingOffset() throws {
        let times = [10, 11].map { month in
            DateInterval(start: calendar.date(from: DateComponents(year: 2026, month: month, day: 15, hour: 9))!,
                         duration: 1800)
        }
        let offered = try XCTUnwrap(AvailabilityFinder.offer(Set(times), among: times, calendar: calendar))
        for slot in times {
            XCTAssertTrue(offered.contains(try XCTUnwrap(calendar.timeZone.abbreviation(for: slot.start))))
        }
    }

    func testGapsBetweenMeetingsWithinWorkingHours() {
        var request = AvailabilityRequest()
        request.dayCount = 1
        let slots = AvailabilityFinder.freeSlots(
            busy: [busy(monday(10), monday(11)), busy(monday(13), monday(14, 30))],
            request: request, now: monday(7), calendar: calendar)
        XCTAssertEqual(slots, [
            busy(monday(9), monday(10)),
            busy(monday(11), monday(13)),
            busy(monday(14, 30), monday(18)),
        ])
    }

    func testNeverOffersThePastAndRoundsUpToTheGrid() {
        var request = AvailabilityRequest()
        request.dayCount = 1
        let slots = AvailabilityFinder.freeSlots(busy: [], request: request,
                                                 now: monday(15, 7), calendar: calendar)
        XCTAssertEqual(slots, [busy(monday(15, 15), monday(18))])
    }

    func testTodayIsSkippedOnceItsWorkingHoursAreOver() {
        var request = AvailabilityRequest()
        request.dayCount = 1
        let slots = AvailabilityFinder.freeSlots(busy: [], request: request,
                                                 now: monday(19), calendar: calendar)
        XCTAssertEqual(slots, [busy(monday(9, plusDays: 1), monday(18, plusDays: 1))])
    }

    func testGapsShorterThanTheMeetingAreNotOffered() {
        var request = AvailabilityRequest()
        request.dayCount = 1
        request.duration = 60 * 60
        let slots = AvailabilityFinder.freeSlots(
            busy: [busy(monday(9), monday(10)), busy(monday(10, 45), monday(17, 30))],
            request: request, now: monday(7), calendar: calendar)
        XCTAssertEqual(slots, [], "45 and 30 minute gaps cannot hold an hour")
    }

    func testOverlappingAndOutOfOrderBusyIntervals() {
        var request = AvailabilityRequest()
        request.dayCount = 1
        let slots = AvailabilityFinder.freeSlots(
            busy: [busy(monday(12), monday(15)), busy(monday(8), monday(9, 30)), busy(monday(11), monday(13))],
            request: request, now: monday(7), calendar: calendar)
        XCTAssertEqual(slots, [busy(monday(9, 30), monday(11)), busy(monday(15), monday(18))])
    }

    func testBufferKeepsRoomAroundMeetings() {
        var request = AvailabilityRequest()
        request.dayCount = 1
        request.buffer = 15 * 60
        let slots = AvailabilityFinder.freeSlots(
            busy: [busy(monday(12), monday(13))], request: request, now: monday(7), calendar: calendar)
        XCTAssertEqual(slots, [busy(monday(9), monday(11, 45)), busy(monday(13, 15), monday(18))])
    }

    func testWeekendsAreSkippedUnlessIncluded() {
        var request = AvailabilityRequest()
        request.dayCount = 6
        let friday = monday(7, plusDays: 4)
        let weekdays = AvailabilityFinder.days(for: request, now: friday, calendar: calendar)
        XCTAssertEqual(weekdays.map { calendar.component(.weekday, from: $0) }, [6, 2, 3, 4, 5, 6])
        request.includeWeekends = true
        let all = AvailabilityFinder.days(for: request, now: friday, calendar: calendar)
        XCTAssertEqual(all.map { calendar.component(.weekday, from: $0) }, [6, 7, 1, 2, 3, 4])
    }

    func testTextGroupsSlotsByDayAndNamesTheZone() {
        let slots = [busy(monday(9), monday(10)), busy(monday(14), monday(15, 30)),
                     busy(monday(9, plusDays: 1), monday(12, plusDays: 1))]
        let text = AvailabilityFinder.text(for: slots, request: AvailabilityRequest(),
                                           timeZone: calendar.timeZone, locale: Locale(identifier: "en_US"))
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("30 minutes"))
        XCTAssertTrue(lines[0].contains("EDT"))
        XCTAssertEqual(lines[1], "• Mon, Sep 28: 9–10 AM, 2–3:30 PM")
        XCTAssertEqual(lines[2], "• Tue, Sep 29: 9 AM–12 PM")
    }

    func testAvailabilityOnBothSidesOfAClockChangeKeepsTheRightZones() throws {
        let friday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: 9)))
        let monday = try XCTUnwrap(calendar.date(byAdding: .day, value: 3, to: friday))
        let slots = [DateInterval(start: friday, duration: 1800), DateInterval(start: monday, duration: 1800)]
        let locale = Locale(identifier: "en_US")
        let text = AvailabilityFinder.text(for: slots, request: AvailabilityRequest(), timeZone: calendar.timeZone, locale: locale)
        let lines = text.components(separatedBy: "\n")
        XCTAssertTrue(lines[0].contains(calendar.timeZone.identifier))
        XCTAssertTrue(lines[1].contains("EDT"))
        XCTAssertTrue(lines[2].contains("EST"))
        let offer = try XCTUnwrap(AvailabilityFinder.offer(Set(slots), among: slots, calendar: calendar, locale: locale))
        XCTAssertTrue(offer.contains("EDT") && offer.contains("EST"))
    }

    func testTextSaysSoWhenNothingIsFree() {
        let text = AvailabilityFinder.text(for: [], request: AvailabilityRequest(), timeZone: calendar.timeZone)
        XCTAssertTrue(text.contains("don't have any open time"))
    }

    func testPreferencesOptionsAndDefaultsHoldInvariants() {
        XCTAssertEqual(AvailabilityPreferences.durationOptions, [15, 30, 45, 60, 90])
        XCTAssertTrue(AvailabilityPreferences.durationOptions.contains(AvailabilityPreferences.defaultDurationMinutes))
        XCTAssertEqual(AvailabilityPreferences.dayCountOptions, [3, 5, 10])
        XCTAssertTrue(AvailabilityPreferences.dayCountOptions.contains(AvailabilityPreferences.defaultDayCount))
        XCTAssertTrue(AvailabilityPreferences.dayStartMinutesOptions.contains(AvailabilityPreferences.defaultDayStartMinutes))
        XCTAssertTrue(AvailabilityPreferences.dayEndMinutesOptions.contains(AvailabilityPreferences.defaultDayEndMinutes))
        XCTAssertTrue(AvailabilityPreferences.bufferOptions.contains(AvailabilityPreferences.defaultBufferMinutes))
        XCTAssertEqual(AvailabilityPreferences.dayStartMinutesOptions.first, 6 * 60)
        XCTAssertEqual(AvailabilityPreferences.dayStartMinutesOptions.last, 12 * 60)
        XCTAssertEqual(AvailabilityPreferences.dayEndMinutesOptions.first, 13 * 60)
        XCTAssertEqual(AvailabilityPreferences.dayEndMinutesOptions.last, 22 * 60)

        let keys = [
            AvailabilityPreferences.Key.durationMinutes,
            AvailabilityPreferences.Key.dayCount,
            AvailabilityPreferences.Key.dayStartMinutes,
            AvailabilityPreferences.Key.dayEndMinutes,
            AvailabilityPreferences.Key.includeWeekends,
            AvailabilityPreferences.Key.bufferMinutes,
        ]
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertTrue(keys.allSatisfy { !$0.contains(".") })
    }

    func testOneOffAvailabilityStartsWithPlanPreferencesAndDoesNotWriteChangesBack() {
        typealias Keys = AvailabilityPreferences.Key
        let stored: [String: Any] = [Keys.dayCount: 3, Keys.durationMinutes: 45, Keys.dayStartMinutes: 480,
                                     Keys.dayEndMinutes: 1020, Keys.includeWeekends: true, Keys.bufferMinutes: 10]
        let initial = AvailabilityPreferences.snapshot { stored[$0] }
        XCTAssertEqual(initial, AvailabilityRequest(duration: 2700, dayStartMinutes: 480, dayEndMinutes: 1020,
                                                    dayCount: 3, includeWeekends: true, buffer: 600))
        var oneOff = AvailabilityRelaxation.clearBuffer.applying(to: initial)
        oneOff.dayCount = 10
        XCTAssertEqual(oneOff.buffer, 0)
        XCTAssertEqual(AvailabilityPreferences.snapshot { stored[$0] }, initial)
    }

    func testBadSavedAvailabilityChoicesFallBackIndependently() {
        typealias Keys = AvailabilityPreferences.Key
        XCTAssertEqual(AvailabilityPreferences.snapshot { _ in nil }, AvailabilityRequest())
        let stored: [String: Any] = [Keys.dayCount: Int.max, Keys.durationMinutes: 60, Keys.dayStartMinutes: -1,
                                     Keys.dayEndMinutes: 0, Keys.includeWeekends: "unknown", Keys.bufferMinutes: -10]
        XCTAssertEqual(AvailabilityPreferences.snapshot { stored[$0] }, AvailabilityRequest(duration: 3600))
    }

    func testPreferencesRequestClampsEndAfterStart() {
        let request = AvailabilityPreferences.request(
            durationMinutes: 90,
            dayCount: 10,
            dayStartMinutes: 12 * 60,
            dayEndMinutes: 11 * 60,
            includeWeekends: true,
            bufferMinutes: 15
        )
        XCTAssertEqual(request.duration, 90 * 60)
        XCTAssertEqual(request.dayCount, 10)
        XCTAssertEqual(request.dayStartMinutes, 12 * 60)
        XCTAssertEqual(request.dayEndMinutes, 12 * 60 + AvailabilityPreferences.minimumWindowMinutes)
        XCTAssertTrue(request.includeWeekends)
        XCTAssertEqual(request.buffer, 15 * 60)
    }

    func testNextRelaxationProgressesThroughAllBranches() {
        var request = AvailabilityPreferences.request(
            durationMinutes: 30,
            dayCount: 5,
            dayStartMinutes: 9 * 60,
            dayEndMinutes: 18 * 60,
            includeWeekends: false,
            bufferMinutes: 15
        )

        let first = AvailabilityFinder.nextRelaxation(for: request)
        XCTAssertEqual(first, .extendDays(10))
        XCTAssertEqual(first?.title, "Check next 10 days")
        request = first!.applying(to: request)
        XCTAssertEqual(request.dayCount, 10)

        let second = AvailabilityFinder.nextRelaxation(for: request)
        XCTAssertEqual(second, .includeWeekends)
        XCTAssertEqual(second?.title, "Include weekends")
        request = second!.applying(to: request)
        XCTAssertTrue(request.includeWeekends)

        let third = AvailabilityFinder.nextRelaxation(for: request)
        XCTAssertEqual(third, .clearBuffer)
        XCTAssertEqual(third?.title, "Remove meeting gap")
        request = third!.applying(to: request)
        XCTAssertEqual(request.buffer, 0)

        XCTAssertNil(AvailabilityFinder.nextRelaxation(for: request))
    }
}
