#if !BANANA_PUBLIC
import Foundation

struct MailStarCommand: Equatable {
    let addsStar: Bool

    init(_ rows: [MailRow]) {
        addsStar = rows.isEmpty || rows.contains { !$0.isStarred }
    }

    var title: String { addsStar ? "Star" : "Unstar" }
    var icon: String { addsStar ? "star" : "star.fill" }
}

struct MailArchiveCommand: Equatable {
    let archived: Bool

    init(_ row: MailRow?) {
        archived = row?.id.isWhatsApp == true && row?.inInbox == false
    }

    init(archived: Bool) {
        self.archived = archived
    }

    var action: MailAction { archived ? .notDone : .done }
    var title: String { archived ? "Unarchive" : "Archive" }
    var icon: String { archived ? "tray.and.arrow.down" : "archivebox" }
}

struct MailSpamCommand: Equatable {
    let inSpam: Bool

    var action: MailAction { inSpam ? .notSpam : .spam }
    var title: String { inSpam ? "Not spam" : "Mark as spam" }
    var icon: String { inSpam ? "tray" : "exclamationmark.shield" }
    var help: String { "\(title) (\(action.key))" }
    var menuIdentifier: String { inSpam ? "mail.action.notSpam" : "mail.action.spam" }
    var quickIdentifier: String { inSpam ? "mail.quick.notSpam" : "mail.quick.spam" }
}

struct MailSenderBlockCommand: Equatable {
    enum Step: Equatable { case confirm, change(blocked: Bool) }

    let isDomain: Bool
    let label: String
    let blocked: Bool
    let pending: Bool
    let desiredBlocked: Bool
    let failed: Bool

    private var wantsBlocked: Bool { failed ? desiredBlocked : !(pending ? desiredBlocked : blocked) }
    private var target: String { isDomain ? label : "sender" }

    var step: Step { wantsBlocked && !pending ? .confirm : .change(blocked: wantsBlocked) }
    var title: String {
        if pending { return desiredBlocked ? "Cancel blocking \(target)" : "Cancel unblocking \(target)" }
        if failed { return desiredBlocked ? "Retry blocking \(target)" : "Retry unblocking \(target)" }
        return blocked ? "Unblock \(target)" : "Block \(target)"
    }
    var icon: String { blocked ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.xmark" }
    var menuIdentifier: String {
        isDomain ? (wantsBlocked ? "mail.domain.block" : "mail.domain.unblock")
            : (wantsBlocked ? "mail.sender.block" : "mail.sender.unblock")
    }
    var quickIdentifier: String { wantsBlocked ? "mail.quick.block" : "mail.quick.unblock" }
}

enum MailMessageAction: CaseIterable, Equatable, Hashable, Sendable {
    case reply, showOriginal, blockSender, reportSpam

    struct Offer: Equatable {
        var canReply: Bool
        var hasOriginal: Bool
        var carriesSenderActions: Bool
        var canBlockSender: Bool
    }

    static let menu = allCases

    static func row(_ offer: Offer) -> [MailMessageAction] {
        allCases.filter { action in
            switch action {
            case .reply: return offer.canReply
            case .showOriginal: return offer.hasOriginal
            case .blockSender: return offer.carriesSenderActions && offer.canBlockSender
            case .reportSpam: return offer.carriesSenderActions
            }
        }
    }

    static func carrier(newestFirst messages: [(id: MailMessageID, senderIsMe: Bool)]) -> MailMessageID? {
        (messages.first { !$0.senderIsMe } ?? messages.first)?.id
    }
}

enum MailActionKind: Equatable, Sendable {
    case disposing
    case marking
    case anotherFeatures
}

enum MailAction: Equatable, Sendable {

    case done
    case trash
    case spam
    case move(account: String, to: MailLabelRef)
    case removeLabel(account: String, label: MailLabelRef)
    case sendAndDone
    case snooze(until: Date, ifNoReply: Bool)
    case backToInbox
    case notSpam
    case restore
    case unsnooze
    case mute
    case addToPlan
    case unsubscribe

    case toggleRead
    case toggleStar
    case label(account: String, add: [MailLabelRef], remove: [MailLabelRef])
    case notDone

    case answerInvitation

    var isIntegratedGmailAction: Bool {
        switch self {
        case .done, .trash, .spam, .move, .removeLabel, .sendAndDone, .backToInbox, .notSpam,
             .restore, .toggleRead, .toggleStar, .label, .notDone, .snooze, .unsnooze: return true
        case .mute, .addToPlan, .unsubscribe, .answerInvitation: return false
        }
    }

    var supportsWhatsApp: Bool {
        switch self {
        case .done, .notDone, .toggleRead, .snooze, .unsnooze: return true
        case .trash, .spam, .move, .removeLabel, .sendAndDone, .backToInbox, .notSpam,
             .restore, .toggleStar, .label, .mute, .addToPlan, .unsubscribe, .answerInvitation: return false
        }
    }

    var kind: MailActionKind {
        switch self {
        case .done, .trash, .spam, .move, .removeLabel, .sendAndDone, .snooze, .backToInbox,
             .notSpam, .restore, .unsnooze, .mute, .addToPlan, .unsubscribe:
            return .disposing
        case .toggleRead, .toggleStar, .label, .notDone:
            return .marking
        case .answerInvitation:
            return .anotherFeatures
        }
    }

    var key: String {
        switch self {
        case .done: return "E"
        case .trash: return "#"
        case .spam: return "!"
        case .move: return "V"
        case .removeLabel: return "Y"
        case .sendAndDone: return "⌘⇧↩"
        case .snooze: return "H"
        case .backToInbox, .notSpam, .restore, .unsnooze, .notDone: return "⇧E"
        case .mute: return "⇧M"
        case .addToPlan: return "A"
        case .unsubscribe: return "⌘U"
        case .toggleRead: return "U"
        case .toggleStar: return "S"
        case .label: return "L"
        case .answerInvitation: return "I"
        }
    }

    var isDecidedByTheModel: Bool {
        switch self {
        case .addToPlan, .unsubscribe, .answerInvitation: return false
        default: return true
        }
    }

    var isUndoable: Bool {
        switch self {
        case .unsubscribe, .answerInvitation: return false
        default: return true
        }
    }

    static func notDone(in place: MailPlace) -> MailAction {
        switch place {
        case .mailbox(.done): return .backToInbox
        case .mailbox(.spam): return .notSpam
        case .mailbox(.trash): return .restore
        case .mailbox(.snoozed): return .unsnooze
        default: return .notDone
        }
    }

    func change(for rows: [MailRow], in scope: MailScope) -> MailChange? {
        switch self {
        case .done, .sendAndDone:
            return .done
        case .trash:
            return .trash
        case .spam:
            return .spam
        case .move(let account, let label):
            return .move(account: account, to: label.id, from: Self.viewedLabel(of: account, in: scope))
        case .removeLabel(let account, let label):
            return .label(account: account, add: [], remove: [label.id])
        case .snooze(let until, let ifNoReply):
            return .snooze(until: until, ifNoReply: ifNoReply)
        case .backToInbox, .notDone:
            return .notDone
        case .notSpam:
            return .notSpam
        case .restore:
            return .restore
        case .unsnooze:
            return .unsnooze
        case .mute:
            return .mute(true)
        case .toggleRead:
            let allRead = !rows.isEmpty && rows.allSatisfy { !$0.isUnread }
            return .read(!allRead)
        case .toggleStar:
            return .star(MailStarCommand(rows).addsStar)
        case .label(let account, let add, let remove):
            return .label(account: account, add: add.map(\.id), remove: remove.map(\.id))
        case .addToPlan, .unsubscribe, .answerInvitation:
            return nil
        }
    }

    private static func viewedLabel(of account: String, in scope: MailScope) -> String? {
        if case .label(let owner, let id) = scope.place, owner == account { return id }
        return nil
    }

    func wouldChangeNothing(on row: MailRow, in scope: MailScope) -> Bool {
        switch self {
        case .move, .snooze, .sendAndDone, .toggleRead, .toggleStar, .addToPlan, .unsubscribe,
             .answerInvitation:
            return false
        case .label(_, let add, _) where !add.isEmpty:
            return false
        default:
            break
        }
        guard let change = change(for: [row], in: scope) else { return false }
        switch MailRowRules.apply(change, to: row, in: scope) {
        case .leaves:
            return false
        case .stays(var changed), .unknown(var changed):
            changed.hasPendingChange = row.hasPendingChange
            return changed == row
        }
    }
}

enum MailActions {
    struct Entry: Equatable, Sendable {
        var name: String
        var key: String
        var kind: MailActionKind
        var afterFirstRelease: Bool
    }

    private static let invoices = MailLabelRef(id: "", name: "", colorHex: nil)

    static let table: [Entry] = [
        entry("Archive", .done),
        entry("Trash", .trash),
        entry("Spam", .spam),
        entry("Move", .move(account: "", to: invoices)),
        entry("Remove this label", .removeLabel(account: "", label: invoices)),
        entry("Send and Archive", .sendAndDone),
        entry("Back to the inbox", .backToInbox),
        entry("Not spam", .notSpam),
        entry("Restore", .restore),
        entry("Snooze", .snooze(until: .distantFuture, ifNoReply: false)),
        entry("Mute", .mute, later: true),
        entry("Add to plan", .addToPlan, later: true),
        entry("Unsubscribe", .unsubscribe, later: true),
        entry("Read or unread", .toggleRead),
        entry("Star", .toggleStar),
        entry("Label", .label(account: "", add: [], remove: [])),
        entry("Move to Inbox", .notDone),
        entry("Answer an invitation", .answerInvitation, later: true),
    ]

    private static func entry(_ name: String, _ action: MailAction, later: Bool = false) -> Entry {
        Entry(name: name, key: action.key, kind: action.kind, afterFirstRelease: later)
    }
}

#endif
