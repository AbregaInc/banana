#if !BANANA_PUBLIC
import Foundation

extension MailRowRules {

    static func apply(_ change: MailChange, to row: MailRow, in scope: MailScope) -> Outcome {
        if let account = labelAccount(of: change), account != row.id.account {
            return .stays(row)
        }

        let changed = self.changed(row, by: change)
        if case .label(_, "UNREAD") = scope.place, !changed.isUnread {
            return .leaves(changed)
        }
        let belongs = self.belongs(after: change, in: scope.place)
        if belongs == false { return .leaves(changed) }
        guard passes(changed, scope.filters) else { return .leaves(changed) }
        return belongs == true ? .stays(changed) : .unknown(changed)
    }

    private static func labelAccount(of change: MailChange) -> String? {
        switch change {
        case .label(let account, _, _), .move(let account, _, _):
            return account
        default:
            return nil
        }
    }

    private static func changed(_ row: MailRow, by change: MailChange) -> MailRow {
        var row = row
        row.hasPendingChange = true
        switch change {
        case .done:
            row.inInbox = false
            row.isUnread = false
            if case .snoozed = row.reason { row.reason = nil }
        case .notDone, .notSpam:
            row.inInbox = true
        case .unsnooze:
            row.inInbox = true
            if case .snoozed = row.reason { row.reason = nil }
        case .trash, .spam:
            row.inInbox = false
        case .move(_, _, let from):
            row.inInbox = false
            if let from { row.labels.removeAll { $0.id == from } }
        case .restore:
            break
        case .read(let read):
            row.isUnread = !read
        case .star(let starred):
            row.isStarred = starred
        case .important(let important):
            row.isImportant = important
        case .mute(let muted):
            row.isMuted = muted
            if muted { row.inInbox = false }
        case .snooze(let until, let ifNoReply):
            row.inInbox = false
            if !outranksASnooze(row.reason) {
                row.reason = .snoozed(until: until, ifNoReply: ifNoReply)
            }
        case .label(_, _, let remove):
            row.labels.removeAll { remove.contains($0.id) }
        }
        return row
    }

    private static func outranksASnooze(_ reason: MailRowReason?) -> Bool {
        switch reason {
        case .asking, .failedToSend, .changeRefused, .held, .waitingToSend, .sending,
             .checkingSent, .scheduled, .draft:
            return true
        case nil, .backFromSnooze, .snoozed, .keptAfterRemoval:
            return false
        }
    }

    private enum PlaceKind {
        case inbox
        case done
        case labelLike
        case bin
        case snoozed
        case search
        case composed
    }

    private static func kind(of place: MailPlace) -> PlaceKind {
        switch place {
        case .split:
            return .inbox
        case .label:
            return .labelLike
        case .search:
            return .search
        case .heldRemoval:
            return .composed
        case .mailbox(let mailbox):
            switch mailbox {
            case .inbox: return .inbox
            case .done: return .done
            case .all, .sent, .starred, .important, .muted: return .labelLike
            case .trash, .spam: return .bin
            case .snoozed: return .snoozed
            case .drafts, .outbox: return .composed
            }
        }
    }

    private static func belongs(after change: MailChange, in place: MailPlace) -> Bool? {
        if case .label(_, let id) = place {
            if case .label(_, _, let remove) = change, remove.contains(id) { return false }
            if case .move(_, _, let from) = change, from == id { return false }
            let mailbox: MailMailbox?
            switch id {
            case "INBOX": mailbox = .inbox
            case "STARRED": mailbox = .starred
            case "IMPORTANT": mailbox = .important
            case "SENT": mailbox = .sent
            case "TRASH": mailbox = .trash
            case "SPAM": mailbox = .spam
            default: mailbox = nil
            }
            if let mailbox { return belongs(after: change, in: .mailbox(mailbox)) }
        }
        let kind = self.kind(of: place)
        if kind == .composed { return nil }
        let inPlace = belongs(after: change, in: place, of: kind)
        if case .split(let id) = place, inPlace == true {
            return staysInSplit(id, after: change)
        }
        return inPlace
    }

    private static func staysInSplit(_ id: String, after change: MailChange) -> Bool? {
        switch id {
        case MailSplit.calendarID:
            return true
        case MailSplit.importantID:
            if case .important(let important) = change { return important }
            return true
        case MailSplit.otherID:
            if case .important(let important) = change { return !important }
            return true
        default:
            return nil
        }
    }

    private static func belongs(after change: MailChange, in place: MailPlace,
                                of kind: PlaceKind) -> Bool? {
        switch change {
        case .done:
            switch kind {
            case .inbox, .snoozed: return false
            case .done, .labelLike, .bin: return true
            case .search, .composed: return nil
            }

        case .notDone:
            switch kind {
            case .done: return false
            case .inbox, .labelLike, .bin: return true
            case .snoozed, .search, .composed: return nil
            }

        case .trash:
            return kind == .bin ? place == .mailbox(.trash) : false

        case .spam:
            return kind == .bin ? place == .mailbox(.spam) : false

        case .restore:
            switch kind {
            case .bin: return place != .mailbox(.trash)
            case .inbox, .done, .labelLike, .snoozed: return true
            case .search, .composed: return nil
            }

        case .notSpam:
            switch kind {
            case .bin: return place != .mailbox(.spam)
            case .inbox, .done, .labelLike, .snoozed: return true
            case .search, .composed: return nil
            }

        case .read:
            return true

        case .star(let starred):
            return starred || place != .mailbox(.starred)

        case .important(let important):
            return important || place != .mailbox(.important)

        case .mute(let muted):
            if kind == .search { return nil }
            return muted ? kind != .inbox : place != .mailbox(.muted)

        case .snooze:
            switch kind {
            case .inbox: return false
            case .done, .labelLike, .bin, .snoozed: return true
            case .search, .composed: return nil
            }

        case .unsnooze:
            switch kind {
            case .done, .snoozed: return false
            case .inbox, .labelLike, .bin: return true
            case .search, .composed: return nil
            }

        case .label(_, _, let remove):
            if kind == .search { return nil }
            if case .label(_, let id) = place { return !remove.contains(id) }
            return true

        case .move(_, _, let from):
            switch kind {
            case .inbox, .snoozed: return false
            case .done, .bin: return true
            case .labelLike:
                if case .label(_, let id) = place { return id != from }
                return true
            case .search, .composed: return nil
            }
        }
    }

    private static func passes(_ row: MailRow, _ filters: Set<MailFilter>) -> Bool {
        if filters.contains(.unread), !row.isUnread { return false }
        if filters.contains(.starred), !row.isStarred { return false }
        if filters.contains(.important), !row.isImportant { return false }
        return true
    }
}

#endif
