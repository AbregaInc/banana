import Combine
import Observation
import XCTest

@MainActor
final class ShellCalendarScopeTests: XCTestCase {
    private final class Flag: @unchecked Sendable {
        var raised = false
    }

    private let changes = PassthroughSubject<[GoogleCalendar], Never>()

    private func calendar(_ id: String, of account: String, hidden: Bool = false, deleted: Bool = false) -> GoogleCalendar {
        GoogleCalendar(accountEmail: account, id: id, summary: id, summaryOverride: nil, backgroundColor: nil,
                       accessRole: "owner", primary: nil, hidden: hidden, deleted: deleted)
    }

    private var home: GoogleCalendar { calendar("home", of: "noor@plan.example") }
    private var team: GoogleCalendar { calendar("team", of: "Work@Plan.Example") }

    func testCreatingTheScopeWhileAViewReadsLeavesThatViewIndependentOfIt() {
        let flag = Flag()
        var scope: ShellCalendarScope?

        withObservationTracking {
            scope = ShellCalendarScope(calendars: [home], changes: changes)
        } onChange: {
            flag.raised = true
        }
        changes.send([home, team])

        XCTAssertFalse(flag.raised)
        XCTAssertEqual(scope?.accounts.map(\.id), ["noor@plan.example", "work@plan.example"])
    }

    func testTheFirstAccountsAreThereFromTheStart() {
        let scope = ShellCalendarScope(calendars: [home, team], changes: changes)

        XCTAssertEqual(scope.accounts, [
            .init(id: "noor@plan.example", calendarIDs: [GoogleCalendarIDs.calendarInfoID("home")]),
            .init(id: "work@plan.example", calendarIDs: [GoogleCalendarIDs.calendarInfoID("team")])])
    }

    func testAnUnchangedListLeavesReadersAlone() {
        let scope = ShellCalendarScope(calendars: [home, team], changes: changes)
        scope.select("work@plan.example")
        let flag = Flag()

        withObservationTracking {
            _ = (scope.accounts, scope.selected, scope.calendarIDs)
        } onChange: {
            flag.raised = true
        }
        changes.send([team, home])
        XCTAssertFalse(flag.raised)

        changes.send([home, team, calendar("gym", of: "noor@plan.example")])
        XCTAssertTrue(flag.raised)
    }

    func testHiddenDeletedAndUnownedCalendarsAreLeftOutAndAGoneAccountIsDeselected() {
        let scope = ShellCalendarScope(calendars: [
            home, team, calendar("old", of: "noor@plan.example", deleted: true),
            calendar("muted", of: "noor@plan.example", hidden: true), calendar("loose", of: "")], changes: changes)
        scope.select("work@plan.example")

        XCTAssertEqual(scope.accounts.map(\.id), ["noor@plan.example", "work@plan.example"])
        XCTAssertEqual(scope.accounts.first?.calendarIDs, [GoogleCalendarIDs.calendarInfoID("home")])
        XCTAssertEqual(scope.calendarIDs, [GoogleCalendarIDs.calendarInfoID("team")])

        changes.send([home])

        XCTAssertNil(scope.selected)
        XCTAssertNil(scope.calendarIDs)
    }
}
