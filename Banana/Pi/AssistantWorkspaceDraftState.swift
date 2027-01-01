import Combine
import Foundation

struct AssistantAction: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case meal, mealUpdate
        case event, eventUpdate, eventCancel, eventRsvp
        case mailDraft, mailTriage
        case whatsAppDraft, whatsAppTriage
        case note, noteUpdate
        case task, taskUpdate
        case alarm, routineAction, takenLog
        case search, navigation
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
    struct WhatsAppTargetSummary: Codable, Equatable, Identifiable {
        var id: String
        var jid: String
        var title: String
        var isGroup: Bool
    }
    struct TakenTargetSummary: Codable, Equatable, Identifiable {
        var id: String
        var name: String
        var dose: String
        var kind: String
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
    var mailAddedRecipients: [String]? = nil
    var mailTriageAction: String? = nil
    var mailTriageLabel: String? = nil
    var mailTriageLabelID: String? = nil
    var mailSnoozeUntil: String? = nil
    var mailUnsubscribeURL: String? = nil
    var mailTargets: [MailTargetSummary]? = nil
    var whatsAppJID: String? = nil
    var whatsAppChatTitle: String? = nil
    var whatsAppIsGroup: Bool? = nil
    var whatsAppIsNewRecipient: Bool? = nil
    var whatsAppBody: String? = nil
    var whatsAppTriageAction: String? = nil
    var whatsAppTargets: [WhatsAppTargetSummary]? = nil
    var targetTaskID: String? = nil
    var taskAction: String? = nil
    var targetNoteID: String? = nil
    var noteAction: String? = nil
    var targetAlarmID: String? = nil
    var alarmAction: String? = nil
    var targetRoutineID: String? = nil
    var routineAction: String? = nil
    var takenStatus: String? = nil
    var takenItems: [TakenTargetSummary]? = nil
    var targetMealID: String? = nil
    var mealAction: String? = nil
    var saved: Bool? = nil

    var isBatchableForConfirmation: Bool {
        switch kind {
        case .event, .eventUpdate:
            let hasExternalGuests = !(guests ?? []).isEmpty
                || !(addedGuests ?? []).isEmpty
                || !(removedGuests ?? []).isEmpty
            return !hasExternalGuests
        case .eventCancel, .eventRsvp:
            return true
        case .meal, .mealUpdate, .mailDraft, .mailTriage, .whatsAppDraft, .whatsAppTriage,
                .note, .noteUpdate, .task, .taskUpdate, .alarm, .routineAction, .takenLog,
                .search, .navigation:
            return false
        }
    }

    static func addedMailRecipients(
        proposedTo: [String],
        proposedCc: [String],
        proposedBcc: [String],
        threadParticipants: [String]
    ) -> [String] {
        let existing = Set(
            threadParticipants
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        var seen = Set<String>()
        var added: [String] = []
        for raw in proposedTo + proposedCc + proposedBcc {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = trimmed.lowercased()
            guard !normalized.isEmpty, !existing.contains(normalized), seen.insert(normalized).inserted else { continue }
            added.append(trimmed)
        }
        return added
    }

    static func resolveWhatsAppDraftTarget(
        requestedJID: String?,
        requestedChat: String?,
        knownChats: [(jid: String, title: String, isGroup: Bool)]
    ) throws -> (jid: String, title: String, isGroup: Bool, isNewRecipient: Bool) {
        if let requestedJID, !requestedJID.isEmpty {
            if let match = knownChats.first(where: { $0.jid == requestedJID }) {
                return (match.jid, match.title, match.isGroup, false)
            }
            return (requestedJID, readableWhatsAppTitle(for: requestedJID), requestedJID.hasSuffix("@g.us"), true)
        }
        if let requestedChat, !requestedChat.isEmpty {
            let exact = knownChats.filter { $0.title.caseInsensitiveCompare(requestedChat) == .orderedSame }
            let matches = exact.isEmpty
                ? knownChats.filter { $0.title.localizedCaseInsensitiveContains(requestedChat) || $0.jid.localizedCaseInsensitiveContains(requestedChat) }
                : exact
            if matches.count == 1 {
                return (matches[0].jid, matches[0].title, matches[0].isGroup, false)
            }
            if matches.count > 1 {
                let names = matches.prefix(4).map(\.title).joined(separator: ", ")
                throw AssistantFailure(message: "Multiple WhatsApp chats match “\(requestedChat)” (\(names)). Specify which chat.")
            }
            let digits = requestedChat.filter(\.isNumber)
            guard digits.count >= 7, digits.count <= 15 else {
                throw AssistantFailure(message: "Couldn’t find a WhatsApp chat for “\(requestedChat)”.")
            }
            let jid = "\(digits)@s.whatsapp.net"
            return (jid, readableWhatsAppTitle(for: jid), false, true)
        }
        throw AssistantFailure(message: "Specify who to message on WhatsApp.")
    }

    static func readableWhatsAppTitle(for jid: String) -> String {
        if jid.hasSuffix("@s.whatsapp.net") {
            let digits = String(jid.dropLast("@s.whatsapp.net".count))
            if digits.allSatisfy(\.isNumber), !digits.isEmpty {
                return "+\(digits)"
            }
        }
        if jid.hasSuffix("@g.us") { return "WhatsApp group" }
        return jid
    }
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
        var whatsAppBodyText: String
        var alarmLabelText: String
        var phase: Phase
        var actionError: String?
        var eventSubmitted: Bool
        var taskSaved: Bool
        #if !BANANA_PUBLIC
        var mailTriageReceipt: MailReceipt?
        var mailSentDraftID: MailDraftID?
        var mailDraftWasSent: Bool
        #endif

        let initialNoteText: String
        let initialScopeChoice: String
        let initialRsvpChoice: String
        let initialMailToText: String
        let initialMailCcText: String
        let initialMailBccText: String
        let initialMailSubjectText: String
        let initialMailBodyText: String
        let initialWhatsAppBodyText: String
        let initialAlarmLabelText: String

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
            let seededWhatsAppBody = action.kind == .whatsAppDraft ? (action.whatsAppBody ?? "") : ""
            let seededAlarmLabel = action.kind == .alarm ? action.title : ""

            self.noteText = seededNote
            self.scopeChoice = seededScope
            self.rsvpChoice = seededRsvp
            self.mailToText = seededMailTo
            self.mailCcText = seededMailCc
            self.mailBccText = seededMailBcc
            self.mailSubjectText = seededMailSubject
            self.mailBodyText = seededMailBody
            self.whatsAppBodyText = seededWhatsAppBody
            self.alarmLabelText = seededAlarmLabel
            self.phase = .draft
            self.actionError = nil
            self.eventSubmitted = false
            self.taskSaved = false
            #if !BANANA_PUBLIC
            self.mailTriageReceipt = nil
            self.mailSentDraftID = nil
            self.mailDraftWasSent = false
            #endif

            self.initialNoteText = seededNote
            self.initialScopeChoice = seededScope
            self.initialRsvpChoice = seededRsvp
            self.initialMailToText = seededMailTo
            self.initialMailCcText = seededMailCc
            self.initialMailBccText = seededMailBcc
            self.initialMailSubjectText = seededMailSubject
            self.initialMailBodyText = seededMailBody
            self.initialWhatsAppBodyText = seededWhatsAppBody
            self.initialAlarmLabelText = seededAlarmLabel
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
                || whatsAppBodyText != initialWhatsAppBodyText
                || alarmLabelText != initialAlarmLabelText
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

    @discardableResult
    func undoMailSend(
        for action: AssistantAction,
        perform: (MailDraftID) async -> Bool
    ) async -> Bool {
        let current = entry(for: action)
        guard current.phase == .saved, let draftID = current.mailSentDraftID else {
            return false
        }
        update(for: action) { entry in
            entry.phase = .undoing
            entry.actionError = nil
        }
        let undone = await perform(draftID)
        updateIfPresent(for: action.id) { entry in
            entry.mailSentDraftID = nil
            if undone {
                entry.mailDraftWasSent = false
                entry.phase = .draft
            } else {
                entry.phase = .saved
                entry.actionError = "Already sent — too late to undo."
            }
        }
        return undone
    }
    #endif
}
