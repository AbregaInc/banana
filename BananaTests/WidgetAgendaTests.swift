import XCTest
import Security

final class WidgetAgendaTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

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
