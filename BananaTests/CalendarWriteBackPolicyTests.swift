import XCTest

final class CalendarWriteBackPolicyTests: XCTestCase {
    func testTaskCalendarChoiceKeepsTheAccountAndAvoidsRepeatingItsName() {
        XCTAssertEqual(TaskCalendarChoice.label(title: "Home", sourceTitle: "Google · Home"), "Google · Home")
        XCTAssertEqual(TaskCalendarChoice.label(title: "Home", sourceTitle: "Google · Work"), "Home\nGoogle · Work")
        XCTAssertEqual(TaskCalendarChoice.label(title: "Home", sourceTitle: ""), "Home")
        XCTAssertEqual(TaskCalendarChoice.label(title: "Work", sourceTitle: "Work"), "Work")
    }

    func testSameNamedTaskCalendarsKeepTheirIdentitiesAcrossReordering() {
        let choices = [("first", "Project", "Studio East"), ("second", "Project", "Studio East"),
                       ("west", "Project", "Studio West"), ("review", "Project review", "Studio East")]
        let labels = TaskCalendarChoice.labels(choices, identity: { $0 })
        XCTAssertEqual(labels, TaskCalendarChoice.labels(Array(choices.reversed()), identity: { $0 }))
        XCTAssertEqual(Set(labels.values).count, choices.count)
        XCTAssertEqual(labels["first"], "Project\nStudio East\nCalendar ID: first")
        XCTAssertEqual(labels["second"], "Project\nStudio East\nCalendar ID: second")
        XCTAssertEqual(labels["west"], "Project\nStudio West")
        XCTAssertEqual(labels["review"], "Project review\nStudio East")
    }

    func testCalendarSectionsDoNotRepeatAccountsOrHideIdenticalNames() {
        let choices = [("first", "Planning", "Studio"), ("second", "Planning", "Studio"),
                       ("third", "Planning", "Research"), ("fourth", "Planning (public)", "Studio")]
        let labels = TaskCalendarChoice.groupedLabels(choices) { $0 }
        XCTAssertEqual(labels["first"], "Planning\nCalendar ID: first")
        XCTAssertEqual(labels["second"], "Planning\nCalendar ID: second")
        XCTAssertEqual(labels["third"], "Planning")
        XCTAssertEqual(labels["fourth"], "Planning (public)")
        XCTAssertEqual(labels, TaskCalendarChoice.groupedLabels(Array(choices.reversed())) { $0 })
    }

    func testCalendarLabelCanWrapAtSeparatorsWithoutLosingIdentity() {
        let name = "Planning and operations\nnoor@research.example"
        let displayed = TaskCalendarChoice.wrappingLabel(name)
        XCTAssertEqual(displayed, "Planning and operations\nnoor@\u{200B}research.\u{200B}example")
        XCTAssertEqual(displayed.replacingOccurrences(of: "\u{200B}", with: ""), name)
        XCTAssertEqual(TaskCalendarChoice.wrappingLabel("School\nStudio East"), "School\nStudio East")
    }

    func testVariantsUseDistinctMarkersAndMigrateLegacyClaimsSafely() {
        XCTAssertEqual(CalendarWriteBackVariant.production.markerScheme, "banana")
        XCTAssertEqual(CalendarWriteBackVariant.beta.markerScheme, "banana-beta")
        XCTAssertTrue(CalendarWriteBackVariant.production.owns(markerScheme: "banana"))
        XCTAssertTrue(CalendarWriteBackVariant.production.owns(markerScheme: "quarters"))
        XCTAssertFalse(CalendarWriteBackVariant.beta.owns(markerScheme: "banana"))
        XCTAssertTrue(CalendarWriteBackVariant.beta.owns(markerScheme: "banana-beta"))
        XCTAssertFalse(CalendarWriteBackVariant.beta.owns(
            markerScheme: "banana",
            appItemID: "mirror-old-source-event"
        ))
        XCTAssertTrue(CalendarWriteBackVariant.beta.owns(
            markerScheme: "banana",
            appItemID: "task:beta-only"
        ))
    }

    func testProductionCoverageWinsWhenBothVariantsAreInstalled() {
        XCTAssertTrue(CalendarWriteBackVariant.beta.reusesCoverage(markerScheme: "banana"))
        XCTAssertFalse(CalendarWriteBackVariant.beta.reusesCoverage(
            markerScheme: "banana",
            appItemID: "task:beta-only"
        ))
        XCTAssertFalse(CalendarWriteBackVariant.production.reusesCoverage(markerScheme: "banana-beta"))
        XCTAssertFalse(CalendarWriteBackVariant.production.reusesCoverage(markerScheme: "banana"))
        XCTAssertFalse(CalendarWriteBackVariant.beta.reusesCoverage(markerScheme: "banana-beta"))
        XCTAssertTrue(CalendarWriteBackVariant.production.reusesCoverage(markerScheme: nil))
        XCTAssertTrue(CalendarWriteBackVariant.beta.reusesCoverage(markerScheme: nil))
        XCTAssertTrue(CalendarWriteBackVariant.production.reusesCoverage(markerScheme: "https"))
        XCTAssertTrue(CalendarWriteBackVariant.beta.reusesCoverage(markerScheme: "https"))
    }

    func testBetaReusesExactProductionCoverageOfTheSameScheduledItem() {
        let item = "travel-item"
        XCTAssertTrue(CalendarWriteBackVariant.beta.reusesExactProductionCoverage(
            markerScheme: "banana", existingItemID: item, wantedItemID: item))
        XCTAssertFalse(CalendarWriteBackVariant.beta.reusesExactProductionCoverage(
            markerScheme: "banana", existingItemID: "another-item", wantedItemID: item))
        XCTAssertFalse(CalendarWriteBackVariant.production.reusesExactProductionCoverage(
            markerScheme: "banana-beta", existingItemID: item, wantedItemID: item))
    }

    func testBetaShadowRequiresExactBlockingCopyAndSameKnownCreator() {
        let content = ["Busy", "time", "1000", "2000"].joined(separator: "\u{1F}")
        let original = BusyVariantShadows.Copy(content: content, creator: "noor@plan.example", blocksTime: true)
        XCTAssertNotNil(original)
        XCTAssertEqual(original, .init(content: content, creator: " NOOR@plan.example ", blocksTime: true))
        XCTAssertNotEqual(original, .init(content: content, creator: "team@plan.example", blocksTime: true))
        XCTAssertNotEqual(original, .init(content: content + "1", creator: "noor@plan.example", blocksTime: true))
        XCTAssertNil(BusyVariantShadows.Copy(content: content, creator: nil, blocksTime: true))
        XCTAssertNil(BusyVariantShadows.Copy(content: content, creator: "noor@plan.example", blocksTime: false))
    }

    func testSelfCommitEchoIsDeferredInsteadOfDiscarded() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let delay = CalendarChangeEchoPolicy.debounceDelay(
            lastSelfCommit: now.addingTimeInterval(-2),
            now: now
        )

        XCTAssertEqual(delay, 8.25, accuracy: 0.001)
    }

    func testOrdinaryCalendarChangeKeepsFiveSecondDebounce() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)

        XCTAssertEqual(
            CalendarChangeEchoPolicy.debounceDelay(lastSelfCommit: nil, now: now),
            5,
            accuracy: 0.001
        )
        XCTAssertEqual(
            CalendarChangeEchoPolicy.debounceDelay(
                lastSelfCommit: now.addingTimeInterval(-11),
                now: now
            ),
            5,
            accuracy: 0.001
        )
    }

    func testPushChangeWaitsOutSelfCommitEchoWindowAndUsesShortDelayOtherwise() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        XCTAssertEqual(
            CalendarChangeEchoPolicy.pushDebounceDelay(lastSelfCommit: nil, now: now),
            CalendarChangeEchoPolicy.pushDebounce,
            accuracy: 0.001
        )
        XCTAssertEqual(
            CalendarChangeEchoPolicy.pushDebounceDelay(lastSelfCommit: now.addingTimeInterval(-11), now: now),
            CalendarChangeEchoPolicy.pushDebounce,
            accuracy: 0.001
        )
        XCTAssertEqual(
            CalendarChangeEchoPolicy.pushDebounceDelay(lastSelfCommit: now.addingTimeInterval(-2), now: now),
            8.25,
            accuracy: 0.001
        )
    }

    func testCoalescedWriteBackRestartsBackOffAndCapAtSixtySeconds() {
        XCTAssertEqual(BusyCopyPass.coalescedRestartDelay(streak: 1), 5, accuracy: 0.001)
        XCTAssertEqual(BusyCopyPass.coalescedRestartDelay(streak: 2), 10, accuracy: 0.001)
        XCTAssertEqual(BusyCopyPass.coalescedRestartDelay(streak: 3), 20, accuracy: 0.001)
        XCTAssertEqual(BusyCopyPass.coalescedRestartDelay(streak: 4), 40, accuracy: 0.001)
        XCTAssertEqual(BusyCopyPass.coalescedRestartDelay(streak: 5), 60, accuracy: 0.001)
        XCTAssertEqual(BusyCopyPass.coalescedRestartDelay(streak: 12), 60, accuracy: 0.001)
    }
}

final class BusyBlockDuplicatesTests: XCTestCase {
    func testEveryDeviceKeepsTheSameCopy() {
        let phone = BusyBlockDuplicates.copyToKeep(["evt-b", "evt-a", "evt-c"])
        let iPad = BusyBlockDuplicates.copyToKeep(["evt-c", "evt-b", "evt-a"])
        XCTAssertEqual(phone, iPad)
        XCTAssertEqual(phone, "evt-a")
        XCTAssertNil(BusyBlockDuplicates.copyToKeep([]))
    }
}

final class BusyCopyNoticeTests: XCTestCase {
    private func notice(_ change: (inout BusyCopyNotice.Facts) -> Void) -> BusyCopyNotice? {
        var facts = BusyCopyNotice.Facts()
        change(&facts)
        return BusyCopyNotice.resolve(facts)
    }

    func testNothingIsSaidWhenBusyBlocksWorkOrAreOff() {
        XCTAssertNil(notice { _ in })
        XCTAssertNil(notice { $0.enabled = false; $0.destinationCount = 0; $0.hasDegradedSources = true })
    }

    func testEveryProblemSaysWhatItIsAndOffersOneWayOut() {
        let problems: [BusyCopyNotice?] = [
            notice { $0.signInAgain = ["noor@plan.example"] },
            notice { $0.hasDegradedSources = true; $0.sinceSettled = BusyCopyNotice.patience },
            notice { $0.destinationCount = 0 }, notice { $0.heldRemovalCount = 42 }, notice { $0.lastError = "Google is down." },
            notice { $0.enabled = false; $0.cleanupPending = true }]
        for problem in problems {
            XCTAssertNotNil(problem?.action)
            XCTAssertNotNil(problem?.actionTitle)
            XCTAssertNotNil(problem?.summary)
            XCTAssertNotEqual(problem?.summary, "Needs attention")
        }
        XCTAssertEqual(Set(problems.compactMap { $0?.text }).count, problems.count)
    }

    func testTroubleThatSettlesItselfIsOnlyShownAfterADay() {
        for trouble in [{ $0.hasDegradedSources = true }, { $0.unsettledError = "Banana couldn\u{2019}t be reached." },
                        { $0.hasDegradedSources = true; $0.destinationCount = 0 }] as [(inout BusyCopyNotice.Facts) -> Void] {
            XCTAssertNil(notice { trouble(&$0); $0.sinceSettled = BusyCopyNotice.patience - 1 })
            XCTAssertNotNil(notice { trouble(&$0); $0.sinceSettled = BusyCopyNotice.patience })
        }
        XCTAssertEqual(notice { $0.lastError = "Permission denied." }, .failed("Permission denied."))
    }

    func testAnExpiredSignInIsTheCauseShownBeforeItsEffects() {
        XCTAssertEqual(notice { $0.signInAgain = ["b@plan.example", "a@plan.example"]; $0.lastError = "Failed"; $0.hasDegradedSources = true },
                       .signIn(["a@plan.example", "b@plan.example"]))
    }

    func testWorkUnderWayAsksForNothing() {
        for working in [notice { $0.removingCount = 1 }, notice { $0.rebuilding = true }, notice { $0.enabled = false; $0.cleanupRunning = true }] {
            XCTAssertNotNil(working)
            XCTAssertNil(working?.action)
            XCTAssertNil(working?.summary)
        }
        XCTAssertEqual(notice { $0.removingCount = 1 }?.text, "Removing 1 busy block\u{2026}")
    }

    func testRemovalQuestionCountsBlocks() {
        XCTAssertEqual(notice { $0.heldRemovalCount = 42 }?.text, "42 busy blocks no longer match an event. Remove them?")
        XCTAssertEqual(notice { $0.heldRemovalCount = 1 }?.text, "1 busy block no longer matches an event. Remove it?")
    }
}

final class ChosenRemovalsTests: XCTestCase {
    private let calendars = ["a": "family", "b": "family", "c": "work"]

    func testLeavingACalendarNeedsNoSecondConfirmation() {
        let split = ChosenRemovals.split(["a", "b", "c"], calendarOf: { calendars[$0] }, chosen: ["work"], choiceIsKnown: true)
        XCTAssertEqual(split.asked, ["a", "b"])
        XCTAssertEqual(split.unexpected, ["c"], "events that vanished from a chosen calendar still go through the safety stop")
    }

    func testADeviceThatDoesNotKnowTheChoiceTreatsEveryRemovalAsUnexpected() {
        let split = ChosenRemovals.split(["a", "c"], calendarOf: { calendars[$0] }, chosen: [], choiceIsKnown: false)
        XCTAssertTrue(split.asked.isEmpty)
        XCTAssertEqual(split.unexpected, ["a", "c"])
    }
}

final class BusyCopyDefaultCalendarsTests: XCTestCase {
    private let main = WriteBackDestinations.Calendar(infoID: "main", titles: ["Noor"], accountEmail: "noor@plan.example", isOwner: true, isPrimary: true)
    private let family = WriteBackDestinations.Calendar(infoID: "family", titles: ["Family"], accountEmail: "noor@plan.example", isOwner: true)

    private func chosen(_ settings: SmartScheduleSettings, copying: Bool = false) -> [String] {
        WriteBackDestinations.destinations(
            [main, family], excludedIDs: settings.writeBackExcludedCalendarIDs, excludedIdentities: [],
            includedShared: settings.writeBackSharedCalendarIDs, everyOwnCalendar: settings.everyOwnCalendarStartsOn(alreadyCopying: copying))
    }

    func testANewSetupCopiesOnlyToMainCalendarsUntilAnotherIsChosen() {
        var settings = SmartScheduleSettings()
        XCTAssertEqual(chosen(settings), ["main"])
        settings.startCopyingBusyTime()
        XCTAssertEqual(chosen(settings), ["main"])
        settings.writeBackSharedCalendarIDs.insert("family")
        XCTAssertEqual(chosen(settings), ["family", "main"])
    }

    func testSomeoneAlreadyCopyingKeepsTheirCalendars() throws {
        var settings = SmartScheduleSettings()
        XCTAssertEqual(chosen(settings, copying: true), ["family", "main"])
        settings.writeBackEnabled = false
        settings.startCopyingBusyTime()
        XCTAssertEqual(chosen(settings), ["family", "main"])
        XCTAssertEqual(try JSONDecoder().decode(SmartScheduleSettings.self, from: JSONEncoder().encode(settings)), settings)
    }
}

final class WriteBackSetupReadinessTests: XCTestCase {
    private let ownedWork = WriteBackDestinations.Calendar(
        infoID: "google:work",
        titles: ["Work"],
        accountEmail: "noor@plan.example",
        isOwner: true
    )
    private let sharedTeam = WriteBackDestinations.Calendar(
        infoID: "google:team",
        titles: ["Team"],
        accountEmail: "noor@plan.example",
        isOwner: false
    )

    func testEmptyCalendarsDistinguishLoadingFromEmpty() {
        let loading = WriteBackSetupReadiness.evaluate(
            calendars: [],
            isLoading: true,
            excludedIDs: [],
            includedShared: []
        )
        XCTAssertEqual(loading.pickerState, .loading)
        XCTAssertEqual(loading.selectedDestinationIDs, [])
        XCTAssertFalse(loading.canEnable)

        let empty = WriteBackSetupReadiness.evaluate(
            calendars: [],
            isLoading: false,
            excludedIDs: [],
            includedShared: []
        )
        XCTAssertEqual(empty.pickerState, .empty)
        XCTAssertEqual(empty.selectedDestinationIDs, [])
        XCTAssertFalse(empty.canEnable)
    }

    func testReadyStateRequiresAtLeastOneSelectedDestination() {
        let ownedReady = WriteBackSetupReadiness.evaluate(
            calendars: [ownedWork, sharedTeam],
            isLoading: true,
            excludedIDs: [],
            includedShared: []
        )
        XCTAssertEqual(ownedReady.pickerState, .ready)
        XCTAssertEqual(ownedReady.selectedDestinationIDs, ["google:work"])
        XCTAssertTrue(ownedReady.canEnable)

        let allDeselected = WriteBackSetupReadiness.evaluate(
            calendars: [ownedWork, sharedTeam],
            isLoading: false,
            excludedIDs: ["google:work"],
            includedShared: []
        )
        XCTAssertEqual(allDeselected.pickerState, .ready)
        XCTAssertEqual(allDeselected.selectedDestinationIDs, [])
        XCTAssertFalse(allDeselected.canEnable)

        let excludedByIdentity = WriteBackSetupReadiness.evaluate(
            calendars: [ownedWork],
            isLoading: false,
            excludedIDs: [],
            excludedIdentities: [.init(sourceTitle: "noor@plan.example", calendarTitle: "Work")],
            includedShared: []
        )
        XCTAssertEqual(excludedByIdentity.pickerState, .ready)
        XCTAssertEqual(excludedByIdentity.selectedDestinationIDs, [])
        XCTAssertFalse(excludedByIdentity.canEnable)
    }

    func testOptedInSharedCalendarAllowsEnablingWhenNoOwnedCalendarSelected() {
        let sharedUnselected = WriteBackSetupReadiness.evaluate(
            calendars: [sharedTeam],
            isLoading: false,
            excludedIDs: [],
            includedShared: []
        )
        XCTAssertEqual(sharedUnselected.pickerState, .ready)
        XCTAssertEqual(sharedUnselected.selectedDestinationIDs, [])
        XCTAssertFalse(sharedUnselected.canEnable)

        let sharedSelected = WriteBackSetupReadiness.evaluate(
            calendars: [sharedTeam],
            isLoading: false,
            excludedIDs: [],
            includedShared: ["google:team"]
        )
        XCTAssertEqual(sharedSelected.pickerState, .ready)
        XCTAssertEqual(sharedSelected.selectedDestinationIDs, ["google:team"])
        XCTAssertTrue(sharedSelected.canEnable)

        let sharedExcluded = WriteBackSetupReadiness.evaluate(
            calendars: [sharedTeam],
            isLoading: false,
            excludedIDs: ["google:team"],
            includedShared: ["google:team"]
        )
        XCTAssertEqual(sharedExcluded.pickerState, .ready)
        XCTAssertEqual(sharedExcluded.selectedDestinationIDs, [])
        XCTAssertFalse(sharedExcluded.canEnable)
    }
}
