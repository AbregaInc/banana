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

    func testSpeakerTurnsCacheMatchesDirectComputationAndSkipsNonTranscriptEdits() {
        var note = makeLongTranscriptNote(wordCount: 80)
        let cache = SpeakerTurnsCache()

        let initialTurns = cache.turns(for: note)
        XCTAssertEqual(initialTurns, note.speakerTurns())
        XCTAssertEqual(cache.recomputationCount, 1)

        XCTAssertEqual(cache.turns(for: note), initialTurns)
        XCTAssertEqual(cache.recomputationCount, 1)

        note.userNotes = "Follow up on Friday"
        note.updatedAt = Date().addingTimeInterval(5)
        note.summary = MeetingSummary(overview: "Weekly sync")

        XCTAssertEqual(cache.turns(for: note), initialTurns)
        XCTAssertEqual(cache.recomputationCount, 1)
    }

    func testSpeakerTurnsCacheRefreshesOnSpeakerRenameTranscriptionAndNoteSwitch() {
        let cache = SpeakerTurnsCache()
        var note = VoiceNote(audioFilename: "meeting.m4a", status: .pendingTranscription)

        XCTAssertTrue(cache.turns(for: note).isEmpty)
        XCTAssertEqual(cache.recomputationCount, 1)

        note.transcript = "Hello team let us begin"
        note.timedWords = [
            TranscriptWord(text: "Hello", start: 0.0, end: 0.3, speaker: 0),
            TranscriptWord(text: "team", start: 0.4, end: 0.7, speaker: 0),
            TranscriptWord(text: "let", start: 1.0, end: 1.2, speaker: 1),
            TranscriptWord(text: "us", start: 1.3, end: 1.5, speaker: 1),
            TranscriptWord(text: "begin", start: 1.6, end: 1.9, speaker: 1),
        ]
        note.status = .transcribed

        let transcribedTurns = cache.turns(for: note)
        XCTAssertEqual(transcribedTurns, note.speakerTurns())
        XCTAssertEqual(transcribedTurns.first?.speaker, "Speaker 1")
        XCTAssertEqual(cache.recomputationCount, 2)

        note.speakerNames = [0: "Noor"]
        let renamedTurns = cache.turns(for: note)
        XCTAssertEqual(renamedTurns, note.speakerTurns())
        XCTAssertEqual(renamedTurns.first?.speaker, "Noor")
        XCTAssertEqual(cache.recomputationCount, 3)

        var plainNote = VoiceNote(audioFilename: "", transcript: "First draft", status: .transcribed)
        XCTAssertEqual(cache.turns(for: plainNote), plainNote.speakerTurns())
        XCTAssertEqual(cache.recomputationCount, 4)

        plainNote.transcript = "Updated draft"
        let updatedPlainTurns = cache.turns(for: plainNote)
        XCTAssertEqual(updatedPlainTurns, plainNote.speakerTurns())
        XCTAssertEqual(updatedPlainTurns.first?.text, "Updated draft")
        XCTAssertEqual(cache.recomputationCount, 5)

        cache.invalidate()
        XCTAssertEqual(cache.turns(for: plainNote), updatedPlainTurns)
        XCTAssertEqual(cache.recomputationCount, 6)
    }

    func testPlaybackAndTypingEliminateRedundantSegmentationAndFileChecksOnLongTranscript() throws {
        let audioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notes-view-state-bench-\(UUID().uuidString).m4a")
        try Data([0x00, 0x01]).write(to: audioURL)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        var note = makeLongTranscriptNote(wordCount: 1200, audioFilename: audioURL.lastPathComponent)
        let expectedTurns = note.speakerTurns()
        XCTAssertGreaterThanOrEqual(expectedTurns.count, 40)

        let playbackTicks = 25
        let typingKeystrokes = 30
        let totalUncachedRenders = 1 + playbackTicks + typingKeystrokes

        var beforeSegmentationCount = 0
        var beforeFileExistsCount = 0
        let beforeStart = CFAbsoluteTimeGetCurrent()
        for renderIndex in 0..<totalUncachedRenders {
            if renderIndex > playbackTicks {
                note.userNotes = String(repeating: "a", count: renderIndex - playbackTicks)
                note.updatedAt = Date()
            }
            _ = note.speakerTurns()
            beforeSegmentationCount += 1
            let turns = note.speakerTurns()
            beforeSegmentationCount += 1
            for _ in 0..<(turns.count + 2) {
                _ = FileManager.default.fileExists(atPath: audioURL.path)
                beforeFileExistsCount += 1
            }
        }
        let beforeElapsed = CFAbsoluteTimeGetCurrent() - beforeStart

        let cache = SpeakerTurnsCache()
        var draftState = PersonalNotesDraftState(draft: "")
        var afterFileExistsCount = 0
        let afterStart = CFAbsoluteTimeGetCurrent()

        let cachedAudioAvailable = FileManager.default.fileExists(atPath: audioURL.path)
        afterFileExistsCount += 1
        var lastCachedTurns = cache.turns(for: note)

        for keystroke in 1...typingKeystrokes {
            let text = String(repeating: "a", count: keystroke)
            draftState.edit(text) { updated in
                note.userNotes = updated
                note.updatedAt = Date()
                return true
            }
            lastCachedTurns = cache.turns(for: note)
        }
        let afterElapsed = CFAbsoluteTimeGetCurrent() - afterStart

        XCTAssertTrue(cachedAudioAvailable)
        XCTAssertEqual(lastCachedTurns, expectedTurns)
        XCTAssertEqual(beforeSegmentationCount, totalUncachedRenders * 2)
        XCTAssertEqual(cache.recomputationCount, 1)
        XCTAssertEqual(beforeFileExistsCount, totalUncachedRenders * (expectedTurns.count + 2))
        XCTAssertEqual(afterFileExistsCount, 1)
        XCTAssertLessThan(cache.recomputationCount, beforeSegmentationCount)
        XCTAssertLessThan(afterFileExistsCount, beforeFileExistsCount)
        XCTAssertLessThan(afterElapsed, beforeElapsed)
    }

    private func makeLongTranscriptNote(wordCount: Int, audioFilename: String = "recording.m4a") -> VoiceNote {
        var words: [TranscriptWord] = []
        words.reserveCapacity(wordCount)
        for index in 0..<wordCount {
            let speaker = (index / 20) % 2
            let start = TimeInterval(index) * 0.4
            words.append(
                TranscriptWord(
                    text: "word\(index)",
                    start: start,
                    end: start + 0.35,
                    speaker: speaker
                )
            )
        }
        let transcript = words.map(\.text).joined(separator: " ")
        return VoiceNote(
            audioFilename: audioFilename,
            transcript: transcript,
            kind: .meeting,
            status: .transcribed,
            timedWords: words
        )
    }
}
#endif
