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

    func testMusicIsLeftOutWithPodcastsOffOrUnavailable() {
        XCTAssertFalse(SetupItem.list(isHub: true, modules: .planOnly).contains(.music))
        XCTAssertFalse(SetupItem.list(isHub: true, modules: .only(["workouts"])).contains(.music))
        XCTAssertTrue(SetupItem.list(isHub: true, modules: .only(["podcasts"])).contains(.music))
        XCTAssertFalse(SetupItem.list(isHub: false, modules: .planOnly).contains(.music))
        XCTAssertTrue(SetupItem.list(isHub: false, modules: .only(["podcasts"])).contains(.music))
        XCTAssertFalse(SetupItem.list(isHub: true, modules: .everything, available: [.workouts]).contains(.music))
        XCTAssertFalse(SetupItem.list(isHub: true, modules: .everything, available: [.podcasts]).contains(.health))
        XCTAssertEqual(
            SetupItem.list(isHub: true, modules: .everything, available: []),
            [.calendar, .reminders, .alarms, .notifications, .location]
        )
    }

    func testPermissionSnapshotEvaluatesEveryItemAndTransition() {
        var snapshot = PermissionSnapshot()
        for item in SetupItem.allCases {
            XCTAssertEqual(snapshot.state(of: item), .todo)
        }

        snapshot.calendarConnected = true
        snapshot.remindersRecorded = .refused
        snapshot.alarms = .refused
        snapshot.notifications = .refused
        snapshot.location = .refused
        snapshot.health = .asked
        snapshot.music = .refused

        XCTAssertEqual(snapshot.state(of: .calendar), .done)
        XCTAssertEqual(snapshot.state(of: .reminders), .refused)
        XCTAssertEqual(snapshot.state(of: .alarms), .refused)
        XCTAssertEqual(snapshot.state(of: .notifications), .refused)
        XCTAssertEqual(snapshot.state(of: .location), .refused)
        XCTAssertEqual(snapshot.state(of: .health), .asked)
        XCTAssertEqual(snapshot.state(of: .music), .refused)

        snapshot.remindersRecorded = .notDetermined
        snapshot.remindersAskedAndNotAllowed = true
        XCTAssertEqual(snapshot.state(of: .reminders), .refused)

        snapshot.remindersRecorded = .allowed
        snapshot.alarms = .authorized
        snapshot.notifications = .authorized
        snapshot.location = .allowed
        snapshot.health = .done
        snapshot.music = .authorized

        for item in SetupItem.allCases {
            XCTAssertEqual(snapshot.state(of: item), .done)
            XCTAssertTrue(snapshot.state(of: item).isGranted)
        }
    }

    func testLocationUnknownCountsAsTodo() {
        var snapshot = PermissionSnapshot()
        snapshot.location = .unknown
        XCTAssertEqual(snapshot.state(of: .location), .todo)
    }

    func testMissingCountExcludesDisabledModulesAndNonHubItems() {
        var snapshot = PermissionSnapshot()
        snapshot.calendarConnected = true
        snapshot.notifications = .authorized
        snapshot.location = .allowed

        XCTAssertEqual(snapshot.checklist(isHub: true, modules: .everything).missing, 4)
        XCTAssertEqual(snapshot.checklist(isHub: true, modules: .only(["podcasts"])).missing, 3)
        XCTAssertEqual(snapshot.checklist(isHub: true, modules: .only(["workouts"])).missing, 3)
        XCTAssertEqual(snapshot.checklist(isHub: true, modules: .planOnly).missing, 2)
        XCTAssertEqual(snapshot.checklist(isHub: false, modules: .everything).missing, 2)
        XCTAssertEqual(snapshot.checklist(isHub: false, modules: .planOnly).missing, 1)

        snapshot.remindersRecorded = .allowed
        XCTAssertEqual(snapshot.checklist(isHub: false, modules: .planOnly).missing, 0)
    }

    func testSettingsActionMatchesRecoveryRules() {
        XCTAssertEqual(SetupState.done.settingsAction(askedWithoutAnswer: false), .allowed)
        XCTAssertEqual(SetupState.done.settingsAction(askedWithoutAnswer: true), .allowed)
        XCTAssertEqual(SetupState.asked.settingsAction(askedWithoutAnswer: false), .openHealth)
        XCTAssertEqual(SetupState.asked.settingsAction(askedWithoutAnswer: true), .openHealth)
        XCTAssertEqual(SetupState.refused.settingsAction(askedWithoutAnswer: false), .openSettings)
        XCTAssertEqual(SetupState.refused.settingsAction(askedWithoutAnswer: true), .openSettings)
        XCTAssertEqual(SetupState.todo.settingsAction(askedWithoutAnswer: false), .connect)
        XCTAssertEqual(SetupState.todo.settingsAction(askedWithoutAnswer: true), .openSettings)
    }

    func testSectionFooterMatchesPlatform() {
        XCTAssertEqual(PermissionCopy.sectionFooter(isMac: false), "iOS asks only the first time.")
        XCTAssertEqual(PermissionCopy.sectionFooter(isMac: true), "macOS asks only the first time.")
    }
}
