import XCTest
import Security

final class WidgetAgendaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAgendaTimingIncludesStartButExcludesEnd() {
        let end = now.addingTimeInterval(90)
        let atStart = AgendaEventTiming(start: now, end: end, now: now)
        XCTAssertTrue(atStart.ongoing)
        XCTAssertEqual(atStart.heading(), "Now")
        XCTAssertFalse(AgendaEventTiming(start: now, end: end, now: end).ongoing)
    }

    func testAgendaTimingUsesCalendarDaysAndDoesNotRepeatTheHeading() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 23, minute: 30)))
        let start = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: reference))
        let next = AgendaEventTiming(start: start, end: start.addingTimeInterval(3600), now: reference)
        XCTAssertEqual(next.heading(calendar: calendar), "Tomorrow")
        XCTAssertNil(next.dayLabel(relativeTo: start, calendar: calendar))
        let midnight = start.addingTimeInterval(2100)
        let live = AgendaEventTiming(start: start, end: next.end, now: midnight)
        XCTAssertEqual(live.displayDay, midnight)
        XCTAssertEqual(live.heading(calendar: calendar), "Now")
        let later = AgendaEventTiming(start: midnight, end: next.end, now: reference)
        XCTAssertNotNil(later.dayLabel(relativeTo: start, calendar: calendar))
        XCTAssertNotEqual(later.heading(calendar: calendar), "Tomorrow")
    }

    func testAgendaTimingShowsOnlyFutureDeparturesBeforeTheMeeting() {
        let start = now.addingTimeInterval(900)
        let timing = AgendaEventTiming(start: start, end: start.addingTimeInterval(300), now: now)
        let leave = start.addingTimeInterval(-60)
        XCTAssertEqual(timing.upcomingDeparture(leave), leave)
        XCTAssertNil(timing.upcomingDeparture(nil))
        XCTAssertNil(timing.upcomingDeparture(now))
        XCTAssertNil(timing.upcomingDeparture(start))
        XCTAssertNil(timing.upcomingDeparture(timing.end))
    }

    private func event(_ id: String, _ startMin: Double, _ endMin: Double, leave: Double? = nil,
                       free: Bool = false) -> WidgetAgenda.Event {
        .init(id: id, title: id, start: now.addingTimeInterval(startMin * 60),
              end: now.addingTimeInterval(endMin * 60), colorHex: nil, location: nil, isVirtual: false,
              joinURL: nil, leaveBy: leave.map { now.addingTimeInterval($0 * 60) }, travelMinutes: nil,
              isTentative: false, showsAsFree: free)
    }

    func testCalendarSnapshotsKeepDistinctGroupsAndEmptyStates() {
        let key = kSecAttrAccessGroup as String
        let watchGroup = WatchCalendarSnapshotStore.accessGroup(team: "team")[key] as? String
        let widgetGroup = WidgetAgenda.accessGroup(team: "team")[key] as? String
        XCTAssertNotNil(watchGroup)
        XCTAssertNotNil(widgetGroup)
        XCTAssertNotEqual(watchGroup, widgetGroup)
        XCTAssertTrue(WatchCalendarSnapshotStore.accessGroup(team: nil).isEmpty)
        XCTAssertEqual(WatchCalendarSnapshotStore.sorted(nil), [])
        let early = WatchCalendarItem(id: "first", title: "First", start: now, end: now.addingTimeInterval(60), location: nil)
        let late = WatchCalendarItem(id: "last", title: "Last", start: early.end, end: now.addingTimeInterval(120), location: nil)
        XCTAssertEqual(WatchCalendarSnapshotStore.sorted([late, early]), [early, late])
        let agenda = WidgetAgenda(generatedAt: now, events: [])
        XCTAssertTrue(agenda.hasChanges(from: nil))
        XCTAssertFalse(agenda.hasChanges(from: .init(generatedAt: now.addingTimeInterval(-10), events: [])))
        XCTAssertTrue(agenda.hasChanges(from: .init(generatedAt: now, events: [event("old", 0, 10)])))
    }

    func testCalendarSnapshotOnlyInsertsAfterMissingUpdate() {
        let item = CalendarSnapshotKeychain(service: "calendar", account: "snapshot")
        var inserts = 0
        func insert(_ attributes: CFDictionary) -> OSStatus {
            inserts += 1
            return errSecSuccess
        }
        XCTAssertTrue(item.save([1], update: { _, _ in errSecSuccess }, insert: insert))
        XCTAssertFalse(item.save([2], update: { _, _ in errSecInteractionNotAllowed }, insert: insert))
        XCTAssertEqual(inserts, 0)
        XCTAssertTrue(item.save([3], update: { _, _ in errSecItemNotFound }, insert: insert))
        XCTAssertEqual(inserts, 1)
    }

    func testFocusIsTheMeetingInProgressThenTheNextOne() {
        let agenda = WidgetAgenda(generatedAt: now, events: [event("later", 60, 90), event("now", -10, 20)])
        XCTAssertEqual(agenda.focus(at: now)?.id, "now")
        XCTAssertEqual(agenda.focus(at: now.addingTimeInterval(30 * 60))?.id, "later")
        XCTAssertNil(agenda.focus(at: now.addingTimeInterval(120 * 60)))
    }

    func testAFreeEventIsNeverTheFocus() {
        let agenda = WidgetAgenda(generatedAt: now, events: [event("dinner", 10, 60, free: true), event("call", 30, 40)])
        XCTAssertEqual(agenda.focus(at: now)?.id, "call")
    }

    func testTheTimelineChangesAtEveryStartEndAndLeaveBy() {
        let agenda = WidgetAgenda(generatedAt: now, events: [event("a", 30, 60, leave: 10), event("b", 60, 90)])
        XCTAssertEqual(agenda.changePoints(after: now).map { $0.timeIntervalSince(now) / 60 }, [10, 30, 60, 90])
    }

    func testEventsInAWindowOverlapIt() {
        let agenda = WidgetAgenda(generatedAt: now, events: [event("before", -120, -60), event("spans", -30, 30), event("after", 300, 330)])
        XCTAssertEqual(agenda.events(from: now, to: now.addingTimeInterval(3600)).map(\.id), ["spans"])
    }
}
