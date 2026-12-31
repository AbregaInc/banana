import Combine
import Foundation

struct AssistantAction: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case meal, event, eventUpdate, eventCancel, eventRsvp
        case mailDraft, mailTriage
        case note, task, search, navigation
    }
    struct Food: Codable, Equatable { var name: String; var quantity: String }
    struct Result: Codable, Equatable, Identifiable {
        var id: String; var title: String; var detail: String; var section: String
    }
    struct MailTargetSummary: Codable, Equatable, Identifiable {
        var id: String
        var conversationID: String
        var subject: String
        var sender: String
        var date: String
        var account: String
    }
    var id: String
    var kind: Kind
    var title: String
    var day: String?
    var foods: [Food]?
    var start: String?
    var end: String?
    var isAllDay: Bool?
    var location: String?
    var notes: String?
    var section: String?
    var query: String?
    var results: [Result]?
    var hasMoreResults: Bool? = nil
    var nextCursor: String? = nil
    var searchedRemote: Bool? = nil
    var sourceRequest: String?
    var mailAccessFingerprint: String?
    var priority: Int? = nil
    var hasTime: Bool? = nil

    var calendarID: String? = nil
    var calendarTitle: String? = nil
    var guests: [String]? = nil
    var addedGuests: [String]? = nil
    var removedGuests: [String]? = nil
    var recurrenceRule: String? = nil
    var recurrenceSummary: String? = nil
    var targetEventID: String? = nil
    var targetCalendarID: String? = nil
    var targetEtag: String? = nil
    var originalTitle: String? = nil
    var originalStart: String? = nil
    var originalEnd: String? = nil
    var originalIsAllDay: Bool? = nil
    var originalLocation: String? = nil
    var originalCalendarTitle: String? = nil
    var originalNotes: String? = nil
    var isRecurring: Bool? = nil
    var guestCount: Int? = nil
    var editScope: String? = nil
    var rsvpResponse: String? = nil
    var originalRsvp: String? = nil

    var mailDraftMode: String? = nil
    var mailAccount: String? = nil
    var mailConversationID: String? = nil
    var mailMessageID: String? = nil
    var mailTo: [String]? = nil
    var mailCc: [String]? = nil
    var mailBcc: [String]? = nil
    var mailSubject: String? = nil
    var mailBody: String? = nil
    var mailTriageAction: String? = nil
    var mailTriageLabel: String? = nil
    var mailTriageLabelID: String? = nil
    var mailSnoozeUntil: String? = nil
    var mailUnsubscribeURL: String? = nil
    var mailTargets: [MailTargetSummary]? = nil
    var saved: Bool? = nil
}

struct AssistantWorkspaceState: Decodable {
    var revision: Int
    var action: AssistantAction?
    var actions: [AssistantAction]? = nil

    var allActions: [AssistantAction] {
        if let actions, !actions.isEmpty { return actions }
        return action.map { [$0] } ?? []
    }

    func hasNewProposal(for prompt: String, since previous: Self?) -> Bool {
        guard revision > (previous?.revision ?? 0), !prompt.isEmpty else { return false }
        let existing = Set(previous?.allActions.map(\.id) ?? [])
        return allActions.contains { action in
            action.sourceRequest == prompt && !action.id.isEmpty && !existing.contains(action.id)
                && action.kind != .search && action.kind != .navigation
        }
    }
}

@MainActor
final class AssistantWorkspaceDraftState: ObservableObject {
    enum Phase: Equatable {
        case draft, saving, saved, undoing, failed
    }

    struct Entry: Equatable {
        var noteText: String
        var scopeChoice: String
        var rsvpChoice: String
        var mailToText: String
        var mailCcText: String
        var mailBccText: String
        var mailSubjectText: String
        var mailBodyText: String
        var phase: Phase
        var actionError: String?
        var eventSubmitted: Bool
        var taskSaved: Bool
        #if !BANANA_PUBLIC
        var mailTriageReceipt: MailReceipt?
        #endif

        let initialNoteText: String
        let initialScopeChoice: String
        let initialRsvpChoice: String
        let initialMailToText: String
        let initialMailCcText: String
        let initialMailBccText: String
        let initialMailSubjectText: String
        let initialMailBodyText: String

        init(action: AssistantAction) {
            let seededNote = action.notes ?? ""
            let seededScope: String
            if let scope = action.editScope, ["occurrence", "this_and_following", "series"].contains(scope) {
                seededScope = scope
            } else {
                seededScope = "occurrence"
            }
            let seededRsvp: String
            if let rsvp = action.rsvpResponse, ["accepted", "tentative", "declined"].contains(rsvp) {
                seededRsvp = rsvp
            } else {
                seededRsvp = "accepted"
            }
            let isMailDraft = action.kind == .mailDraft
            let seededMailTo = isMailDraft ? (action.mailTo ?? []).joined(separator: ", ") : ""
            let seededMailCc = isMailDraft ? (action.mailCc ?? []).joined(separator: ", ") : ""
            let seededMailBcc = isMailDraft ? (action.mailBcc ?? []).joined(separator: ", ") : ""
            let seededMailSubject = isMailDraft ? (action.mailSubject ?? action.title) : ""
            let seededMailBody = isMailDraft ? (action.mailBody ?? "") : ""

            self.noteText = seededNote
            self.scopeChoice = seededScope
            self.rsvpChoice = seededRsvp
            self.mailToText = seededMailTo
            self.mailCcText = seededMailCc
            self.mailBccText = seededMailBcc
            self.mailSubjectText = seededMailSubject
            self.mailBodyText = seededMailBody
            self.phase = .draft
            self.actionError = nil
            self.eventSubmitted = false
            self.taskSaved = false
            #if !BANANA_PUBLIC
            self.mailTriageReceipt = nil
            #endif

            self.initialNoteText = seededNote
            self.initialScopeChoice = seededScope
            self.initialRsvpChoice = seededRsvp
            self.initialMailToText = seededMailTo
            self.initialMailCcText = seededMailCc
            self.initialMailBccText = seededMailBcc
            self.initialMailSubjectText = seededMailSubject
            self.initialMailBodyText = seededMailBody
        }

        var canEdit: Bool {
            phase == .draft || phase == .failed
        }

        var isDirty: Bool {
            noteText != initialNoteText
                || scopeChoice != initialScopeChoice
                || rsvpChoice != initialRsvpChoice
                || mailToText != initialMailToText
                || mailCcText != initialMailCcText
                || mailBccText != initialMailBccText
                || mailSubjectText != initialMailSubjectText
                || mailBodyText != initialMailBodyText
        }
    }

    @Published private(set) var entries: [String: Entry] = [:]

    var hasPendingEdits: Bool {
        entries.values.contains { $0.phase == .saving || $0.phase == .undoing || ($0.canEdit && $0.isDirty) }
    }

    func entry(for action: AssistantAction) -> Entry {
        entries[action.id] ?? Entry(action: action)
    }

    func contains(actionID: String) -> Bool {
        entries[actionID] != nil
    }

    @discardableResult
    func seedIfNeeded(for action: AssistantAction) -> Entry {
        if let existing = entries[action.id] {
            return existing
        }
        let seeded = Entry(action: action)
        entries[action.id] = seeded
        return seeded
    }

    func update(for action: AssistantAction, _ mutate: (inout Entry) -> Void) {
        var current = entries[action.id] ?? Entry(action: action)
        let previous = current
        let existed = entries[action.id] != nil
        mutate(&current)
        if !existed || current != previous {
            entries[action.id] = current
        }
    }

    func updateIfPresent(for actionID: String, _ mutate: (inout Entry) -> Void) {
        guard var current = entries[actionID] else { return }
        let previous = current
        mutate(&current)
        if current != previous {
            entries[actionID] = current
        }
    }

    func sync(with workspace: AssistantWorkspaceState?) {
        let actions = workspace?.allActions ?? []
        let activeIDs = Set(actions.map(\.id))
        var next = entries.filter { activeIDs.contains($0.key) }
        for action in actions where next[action.id] == nil {
            next[action.id] = Entry(action: action)
        }
        if next != entries {
            entries = next
        }
    }

    func remove(actionID: String) {
        guard entries[actionID] != nil else { return }
        entries.removeValue(forKey: actionID)
    }

    func removeAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
    }

    #if !BANANA_PUBLIC
    @discardableResult
    func undoMailTriage(
        for action: AssistantAction,
        perform: (MailReceipt) async -> Void
    ) async -> Bool {
        let current = entry(for: action)
        guard current.phase == .saved, let receipt = current.mailTriageReceipt else {
            return false
        }
        update(for: action) { entry in
            entry.phase = .undoing
            entry.actionError = nil
        }
        await perform(receipt)
        updateIfPresent(for: action.id) { entry in
            entry.mailTriageReceipt = nil
            entry.phase = .draft
        }
        return true
    }
    #endif
}
