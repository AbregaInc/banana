#if BANANA_MODULE_NOTES
import XCTest

final class NotesViewStateTests: XCTestCase {
    private struct SampleError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func testRetryAttemptProducesDistinctQueryKeyForReloads() {
        let filter = LiveFilter(scope: "notes")
        let initial = NotesQueryKey(
            revision: 3,
            search: "podcast",
            filter: filter,
            day: nil,
            archived: false,
            offset: 0
        )
        let retried = initial.retrying()
        let retriedAgain = retried.retrying()

        XCTAssertEqual(initial.retryAttempt, 0)
        XCTAssertEqual(retried.retryAttempt, 1)
        XCTAssertEqual(retriedAgain.retryAttempt, 2)
        XCTAssertNotEqual(initial, retried)
        XCTAssertNotEqual(retried, retriedAgain)
        XCTAssertEqual(
            retried,
            NotesQueryKey(
                revision: 3,
                search: "podcast",
                filter: filter,
                day: nil,
                archived: false,
                offset: 0,
                retryAttempt: 1
            )
        )
        XCTAssertEqual(Set([initial, retried, retriedAgain]).count, 3)
    }

    func testEmptyStateSuppressesWhenPageErrorIsPresent() {
        XCTAssertTrue(
            NotesEmptyState.shouldShowEmptyState(isEmpty: true, waitingForFirstPage: false, pageError: nil)
        )
        XCTAssertFalse(
            NotesEmptyState.shouldShowEmptyState(isEmpty: true, waitingForFirstPage: false, pageError: "Database busy")
        )
        XCTAssertFalse(
            NotesEmptyState.shouldShowEmptyState(isEmpty: true, waitingForFirstPage: true, pageError: nil)
        )
        XCTAssertFalse(
            NotesEmptyState.shouldShowEmptyState(isEmpty: false, waitingForFirstPage: false, pageError: nil)
        )
    }

    func testEmptyStateOffersTheRelevantActionForTheVisibleNotes() {
        let archivedOnly = NotesEmptyState.resolve(search: "", hasArchived: true, showingArchived: false)
        XCTAssertEqual(archivedOnly.title, "All notes are archived")
        XCTAssertNil(archivedOnly.description)
        XCTAssertTrue(archivedOnly.showsShowArchivedButton)
        XCTAssertFalse(archivedOnly.showsWriteButton)

        let filtered = NotesEmptyState.resolve(search: "", hasArchived: true, showingArchived: false, isFiltered: true)
        XCTAssertEqual(filtered.title, "No matching notes")
        XCTAssertFalse(filtered.showsShowArchivedButton)
        XCTAssertFalse(filtered.showsWriteButton)

        let noNotes = NotesEmptyState.resolve(search: "", hasArchived: false, showingArchived: false)
        XCTAssertEqual(noNotes.title, "No notes yet")
        XCTAssertNil(noNotes.description)
        XCTAssertFalse(noNotes.showsShowArchivedButton)
        XCTAssertTrue(noNotes.showsWriteButton)

        let archivedVisible = NotesEmptyState.resolve(search: "", hasArchived: true, showingArchived: true)
        XCTAssertEqual(archivedVisible.title, "No notes yet")
        XCTAssertFalse(archivedVisible.showsShowArchivedButton)
        XCTAssertTrue(archivedVisible.showsWriteButton)

        let searchMiss = NotesEmptyState.resolve(search: "quarterly", hasArchived: true, showingArchived: false)
        XCTAssertEqual(searchMiss.title, "No matching notes")
        XCTAssertFalse(searchMiss.showsShowArchivedButton)
        XCTAssertFalse(searchMiss.showsWriteButton)
    }

    func testPersonalNotesDraftPreservesUnsavedTextAcrossFailureAndRecoversOnRetry() {
        var state = PersonalNotesDraftState(draft: "Initial note")
        var storedText: String? = "Initial note"
        var storageError: String? = nil
        var shouldFailSave = true

        state.draft = "Initial note with unsaved edit"
        let firstAttempt = state.save { text in
            if shouldFailSave {
                storageError = "Notes could not be saved. Disk full"
                return false
            }
            storedText = text
            storageError = nil
            return true
        }

        XCTAssertFalse(firstAttempt)
        XCTAssertTrue(state.hasUnsavedChanges)
        XCTAssertEqual(state.draft, "Initial note with unsaved edit")
        XCTAssertFalse(NotesDraftPolicy.shouldSyncDraftFromStore(hasUnsavedDraft: state.hasUnsavedChanges, storageError: storageError))

        state.syncFromStoreIfSafe(storedText, storageError: storageError)
        XCTAssertEqual(state.draft, "Initial note with unsaved edit")

        shouldFailSave = false
        let retryAttempt = state.retry { text in
            storedText = text
            storageError = nil
            return true
        }

        XCTAssertTrue(retryAttempt)
        XCTAssertFalse(state.hasUnsavedChanges)
        XCTAssertEqual(storedText, "Initial note with unsaved edit")
        XCTAssertNil(storageError)
        XCTAssertTrue(NotesDraftPolicy.shouldSyncDraftFromStore(hasUnsavedDraft: state.hasUnsavedChanges, storageError: storageError))

        state.syncFromStoreIfSafe("Synced from another device", storageError: nil)
        XCTAssertEqual(state.draft, "Synced from another device")
    }

    func testOnlyFailedUserEditsOfferRetryEvenWhenAnUnrelatedStorageErrorClears() {
        var state = PersonalNotesDraftState()
        state.syncFromStoreIfSafe("Existing", storageError: nil)
        XCTAssertNil(state.saveError)
        state.edit("Pending") { _ in false }
        state.syncFromStoreIfSafe("Other version", storageError: nil)
        XCTAssertEqual(state.draft, "Pending")
        XCTAssertNotNil(state.saveError)
        XCTAssertTrue(state.retry { $0 == "Pending" })
        XCTAssertNil(state.saveError)
        state.resetForNote("Other note")
        XCTAssertNil(state.saveError)
    }

    func testPersonalNotesDraftResetsWhenSwitchingToAnotherNote() {
        var state = PersonalNotesDraftState(draft: "Unsaved edit")
        _ = state.save { _ in false }
        XCTAssertTrue(state.hasUnsavedChanges)

        state.resetForNote("Other note text")
        XCTAssertFalse(state.hasUnsavedChanges)
        XCTAssertEqual(state.draft, "Other note text")
    }

    func testSyncIndicatorAndErrorFeedbackUsePlainUserFacingCopy() {
        XCTAssertEqual(NotesSyncIndicatorText.unavailableHelp, "iCloud sync is unavailable")
        XCTAssertFalse(NotesSyncIndicatorText.unavailableHelp.localizedCaseInsensitiveContains("build"))
        XCTAssertEqual(NotesErrorFeedback.loadErrorMessage(for: SampleError(message: "   ")), NotesErrorFeedback.fallbackLoadErrorMessage)
        XCTAssertEqual(NotesErrorFeedback.loadErrorMessage(for: SampleError(message: "Disk locked")), "Disk locked")
        XCTAssertEqual(NotesAudioFeedback.playbackErrorMessage(for: SampleError(message: "")), NotesAudioFeedback.couldNotStartPlaybackMessage)
        XCTAssertEqual(
            NotesAudioFeedback.playbackErrorMessage(for: SampleError(message: "Unsupported format")),
            "Couldn\u{2019}t play this recording. Unsupported format"
        )
    }
}
#endif
