#if !BANANA_PUBLIC
import Foundation

struct MailToast: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case undo
        case undoDone
        case undoPrevious(String)
        case retry
        case editDraft

        var title: String {
            switch self {
            case .undo: return "Undo"
            case .undoDone: return "Undo Archive"
            case .undoPrevious(let what): return "Undo previous: \(what)"
            case .retry: return "Retry"
            case .editDraft: return "Edit Draft"
            }
        }
    }

    var text: String
    var action: Action?
    var lasts: TimeInterval? = nil

    static let duration: TimeInterval = 6
}

enum MailToastText {

    static func cleanSubject(_ subject: String) -> String {
        var text = Substring(subject.trimmingCharacters(in: .whitespacesAndNewlines))
        var stripped = true
        while stripped {
            stripped = false
            for prefix in ["re:", "fwd:", "fw:"] where text.lowercased().hasPrefix(prefix) {
                text = text.dropFirst(prefix.count)
                text = Substring(text.trimmingCharacters(in: .whitespaces))
                stripped = true
                break
            }
        }
        return text.isEmpty ? "(no subject)" : String(text)
    }

    static let subjectLength = 30

    static func quoted(_ subject: String) -> String {
        let clean = cleanSubject(subject)
        let name = clean.count > subjectLength ? String(clean.prefix(subjectLength)) + "\u{2026}" : clean
        return "\u{201C}\(name)\u{201D}"
    }

    static func number(_ value: Int, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func toast(for action: MailAction, change: MailChange, subjects: [String],
                      count: Int, time: String? = nil, keepsInInbox: Bool = false) -> MailToast? {
        guard var text = line(for: action, change: change, subjects: subjects, count: count,
                              time: time)
        else { return nil }
        if keepsInInbox, action == .done, count == 1, let subject = subjects.first {
            text = "Archived \u{00B7} a new reply keeps \(quoted(subject)) in the inbox"
        }
        return MailToast(text: text, action: .undo)
    }

    private static func line(for action: MailAction, change: MailChange, subjects: [String],
                             count: Int, time: String?) -> String? {
        let one = count == 1 ? subjects.first.map(quoted) : nil
        let many = number(count)
        switch action {
        case .done:
            return one.map { "Archived \($0)" } ?? "\(many) archived"
        case .trash:
            return one.map { "Moved \($0) to Trash" } ?? "\(many) moved to Trash"
        case .spam:
            return one.map { "Marked \($0) as spam" } ?? "\(many) marked as spam"
        case .move(_, let label):
            return one.map { "Moved \($0) to \(label.name)" } ?? "\(many) moved to \(label.name)"
        case .removeLabel(_, let label):
            return one.map { "Removed \($0) from \(label.name)" } ?? "\(many) removed from \(label.name)"
        case .label(_, let add, let remove):
            if !add.isEmpty {
                let names = add.map(\.name).joined(separator: ", ")
                return one.map { "Labelled \($0) \(names)" } ?? "\(many) labelled \(names)"
            }
            let names = remove.map(\.name).joined(separator: ", ")
            return one.map { "Removed \($0) from \(names)" } ?? "\(many) removed from \(names)"
        case .backToInbox, .notSpam, .notDone, .unsnooze:
            return one.map { "\($0) is back in the inbox" } ?? "\(many) are back in the inbox"
        case .restore:
            return one.map { "Restored \($0)" } ?? "\(many) restored"
        case .snooze(_, let ifNoReply):
            let until = (time.map { " until \($0)" } ?? "") + (ifNoReply ? ", unless they reply" : "")
            return one.map { "Snoozed \($0)\(until)" } ?? "\(many) snoozed\(until)"
        case .mute:
            return one.map { "Muted \($0)" } ?? "\(many) muted"
        case .toggleRead, .toggleStar, .sendAndDone, .addToPlan, .unsubscribe, .answerInvitation:
            return nil
        }
    }

    static func description(for action: MailAction, change: MailChange, count: Int) -> String {
        let base: String
        switch action {
        case .done: base = "Archived"
        case .trash: base = "Moved to Trash"
        case .spam: base = "Marked as spam"
        case .move(_, let label): base = "Moved to \(label.name)"
        case .removeLabel(_, let label): base = "Removed from \(label.name)"
        case .label(_, let add, let remove):
            base = add.isEmpty
                ? "Removed from \(remove.map(\.name).joined(separator: ", "))"
                : "Labelled \(add.map(\.name).joined(separator: ", "))"
        case .backToInbox, .notSpam, .notDone, .unsnooze: base = "Back in the inbox"
        case .restore: base = "Restored"
        case .snooze: base = "Snoozed"
        case .mute: base = "Muted"
        case .sendAndDone: base = "Sent and archived"
        case .toggleRead:
            if case .read(let read) = change { base = read ? "Marked read" : "Marked unread" }
            else { base = "Marked read" }
        case .toggleStar:
            if case .star(let starred) = change { base = starred ? "Starred" : "Unstarred" }
            else { base = "Starred" }
        case .addToPlan, .unsubscribe, .answerInvitation: return ""
        }
        guard count > 1 else { return base }
        return "\(number(count)) \(base.prefix(1).lowercased())\(base.dropFirst())"
    }

    static func undone(previous: String?) -> MailToast {
        MailToast(text: "Undone", action: previous.map { .undoPrevious($0) })
    }

    static let cannotBeUndone = MailToast(text: "That can no longer be undone.", action: nil)

    static func alreadySent(backInInbox subject: String? = nil) -> MailToast {
        guard let subject else { return MailToast(text: "Already sent.", action: nil) }
        return MailToast(text: "Already sent. \(quoted(subject)) is back in the inbox.", action: nil)
    }

    static func refused(_ action: MailAction, change: MailChange, subjects: [String], count: Int,
                        failure: MailFailure) -> MailToast {
        let what: String
        if count == 1, let subject = subjects.first {
            what = quoted(subject)
        } else {
            what = "\(number(count)) conversations"
        }
        let verb: String
        switch action {
        case .done, .sendAndDone: verb = "archive \(what)"
        case .trash: verb = "move \(what) to Trash"
        case .spam: verb = "mark \(what) as spam"
        case .move: verb = "move \(what)"
        case .removeLabel(_, let label): verb = "take \(label.name) off \(what)"
        case .label(_, let add, let remove):
            verb = add.isEmpty && !remove.isEmpty
                ? "take \(remove.map(\.name).joined(separator: ", ")) off \(what)"
                : "label \(what)"
        case .backToInbox, .notSpam, .notDone, .unsnooze: verb = "move \(what) back to the inbox"
        case .restore: verb = "restore \(what)"
        case .snooze: verb = "snooze \(what)"
        case .mute: verb = "mute \(what)"
        case .toggleRead:
            if case .read(let read) = change { verb = "mark \(what) \(read ? "read" : "unread")" }
            else { verb = "mark \(what) read" }
        case .toggleStar:
            if case .star(let starred) = change { verb = "\(starred ? "star" : "unstar") \(what)" }
            else { verb = "star \(what)" }
        case .addToPlan, .unsubscribe, .answerInvitation: verb = "change \(what)"
        }
        let reason = failure == .limitReached
            ? "Gmail's limit for today was reached."
            : Self.reason(for: failure)
        return MailToast(text: "Couldn't \(verb): \(reason)",
                         action: failure == .limitReached ? nil : .retry)
    }

    static func reason(for failure: MailFailure) -> String {
        switch failure {
        case .tooLarge: return "it's over Gmail's size limit."
        case .addressRejected: return "Gmail rejected one of the addresses."
        case .signedOut, .accessMissing: return "this account has to be allowed again."
        case .notAllowedByAdmin: return "the organisation doesn't allow it."
        case .labelMissing: return "that label no longer exists."
        case .limitReached: return "Gmail's limit for today was reached. Try again tomorrow."
        case .internalError, .other: return "Gmail refused it."
        }
    }

    static func notSaved(on device: String, problem: MailStoreProblem) -> MailToast {
        let reason: String
        switch problem {
        case .diskFull: reason = "this \(device) is full."
        case .damaged: reason = "Mail's data on this \(device) is being repaired."
        case .newerVersion: reason = "this \(device)'s mail was made by a newer Banana. Update Banana."
        case .unavailable: reason = "Mail's data can't be opened right now."
        }
        return MailToast(text: "Couldn't save that: \(reason)", action: nil)
    }

    static let chatNotChanged = MailToast(text: "WhatsApp didn't take that change.", action: nil)

    static func notSaved(on device: String, problem: MailStoreProblem, chats: Bool) -> MailToast {
        chats ? chatNotChanged : notSaved(on: device, problem: problem)
    }

    static func onlyChats(_ rows: [MailRow]) -> Bool {
        !rows.isEmpty && rows.allSatisfy(\.id.isWhatsApp)
    }

    static func sending(thenDone: Bool) -> MailToast {
        MailToast(text: thenDone ? "Sending · archived" : "Sending", action: .undo)
    }

    static let sent = MailToast(text: "Sent.", action: nil)

    static let sentDescription = "Sent"

    static let nothingToSend = MailToast(text: "Nothing to send yet.", action: nil)
    static let addSomeone = MailToast(text: "Add someone to send to.", action: nil)

    static func notAnAddress(_ text: String) -> MailToast {
        MailToast(text: "\(quoted(text)) isn't an address.", action: nil)
    }

    static let draftKept = MailToast(text: "Draft kept", action: nil)

    static let willSendWhenOnline =
        MailToast(text: "Will send when Banana is next open and online", action: .undo)

    static let draftDiscarded = MailToast(text: "Draft discarded", action: .undo)
}

#endif
