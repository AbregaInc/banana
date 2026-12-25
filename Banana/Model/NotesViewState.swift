#if BANANA_MODULE_NOTES
import Foundation

struct NotesQueryKey: Hashable {
    let revision: Int
    let search: String
    let filter: LiveFilter
    let day: Date?
    let archived: Bool
    let offset: Int
    let retryAttempt: Int

    init(
        revision: Int,
        search: String,
        filter: LiveFilter,
        day: Date?,
        archived: Bool,
        offset: Int,
        retryAttempt: Int = 0
    ) {
        self.revision = revision
        self.search = search
        self.filter = filter
        self.day = day
        self.archived = archived
        self.offset = offset
        self.retryAttempt = retryAttempt
    }

    func retrying() -> NotesQueryKey {
        NotesQueryKey(
            revision: revision,
            search: search,
            filter: filter,
            day: day,
            archived: archived,
            offset: offset,
            retryAttempt: retryAttempt + 1
        )
    }
}

struct NotesEmptyState: Equatable {
    let title: String
    let description: String?
    let showsWriteButton: Bool
    let showsShowArchivedButton: Bool

    static func resolve(search: String, hasArchived: Bool, showingArchived: Bool, isFiltered: Bool = false) -> NotesEmptyState {
        if isFiltered || !search.isEmpty {
            return NotesEmptyState(
                title: "No matching notes",
                description: "Try a podcast name, episode title, or words from the note.",
                showsWriteButton: false,
                showsShowArchivedButton: false
            )
        }
        if hasArchived && !showingArchived {
            return NotesEmptyState(
                title: "All notes are archived",
                description: nil,
                showsWriteButton: false,
                showsShowArchivedButton: true
            )
        }
        return NotesEmptyState(
            title: "No notes yet",
            description: nil,
            showsWriteButton: true,
            showsShowArchivedButton: false
        )
    }

    static func shouldShowEmptyState(isEmpty: Bool, waitingForFirstPage: Bool, pageError: String?) -> Bool {
        isEmpty && !waitingForFirstPage && pageError == nil
    }
}

enum NotesDraftPolicy {
    static func shouldSyncDraftFromStore(hasUnsavedDraft: Bool, storageError: String?) -> Bool {
        !hasUnsavedDraft && storageError == nil
    }
}

struct PersonalNotesDraftState: Equatable {
    var draft: String
    private(set) var hasUnsavedChanges = false

    init(draft: String = "") {
        self.draft = draft
    }

    var saveError: String? {
        hasUnsavedChanges ? "Couldn’t save your notes." : nil
    }

    mutating func edit(_ text: String, using persist: (String) -> Bool) {
        draft = text
        save(using: persist)
    }

    @discardableResult
    mutating func save(using persist: (String) -> Bool) -> Bool {
        let saved = persist(draft)
        hasUnsavedChanges = !saved
        return saved
    }

    @discardableResult
    mutating func retry(using persist: (String) -> Bool) -> Bool {
        save(using: persist)
    }

    mutating func syncFromStoreIfSafe(_ stored: String?, storageError: String?) {
        guard NotesDraftPolicy.shouldSyncDraftFromStore(hasUnsavedDraft: hasUnsavedChanges, storageError: storageError) else {
            return
        }
        draft = stored ?? ""
    }

    mutating func resetForNote(_ stored: String?) {
        draft = stored ?? ""
        hasUnsavedChanges = false
    }
}

enum NotesErrorFeedback {
    static let fallbackLoadErrorMessage = "Notes could not be loaded. Try again."
    static let missingEpisodeMessage = "This episode is no longer in your podcast library."

    static func loadErrorMessage(for error: Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? fallbackLoadErrorMessage : message
    }
}

enum NotesAudioFeedback {
    static let unavailableMessage = "This recording is unavailable on this device."
    static let downloadFailedMessage = "Couldn\u{2019}t download the recording from iCloud. Check your connection and try again."
    static let couldNotStartPlaybackMessage = "Couldn\u{2019}t start audio playback. Try again."

    static func playbackErrorMessage(for error: Error) -> String {
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? couldNotStartPlaybackMessage : "Couldn\u{2019}t play this recording. \(message)"
    }
}

enum NotesSyncIndicatorText {
    static let unavailableHelp = "iCloud sync is unavailable"
}

final class SpeakerTurnsCache {
    struct Key: Hashable {
        let id: UUID
        let transcript: String?
        let speakerNames: [Int: String]?
        let timedWords: [TranscriptWord]?

        init(note: VoiceNote) {
            self.id = note.id
            self.transcript = note.transcript
            self.speakerNames = note.speakerNames
            self.timedWords = note.timedWords
        }
    }

    private var cachedKey: Key?
    private var cachedTurns: [SpeakerTurnLine] = []
    private(set) var recomputationCount = 0

    func turns(for note: VoiceNote) -> [SpeakerTurnLine] {
        let key = Key(note: note)
        if cachedKey == key {
            return cachedTurns
        }
        let turns = note.speakerTurns()
        cachedKey = key
        cachedTurns = turns
        recomputationCount += 1
        return turns
    }

    func invalidate() {
        cachedKey = nil
        cachedTurns = []
    }
}
#endif
