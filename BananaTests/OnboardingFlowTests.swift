import XCTest

final class OnboardingFlowTests: XCTestCase {
    private typealias Situation = OnboardingFlow.Situation
    private let nothing = Situation()
    private let connected = Situation(accounts: 1, copiesSettled: false, ownsWritableCalendar: true)

    func testThereIsOnePath() {
        XCTAssertEqual(OnboardingStep.allCases, [.welcome, .connect, .modules, .wake, .windDown, .calendars, .copies, .done])
        XCTAssertEqual(OnboardingFlow.next(after: .welcome, in: nothing), .connect, "signing in comes before any question")
        XCTAssertEqual(OnboardingFlow.next(after: .connect, in: nothing), .modules)
        XCTAssertEqual(OnboardingFlow.next(after: .modules, in: nothing), .wake)
        XCTAssertEqual(OnboardingFlow.next(after: .wake, in: nothing), .windDown)
    }

    func testAnAccountAnotherDeviceUsesBelongsToSomeoneReturning() {
        XCTAssertFalse(ReturningPerson.isKnown(devicesOnAccount: nil))
        XCTAssertFalse(ReturningPerson.isKnown(devicesOnAccount: 1), "only the device signing in")
        XCTAssertTrue(ReturningPerson.isKnown(devicesOnAccount: 2))
    }

    func testABuildWithNoModuleToChooseSkipsTheModulesPage() {
        var calendarOnly = nothing
        calendarOnly.offersModules = false
        XCTAssertEqual(OnboardingFlow.next(after: .connect, in: calendarOnly), .wake)
        XCTAssertEqual(OnboardingFlow.previous(before: .wake, in: calendarOnly), .connect)
        XCTAssertEqual(OnboardingFlow.resume(.modules, in: calendarOnly), .wake)
        XCTAssertEqual(OnboardingFlow.previous(before: .wake, in: nothing), .modules)
        XCTAssertEqual(OnboardingFlow.resume(.modules, in: nothing), .modules)
    }

    func testWithoutACalendarTheAppOpensWithNoReceipt() {
        XCTAssertNil(OnboardingFlow.next(after: .windDown, in: nothing))
    }

    func testAConnectedCalendarIsSetUpShownBusyThenCopies() {
        XCTAssertEqual(OnboardingFlow.next(after: .windDown, in: connected), .calendars)
        XCTAssertEqual(OnboardingFlow.next(after: .calendars, in: connected), .copies)
        XCTAssertEqual(OnboardingFlow.next(after: .copies, in: connected), .done)
        XCTAssertNil(OnboardingFlow.next(after: .done, in: connected))
    }

    func testCopiesAreAskedOnlyWithACalendarOfYourOwnAndNoAnswerYet() {
        var settled = connected
        settled.copiesSettled = true
        XCTAssertEqual(OnboardingFlow.next(after: .calendars, in: settled), .done)
        var shared = connected
        shared.ownsWritableCalendar = false
        XCTAssertEqual(OnboardingFlow.next(after: .calendars, in: shared), .done)
        XCTAssertFalse(OnboardingFlow.asksAboutCopies(nothing))
        XCTAssertTrue(OnboardingFlow.asksAboutCopies(connected))
    }

    func testBusyBlocksAreSettledByAnAnswerHereOrAChoiceFromElsewhere() {
        XCTAssertFalse(WriteBackStart.settled(questionAnswered: false, hasPreference: false, sharedChoice: nil))
        XCTAssertTrue(WriteBackStart.settled(questionAnswered: true, hasPreference: false, sharedChoice: nil))
        XCTAssertTrue(WriteBackStart.settled(questionAnswered: false, hasPreference: true, sharedChoice: nil))
        XCTAssertTrue(WriteBackStart.settled(questionAnswered: false, hasPreference: false, sharedChoice: false))
    }

    func testBackRetracesTheSameSteps() {
        XCTAssertNil(OnboardingFlow.previous(before: .welcome))
        XCTAssertEqual(OnboardingFlow.previous(before: .connect), .welcome)
        XCTAssertEqual(OnboardingFlow.previous(before: .modules), .connect)
        XCTAssertEqual(OnboardingFlow.previous(before: .wake), .modules)
        XCTAssertEqual(OnboardingFlow.previous(before: .windDown), .wake)
        XCTAssertEqual(OnboardingFlow.previous(before: .calendars), .windDown)
        XCTAssertEqual(OnboardingFlow.previous(before: .copies), .calendars)
        XCTAssertNil(OnboardingFlow.previous(before: .done), "what the receipt lists has been applied")
    }

    func testAResumedFirstRunOpensWhereItWasUnlessThatPageNoLongerApplies() {
        XCTAssertEqual(OnboardingFlow.resume(nil, in: nothing), .welcome)
        XCTAssertEqual(OnboardingFlow.resume(.windDown, in: nothing), .windDown)
        XCTAssertEqual(OnboardingFlow.resume(.copies, in: connected), .copies)
        XCTAssertEqual(OnboardingFlow.resume(.calendars, in: nothing), .connect)
        XCTAssertEqual(OnboardingFlow.resume(.copies, in: nothing), .connect)
        XCTAssertEqual(OnboardingFlow.resume(.done, in: nothing), .connect)
        var settled = connected
        settled.copiesSettled = true
        XCTAssertEqual(OnboardingFlow.resume(.copies, in: settled), .done)
    }

    func testOnceTheFirstRunIsDoneTheAppIsOpenWhateverIsConnected() {
        XCTAssertFalse(OnboardingFlow.showsFirstRun(completed: true))
        XCTAssertTrue(OnboardingFlow.showsFirstRun(completed: false))
    }

    private func calendar(_ id: String, _ title: String, role: String, owner: String? = nil) -> GoogleCalendar {
        GoogleCalendar(accountEmail: "noor@plan.example", id: id, summary: title, summaryOverride: nil,
                       backgroundColor: nil, accessRole: role, primary: id == "noor@plan.example" ? true : nil,
                       hidden: nil, deleted: nil, dataOwner: owner)
    }

    private var three: [GoogleCalendar] {
        [calendar("family@group.calendar.google.com", "Family", role: "writer", owner: "sam@plan.example"),
         calendar("noor@plan.example", "Work", role: "owner"),
         calendar("personal@group.calendar.google.com", "Personal", role: "owner", owner: "noor@plan.example")]
    }

    func testSharedCalendarsShowButDoNotMakeYouBusy() {
        let rows = CalendarChoices.rows(three, settings: SmartScheduleSettings())
        XCTAssertEqual(rows.map(\.title), ["Personal", "Work", "Family"], "yours first, then shared")
        XCTAssertTrue(rows.allSatisfy(\.shown))
        XCTAssertEqual(rows.filter(\.busy).map(\.title), ["Personal", "Work"])
    }

    func testShowAndBusyWriteTheSettingsSettingsUses() {
        var settings = SmartScheduleSettings()
        var rows = CalendarChoices.rows(three, settings: settings)
        let family = rows.first { $0.title == "Family" }!
        CalendarChoices.setBusy(true, for: family, in: &settings)
        XCTAssertEqual(settings.calendarBlockingOverrides[family.id], true)
        let work = rows.first { $0.title == "Work" }!
        CalendarChoices.setShown(false, for: work, in: &settings)
        XCTAssertTrue(settings.excludedCalendarIDs.contains(GoogleCalendarIDs.calendarInfoID(work.id)))
        rows = CalendarChoices.rows(three, settings: settings)
        XCTAssertFalse(rows.first { $0.title == "Work" }!.busy, "a hidden calendar blocks nothing")
        XCTAssertTrue(rows.first { $0.title == "Family" }!.busy)
        CalendarChoices.setBusy(true, for: rows.first { $0.title == "Work" }!, in: &settings)
        XCTAssertFalse(settings.excludedCalendarIDs.contains(GoogleCalendarIDs.calendarInfoID(work.id)))
    }

    func testTheReceiptSaysWhatWasChosen() {
        let rows = CalendarChoices.rows(three, settings: SmartScheduleSettings())
        let off = OnboardingReceipt(choices: rows, copies: .off)
        XCTAssertEqual(OnboardingReceipt.line(off.shown), "Personal, Work, Family")
        XCTAssertEqual(OnboardingReceipt.line(off.busy), "Personal, Work")
        XCTAssertEqual(off.copiesLine, "Off")
        XCTAssertEqual(OnboardingReceipt(choices: rows, copies: .on(count: 12, to: ["Work"])).copiesLine, "12 on Work")
        XCTAssertEqual(OnboardingReceipt(choices: rows, copies: .on(count: nil, to: [])).copiesLine, "On")
        XCTAssertEqual(OnboardingReceipt.line([]), "None")
    }

    func testTheTimeStripStaysInsideTheQuestion() {
        XCTAssertEqual(TimeTicks.around(6 * 60 + 30, in: DayAnchors.wakeRange), [360, 375, 390, 405, 420])
        XCTAssertEqual(TimeTicks.around(3 * 60, in: DayAnchors.wakeRange), [180, 195, 210, 225, 240])
        XCTAssertEqual(TimeTicks.around(23 * 60 + 59, in: DayAnchors.windDownRange), [1365, 1380, 1395, 1410, 1425])
        XCTAssertTrue(TimeTicks.around(21 * 60, in: DayAnchors.windDownRange).contains(21 * 60))
    }

    func testBothGrantedAndEligibleTurnsEmailOn() {
        XCTAssertEqual(EmailSetup.outcome(inBuild: true, gmailGranted: true, eligible: true), .on)
    }

    func testBothGrantedButNotEligibleLeavesEmailOffQuietly() {
        XCTAssertEqual(EmailSetup.outcome(inBuild: true, gmailGranted: true, eligible: false), .off(.notEligible))
    }

    func testGmailUntickedIsACalendarSuccessWithEmailOff() {
        XCTAssertEqual(EmailSetup.outcome(inBuild: true, gmailGranted: false, eligible: true), .off(.notGranted))
    }

    func testEligibilityNotLoadedSkipsRatherThanBlocks() {
        XCTAssertEqual(EmailSetup.outcome(inBuild: true, gmailGranted: true, eligible: nil), .off(.eligibilityUnknown))
    }

    func testAStableBuildNeverMentionsEmail() {
        XCTAssertEqual(EmailSetup.outcome(inBuild: false, gmailGranted: true, eligible: true), .off(.notInBuild))
        XCTAssertNil(OnboardingReceipt(choices: [], copies: .off, accounts: ["noor@plan.example"], email: nil).emailLine,
                     "no Email line in a build without Email")
    }

    func testAFailedConsentStaysOnThePageAndACancelSaysNothing() {
        XCTAssertEqual(ConnectAttempt.failed("Google couldn\u{2019}t be reached.").problem, "Google couldn\u{2019}t be reached.")
        XCTAssertNil(ConnectAttempt.cancelled.problem)
        XCTAssertNil(ConnectAttempt.connected.problem)
    }

    func testTheReceiptNamesTheCalendarAndEmail() {
        let receipt = OnboardingReceipt(choices: [], copies: .off, accounts: ["noor@plan.example"], email: .on)
        XCTAssertEqual(receipt.calendarLine, "noor@plan.example")
        XCTAssertEqual(receipt.emailLine, "Connected")
        XCTAssertEqual(OnboardingReceipt(choices: [], copies: .off, email: .off(.notGranted)).emailLine, "Not connected")
        XCTAssertEqual(OnboardingReceipt(choices: [], copies: .off, email: .off(.eligibilityUnknown)).emailLine, "Setting up")
    }

    func testGoogleConnectionRequestsOnlyScopesAvailableInTheBuild() {
        XCTAssertEqual(EmailSetup.signInRequest(inBuild: true).scopes, GoogleScopes.all)
        XCTAssertEqual(Set(EmailSetup.signInRequest(inBuild: false).scopes), Set(GoogleScopes.Permission.calendar.scopes))
    }

    func testEmailSetupCanResolveAfterOnboarding() {
        let waiting = EmailSetup.outcome(inBuild: true, gmailGranted: true, eligible: nil)
        let connected = EmailSetup.outcome(inBuild: true, gmailGranted: true, eligible: true)
        XCTAssertEqual(waiting, .off(.eligibilityUnknown))
        XCTAssertEqual(connected, .on)
        XCTAssertEqual(EmailSetup.outcome(inBuild: true, gmailGranted: false, eligible: true), .off(.notGranted))
    }

    func testNothingIsDrawnOverBananaOnAnyPage() {
        XCTAssertEqual(FirstRunArt.all.count, OnboardingStep.allCases.count)
        for (page, scene) in FirstRunArt.all {
            XCTAssertEqual(scene.coveredArea, 0, "\(page): something is drawn over Banana")
            XCTAssertTrue(scene.drawnAbove.isEmpty, "\(page): Banana is not drawn last")
            XCTAssertTrue(scene.mascotInsideCanvas, "\(page): Banana leaves the picture")
            XCTAssertTrue(scene.groundInsideWidth, "\(page): the ground under Banana runs past the picture's side")
        }
    }

    func testBananaFramesAreRoughlySquare() {
        for (page, scene) in FirstRunArt.all {
            let ratio = scene.mascot.height / scene.mascot.width
            XCTAssertTrue((0.85...1.2).contains(ratio), "\(page): Banana's frame is \(ratio) tall to wide")
        }
    }

    func testCoverageIsMeasured() {
        var scene = FirstRunArt.calendars
        scene.drawnAbove = [FirstRunArt.rect(300, 600, 400, 700)]
        XCTAssertEqual(scene.coveredArea, 65 * 80, accuracy: 0.001, "a card over Banana's edge is counted")
    }

    func testTheAnswersStartWhereTheStarterRoutinesAre() {
        XCTAssertEqual(DayAnchors().wakeMinutes, 6 * 60 + 30)
        XCTAssertEqual(DayAnchors().windDownMinutes, 21 * 60)
    }

    func testEachAnswerMovesItsOwnRoutineAndNoOther() {
        let anchors = DayAnchors(wakeMinutes: 7 * 60 + 15, windDownMinutes: 22 * 60 + 30)
        XCTAssertEqual(anchors.time(for: .wake)?.hour, 7)
        XCTAssertEqual(anchors.time(for: .wake)?.minute, 15)
        XCTAssertEqual(anchors.time(for: .windDown)?.hour, 22)
        XCTAssertEqual(anchors.time(for: .windDown)?.minute, 30)
        XCTAssertNil(anchors.time(for: .other), "Commute, Focus and the rest keep their times")
    }

    func testADayIsNeverDrawnUpsideDown() {
        let odd = DayAnchors(wakeMinutes: 20 * 60, windDownMinutes: 8 * 60).clamped
        XCTAssertEqual(odd.wakeMinutes, DayAnchors.wakeRange.upperBound)
        XCTAssertEqual(odd.windDownMinutes, DayAnchors.windDownRange.lowerBound)
        XCTAssertLessThan(odd.wakeMinutes, odd.windDownMinutes)
        XCTAssertEqual(DayAnchors().clamped, DayAnchors())
    }

    func testBananaNeverAsksForLocationByItself() {
        XCTAssertEqual(LocationUse.unprompted(.notAsked), .nothing)
        XCTAssertEqual(LocationUse.unprompted(.unknown), .nothing)
        XCTAssertEqual(LocationUse.unprompted(.refused), .nothing)
    }

    func testAllowedLocationIsUsed() {
        XCTAssertEqual(LocationUse.unprompted(.allowed), .fetch)
    }

    func testFirstRunArtShrinksAboutItsCentreAndNeverGrows() {
        XCTAssertEqual(FirstRunFit.artScales.first, 1)
        XCTAssertEqual(FirstRunFit.artScales, FirstRunFit.artScales.sorted(by: >))
        XCTAssertTrue(FirstRunFit.artScales.allSatisfy { $0 > 0 && $0 <= 1 })
        let whole = FirstRunFit.Art(scale: 1, width: 400)
        XCTAssertNil(whole.drawnWidth)
        XCTAssertEqual(whole.sideRoom, 0)
        let small = FirstRunFit.Art(scale: 0.7, width: 400)
        XCTAssertEqual(small.drawnWidth ?? 0, 280, accuracy: 0.001)
        XCTAssertEqual(small.sideRoom, 60, accuracy: 0.001)
        XCTAssertNil(FirstRunFit.Art(scale: 0.7, width: 0).drawnWidth)
    }

    func testCalendarLoadStateTransitionsAndContinueGating() {
        var machine = OnboardingCalendarLoadMachine()
        XCTAssertEqual(machine.state, .loading)
        XCTAssertFalse(machine.state.canContinue)

        machine.finish(visibleCount: 2, error: nil)
        XCTAssertEqual(machine.state, .loaded)
        XCTAssertTrue(machine.state.canContinue)

        machine.startLoading()
        XCTAssertEqual(machine.state, .loading)
        XCTAssertFalse(machine.state.canContinue)

        machine.finish(visibleCount: 0, error: nil)
        XCTAssertEqual(machine.state, .empty)
        XCTAssertTrue(machine.state.canContinue)
    }

    func testCalendarLoadFailureAndRetryRecovery() {
        var machine = OnboardingCalendarLoadMachine()
        machine.finish(visibleCount: 0, error: "Network offline")
        XCTAssertEqual(machine.state, .failed("Network offline"))
        XCTAssertFalse(machine.state.canContinue)

        machine.startLoading()
        XCTAssertEqual(machine.state, .loading)
        XCTAssertFalse(machine.state.canContinue)

        machine.finish(visibleCount: 1, error: nil)
        XCTAssertEqual(machine.state, .loaded)
        XCTAssertTrue(machine.state.canContinue)

        machine.startLoading()
        machine.finish(visibleCount: 0, error: "   ", unreadable: true)
        XCTAssertEqual(machine.state, .failed("Calendars couldn\u{2019}t be loaded."))
        XCTAssertFalse(machine.state.canContinue)

        machine.startLoading()
        machine.finish(visibleCount: 0, error: nil, unreadable: false)
        XCTAssertEqual(machine.state, .empty)
        XCTAssertTrue(machine.state.canContinue)
    }

    func testCalendarLoadCanDeferOnlyWhenFailed() {
        XCTAssertFalse(OnboardingCalendarLoadState.loading.canDefer)
        XCTAssertFalse(OnboardingCalendarLoadState.loaded.canDefer)
        XCTAssertFalse(OnboardingCalendarLoadState.empty.canDefer)
        XCTAssertTrue(OnboardingCalendarLoadState.failed("Network offline").canDefer)
        XCTAssertFalse(OnboardingCalendarLoadState.failed("Network offline").canContinue)
    }

    func testDeferredCalendarReceiptDistinguishesDeferredFromEmpty() {
        let rows = CalendarChoices.rows(three, settings: SmartScheduleSettings())
        let deferred = OnboardingReceipt(choices: rows, copies: .off, accounts: ["noor@plan.example"],
                                         email: .on, calendarsDeferred: true)
        XCTAssertTrue(deferred.calendarsDeferred)
        XCTAssertEqual(deferred.calendarLine, "noor@plan.example")
        XCTAssertEqual(deferred.emailLine, "Connected")
        XCTAssertEqual(deferred.shownLine, "Set up later")
        XCTAssertEqual(deferred.busyLine, "Set up later")
        XCTAssertEqual(deferred.copiesLine, "Off")

        let empty = OnboardingReceipt(choices: [], copies: .off, accounts: ["noor@plan.example"],
                                      email: .on, calendarsDeferred: false)
        XCTAssertFalse(empty.calendarsDeferred)
        XCTAssertEqual(empty.shownLine, "None")
        XCTAssertEqual(empty.busyLine, "None")

        let loaded = OnboardingReceipt(choices: rows, copies: .off, accounts: ["noor@plan.example"],
                                       email: .on, calendarsDeferred: false)
        XCTAssertEqual(loaded.shownLine, "Personal, Work, Family")
        XCTAssertEqual(loaded.busyLine, "Personal, Work")
    }
}
