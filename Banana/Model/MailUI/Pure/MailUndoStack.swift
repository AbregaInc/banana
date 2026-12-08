#if !BANANA_PUBLIC
import Foundation

struct MailUndoEntry: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case change(MailAction, MailChange)
        case send(MailDraftID, holdEnds: Date, doneSubject: String?)
        case discard(MailDraftID)
        case schedule(MailDraftID, restoreTo: Date)
    }

    var kind: Kind
    var receipt: MailReceipt
    var description: String
    var subjects: [String]
    var count: Int?
    var pushedAt: Date

    var scope: MailScope
    var cursor: MailConversationID?
    var cursorKey: MailOrderKey?
    var direction: MailDirection
    var selection: MailSelection
    var open: MailOpenConversation?
    var viewport: MailViewport?
    var rowsBefore: [MailRow]

    init(kind: Kind, receipt: MailReceipt, description: String, subjects: [String] = [],
         count: Int? = nil, pushedAt: Date = .distantPast, scope: MailScope,
         cursor: MailConversationID? = nil, cursorKey: MailOrderKey? = nil,
         direction: MailDirection = .older, selection: MailSelection = .none,
         open: MailOpenConversation? = nil, viewport: MailViewport? = nil,
         rowsBefore: [MailRow] = []) {
        self.kind = kind
        self.receipt = receipt
        self.description = description
        self.subjects = subjects
        self.count = count
        self.pushedAt = pushedAt
        self.scope = scope
        self.cursor = cursor
        self.cursorKey = cursorKey
        self.direction = direction
        self.selection = selection
        self.open = open
        self.viewport = viewport
        self.rowsBefore = rowsBefore
    }
}

enum MailUndoStep: Equatable, Sendable {
    case nothingToUndo
    case reverse(MailUndoEntry)
    case cancelSend(MailUndoEntry)
    case alreadySent(MailUndoEntry)
}

enum MailUndoOutcome: Equatable, Sendable {
    case undone(MailToast)
    case cannotBeUndone(MailToast)
    case alreadySent(MailToast)

    var toast: MailToast {
        switch self {
        case .undone(let toast), .cannotBeUndone(let toast), .alreadySent(let toast): return toast
        }
    }
}

struct MailUndoStack: Equatable, Sendable {

    static let depth = 50

    static let buttonWindow: TimeInterval = 120

    private(set) var entries: [MailUndoEntry] = []

    init() {}

    var top: MailUndoEntry? { entries.last }
    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }

    mutating func push(_ entry: MailUndoEntry, at now: Date) {
        var entry = entry
        entry.pushedAt = now
        entries.append(entry)
        if entries.count > Self.depth { entries.removeFirst(entries.count - Self.depth) }
    }

    mutating func restoreFailedUndo(_ entry: MailUndoEntry) {
        guard !entries.contains(where: { $0.receipt == entry.receipt }) else { return }
        entries.append(entry)
        entries.sort {
            if $0.pushedAt != $1.pushedAt { return $0.pushedAt < $1.pushedAt }
            return $0.receipt.sequence < $1.receipt.sequence
        }
        if entries.count > Self.depth { entries.removeFirst(entries.count - Self.depth) }
    }

    mutating func confirmedSend(_ receipt: MailReceipt, at now: Date) -> Bool {
        guard let index = entries.lastIndex(where: { $0.receipt == receipt }),
              case .send(let draft, let end, let done) = entries[index].kind else { return false }
        entries[index].kind = .send(draft, holdEnds: min(end, now), doneSubject: done)
        return done != nil
    }

    @discardableResult
    mutating func remove(receipt: MailReceipt) -> MailUndoEntry? {
        guard let index = entries.lastIndex(where: { $0.receipt == receipt }) else { return nil }
        return entries.remove(at: index)
    }

    @discardableResult
    mutating func setCount(_ count: Int, for receipt: MailReceipt) -> MailUndoEntry? {
        guard let index = entries.lastIndex(where: { $0.receipt == receipt }) else { return nil }
        if count == 0 { return entries.remove(at: index) }
        entries[index].count = count
        entries[index].description = Self.redescribe(entries[index], count: count)
        return nil
    }

    mutating func beginUndo(now: Date) -> MailUndoStep {
        guard let entry = entries.popLast() else { return .nothingToUndo }
        guard case .send(_, let holdEnds, _) = entry.kind else { return .reverse(entry) }
        return now >= holdEnds ? .alreadySent(entry) : .cancelSend(entry)
    }

    func outcome(reversing entry: MailUndoEntry, answer: MailReceipt) -> MailUndoOutcome {
        if answer.sequence == 0 || answer.count == 0 {
            return .cannotBeUndone(MailToastText.cannotBeUndone)
        }
        return .undone(MailToastText.undone(previous: top?.description))
    }

    func outcome(cancelling entry: MailUndoEntry, succeeded: Bool) -> MailUndoOutcome {
        guard succeeded else { return outcome(forAlreadySent: entry) }
        return .undone(MailToastText.undone(previous: top?.description))
    }

    func outcome(forAlreadySent entry: MailUndoEntry) -> MailUndoOutcome {
        if case .send(_, _, let doneSubject) = entry.kind {
            return .alreadySent(MailToastText.alreadySent(backInInbox: doneSubject))
        }
        return .alreadySent(MailToastText.alreadySent())
    }

    func showsUndoButton(now: Date) -> Bool {
        guard let newest = entries.last else { return false }
        return now.timeIntervalSince(newest.pushedAt) <= Self.buttonWindow
    }

    private static func redescribe(_ entry: MailUndoEntry, count: Int) -> String {
        guard case .change(let action, let change) = entry.kind else { return entry.description }
        return MailToastText.description(for: action, change: change, count: count)
    }
}

#endif
