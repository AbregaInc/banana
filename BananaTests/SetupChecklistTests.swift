import XCTest

final class SetupChecklistTests: XCTestCase {
    private func list(_ states: [SetupItem: SetupState], isHub: Bool = true) -> SetupChecklist {
        SetupChecklist(items: SetupItem.list(isHub: isHub)) { states[$0] ?? .todo }
    }

    func testEveryItemIsListedInOneOrderWhateverItsState() {
        let all = list([.calendar: .done, .notifications: .refused, .health: .asked])
        XCTAssertEqual(all.rows.map(\.item), [.calendar, .reminders, .alarms, .notifications, .location, .health, .music])
        XCTAssertEqual(all.state(of: .calendar), .done)
        XCTAssertEqual(all.state(of: .notifications), .refused)
        XCTAssertEqual(all.total, 7)
    }

    func testHealthAndAlarmsAreThePhonesAlone() {
        XCTAssertEqual(SetupItem.list(isHub: false), [.calendar, .reminders, .notifications, .location, .music])
    }

    func testHealthIsLeftOutWithWorkoutsOff() {
        XCTAssertFalse(SetupItem.list(isHub: true, modules: .planOnly).contains(.health))
        XCTAssertTrue(SetupItem.list(isHub: true, modules: .only(["workouts"])).contains(.health))
        XCTAssertEqual(SetupItem.list(isHub: true, modules: .everything), SetupItem.allCases)
    }

    func testOnlyWhatIsReallyOnCountsAsSetUp() {
        let some = list([.calendar: .done, .reminders: .done, .notifications: .refused, .health: .asked])
        XCTAssertEqual(some.done, 2)
        XCTAssertEqual(some.summary, "2 of 7 set up")
    }

    func testTheLineIsThereWithNoCalendarAtAll() {
        let fresh = list([:])
        XCTAssertTrue(fresh.showsLine(hidden: false))
        XCTAssertTrue(fresh.hasTodoBesidesCalendar)
    }

    func testHidingTheLineLeavesTheWayBackInTheMenu() {
        let fresh = list([.calendar: .done])
        XCTAssertFalse(fresh.showsLine(hidden: true))
        XCTAssertTrue(fresh.showsMenuItem, "hidden meant gone for good")
    }

    func testNothingLeftToAskForMeansNoLineAndNoMenuItem() {
        let settled = SetupChecklist(items: SetupItem.list(isHub: true)) { item in
            switch item {
            case .notifications: .refused
            case .health: .asked
            default: .done
            }
        }
        XCTAssertFalse(settled.hasTodo)
        XCTAssertFalse(settled.showsLine(hidden: false))
        XCTAssertFalse(settled.showsMenuItem)
        XCTAssertEqual(settled.summary, "5 of 7 set up")
    }

    func testTheCalendarCardOnlyPointsAtTheRestWhenThereIsARest() {
        XCTAssertFalse(list([.reminders: .done, .alarms: .done, .notifications: .done, .location: .done,
                             .health: .done, .music: .done]).hasTodoBesidesCalendar)
        XCTAssertTrue(list([.reminders: .done]).hasTodoBesidesCalendar)
    }

    func testHealthIsNotConnectedJustBecauseItsSheetWasShown() {
        XCTAssertEqual(HealthAccess.state(asked: true, hasData: false, canSave: false), .asked)
    }

    func testHealthIsConnectedOnceSomethingProvesIt() {
        XCTAssertEqual(HealthAccess.state(asked: true, hasData: true, canSave: false), .done)
        XCTAssertEqual(HealthAccess.state(asked: true, hasData: false, canSave: true), .done)
    }

    func testHealthNeverAskedIsStillToDo() {
        XCTAssertEqual(HealthAccess.state(asked: false, hasData: false, canSave: false), .todo)
    }

    func testARemindersNoIsARefusalEvenWhenTheSystemStillSaysUndetermined() {
        XCTAssertEqual(RemindersAccess.state(recorded: .notDetermined, askedAndNotAllowed: true), .refused)
        XCTAssertEqual(RemindersAccess.state(recorded: .notDetermined, askedAndNotAllowed: false), .todo)
    }

    func testWhatTheSystemRecordsForRemindersStillWins() {
        XCTAssertEqual(RemindersAccess.state(recorded: .refused, askedAndNotAllowed: false), .refused)
        XCTAssertEqual(RemindersAccess.state(recorded: .allowed, askedAndNotAllowed: true), .done)
    }
}
