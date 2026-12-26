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

final class WriteBackStatusTests: XCTestCase {
    private func resolve(
        enabled: Bool = true,
        calendarAuthorized: Bool = true,
        lastError: String? = nil,
        cleanupPending: Bool = false,
        cleanupRunning: Bool = false,
        adoption: WriteBackStatus.AdoptionPhase = .finished,
        heldRemovalCount: Int = 0,
        hasDegradedSources: Bool = false,
        destinationCount: Int = 1
    ) -> WriteBackStatus {
        WriteBackStatus.resolve(
            enabled: enabled,
            calendarAuthorized: calendarAuthorized,
            lastError: lastError,
            cleanupPending: cleanupPending,
            cleanupRunning: cleanupRunning,
            adoption: adoption,
            heldRemovalCount: heldRemovalCount,
            hasDegradedSources: hasDegradedSources,
            destinationCount: destinationCount
        )
    }

    func testDisabledStatesReflectOffCleanupPendingAndCleanupRunning() {
        let off = resolve(enabled: false, lastError: "Ignored while off", hasDegradedSources: true, destinationCount: 0)
        XCTAssertEqual(off, .off)
        XCTAssertEqual(off.connectionStatus, .off)
        XCTAssertEqual(off.detailLabel, "Off")
        XCTAssertEqual(off.featureSummary, "Busy blocks off")

        let pending = resolve(enabled: false, cleanupPending: true)
        XCTAssertEqual(pending, .cleanupPending)
        XCTAssertEqual(pending.connectionStatus, .attention)
        XCTAssertEqual(pending.detailLabel, "Cleanup pending")
        XCTAssertEqual(pending.featureSummary, "Cleanup pending")

        let running = resolve(enabled: false, cleanupPending: true, cleanupRunning: true)
        XCTAssertEqual(running, .working)
        XCTAssertEqual(running.connectionStatus, .working)
        XCTAssertEqual(running.detailLabel, "Updating")
        XCTAssertEqual(running.featureSummary, "Updating")
    }

    func testEnabledErrorsAuthorizationDegradedSourcesAndEmptyDestinationsNeedAttention() {
        let errorStatus = resolve(
            lastError: "Sync failed",
            cleanupPending: true,
            cleanupRunning: true,
            adoption: .running,
            heldRemovalCount: 25
        )
        XCTAssertEqual(errorStatus, .needsAttention)
        XCTAssertEqual(errorStatus.connectionStatus, .attention)
        XCTAssertEqual(errorStatus.detailLabel, "Needs attention")
        XCTAssertEqual(errorStatus.featureSummary, "Needs attention")

        XCTAssertEqual(resolve(calendarAuthorized: false), .needsAttention)
        XCTAssertEqual(resolve(adoption: .running, hasDegradedSources: true), .needsAttention)
        XCTAssertEqual(resolve(adoption: .running, destinationCount: 0), .needsAttention)
        XCTAssertEqual(resolve(cleanupPending: true), .cleanupPending)
        XCTAssertEqual(resolve(cleanupPending: true, cleanupRunning: true), .working)
    }

    func testEnabledAdoptionAndHeldRemovalsReportWorkingOrPaused() {
        let adopting = resolve(adoption: .running, heldRemovalCount: 30)
        XCTAssertEqual(adopting, .working)
        XCTAssertEqual(adopting.connectionStatus, .working)
        XCTAssertEqual(adopting.detailLabel, "Updating")
        XCTAssertEqual(adopting.featureSummary, "Updating")

        let awaiting = resolve(adoption: .awaitingConfirmation)
        XCTAssertEqual(awaiting, .paused)
        XCTAssertEqual(awaiting.connectionStatus, .attention)
        XCTAssertEqual(awaiting.detailLabel, "Paused")
        XCTAssertEqual(awaiting.featureSummary, "Paused")

        XCTAssertEqual(resolve(adoption: .notStarted), .paused)
        XCTAssertEqual(resolve(adoption: .finished, heldRemovalCount: 20), .paused)
    }

    func testActiveOnlyWhenEnabledAuthorizedPermittedAndHealthy() {
        let finished = resolve(adoption: .finished)
        XCTAssertEqual(finished, .active)
        XCTAssertEqual(finished.connectionStatus, .ok)
        XCTAssertEqual(finished.detailLabel, "Active")
        XCTAssertEqual(finished.featureSummary, "Busy blocks on")

        let skipped = resolve(adoption: .skipped)
        XCTAssertEqual(skipped, .active)
        XCTAssertEqual(skipped.connectionStatus, .ok)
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
