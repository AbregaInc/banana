#if !BANANA_PUBLIC
import Foundation
import Combine

enum MailDirection: Equatable, Sendable {
    case older, newer

    var reversed: MailDirection { self == .older ? .newer : .older }
}

struct MailViewport: Equatable, Sendable {
    var firstRow: MailConversationID
    var key: MailOrderKey
    var offset: Int
    var rowsOnScreen: Int = 0
}

struct MailVisibleRows: Equatable, Sendable {
    var first: MailConversationID
    var last: MailConversationID
}

struct MailReaderFacts: Equatable, Sendable {
    var topMessage: MailMessageID?
    var offset: Int
    var newestSeen: MailMessageID?
    var hasUnseen: Bool

    static let fresh = MailReaderFacts(topMessage: nil, offset: 0, newestSeen: nil, hasUnseen: false)
}

struct MailOpenConversation: Equatable, Sendable {
    var id: MailConversationID
    var facts: MailReaderFacts
}

enum MailSelection: Equatable, Sendable {
    case none
    case rows(Set<MailConversationID>)
    case scope(MailScope, from: MailOrderKey, count: MailCount)

    var isEmpty: Bool {
        switch self {
        case .none: return true
        case .rows(let ids): return ids.isEmpty
        case .scope: return false
        }
    }
}

enum MailComposerStart: Equatable, Sendable {
    case reply, forward
}

struct MailCursorHint: Equatable, Sendable {
    var id: MailConversationID
    var key: MailOrderKey
    var direction: MailDirection
}

enum MailReversal: Equatable, Sendable {
    case refused(MailFailure)
    case notSaved(MailStoreProblem)
}

struct MailListShown {
    var rows: [MailRow]
    var dimmed: Set<MailConversationID>
    var arrivals: Int
    var total: MailCount
    var hasMore: Bool
    var stillLoading: Int
    var isRebuilding: Bool
    var remote: MailRemoteSearch?
    var coverage: MailCoverage?
    var hasDelivered: Bool
    var generation: Int
    var paging: MailPaging.Status = .hidden
    var windowBefore: MailOrderKey? = nil
    var viewKey: String? = nil
    var chatSearch: MailChatSearch? = nil

    var searchUnavailable: Bool { remote == .failed || remote == .offline }

    var searchCount: MailCount? {
        guard hasDelivered else { return nil }
        let value = max(rows.count, total.value)
        let providerHasMore: Bool
        if case .done(_, more: true)? = remote { providerHasMore = true } else { providerHasMore = false }
        let partial = total.isAtLeast || hasMore || providerHasMore || searchUnavailable || remote == .pending || chatSearch != nil
        guard value > 0 || !partial else { return nil }
        return MailCount(value: value, isAtLeast: partial)
    }

    var searchCountLabel: String? {
        guard let count = searchCount else { return nil }
        let number = MailToastText.number(count.value)
        let noun = count.value == 1 ? "result" : "results"
        return (count.isAtLeast ? "At least " : "") + "\(number) \(noun)"
    }
}

@MainActor
final class MailListFeed: ObservableObject {
    @Published fileprivate(set) var shown: MailListShown

    fileprivate init(_ shown: MailListShown) {
        self.shown = shown
    }
}

enum MailMarkChange: Equatable, Sendable {
    case cursor(from: MailConversationID?, to: MailConversationID?)
    case selection(added: Set<MailConversationID>, removed: Set<MailConversationID>)
}

struct MailPerformRequest: Equatable, Sendable {
    var token: UInt64
    var action: MailAction?
    var change: MailChange
    var target: MailTarget
    var isUndoable: Bool
}

enum MailListEffect: Equatable, Sendable {
    case perform(MailPerformRequest)
    case pushUndo(MailUndoEntry)
    case settled(MailUndoEntry)
    case toast(MailToast)
    case open(MailConversationID, composer: MailComposerStart?, at: MailReaderFacts?)
    case close
    case reveal(MailConversationID, beyond: MailDirection?)
    case scrollToTop
    case scrollPage(MailDirection)
    case restoreViewport(MailViewport)
    case markReadAfter(MailConversationID, delay: TimeInterval)
    case growTo(limit: Int)
    case moveWindow(before: MailOrderKey?, limit: Int)
    case askGmail
    case checkNow
    case leaveSearch
    case clearFilters
}

enum MailListInput {

    case snapshot(MailListSnapshot, answersEntry: Bool = false, answersRequest: Bool = false)
    case checkFinished
    case performed(token: UInt64, MailReceipt)
    case reverted(MailUndoEntry, MailReversal)
    case idle
    case firstRowOnScreen(Bool)
    case scrolled(MailViewport)
    case pagedTo(MailVisibleRows)
    case reader(MailReaderFacts)
    case readDelayElapsed(MailConversationID)
    case keptRead(MailConversationID)
    case reading(MailConversationID)
    case dropLeavingKept

    case enter
    case leave
    case refresh
    case move(MailDirection)
    case jumpToOldest, jumpToNewest
    case page(MailDirection)
    case place(MailConversationID)
    case open(MailConversationID?)
    case openExternal(MailConversationID)
    case openDraft(row: MailConversationID, reading: MailConversationID)
    case openAndReply(MailComposerStart)
    case close
    case step(MailDirection)
    case toggleSelected(MailConversationID?)
    case extendSelection(MailDirection)
    case selectFromHere, selectAll
    case clearSelection
    case back
    case act(MailAction, on: MailConversationID?)
    case actOnRow(MailAction, MailRow)
    case actOnMessage(MailAction, message: MailMessageID, conversation: MailConversationID, advance: Bool)
    case chipUsed
    case restore(MailUndoEntry, through: UInt64)
    case retryPaging
    case searchMoreChats

    fileprivate var isThePersons: Bool {
        switch self {
        case .snapshot, .checkFinished, .performed, .reverted, .idle, .firstRowOnScreen, .reader,
             .readDelayElapsed, .keptRead, .reading:
            return false
        default:
            return true
        }
    }

    fileprivate var movesTheCursorByChoice: Bool {
        switch self {
        case .move, .step, .extendSelection, .jumpToOldest, .jumpToNewest, .place,
             .open, .openDraft, .openAndReply, .act, .actOnRow, .actOnMessage, .restore:
            return true
        default:
            return false
        }
    }

    fileprivate var endsARun: Bool {
        switch self {
        case .extendSelection, .scrolled, .pagedTo: return false
        default: return isThePersons
        }
    }
}

@MainActor
final class MailListModel {

    static let readDelay: TimeInterval = 0.4
    static let growMargin = MailPaging.minimumLead

    let scope: MailScope
    let list: MailListFeed

    var markChanges: AnyPublisher<MailMarkChange, Never> { marks.eraseToAnyPublisher() }

    private(set) var rows: [MailRow] = []
    private(set) var direction: MailDirection = .older
    private(set) var open: MailOpenConversation?
    private(set) var arrivals = 0
    private(set) var isIdle = true
    private(set) var firstRowIsOnScreen = true
    private(set) var viewport: MailViewport?
    private(set) var appliedThrough: UInt64 = 0
    private(set) var limit = MailTuning.listStep
    let cap: Int
    private(set) var windowBefore: MailOrderKey?
    private(set) var cursorChangeDefersPane = false
    private(set) var cursorWasChosen = false
    var windowScope: MailScope {
        var window = scope
        window.before = windowBefore
        return window
    }
    private(set) var cursorID: MailConversationID?

    var cursor: MailConversationID? {
        cursorIndex() == nil ? nil : cursorID
    }

    var selection: MailSelection {
        if let scopeSelection {
            return .scope(scope, from: scopeSelection.from, count: scopeSelection.count)
        }
        let ids = selectedRowIDs()
        return ids.isEmpty ? .none : .rows(ids)
    }

    var selectedIDs: Set<MailConversationID> {
        guard let scopeSelection else { return selectedRowIDs() }
        return Set(rows.lazy.filter { $0.key <= scopeSelection.from }.map(\.id))
    }

    func isSelected(_ row: MailRow) -> Bool {
        if let scopeSelection { return row.key <= scopeSelection.from }
        if selectionBase.contains(row.id) { return true }
        guard runAnchor != nil, let anchor = runAnchorIndex() else { return false }
        let other = cursorIndex() ?? anchor
        let low = min(rows[anchor].key, rows[other].key)
        let high = max(rows[anchor].key, rows[other].key)
        return row.key >= low && row.key <= high
    }

    func isSelected(_ id: MailConversationID) -> Bool {
        guard let row = rows.first(where: { $0.id == id }) else { return false }
        return isSelected(row)
    }

    func isDimmed(_ id: MailConversationID) -> Bool { kept[id]?.isDimmed == true }

    var keptIDs: Set<MailConversationID> { Set(kept.keys) }

    var hasWaitingReading: Bool { pending != nil }

    var isAwaitingCheck: Bool { awaitingCheck }

    var rowsInNewestReading: Int { readingCount }

    var cursorConversation: MailConversationID? {
        cursorIsOutsideWindow ? cursorID : cursor
    }

    func canStep(_ direction: MailDirection) -> Bool {
        open != nil && !openIsExternal && neighbour(of: cursorKey, in: direction) != nil
    }

    func neighbourID(of id: MailConversationID, _ direction: MailDirection) -> MailConversationID? {
        if open?.id == id {
            guard !openIsExternal else { return nil }
            return neighbour(of: cursorKey, in: direction).map { rows[$0].id }
        }
        guard let index = indexOf(id) else { return nil }
        let next = direction == .older ? index + 1 : index - 1
        return rows.indices.contains(next) ? rows[next].id : nil
    }


    private let marks = PassthroughSubject<MailMarkChange, Never>()
    private let deviceName: String
    private let timePhrase: (Date) -> String

    private struct Meta: Equatable {
        var total = MailCount(value: 0, isAtLeast: false)
        var hasMore = false
        var stillLoading = 0
        var isRebuilding = false
        var remote: MailRemoteSearch?
        var coverage: MailCoverage?
        var delivered = false
        var chatSearch: MailChatSearch?
    }
    private var meta = Meta()
    private var hasHadAReading = false

    private var latest: MailListSnapshot?
    private var readingCount: Int { latest?.rows.count ?? 0 }
    private var pending: MailListSnapshot?
    private enum KeptState {
        case checking
        case leaving
        case dimmed
        case readingSearchMatch
        case readSearchMatch

        var isDimmed: Bool { self == .dimmed || self == .readSearchMatch }
        var holdsSearchMatch: Bool { self == .readingSearchMatch || self == .readSearchMatch }
    }

    private var kept: [MailConversationID: KeptState] = [:]
    private var beingRead: MailConversationID?
    private var placesCursorByChoice = false
    private var unresolved: Set<MailConversationID> = []

    private var cursorKey: MailOrderKey?
    private var cursorIndexCache: Int?
    private var hint: MailCursorHint?
    private let cursorWasCarried: Bool
    private var visited = false
    private var openSubject: String?
    private var openIsExternal = false

    private var awaitingCheck = false

    private var selectionBase: Set<MailConversationID> = []
    private var runAnchor: MailConversationID?
    private var runAnchorKey: MailOrderKey?
    private var scopeSelection: (from: MailOrderKey, count: MailCount)?

    private struct InFlight {
        var entry: MailUndoEntry?
        var action: MailAction?
        var change: MailChange
        var viaMessage = false
    }
    private var inFlight: [UInt64: InFlight] = [:]
    private var nextToken: UInt64 = 1

    private var dirty = false
    private var generation = 0

    private var windowTrail: [MailOrderKey?] = []
    private var requestInFlight = false
    private var adoptingFrom: MailOrderKey??
    private var toTopAfterWindow = false
    private var edge: MailPaging.Edge = .idle
    private var cursorMovedLast = false
    private var cursorIsOutsideWindow = false
    private var shownWindow: MailOrderKey?
    private var publishedWindow: MailOrderKey?
    private var currentViewKey: String?
    private var publishedViewKey: String?
    private var publishedPaging = MailPaging.Status.hidden
    private var askedEdge = false
    private var hasPaged: Bool {
        limit > MailTuning.listStep || windowBefore != nil || !windowTrail.isEmpty || askedEdge
    }

    init(scope: MailScope, carrying hint: MailCursorHint? = nil, deviceName: String,
         cap: Int = MailTuning.listCap, timePhrase: @escaping (Date) -> String) {
        self.scope = scope
        self.cap = max(MailTuning.listStep, cap)
        self.windowBefore = scope.before
        self.shownWindow = scope.before
        self.publishedWindow = scope.before
        self.hint = hint
        self.cursorWasCarried = hint != nil
        self.deviceName = deviceName
        self.timePhrase = timePhrase
        self.list = MailListFeed(MailListShown(
            rows: [], dimmed: [], arrivals: 0, total: MailCount(value: 0, isAtLeast: false),
            hasMore: false, stillLoading: 0, isRebuilding: false, remote: nil, coverage: nil,
            hasDelivered: false, generation: 0, windowBefore: scope.before))
    }

    @discardableResult
    func handle(_ input: MailListInput) -> [MailListEffect] {
        var fx: [MailListEffect] = []
        if input.isThePersons { isIdle = false }
        if input.endsARun { endRun() }
        switch input {
        case .scrolled, .pagedTo: cursorMovedLast = false
        case .move, .step, .jumpToOldest, .jumpToNewest, .place, .extendSelection: cursorMovedLast = true
        default: break
        }
        switch input {
        case .move, .extendSelection: cursorChangeDefersPane = true
        default: cursorChangeDefersPane = false
        }
        placesCursorByChoice = input.movesTheCursorByChoice
        defer {
            cursorChangeDefersPane = false
            placesCursorByChoice = false
        }

        switch input {
        case .snapshot(let snapshot, let answersEntry, let answersRequest):
            receive(snapshot, answersEntry: answersEntry, answersRequest: answersRequest, &fx)
        case .checkFinished: awaitingCheck = false
        case .performed(let token, let receipt): performed(token, receipt, &fx)
        case .reverted(let entry, let why): reverted(entry, why, &fx)
        case .idle: becameIdle()
        case .firstRowOnScreen(let on): firstRowOnScreenChanged(on)
        case .scrolled(let viewport): self.viewport = viewport
        case .pagedTo(let visible): pagedTo(visible)
        case .reader(let facts): readerSaid(facts, &fx)
        case .readDelayElapsed(let id): readDelayElapsed(id, &fx)
        case .keptRead(let id):
            if let index = indexOf(id), rows[index].isUnread {
                markReadInPlace(id)
            }
        case .reading(let id):
            if cursorID == id || open?.id == id { beingRead = id }
        case .dropLeavingKept:
            dropLeavingKeptRows(except: nil)

        case .enter: enter(&fx)
        case .leave: leave()
        case .refresh: refresh(&fx)
        case .move(let direction): move(direction, &fx)
        case .jumpToOldest: jumpToOldest(&fx)
        case .jumpToNewest: jumpToNewest(&fx)
        case .page(let direction): fx.append(.scrollPage(direction))
        case .place(let id): place(id)
        case .open(let id): openConversation(id, composer: nil, &fx)
        case .openExternal(let id): openExternalConversation(id, &fx)
        case .openDraft(let row, let reading): openConversation(row, reading: reading, composer: nil, &fx)
        case .openAndReply(let start): openAndReply(start, &fx)
        case .close: closeConversation(&fx)
        case .step(let direction): step(direction, &fx)
        case .toggleSelected(let id): toggleSelected(id)
        case .extendSelection(let direction): extendSelection(direction, &fx)
        case .selectFromHere: selectByScope(fromCursor: true)
        case .selectAll: selectByScope(fromCursor: false)
        case .clearSelection: clearSelection()
        case .back: back(&fx)
        case .act(let action, let id): act(action, on: id, &fx)
        case .actOnRow(let action, let row): act(action, on: row.id, &fx, displayed: row)
        case .actOnMessage(let action, let message, let conversation, let advance):
            act(action, on: conversation, &fx, message: message, advance: advance)
        case .chipUsed: chipUsed(&fx)
        case .restore(let entry, let through): restore(entry, through: through, &fx)
        case .retryPaging: retryPaging(&fx)
        case .searchMoreChats:
            if scope.isSearching, meta.chatSearch == .more, !requestInFlight, limit < cap {
                meta.chatSearch = .checking
                dirty = true
                grow(to: min(cap, limit + MailTuning.listStep), &fx)
            }
        }

        ensureACursor()
        pageIfNeeded(&fx)
        commit()
        return fx
    }

    private func ensureACursor() {
        guard open == nil else { return }
        if cursorIsOutsideWindow {
            if cursorIndex() != nil { cursorIsOutsideWindow = false } else if cursorID != nil { return }
        }
        if rows.isEmpty {
            if cursorID != nil { moveCursor(to: nil) }
            cursorKey = nil
            return
        }
        guard cursorID == nil || cursorIndex() == nil else { return }
        let nearest = cursorKey.flatMap { successor(of: $0, presentAt: nil, excluding: [])?.id }
        moveCursor(to: nearest ?? rows[0].id)
    }

    private func receive(_ snapshot: MailListSnapshot, answersEntry: Bool, answersRequest: Bool,
                         _ fx: inout [MailListEffect]) {
        guard snapshot.scope == windowScope, snapshot.appliedThrough >= appliedThrough else { return }
        appliedThrough = snapshot.appliedThrough
        latest = snapshot
        updateMeta(snapshot)
        if answersRequest || snapshot.rows.count >= limit || adoptingFrom != nil { requestInFlight = false }
        if snapshot.remote == .failed { edge = .failed }
        else if snapshot.remote != .pending { edge = .idle }
        guard hasHadAReading else {
            adoptingFrom = nil
            firstReading(snapshot)
            reconcileOpenAfterRowsChanged(&fx)
            return
        }
        if let from = adoptingFrom {
            adoptingFrom = nil
            adoptWindow(snapshot, from: from)
            if toTopAfterWindow {
                toTopAfterWindow = false
                direction = .older
                if let first = rows.first { moveCursor(to: first.id, at: 0) }
                fx.append(.scrollToTop)
            }
        }
        if snapshot.viewKey != currentViewKey {
            replaceView(with: snapshot, &fx)
            reconcileOpenAfterRowsChanged(&fx)
            return
        }
        let free = isIdle || open != nil || awaitingCheck || answersEntry || (snapshot.forcesStructureMerge == true)
        let openedMissingFromRows = openIsExternal && (open.map { current in
            snapshot.rows.contains { $0.id == current.id }
        } ?? false)
        let topShowing = answersEntry ? viewportIsAtTop : (firstRowIsOnScreen || openedMissingFromRows)
        merge(snapshot, structure: free, top: free && topShowing)
        reconcileOpenAfterRowsChanged(&fx)
    }

    private func replaceView(with snapshot: MailListSnapshot, _ fx: inout [MailListEffect]) {
        currentViewKey = snapshot.viewKey
        pending = nil
        kept = [:]
        beingRead = nil
        unresolved = []
        direction = .older
        viewport = nil
        firstRowIsOnScreen = true
        cursorIsOutsideWindow = false
        setArrivals(0)
        changeSelection {
            selectionBase = []
            scopeSelection = nil
            runAnchor = nil
            runAnchorKey = nil
        }
        rows = snapshot.rows
        dirty = true
        if windowBefore != nil {
            windowTrail.removeAll()
            limit = MailTuning.listStep
            toTopAfterWindow = true
            moveWindow(to: nil, &fx)
        }
        if open == nil {
            moveCursor(to: rows.first?.id, at: rows.isEmpty ? nil : 0)
        }
        fx.append(.scrollToTop)
    }

    private func updateMeta(_ snapshot: MailListSnapshot) {
        let new = Meta(total: snapshot.total, hasMore: snapshot.hasMore,
                       stillLoading: snapshot.stillLoading, isRebuilding: snapshot.isRebuilding,
                       remote: snapshot.remote, coverage: snapshot.coverage, delivered: true,
                       chatSearch: snapshot.chatSearch)
        if new != meta {
            meta = new
            dirty = true
        }
    }

    private func firstReading(_ snapshot: MailListSnapshot) {
        hasHadAReading = true
        currentViewKey = snapshot.viewKey
        rows = snapshot.rows
        dirty = true
        if let hint {
            self.hint = nil
            direction = hint.direction
            if let index = indexOf(hint.id) {
                moveCursor(to: rows[index].id, at: index)
            } else if let successor = successor(of: hint.key, presentAt: nil, excluding: []) {
                moveCursor(to: successor.id)
            }
        }
        if cursorID == nil, let first = rows.first { moveCursor(to: first.id, at: 0) }
    }

    private func merge(_ snapshot: MailListSnapshot, structure: Bool, top: Bool) {
        keepWhatIsBeingRead(absentFrom: snapshot)
        if kept.isEmpty, unresolved.isEmpty, snapshot.rows.count == rows.count,
           sameOrder(snapshot.rows) {
            if snapshot.rows != rows {
                rows = snapshot.rows
                dirty = true
                refreshCursorKey()
            }
            pending = nil
            setArrivals(0)
            return
        }

        var indexInReading = [MailConversationID: Int](minimumCapacity: snapshot.rows.count)
        for (index, row) in snapshot.rows.enumerated() where indexInReading[row.id] == nil {
            indexInReading[row.id] = index
        }

        if !kept.isEmpty {
            for (id, state) in Array(kept) {
                if indexInReading[id] != nil {
                    kept[id] = nil
                    if state.isDimmed { dirty = true }
                } else if !state.isDimmed {
                    kept[id] = state.holdsSearchMatch ? .readSearchMatch : .dimmed
                    dirty = true
                }
            }
        }

        if !unresolved.isEmpty {
            endRun()
            let before = rows.count
            rows.removeAll { unresolved.contains($0.id) && indexInReading[$0.id] == nil }
            unresolved.removeAll()
            if rows.count != before {
                dirty = true
                rowsLeft()
            }
        }

        let above = arrivalIDs(in: snapshot)
        let hold = top ? [] : above
        let (candidate, cursorHeld) = makeCandidate(snapshot, indexInReading, hold: hold)

        if sameIDs(candidate) || structure {
            let same = sameIDs(candidate)
            if !same { endRun() }
            if !same || candidate != rows {
                rows = candidate
                dirty = true
            }
            if !same { rowsLeft() } else { refreshCursorKey() }
            pending = (hold.isEmpty && !cursorHeld) ? nil : snapshot
            setArrivals(hold.count)
        } else {
            for index in rows.indices {
                guard let at = indexInReading[rows[index].id] else { continue }
                var row = snapshot.rows[at]
                row.key = rows[index].key
                if row != rows[index] {
                    rows[index] = row
                    dirty = true
                }
            }
            appendRowsBelowTheLast(of: candidate)
            let everythingIsIn = sameIDs(candidate) && !cursorHeld && hold.isEmpty
            pending = everythingIsIn ? nil : snapshot
            setArrivals(above.count)
        }
    }

    private func sameOrder(_ other: [MailRow]) -> Bool {
        for index in rows.indices where rows[index].id != other[index].id { return false }
        return true
    }

    private func sameIDs(_ other: [MailRow]) -> Bool {
        other.count == rows.count && sameOrder(other)
    }

    private func appendRowsBelowTheLast(of candidate: [MailRow]) {
        guard let lastKey = rows.last?.key else { return }
        var start = candidate.count
        while start > 0, candidate[start - 1].key < lastKey { start -= 1 }
        guard start < candidate.count else { return }
        let present = Set(rows.lazy.map(\.id))
        let tail = candidate[start...].filter { !present.contains($0.id) }
        guard !tail.isEmpty else { return }
        rows.append(contentsOf: tail)
        dirty = true
    }

    private func arrivalIDs(in snapshot: MailListSnapshot) -> Set<MailConversationID> {
        guard let first = rows.first else { return Set(snapshot.rows.lazy.map(\.id)) }
        var ids = Set<MailConversationID>()
        for row in snapshot.rows {
            guard row.key > first.key else { break }
            if row.id != first.id { ids.insert(row.id) }
        }
        return ids
    }

    private func makeCandidate(_ snapshot: MailListSnapshot,
                               _ indexInReading: [MailConversationID: Int],
                               hold: Set<MailConversationID>) -> (rows: [MailRow], cursorHeld: Bool) {
        var frozen: [MailConversationID: MailOrderKey] = [:]
        var cursorHeld = false
        let handOnList = !isIdle && open == nil
        if handOnList, let id = cursorID, let current = cursorIndex(), let at = indexInReading[id],
           snapshot.rows[at].key != rows[current].key {
            frozen[id] = rows[current].key
            cursorHeld = true
        }
        if !hold.isEmpty {
            for row in rows where hold.contains(row.id) { frozen[row.id] = row.key }
        }

        var base: [MailRow] = []
        base.reserveCapacity(snapshot.rows.count)
        for row in snapshot.rows where frozen[row.id] == nil && !hold.contains(row.id) {
            base.append(row)
        }

        var extras: [MailRow] = []
        for (id, key) in frozen {
            guard let at = indexInReading[id] else { continue }
            var row = snapshot.rows[at]
            row.key = key
            extras.append(row)
        }
        if !kept.isEmpty {
            for row in rows where kept[row.id] != nil && indexInReading[row.id] == nil {
                extras.append(row)
            }
        }
        guard !extras.isEmpty else { return (base, cursorHeld) }
        extras.sort { $0.key > $1.key }
        return (Self.merged(base, extras), cursorHeld)
    }

    private static func merged(_ base: [MailRow], _ extras: [MailRow]) -> [MailRow] {
        var out: [MailRow] = []
        out.reserveCapacity(base.count + extras.count)
        var next = 0
        for row in base {
            while next < extras.count, extras[next].key > row.key {
                out.append(extras[next])
                next += 1
            }
            out.append(row)
        }
        out.append(contentsOf: extras[next...])
        return out
    }

    private func setArrivals(_ count: Int) {
        if arrivals != count {
            arrivals = count
            dirty = true
        }
    }

    private func becameIdle() {
        isIdle = true
        awaitingCheck = false
        if let pending { merge(pending, structure: true, top: firstRowIsOnScreen) }
    }

    private func firstRowOnScreenChanged(_ on: Bool) {
        firstRowIsOnScreen = on
        if on, isIdle, let pending { merge(pending, structure: true, top: true) }
    }

    private func chipUsed(_ fx: inout [MailListEffect]) {
        if let pending { merge(pending, structure: true, top: true) }
        fx.append(.scrollToTop)
    }

    private func takeInWhatWaited() {
        if let pending { merge(pending, structure: true, top: firstRowIsOnScreen) }
    }

    private func indexOf(_ id: MailConversationID) -> Int? {
        rows.firstIndex { $0.id == id }
    }

    private func indexByKey(_ key: MailOrderKey) -> Int? {
        let older = firstIndexOlder(than: key)
        return older > 0 && rows[older - 1].key == key ? older - 1 : nil
    }

    private func cursorIndex() -> Int? {
        guard let id = cursorID else { return nil }
        if let cached = cursorIndexCache, cached < rows.count, rows[cached].id == id { return cached }
        guard let found = indexOf(id) else { return nil }
        cursorIndexCache = found
        return found
    }

    private func refreshCursorKey() {
        if let index = cursorIndex() { cursorKey = rows[index].key }
    }

    private func moveCursor(to id: MailConversationID?, at index: Int? = nil, keepingPlace: Bool = false) {
        let old = cursorID
        cursorID = id
        cursorIsOutsideWindow = false
        if let id {
            let found = index ?? indexOf(id)
            cursorIndexCache = found
            if let found { cursorKey = rows[found].key }
        } else {
            if !keepingPlace { cursorKey = nil }
            cursorIndexCache = nil
        }
        if old != id { beingRead = nil }
        let wasChosen = cursorWasChosen
        if id == nil {
            cursorWasChosen = false
        } else if old != id {
            cursorWasChosen = placesCursorByChoice
        }
        if old != id || wasChosen != cursorWasChosen { marks.send(.cursor(from: old, to: id)) }
    }

    private func chooseCursorRow() {
        guard let id = cursorID, !cursorWasChosen else { return }
        cursorWasChosen = true
        marks.send(.cursor(from: id, to: id))
    }

    private func keepWhatIsBeingRead(absentFrom snapshot: MailListSnapshot) {
        guard let id = beingRead, kept[id] == nil, let index = indexOf(id),
              !snapshot.rows.contains(where: { $0.id == id })
        else { return }
        rows[index].isUnread = false
        kept[id] = holdsOpenedSearchMatches ? .readSearchMatch : .dimmed
        dirty = true
    }

    private func rowsLeft() {
        if let id = cursorID {
            if let index = indexOf(id) {
                cursorIndexCache = index
                cursorKey = rows[index].key
                cursorIsOutsideWindow = false
            } else if cursorIsOutsideWindow {
            } else if open?.id == id {
            } else if let place = cursorKey {
                moveCursor(to: successor(of: place, presentAt: nil, excluding: [])?.id)
            } else {
                moveCursor(to: nil)
            }
        }
        if cursorID == nil, open == nil, let first = rows.first { moveCursor(to: first.id, at: 0) }

        pruneSelection()
        pruneKept()
    }

    private func pruneKept() {
        guard !kept.isEmpty else { return }
        let present = Set(rows.lazy.map(\.id))
        for id in Array(kept.keys) where !present.contains(id) { kept[id] = nil }
    }

    private func pruneSelection() {
        if !selectionBase.isEmpty {
            let present = Set(rows.lazy.map(\.id))
            let gone = selectionBase.subtracting(present)
            if !gone.isEmpty {
                selectionBase.subtract(gone)
                marks.send(.selection(added: [], removed: gone))
            }
        }
        if let anchor = runAnchor, indexOf(anchor) == nil {
            runAnchor = nil
            runAnchorKey = nil
        }
    }

    private func firstIndexOlder(than key: MailOrderKey) -> Int {
        var low = 0
        var high = rows.count
        while low < high {
            let mid = (low + high) / 2
            if rows[mid].key < key { high = mid } else { low = mid + 1 }
        }
        return low
    }

    private func neighbour(of place: MailOrderKey?, in direction: MailDirection) -> Int? {
        guard let place else { return nil }
        let index: Int
        if let current = cursorIndex(), rows[current].key == place {
            index = direction == .older ? current + 1 : current - 1
        } else {
            let older = firstIndexOlder(than: place)
            index = direction == .older ? older : older - 1
        }
        return rows.indices.contains(index) ? index : nil
    }

    private struct Successor {
        var id: MailConversationID
        var inTravelDirection: Bool
    }

    private func successor(of place: MailOrderKey, presentAt: Int?,
                           excluding targets: Set<MailConversationID>) -> Successor? {
        let olderFrom: Int
        let newerFrom: Int
        if let presentAt {
            olderFrom = presentAt
            newerFrom = presentAt
        } else {
            olderFrom = firstIndexOlder(than: place)
            newerFrom = olderFrom - 1
        }
        func nearest(older: Bool) -> Int? {
            if older {
                var index = olderFrom
                while index < rows.count {
                    if !targets.contains(rows[index].id) { return index }
                    index += 1
                }
            } else {
                var index = newerFrom
                while index >= 0 {
                    if !targets.contains(rows[index].id) { return index }
                    index -= 1
                }
            }
            return nil
        }
        if let index = nearest(older: direction == .older) {
            return Successor(id: rows[index].id, inTravelDirection: true)
        }
        if let index = nearest(older: direction != .older) {
            return Successor(id: rows[index].id, inTravelDirection: false)
        }
        return nil
    }

    private func move(_ direction: MailDirection, _ fx: inout [MailListEffect]) {
        if open != nil { return step(direction, &fx) }
        guard let current = cursorIndex() else {
            guard cursorIsOutsideWindow, !rows.isEmpty else { return }
            let at = viewport.flatMap { indexByKey($0.key) } ?? 0
            let targetID = rows[at].id
            let index = dropLeavingKeptRows(except: targetID) ? indexOf(targetID) : at
            guard let index else { return }
            moveCursor(to: targetID, at: index)
            fx.append(.reveal(targetID, beyond: nil))
            return
        }
        let target = direction == .older ? current + 1 : current - 1
        guard rows.indices.contains(target) else { return }
        let targetID = rows[target].id
        self.direction = direction
        let newIndex = dropLeavingKeptRows(except: targetID) ? indexOf(targetID) : target
        guard let newIndex else { return }
        moveCursor(to: targetID, at: newIndex)
        fx.append(.reveal(targetID, beyond: direction))
    }

    private func jumpToOldest(_ fx: inout [MailListEffect]) {
        guard open == nil, let last = rows.last else { return }
        direction = .older
        moveCursor(to: last.id, at: rows.count - 1)
        fx.append(.reveal(last.id, beyond: nil))
    }

    private func jumpToNewest(_ fx: inout [MailListEffect]) {
        guard open == nil else { return }
        if windowBefore != nil {
            windowTrail.removeAll()
            limit = MailTuning.listStep
            toTopAfterWindow = true
            moveWindow(to: nil, &fx)
            return
        }
        if let pending { merge(pending, structure: true, top: true) }
        direction = .older
        if let first = rows.first { moveCursor(to: first.id, at: 0) }
        fx.append(.scrollToTop)
    }

    private func pagedTo(_ visible: MailVisibleRows) {
        guard open == nil, let firstIndex = indexOf(visible.first), let lastIndex = indexOf(visible.last),
              let current = cursorIndex(), current < firstIndex || current > lastIndex
        else { return }
        moveCursor(to: visible.first, at: firstIndex)
    }

    private func place(_ id: MailConversationID) {
        guard open == nil, let initial = indexOf(id) else { return }
        let index = dropLeavingKeptRows(except: id) ? indexOf(id) : initial
        guard let index else { return }
        moveCursor(to: id, at: index)
        chooseCursorRow()
    }

    private func openConversation(_ id: MailConversationID?, reading: MailConversationID? = nil, composer: MailComposerStart?,
                                  _ fx: inout [MailListEffect]) {
        guard let target = id ?? cursorID, let initial = indexOf(target) else { return }
        let index = dropLeavingKeptRows(except: target) ? indexOf(target) : initial
        guard let index else { return }
        if cursorID != target { moveCursor(to: target, at: index) }
        chooseCursorRow()
        let conversation = reading ?? target
        open = MailOpenConversation(id: conversation, facts: .fresh)
        openSubject = rows[index].subject
        openIsExternal = false
        fx.append(.open(conversation, composer: composer, at: nil))
        if rows[index].isUnread { fx.append(.markReadAfter(conversation, delay: Self.readDelay)) }
        takeInWhatWaited()
    }

    private func openExternalConversation(_ id: MailConversationID, _ fx: inout [MailListEffect]) {
        if indexOf(id) != nil {
            openConversation(id, composer: nil, &fx)
            return
        }
        open = MailOpenConversation(id: id, facts: .fresh)
        openSubject = nil
        openIsExternal = true
        fx.append(.open(id, composer: nil, at: nil))
    }

    private func reconcileOpenAfterRowsChanged(_ fx: inout [MailListEffect]) {
        guard openIsExternal, let current = open, let index = indexOf(current.id) else { return }
        openIsExternal = false
        if cursorID != current.id { moveCursor(to: current.id, at: index) }
        if openSubject == nil { openSubject = rows[index].subject }
        if rows[index].isUnread { fx.append(.markReadAfter(current.id, delay: Self.readDelay)) }
    }

    private func openAndReply(_ start: MailComposerStart, _ fx: inout [MailListEffect]) {
        guard open == nil, selection.isEmpty else { return }
        openConversation(nil, composer: start, &fx)
    }

    func transferReader(_ id: MailConversationID, toPane: Bool) -> Bool {
        guard !id.isWhatsApp, cursorConversation == id, selection.isEmpty,
              let index = indexOf(id), !openIsExternal else { return false }
        if toPane {
            guard open?.id == id else { return false }
            open = nil
            openSubject = nil
        } else {
            guard open == nil else { return false }
            open = MailOpenConversation(id: id, facts: .fresh)
            openSubject = rows[index].subject
        }
        chooseCursorRow()
        commit()
        return true
    }

    private func closeConversation(_ fx: inout [MailListEffect]) {
        guard open != nil else { return }
        open = nil
        openSubject = nil
        openIsExternal = false
        fx.append(.close)
        if cursorIndex() == nil, let place = cursorKey {
            moveCursor(to: successor(of: place, presentAt: nil, excluding: [])?.id)
        }
        if let viewport { fx.append(.restoreViewport(resolved(viewport))) }
        if let id = cursorID { fx.append(.reveal(id, beyond: nil)) }
    }

    private func step(_ direction: MailDirection, _ fx: inout [MailListEffect]) {
        guard open != nil, !openIsExternal, let index = neighbour(of: cursorKey, in: direction) else { return }
        self.direction = direction
        let id = rows[index].id
        let newIndex = dropLeavingKeptRows(except: id) ? indexOf(id) : index
        guard let newIndex else { return }
        moveCursor(to: id, at: newIndex)
        self.open = MailOpenConversation(id: id, facts: .fresh)
        openSubject = rows[newIndex].subject
        openIsExternal = false
        fx.append(.open(id, composer: nil, at: nil))
        if rows[newIndex].isUnread { fx.append(.markReadAfter(id, delay: Self.readDelay)) }
        fx.append(.reveal(id, beyond: direction))
        takeInWhatWaited()
    }

    private func readerSaid(_ facts: MailReaderFacts, _ fx: inout [MailListEffect]) {
        guard let current = open else { return }
        open?.facts = facts
        if current.facts.hasUnseen, !facts.hasUnseen, let index = indexOf(current.id),
           rows[index].isUnread {
            fx.append(.markReadAfter(current.id, delay: Self.readDelay))
        }
    }

    private var holdsOpenedSearchMatches: Bool {
        guard case .search(let expression) = scope.place else { return false }
        return scope.filters.contains(.unread) ||
            LiveFilter.fromSearchExpression(expression, scope: "mail")?.terms.contains { $0.field == "unread" && $0.value == "true" } == true
    }

    private func markReadInPlace(_ id: MailConversationID) {
        applyToRows(.read(true), ids: [id], disposing: false)
        if holdsOpenedSearchMatches { kept[id] = .readingSearchMatch }
    }

    private func readDelayElapsed(_ id: MailConversationID, _ fx: inout [MailListEffect]) {
        guard let open, open.id == id, let index = indexOf(id), rows[index].isUnread else { return }
        let change = MailChange.read(true)
        var target = MailTarget.asShown([rows[index]])
        if open.facts.hasUnseen, let seen = open.facts.newestSeen {
            target = .message(seen)
        } else {
            markReadInPlace(id)
        }
        let token = nextToken
        nextToken += 1
        inFlight[token] = InFlight(entry: nil, action: nil, change: change)
        fx.append(.perform(MailPerformRequest(token: token, action: nil, change: change,
                                              target: target, isUndoable: false)))
    }

    private func enter(_ fx: inout [MailListEffect]) {
        let returning = visited
        visited = true
        direction = .older
        dropKeptRows(preservingSearch: true)
        if let pending { merge(pending, structure: true, top: viewportIsAtTop) }
        if returning {
            if let viewport {
                fx.append(.restoreViewport(resolved(viewport)))
            } else if let id = cursorID, cursorIndex() != nil {
                fx.append(.reveal(id, beyond: nil))
            }
        } else if cursorWasCarried {
            if let id = cursorID, cursorIndex() != nil { fx.append(.reveal(id, beyond: nil)) }
        } else {
            if let first = rows.first { moveCursor(to: first.id, at: 0) }
            if let viewport { fx.append(.restoreViewport(resolved(viewport))) } else { fx.append(.scrollToTop) }
        }
    }

    func screenRows(lead: Int = 10, minimumScreen: Int = 8) -> [MailConversationID] {
        guard !rows.isEmpty else { return [] }
        let start = viewport.flatMap { place in rows.firstIndex { $0.id == place.firstRow } } ?? 0
        let end = min(rows.count, start + max(viewport?.rowsOnScreen ?? 0, minimumScreen))
        var ids = rows[start..<end].map(\.id)
        if direction == .older { ids += rows[end..<min(rows.count, end + lead)].map(\.id) }
        else { ids += rows[max(0, start - lead)..<start].reversed().map(\.id) }
        return ids
    }

    private var viewportIsAtTop: Bool {
        guard let viewport, let first = rows.first else { return true }
        return viewport.firstRow == first.id || viewport.key >= first.key
    }

    var restorableViewport: MailViewport? {
        guard visited, let viewport, !rows.isEmpty else { return nil }
        return resolved(viewport)
    }

    private func resolved(_ viewport: MailViewport) -> MailViewport {
        if let index = indexByKey(viewport.key), rows[index].id == viewport.firstRow { return viewport }
        if let index = indexOf(viewport.firstRow) {
            return MailViewport(firstRow: viewport.firstRow, key: rows[index].key, offset: viewport.offset)
        }
        guard !rows.isEmpty else { return viewport }
        let row = rows[min(firstIndexOlder(than: viewport.key), rows.count - 1)]
        return MailViewport(firstRow: row.id, key: row.key, offset: 0)
    }

    private func leave() {
        changeSelection {
            selectionBase = []
            scopeSelection = nil
            runAnchor = nil
            runAnchorKey = nil
        }
    }

    private func refresh(_ fx: inout [MailListEffect]) {
        awaitingCheck = true
        dropKeptRows()
        if let pending { merge(pending, structure: true, top: firstRowIsOnScreen) }
        fx.append(.checkNow)
    }

    private func dropKeptRows(preservingSearch: Bool = false) {
        guard !kept.isEmpty else { return }
        endRun()
        let before = rows.count
        rows.removeAll { row in
            guard let state = kept[row.id] else { return false }
            return !preservingSearch || !state.holdsSearchMatch
        }
        kept = preservingSearch ? kept.filter { $0.value.holdsSearchMatch } : [:]
        if rows.count != before {
            dirty = true
            rowsLeft()
        }
    }

    @discardableResult
    private func dropLeavingKeptRows(except keep: MailConversationID?) -> Bool {
        guard !kept.isEmpty else { return false }
        let dropping = Set(kept.compactMap { id, state in
            id != keep && (state == .leaving || state == .dimmed) ? id : nil
        })
        guard !dropping.isEmpty else { return false }
        endRun()
        let before = rows.count
        rows.removeAll { dropping.contains($0.id) }
        for id in dropping { kept[id] = nil }
        let changed = rows.count != before
        if changed {
            dirty = true
            rowsLeft()
        }
        return changed
    }

    private func selectedRowIDs() -> Set<MailConversationID> {
        var ids = selectionBase
        if let range = runRange() { ids.formUnion(range) }
        return ids
    }

    private func runAnchorIndex() -> Int? {
        guard let anchor = runAnchor else { return nil }
        if let key = runAnchorKey, let index = indexByKey(key), rows[index].id == anchor { return index }
        return indexOf(anchor)
    }

    private func runRange() -> [MailConversationID]? {
        guard let from = runAnchorIndex() else { return nil }
        let to = cursorIndex() ?? from
        return rows[min(from, to)...max(from, to)].map(\.id)
    }

    private func endRun() {
        guard runAnchor != nil else { return }
        if let range = runRange() { selectionBase.formUnion(range) }
        runAnchor = nil
        runAnchorKey = nil
    }

    private func changeSelection(_ body: () -> Void) {
        let before = selectedIDs
        body()
        let after = selectedIDs
        if before != after {
            marks.send(.selection(added: after.subtracting(before), removed: before.subtracting(after)))
        }
    }

    private func toggleSelected(_ id: MailConversationID?) {
        guard scopeSelection == nil, let target = id ?? cursor, indexOf(target) != nil else { return }
        if selectionBase.remove(target) != nil {
            marks.send(.selection(added: [], removed: [target]))
        } else {
            selectionBase.insert(target)
            marks.send(.selection(added: [target], removed: []))
        }
    }

    private func extendSelection(_ direction: MailDirection, _ fx: inout [MailListEffect]) {
        guard open == nil, scopeSelection == nil, let current = cursorIndex() else { return }
        let hadARun = runAnchor != nil
        if !hadARun {
            runAnchor = rows[current].id
            runAnchorKey = rows[current].key
        }
        guard let anchor = runAnchorIndex() else { return }
        let before: ClosedRange<Int>? = hadARun ? min(anchor, current)...max(anchor, current) : nil

        var now = current
        let target = direction == .older ? current + 1 : current - 1
        if rows.indices.contains(target) {
            self.direction = direction
            moveCursor(to: rows[target].id, at: target)
            fx.append(.reveal(rows[target].id, beyond: direction))
            now = target
        }
        let after = min(anchor, now)...max(anchor, now)

        var added = Set<MailConversationID>()
        var removed = Set<MailConversationID>()
        for index in after where !(before?.contains(index) ?? false) {
            if !selectionBase.contains(rows[index].id) { added.insert(rows[index].id) }
        }
        if let before {
            for index in before where !after.contains(index) {
                if !selectionBase.contains(rows[index].id) { removed.insert(rows[index].id) }
            }
        }
        if !added.isEmpty || !removed.isEmpty { marks.send(.selection(added: added, removed: removed)) }
    }

    private func selectByScope(fromCursor: Bool) {
        let start: Int
        if fromCursor {
            guard let current = cursorIndex() else { return }
            start = current
        } else {
            guard !rows.isEmpty else { return }
            start = 0
        }
        if latest?.selectLoadedRowsOnly == true || rows.contains(where: { $0.id.isWhatsApp }) {
            changeSelection {
                selectionBase = Set(rows[start...].map(\.id))
                runAnchor = nil
                runAnchorKey = nil
                scopeSelection = nil
            }
            return
        }
        let key = rows[start].key
        let known = max(meta.total.value - arrivals, rows.count) - start
        changeSelection {
            selectionBase = []
            runAnchor = nil
            runAnchorKey = nil
            scopeSelection = (key, MailCount(value: max(known, rows.count - start),
                                             isAtLeast: meta.total.isAtLeast))
        }
    }

    private func clearSelection() {
        changeSelection {
            selectionBase = []
            runAnchor = nil
            runAnchorKey = nil
            scopeSelection = nil
        }
    }

    private func back(_ fx: inout [MailListEffect]) {
        if open != nil {
            closeConversation(&fx)
        } else if !selection.isEmpty {
            clearSelection()
        } else if case .search = scope.place {
            fx.append(.leaveSearch)
        } else if !scope.filters.isEmpty {
            fx.append(.clearFilters)
        }
    }

    private struct Resolved {
        var target: MailTarget
        var ids: Set<MailConversationID>
        var rows: [MailRow]
        var count: Int
        var subjects: [String]
        var fromSelection = false
        var viaMessage = false
        var isTheOpenConversation = false
        var isAScope = false
    }

    func actionTarget(for action: MailAction, explicit: MailConversationID?) -> MailTarget? {
        resolveTarget(for: action, explicit: explicit)?.target
    }

    func starCommand() -> (command: MailStarCommand, target: MailTarget?) {
        let resolved = resolveTarget(for: .toggleStar, explicit: nil)
        return (MailStarCommand(resolved?.rows ?? []), resolved?.target)
    }

    private func resolveTarget(for action: MailAction, explicit: MailConversationID?) -> Resolved? {
        if let id = explicit {
            let row = indexOf(id).map { [rows[$0]] } ?? []
            return Resolved(target: row.isEmpty ? .conversations([id]) : .asShown(row), ids: [id], rows: row, count: 1,
                            subjects: row.map(\.subject))
        }
        if let open {
            let row = indexOf(open.id).map { [rows[$0]] } ?? []
            let subjects = row.isEmpty ? (openSubject.map { [$0] } ?? []) : row.map(\.subject)
            let actsOnWhatWasSeen = action.kind == .disposing || action == .toggleRead
            if open.facts.hasUnseen, actsOnWhatWasSeen, let message = open.facts.newestSeen {
                return Resolved(target: .message(message), ids: [open.id], rows: row, count: 1,
                                subjects: subjects, viaMessage: true, isTheOpenConversation: true)
            }
            return Resolved(target: row.isEmpty ? .conversations([open.id]) : .asShown(row), ids: [open.id], rows: row, count: 1,
                            subjects: subjects, isTheOpenConversation: true)
        }
        if let scopeSelection {
            var targets = rows.filter { $0.key <= scopeSelection.from }
            if let waiting = pending {
                var readingKeys: [MailConversationID: MailOrderKey] = [:]
                for row in waiting.rows where readingKeys[row.id] == nil { readingKeys[row.id] = row.key }
                targets = targets.filter { (readingKeys[$0.id] ?? $0.key) <= scopeSelection.from }
            }
            return Resolved(target: .scope(scope, from: scopeSelection.from),
                            ids: Set(targets.map(\.id)), rows: targets,
                            count: scopeSelection.count.value, subjects: targets.prefix(1).map(\.subject),
                            fromSelection: true, isAScope: true)
        }
        let selected = selectedRowIDs()
        if !selected.isEmpty {
            let targets = rows.filter { selected.contains($0.id) }
            guard !targets.isEmpty else { return nil }
            return Resolved(target: .asShown(targets), ids: selected, rows: targets,
                            count: targets.count, subjects: targets.prefix(1).map(\.subject),
                            fromSelection: true)
        }
        guard let id = cursorID, let index = indexOf(id) else { return nil }
        return Resolved(target: .asShown([rows[index]]), ids: [id], rows: [rows[index]], count: 1,
                        subjects: [rows[index].subject])
    }

    private func act(_ action: MailAction, on explicit: MailConversationID?,
                     _ fx: inout [MailListEffect], message: MailMessageID? = nil, advance: Bool = true, displayed: MailRow? = nil) {
        guard action.isDecidedByTheModel,
              var resolved = resolveTarget(for: action, explicit: explicit)
        else { return }
        if let displayed {
            resolved = Resolved(target: .asShown([displayed]), ids: [displayed.id], rows: [displayed], count: 1, subjects: [displayed.subject])
        }
        if let message {
            guard explicit?.account == message.account else { return }
            resolved.target = .message(message)
            resolved.viaMessage = true
            resolved.isTheOpenConversation = open?.id == explicit
        }
        guard var change = action.change(for: resolved.rows, in: scope) else { return }

        if action == .toggleRead, resolved.isTheOpenConversation {
            if !resolved.viaMessage, resolved.rows.first?.isUnread == true {
                open = nil
                openSubject = nil
                openIsExternal = false
                fx.append(.close)
                if let id = cursorID { fx.append(.reveal(id, beyond: nil)) }
                return
            }
            change = .read(false)
        }

        let disposing = action.kind == .disposing
        let changesNothing = !resolved.isAScope && !resolved.rows.isEmpty
            && resolved.rows.allSatisfy { action.wouldChangeNothing(on: $0, in: scope) }
        if changesNothing {
            if disposing && advance { settle(excluding: resolved.ids, &fx) }
            return
        }

        let before = MailUndoEntry(
            kind: .change(action, change), receipt: MailReceipt(sequence: 0, count: nil),
            description: MailToastText.description(for: action, change: change,
                                                   count: resolved.count),
            subjects: resolved.subjects, count: resolved.count, scope: scope,
            cursor: cursorID, cursorKey: cursorKey, direction: direction, selection: selection,
            open: open, viewport: viewport, rowsBefore: resolved.rows)

        if !resolved.viaMessage {
            applyToRows(change, ids: resolved.ids, disposing: disposing)
        }

        if disposing && advance {
            if resolved.fromSelection { clearSelection() }
            settle(excluding: resolved.ids, &fx)
        } else if resolved.isTheOpenConversation, case .read(false) = change {
            open = nil
            openSubject = nil
            openIsExternal = false
            fx.append(.close)
            if let id = cursorID { fx.append(.reveal(id, beyond: nil)) }
        }

        guard action != .sendAndDone else {
            fx.append(.settled(before))
            return
        }
        let token = nextToken
        nextToken += 1
        inFlight[token] = InFlight(entry: action.isUndoable ? before : nil, action: action,
                                   change: change, viaMessage: resolved.viaMessage)
        fx.insert(.perform(MailPerformRequest(token: token, action: action, change: change,
                                              target: resolved.target,
                                              isUndoable: action.isUndoable)), at: 0)
    }

    private func applyToRows(_ change: MailChange, ids: Set<MailConversationID>, disposing: Bool) {
        var out: [MailRow] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard ids.contains(row.id) else {
                out.append(row)
                continue
            }
            switch MailRowRules.apply(change, to: row, in: scope) {
            case .stays(let changed):
                out.append(changed)
                if !disposing { kept[row.id] = .checking }
            case .leaves(let changed):
                if disposing {
                    unresolved.remove(row.id)
                } else {
                    out.append(changed)
                    kept[row.id] = .leaving
                }
            case .unknown(let changed):
                out.append(changed)
                if disposing { unresolved.insert(row.id) } else { kept[row.id] = .checking }
            }
        }
        let removed = out.count != rows.count
        if removed { endRun() }
        let goneCount = rows.count - out.count
        rows = out
        dirty = true
        if removed {
            pruneSelection()
            pruneKept()
            meta.total.value = max(0, meta.total.value - goneCount)
        }

        if var waiting = pending {
            waiting.rows = waiting.rows.compactMap { row in
                guard ids.contains(row.id) else { return row }
                switch MailRowRules.apply(change, to: row, in: scope) {
                case .stays(let changed), .unknown(let changed): return changed
                case .leaves: return nil
                }
            }
            pending = waiting
        }
    }

    private func settle(excluding targets: Set<MailConversationID>, _ fx: inout [MailListEffect]) {
        if openIsExternal, open != nil {
            open = nil
            openSubject = nil
            openIsExternal = false
            fx.append(.close)
            return
        }
        let wasOpen = open != nil
        guard let place = cursorKey else {
            if wasOpen {
                open = nil
                openSubject = nil
                openIsExternal = false
                fx.append(.close)
            }
            return
        }
        if let next = successor(of: place, presentAt: cursorIndex(), excluding: targets) {
            moveCursor(to: next.id)
            if wasOpen {
                if next.inTravelDirection, let index = indexOf(next.id) {
                    open = MailOpenConversation(id: next.id, facts: .fresh)
                    openSubject = rows[index].subject
                    openIsExternal = false
                    fx.append(.open(next.id, composer: nil, at: nil))
                    if rows[index].isUnread { fx.append(.markReadAfter(next.id, delay: Self.readDelay)) }
                    takeInWhatWaited()
                } else {
                    open = nil
                    openSubject = nil
                    openIsExternal = false
                    fx.append(.close)
                }
            }
            fx.append(.reveal(next.id, beyond: direction))
        } else {
            if cursorIndex() == nil { moveCursor(to: nil, keepingPlace: true) }
            if wasOpen {
                open = nil
                openSubject = nil
                openIsExternal = false
                fx.append(.close)
            }
        }
    }

    private func performed(_ token: UInt64, _ receipt: MailReceipt, _ fx: inout [MailListEffect]) {
        appliedThrough = max(appliedThrough, receipt.sequence)
        guard let flight = inFlight.removeValue(forKey: token), var entry = flight.entry,
              let action = flight.action, receipt.sequence != 0, receipt.count != 0
        else { return }
        entry.receipt = receipt
        if let count = receipt.count {
            entry.count = count
            entry.description = MailToastText.description(for: action, change: flight.change,
                                                          count: count)
        }
        fx.append(.pushUndo(entry))
        var time: String?
        if case .snooze(let until, _) = action { time = timePhrase(until) }
        if let toast = MailToastText.toast(for: action, change: flight.change,
                                           subjects: entry.subjects, count: entry.count ?? 1,
                                           time: time, keepsInInbox: flight.viaMessage) {
            fx.append(.toast(toast))
        }
    }

    private func restore(_ entry: MailUndoEntry, through: UInt64, _ fx: inout [MailListEffect]) {
        var existing: Set<MailConversationID>?
        if let latest, through > 0, latest.appliedThrough >= through {
            existing = Set(latest.rows.lazy.map(\.id))
        }
        appliedThrough = max(appliedThrough, through)
        putBack(entry.rowsBefore.filter { existing?.contains($0.id) ?? true }, reason: nil)
        direction = entry.direction

        if let id = entry.cursor, let index = indexOf(id) {
            moveCursor(to: id, at: index)
        } else if let place = entry.cursorKey {
            moveCursor(to: successor(of: place, presentAt: nil, excluding: [])?.id)
        }

        changeSelection {
            selectionBase = []
            runAnchor = nil
            runAnchorKey = nil
            scopeSelection = nil
            switch entry.selection {
            case .none: break
            case .rows(let ids): selectionBase = ids.intersection(rows.lazy.map(\.id))
            case .scope(_, let key, let count): scopeSelection = (key, count)
            }
        }

        if let reading = entry.open {
            open = reading
            openSubject = entry.subjects.first
            if let index = indexOf(reading.id) {
                openIsExternal = false
                moveCursor(to: reading.id, at: index)
                if rows[index].isUnread { fx.append(.markReadAfter(reading.id, delay: Self.readDelay)) }
            } else if entry.rowsBefore.isEmpty && entry.cursor != reading.id {
                openIsExternal = true
            } else {
                openIsExternal = false
                if cursorID != nil { marks.send(.cursor(from: cursorID, to: nil)) }
                cursorID = reading.id
                cursorKey = entry.cursorKey ?? cursorKey
                cursorIndexCache = nil
            }
            fx.append(.open(reading.id, composer: nil, at: reading.facts))
            takeInWhatWaited()
        } else if open != nil {
            open = nil
            openSubject = nil
            openIsExternal = false
            fx.append(.close)
        }
        if let viewport = entry.viewport { fx.append(.restoreViewport(resolved(viewport))) }
        if let id = cursorID, cursorIndex() != nil { fx.append(.reveal(id, beyond: nil)) }
    }

    private func reverted(_ entry: MailUndoEntry, _ why: MailReversal, _ fx: inout [MailListEffect]) {
        var reason: MailRowReason?
        if case .refused(let failure) = why { reason = .changeRefused(failure) }
        putBack(entry.rowsBefore, reason: reason)

        switch (why, entry.kind) {
        case (.refused(let failure), .change(let action, let change)):
            fx.append(.toast(MailToastText.refused(action, change: change, subjects: entry.subjects,
                                                   count: entry.count ?? entry.rowsBefore.count,
                                                   failure: failure)))
        case (.notSaved(let problem), _):
            fx.append(.toast(MailToastText.notSaved(on: deviceName, problem: problem,
                                                    chats: MailToastText.onlyChats(entry.rowsBefore))))
        default:
            break
        }
    }

    private func putBack(_ before: [MailRow], reason: MailRowReason?) {
        guard !before.isEmpty else { return }
        endRun()
        for original in before {
            var row = original
            if let reason { row.reason = reason }
            if let index = indexOf(row.id) {
                row.key = rows[index].key
                rows[index] = row
            } else {
                rows.insert(row, at: firstIndexOlder(than: row.key))
            }
            kept[row.id] = nil
            unresolved.insert(row.id)
        }
        dirty = true
        if var waiting = pending {
            for original in before where !waiting.rows.contains(where: { $0.id == original.id }) {
                waiting.rows.insert(original, at: waiting.rows.firstIndex { $0.key < original.key }
                    ?? waiting.rows.count)
            }
            pending = waiting
        }
        rowsLeft()
    }

    private func pageIfNeeded(_ fx: inout [MailListEffect]) {
        guard hasHadAReading, !rows.isEmpty else { return }
        let cursorAt = cursorIndex()
        let top = viewport.flatMap { indexByKey($0.key) }
        let screen = viewport?.rowsOnScreen ?? 0
        let first: Int
        if cursorMovedLast, let cursorAt { first = cursorAt }
        else if let top { first = top }
        else if let cursorAt { first = cursorAt }
        else { return }
        var last = first
        if let top { last = max(last, top + max(screen, 1) - 1) }
        if let cursorAt { last = max(last, cursorAt) }
        let state = MailPaging.State(
            firstVisible: first, lastVisible: min(last, rows.count - 1), screenRows: screen,
            loaded: rows.count, reading: readingCount, limit: limit, inFlight: requestInFlight,
            hasMore: sourceHasMore, isSlid: windowBefore != nil, edge: edge, cap: cap)
        switch MailPaging.decide(state) {
        case .none:
            break
        case .grow(let next):
            grow(to: next, &fx)
        case .slideOlder(let keep):
            guard keep > 0, keep < rows.count else { return }
            windowTrail.append(windowBefore)
            moveWindow(to: rows[keep - 1].key, &fx)
        case .slideNewer:
            moveWindow(to: windowTrail.popLast() ?? nil, &fx)
        case .askEdge:
            if meta.chatSearch != nil {
                guard case .done(_, more: true)? = meta.remote else { return }
            }
            edge = .asked
            askedEdge = true
            fx.append(.askGmail)
        }
    }

    private var sourceHasMore: Bool {
        if case .done(_, true)? = meta.remote { return true }
        return meta.hasMore
    }

    private func moveWindow(to before: MailOrderKey?, _ fx: inout [MailListEffect]) {
        if adoptingFrom == nil { adoptingFrom = .some(windowBefore) }
        windowBefore = before
        requestInFlight = true
        edge = .idle
        fx.append(.moveWindow(before: before, limit: limit))
    }

    private func adoptWindow(_ snapshot: MailListSnapshot, from oldBefore: MailOrderKey?) {
        endRun()
        let reading = snapshot.rows
        let bottom = reading.count >= limit ? reading.last?.key : nil
        var above: [MailRow] = []
        if let oldBefore {
            for row in reading {
                guard row.key >= oldBefore else { break }
                above.append(row)
            }
        }
        let aboveIDs = Set(above.lazy.map(\.id))
        let middle = rows.filter { row in
            !aboveIDs.contains(row.id)
                && (windowBefore.map { row.key < $0 } ?? true)
                && (bottom.map { row.key >= $0 } ?? true)
        }
        let middleIDs = Set(middle.lazy.map(\.id))
        var next = above
        next.reserveCapacity(reading.count + middle.count)
        next.append(contentsOf: middle)
        if let lastKey = middle.last?.key {
            next.append(contentsOf: reading.lazy.filter { $0.key < lastKey && !middleIDs.contains($0.id) })
        } else {
            next.append(contentsOf: reading.lazy.filter { !aboveIDs.contains($0.id) })
        }
        rows = next
        dirty = true
        shownWindow = windowBefore
        pending = nil
        setArrivals(0)
        unresolved = unresolved.filter { id in rows.contains { $0.id == id } }
        if let id = cursorID, open?.id != id, indexOf(id) == nil, let key = cursorKey, !windowHolds(key, bottom: bottom) {
            cursorIsOutsideWindow = true
            cursorIndexCache = nil
        }
        rowsLeft()
    }

    private func windowHolds(_ key: MailOrderKey, bottom: MailOrderKey?) -> Bool {
        if let windowBefore, key >= windowBefore { return false }
        if let bottom, key < bottom { return false }
        return true
    }

    private func grow(to next: Int, _ fx: inout [MailListEffect]) {
        limit = next
        requestInFlight = true
        fx.append(.growTo(limit: limit))
    }

    private func retryPaging(_ fx: inout [MailListEffect]) {
        guard edge == .failed || meta.remote == .failed || meta.remote == .offline else { return }
        grow(to: limit, &fx)
        if case .search = scope.place {} else {
            edge = .asked
            fx.append(.askGmail)
        }
    }

    private func commit() {
        let paging = scope.isWriting ? MailPaging.Status.hidden : MailPaging.status(
            loaded: rows.count, hasMore: sourceHasMore,
            loading: meta.remote == .pending,
            failed: edge == .failed, hasPaged: hasPaged)
        if paging != publishedPaging || shownWindow != publishedWindow || currentViewKey != publishedViewKey { dirty = true }
        guard dirty else { return }
        dirty = false
        publishedPaging = paging
        publishedWindow = shownWindow
        publishedViewKey = currentViewKey
        generation += 1
        list.shown = MailListShown(
            rows: rows, dimmed: Set(kept.filter { $0.value.isDimmed }.map(\.key)), arrivals: arrivals,
            total: meta.total, hasMore: meta.hasMore, stillLoading: meta.stillLoading,
            isRebuilding: meta.isRebuilding, remote: meta.remote, coverage: meta.coverage,
            hasDelivered: meta.delivered, generation: generation, paging: paging,
            windowBefore: shownWindow, viewKey: currentViewKey,
            chatSearch: meta.chatSearch == .more && limit >= cap ? .limited : meta.chatSearch)
    }
}

extension MailListModel {

    nonisolated static func splitAfter(_ place: MailPlace, in splits: [MailSplit],
                                       backwards: Bool) -> MailPlace? {
        guard !splits.isEmpty else { return nil }
        if case .split(let id) = place, let index = splits.firstIndex(where: { $0.id == id }) {
            let count = splits.count
            let next = backwards ? (index + count - 1) % count : (index + 1) % count
            return .split(splits[next].id)
        }
        return .split((backwards ? splits.last! : splits.first!).id)
    }

    nonisolated static func scopeAfterTab(from scope: MailScope, in splits: [MailSplit],
                                          backwards: Bool) -> MailScope? {
        guard let place = splitAfter(scope.place, in: splits, backwards: backwards) else { return nil }
        var next = scope
        next.place = place
        next.before = nil
        return next
    }

    nonisolated static func scope(toggling filter: MailFilter, in scope: MailScope) -> MailScope {
        var scope = scope
        scope.before = nil
        if scope.filters.contains(filter) { scope.filters.remove(filter) }
        else { scope.filters.insert(filter) }
        return scope
    }

    var cursorHint: MailCursorHint? {
        guard let id = cursorID, let key = cursorKey else { return nil }
        return MailCursorHint(id: id, key: key, direction: direction)
    }
}

#endif
