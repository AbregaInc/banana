import XCTest

final class EventDetailLoadAndDeclineTests: XCTestCase {
    private struct LoadedEvent: Equatable, Sendable {
        let canEditPersonal: Bool
        let attendees: [String]
        let notes: String
    }

    private struct SampleError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func meeting(eventID: String?) -> MeetingInfo {
        MeetingInfo(start: start, end: start.addingTimeInterval(1_800), coordinate: nil, address: nil,
                    isVirtual: false, title: "Design review", eventID: eventID)
    }

    func testInitialLoadStateIsLoadingAndEditIsGated() {
        let tracker = EventDetailLoadTracker<LoadedEvent>()
        XCTAssertEqual(tracker.loadState, .loading)
        XCTAssertNil(tracker.details)
        XCTAssertFalse(DetailsLoadState.canEdit(detailsCanEditPersonal: tracker.details?.canEditPersonal))
    }

    func testCanEditRequiresLoadedEditablePermissions() {
        XCTAssertFalse(DetailsLoadState.canEdit(detailsCanEditPersonal: nil))
        XCTAssertFalse(DetailsLoadState.canEdit(detailsCanEditPersonal: false))
        XCTAssertTrue(DetailsLoadState.canEdit(detailsCanEditPersonal: true))

        var tracker = EventDetailLoadTracker<LoadedEvent>()
        tracker.finishLoad(LoadedEvent(canEditPersonal: false, attendees: [], notes: ""))
        XCTAssertEqual(tracker.loadState, .loaded)
        XCTAssertFalse(DetailsLoadState.canEdit(detailsCanEditPersonal: tracker.details?.canEditPersonal))

        tracker.finishLoad(LoadedEvent(canEditPersonal: true, attendees: ["noor@plan.example"], notes: "Agenda"))
        XCTAssertEqual(tracker.loadState, .loaded)
        XCTAssertTrue(DetailsLoadState.canEdit(detailsCanEditPersonal: tracker.details?.canEditPersonal))
    }

    func testEmptyLoadedEventIsDistinctFromFailedFetch() {
        var loadedTracker = EventDetailLoadTracker<LoadedEvent>()
        loadedTracker.finishLoad(LoadedEvent(canEditPersonal: true, attendees: [], notes: ""))
        XCTAssertEqual(loadedTracker.loadState, .loaded)
        XCTAssertEqual(loadedTracker.details?.attendees, [])
        XCTAssertEqual(loadedTracker.details?.notes, "")

        var failedTracker = EventDetailLoadTracker<LoadedEvent>()
        failedTracker.failLoad(SampleError(message: "Offline"))
        XCTAssertEqual(failedTracker.loadState, .failed("Offline"))
        XCTAssertNil(failedTracker.details)
        XCTAssertFalse(DetailsLoadState.canEdit(detailsCanEditPersonal: failedTracker.details?.canEditPersonal))
    }

    func testBlankErrorFallsBackToDefaultMessage() {
        var tracker = EventDetailLoadTracker<LoadedEvent>()
        tracker.failLoad(SampleError(message: "   "))
        XCTAssertEqual(tracker.loadState, .failed(DetailsLoadState.fallbackErrorMessage))
    }

    func testCancellationDoesNotProduceFalseError() {
        var tracker = EventDetailLoadTracker<LoadedEvent>()
        tracker.failLoad(CancellationError())
        XCTAssertEqual(tracker.loadState, .loading)

        tracker.failLoad(URLError(.cancelled))
        XCTAssertEqual(tracker.loadState, .loading)

        tracker.failLoad(SampleError(message: "Network reset"), isCancelled: true)
        XCTAssertEqual(tracker.loadState, .loading)
    }

    func testRetryRecoversFromFailureToLoaded() {
        var tracker = EventDetailLoadTracker<LoadedEvent>()
        tracker.failLoad(SampleError(message: "Timed out"))
        XCTAssertEqual(tracker.loadState, .failed("Timed out"))
        XCTAssertFalse(DetailsLoadState.canEdit(detailsCanEditPersonal: tracker.details?.canEditPersonal))

        tracker.beginLoad()
        XCTAssertEqual(tracker.loadState, .loading)
        XCTAssertNil(tracker.details)
        XCTAssertFalse(DetailsLoadState.canEdit(detailsCanEditPersonal: tracker.details?.canEditPersonal))

        tracker.finishLoad(LoadedEvent(canEditPersonal: true, attendees: ["noor@plan.example"], notes: "Notes"))
        XCTAssertEqual(tracker.loadState, .loaded)
        XCTAssertTrue(DetailsLoadState.canEdit(detailsCanEditPersonal: tracker.details?.canEditPersonal))
    }

    func testDebugPreviewCanMarkLoadedWithoutDetails() {
        var tracker = EventDetailLoadTracker<LoadedEvent>()
        tracker.markLoadedWithoutDetails()
        XCTAssertEqual(tracker.loadState, .loaded)
        XCTAssertNil(tracker.details)
    }

    func testLoadKeyEqualityUsesMeetingIDAndAttempt() {
        XCTAssertEqual(EventDetailLoadKey(meetingID: "evt-1", attempt: 0),
                       EventDetailLoadKey(meetingID: "evt-1", attempt: 0))
        XCTAssertNotEqual(EventDetailLoadKey(meetingID: "evt-1", attempt: 0),
                          EventDetailLoadKey(meetingID: "evt-1", attempt: 1))
        XCTAssertNotEqual(EventDetailLoadKey(meetingID: "evt-1", attempt: 0),
                          EventDetailLoadKey(meetingID: "evt-2", attempt: 0))
    }

    @MainActor
    func testReloadSuccessPopulatesDetailsAndNotes() async {
        var tracker = EventDetailLoadTracker<LoadedEvent>()
        var observedStates: [DetailsLoadState] = []
        let expected = LoadedEvent(canEditPersonal: true, attendees: ["noor@plan.example"], notes: "Agenda: review")

        await EventDetailLoadTracker<LoadedEvent>.reload(
            fetch: {
                XCTAssertEqual(tracker.loadState, .loading)
                XCTAssertNil(tracker.details)
                XCTAssertNil(tracker.notesText)
                return expected
            },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { mutate in
                mutate(&tracker)
                observedStates.append(tracker.loadState)
            }
        )

        XCTAssertEqual(observedStates, [.loading, .loaded])
        XCTAssertEqual(tracker.loadState, .loaded)
        XCTAssertEqual(tracker.details, expected)
        XCTAssertEqual(tracker.notesText, ShowNotes.attributed("Agenda: review"))
    }

    @MainActor
    func testReloadCancellationLeavesTrackerLoadingWithoutError() async {
        var tracker = EventDetailLoadTracker<LoadedEvent>()

        await EventDetailLoadTracker<LoadedEvent>.reload(
            fetch: { throw CancellationError() },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { $0(&tracker) }
        )
        XCTAssertEqual(tracker.loadState, .loading)
        XCTAssertNil(tracker.details)
        XCTAssertNil(tracker.notesText)

        await EventDetailLoadTracker<LoadedEvent>.reload(
            fetch: { throw URLError(.cancelled) },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { $0(&tracker) }
        )
        XCTAssertEqual(tracker.loadState, .loading)
        XCTAssertNil(tracker.details)
        XCTAssertNil(tracker.notesText)

        let task = Task { @MainActor in
            var taskTracker = EventDetailLoadTracker<LoadedEvent>()
            await EventDetailLoadTracker<LoadedEvent>.reload(
                fetch: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return LoadedEvent(canEditPersonal: true, attendees: [], notes: "Ignored")
                },
                notes: { ShowNotes.attributed($0.notes) },
                apply: { $0(&taskTracker) }
            )
            return taskTracker
        }
        let cancelledTracker = await task.value
        XCTAssertEqual(cancelledTracker.loadState, .loading)
        XCTAssertNil(cancelledTracker.details)
        XCTAssertNil(cancelledTracker.notesText)
    }

    @MainActor
    func testReloadFailureRecordsErrorAndClearsPreviousDetailsAndNotes() async {
        var tracker = EventDetailLoadTracker<LoadedEvent>()
        let initial = LoadedEvent(canEditPersonal: true, attendees: ["noor@plan.example"], notes: "Old notes")
        tracker.finishLoad(initial, notes: ShowNotes.attributed(initial.notes))

        await EventDetailLoadTracker<LoadedEvent>.reload(
            fetch: { throw SampleError(message: "Offline") },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { $0(&tracker) }
        )

        XCTAssertEqual(tracker.loadState, .failed("Offline"))
        XCTAssertNil(tracker.details)
        XCTAssertNil(tracker.notesText)
    }

    @MainActor
    func testReloadRetryRecoversFromFailure() async {
        var tracker = EventDetailLoadTracker<LoadedEvent>()
        var attempts = 0
        let expected = LoadedEvent(canEditPersonal: true, attendees: ["noor@plan.example"], notes: "Recovered")

        await EventDetailLoadTracker<LoadedEvent>.reload(
            fetch: {
                attempts += 1
                throw SampleError(message: "Timed out")
            },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { $0(&tracker) }
        )
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(tracker.loadState, .failed("Timed out"))

        var retryStates: [DetailsLoadState] = []
        await EventDetailLoadTracker<LoadedEvent>.reload(
            fetch: {
                attempts += 1
                return expected
            },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { mutate in
                mutate(&tracker)
                retryStates.append(tracker.loadState)
            }
        )
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(retryStates, [.loading, .loaded])
        XCTAssertEqual(tracker.loadState, .loaded)
        XCTAssertEqual(tracker.details, expected)
        XCTAssertEqual(tracker.notesText, ShowNotes.attributed("Recovered"))
    }

    @MainActor
    func testReloadDebugOverrideSkipsFetchAndAppliesPreviewNotes() async {
        var emptyOverrideTracker = EventDetailLoadTracker<LoadedEvent>()
        var fetchCalled = false

        await EventDetailLoadTracker<LoadedEvent>.reload(
            override: .loadedWithoutDetails(),
            fetch: {
                fetchCalled = true
                return LoadedEvent(canEditPersonal: true, attendees: [], notes: "Unused")
            },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { $0(&emptyOverrideTracker) }
        )

        XCTAssertFalse(fetchCalled)
        XCTAssertEqual(emptyOverrideTracker.loadState, .loaded)
        XCTAssertNil(emptyOverrideTracker.details)
        XCTAssertNil(emptyOverrideTracker.notesText)

        var linksOverrideTracker = EventDetailLoadTracker<LoadedEvent>()
        let previewNotes = ShowNotes.attributed("Agenda: https://docs.example.com/review")

        await EventDetailLoadTracker<LoadedEvent>.reload(
            override: .loadedWithoutDetails(notes: previewNotes),
            fetch: {
                fetchCalled = true
                return LoadedEvent(canEditPersonal: true, attendees: [], notes: "Unused")
            },
            notes: { ShowNotes.attributed($0.notes) },
            apply: { $0(&linksOverrideTracker) }
        )

        XCTAssertFalse(fetchCalled)
        XCTAssertEqual(linksOverrideTracker.loadState, .loaded)
        XCTAssertNil(linksOverrideTracker.details)
        XCTAssertEqual(linksOverrideTracker.notesText, previewNotes)
    }

    func testDeclineThrowsNotInCalendarWhenEventIDIsMissing() {
        var called = false
        XCTAssertThrowsError(try InvitationReplyDecline.run(meeting(eventID: nil)) { _, _, _ in
            called = true
            return UUID()
        }) { error in
            XCTAssertEqual(error as? InvitationReplyFailure, .notInCalendar)
        }
        XCTAssertFalse(called)
    }

    func testDeclineThrowsCouldNotSaveWhenEnqueueReturnsNil() {
        var captured: (String, String, String?)?
        XCTAssertThrowsError(try InvitationReplyDecline.run(meeting(eventID: "cal/evt"), accountEmail: "noor@plan.example") { id, title, account in
            captured = (id, title, account)
            return nil
        }) { error in
            XCTAssertEqual(error as? InvitationReplyFailure, .couldNotSave)
        }
        XCTAssertEqual(captured?.0, "cal/evt")
        XCTAssertEqual(captured?.1, "Design review")
        XCTAssertEqual(captured?.2, "noor@plan.example")
    }

    func testDeclineSucceedsWhenEnqueueReturnsOperationID() throws {
        var captured: (String, String, String?)?
        try InvitationReplyDecline.run(meeting(eventID: "cal/evt"), accountEmail: "noor@plan.example") { id, title, account in
            captured = (id, title, account)
            return UUID()
        }
        XCTAssertEqual(captured?.0, "cal/evt")
        XCTAssertEqual(captured?.1, "Design review")
        XCTAssertEqual(captured?.2, "noor@plan.example")
    }

    func testRSVPOptimisticSelectionHighlightsYesMaybeAndNo() {
        var state = EventRSVPSelectionState()
        XCTAssertFalse(state.hasSelection)
        XCTAssertTrue(state.isSelected(.accepted, fallback: .accepted))
        XCTAssertFalse(state.isSelected(.declined, fallback: .accepted))
        XCTAssertFalse(state.isSelected(.tentative, fallback: .accepted))

        state.begin(.tentative)
        XCTAssertTrue(state.hasSelection)
        XCTAssertEqual(state.reply, .tentative)
        XCTAssertFalse(state.declined)
        XCTAssertTrue(state.isSelected(.tentative, fallback: .accepted))
        XCTAssertFalse(state.isSelected(.accepted, fallback: .accepted))
        XCTAssertFalse(state.isSelected(.declined, fallback: .accepted))

        state.begin(.declined)
        XCTAssertTrue(state.hasSelection)
        XCTAssertNil(state.reply)
        XCTAssertTrue(state.declined)
        XCTAssertTrue(state.isSelected(.declined, fallback: .accepted))
        XCTAssertFalse(state.isSelected(.accepted, fallback: .accepted))
        XCTAssertFalse(state.isSelected(.tentative, fallback: .accepted))

        state.begin(.accepted)
        XCTAssertTrue(state.hasSelection)
        XCTAssertEqual(state.reply, .accepted)
        XCTAssertFalse(state.declined)
        XCTAssertTrue(state.isSelected(.accepted, fallback: .needsAction))
        XCTAssertFalse(state.isSelected(.declined, fallback: .needsAction))
    }

    func testRSVPRollbackRestoresPreviousStateAfterFailedReply() {
        var state = EventRSVPSelectionState()
        let acceptedSnapshot = state.begin(.accepted)
        XCTAssertTrue(state.isSelected(.accepted, fallback: .needsAction))

        state.rollback(to: acceptedSnapshot)
        XCTAssertFalse(state.hasSelection)
        XCTAssertNil(state.reply)
        XCTAssertFalse(state.declined)
        XCTAssertFalse(state.isSelected(.accepted, fallback: .needsAction))

        state.begin(.accepted)
        let declineSnapshot = state.begin(.declined)
        XCTAssertTrue(state.declined)
        XCTAssertTrue(state.isSelected(.declined, fallback: .tentative))
        XCTAssertFalse(state.isSelected(.accepted, fallback: .tentative))

        state.rollback(to: declineSnapshot)
        XCTAssertFalse(state.declined)
        XCTAssertEqual(state.reply, .accepted)
        XCTAssertTrue(state.isSelected(.accepted, fallback: .tentative))
        XCTAssertFalse(state.isSelected(.declined, fallback: .tentative))
    }

    func testRSVPResetClearsSelectionAndIgnoresStaleRollback() {
        var state = EventRSVPSelectionState()
        let firstSnapshot = state.begin(.tentative)
        let secondSnapshot = state.begin(.accepted)

        state.rollback(to: firstSnapshot)
        XCTAssertEqual(state.reply, .accepted)
        XCTAssertFalse(state.declined)

        state.reset()
        XCTAssertEqual(state, EventRSVPSelectionState())
        XCTAssertFalse(state.hasSelection)
        XCTAssertNil(state.reply)
        XCTAssertFalse(state.declined)

        state.rollback(to: secondSnapshot)
        XCTAssertEqual(state, EventRSVPSelectionState())
        XCTAssertFalse(state.isSelected(.accepted, fallback: .needsAction))
        XCTAssertFalse(state.isSelected(.declined, fallback: .needsAction))
    }

    func testRSVPFinishesOnlyTheActiveSubmissionAndPreservesConfirmedChoice() {
        var state = EventRSVPSelectionState()
        let first = state.begin(.accepted)
        XCTAssertTrue(state.isPending)
        state.reset()
        XCTAssertFalse(state.isPending)
        let current = state.begin(.tentative)
        state.confirm(first)
        XCTAssertTrue(state.isPending)
        state.confirm(current)
        XCTAssertFalse(state.isPending)
        state.rollback(to: current)
        XCTAssertTrue(state.isSelected(.tentative, fallback: nil))
        let next = state.begin(.declined)
        state.rollback(to: next)
        XCTAssertFalse(state.isPending)
        XCTAssertTrue(state.isSelected(.tentative, fallback: nil))
    }
}
