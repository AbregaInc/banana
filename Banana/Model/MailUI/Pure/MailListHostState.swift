#if !BANANA_PUBLIC
import Foundation
import Combine

struct MailListHostState {
    enum Transition: Equatable, Sendable {
        case resetView
        case shiftWindow
        case incremental
    }

    struct Update: Equatable, Sendable {
        let previousOrder: [MailConversationID]
        let changed: [MailConversationID]
        let retired: [MailConversationID]
        let generation: UInt64
        let removed: Bool
    }

    private(set) var order: [MailConversationID] = []
    private(set) var rows: [MailConversationID: MailRow] = [:]
    private(set) var displays: [MailConversationID: MailRowDisplay] = [:]
    private(set) var displayDay: Date?
    private(set) var showingDrafts = false
    private(set) var shownViewKey: String?
    private(set) var shownWindow: MailOrderKey?
    private(set) var snapshotGeneration: UInt64 = 0
    private(set) var retiredRows: [MailConversationID: UInt64] = [:]

    init(shown: MailListShown? = nil) {
        shownViewKey = shown?.viewKey
        shownWindow = shown?.windowBefore
    }

    func needsDateRefresh(now: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: now)
        return displayDay != nil && displayDay != day
    }

    mutating func classify(_ shown: MailListShown) -> Transition {
        if shown.viewKey != shownViewKey {
            shownViewKey = shown.viewKey
            shownWindow = shown.windowBefore
            return .resetView
        }
        if shown.windowBefore != shownWindow {
            shownWindow = shown.windowBefore
            return .shiftWindow
        }
        return .incremental
    }

    @discardableResult
    mutating func update(
        _ shown: [MailRow],
        now: Date,
        inDrafts: Bool,
        deferRetirement: Bool = false,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> Update {
        let day = calendar.startOfDay(for: now)
        let dayChanged = displayDay != nil && displayDay != day
        displayDay = day
        let mailboxChanged = showingDrafts != inDrafts
        showingDrafts = inDrafts
        lazy var dates = MailDateText.Rows(now: now, calendar: calendar, locale: locale)
        let generation: UInt64
        if deferRetirement {
            snapshotGeneration &+= 1
            generation = snapshotGeneration
        } else {
            generation = snapshotGeneration
        }
        var seen = Set<MailConversationID>()
        var newOrder: [MailConversationID] = []
        var changed: [MailConversationID] = []
        for row in shown where seen.insert(row.id).inserted {
            if deferRetirement {
                retiredRows.removeValue(forKey: row.id)
            }
            newOrder.append(row.id)
            let existing = rows[row.id]
            if existing != row {
                if existing != nil { changed.append(row.id) }
                rows[row.id] = row
                displays[row.id] = MailRowDisplay(row, dates: dates, inDrafts: inDrafts)
            } else if dayChanged || mailboxChanged {
                let updated = MailRowDisplay(row, dates: dates, inDrafts: inDrafts)
                if displays[row.id] != updated {
                    displays[row.id] = updated
                    changed.append(row.id)
                }
            }
        }
        let previousOrder = order
        let retired: [MailConversationID]
        if deferRetirement {
            retired = previousOrder.filter { !seen.contains($0) }
            for id in retired { retiredRows[id] = generation }
        } else {
            retired = []
            for id in previousOrder where !seen.contains(id) {
                rows.removeValue(forKey: id)
                displays.removeValue(forKey: id)
                retiredRows.removeValue(forKey: id)
            }
        }
        let removed = previousOrder.count > newOrder.count
        order = newOrder
        return Update(
            previousOrder: previousOrder,
            changed: changed,
            retired: retired,
            generation: generation,
            removed: removed
        )
    }

    mutating func pruneRetired(_ ids: [MailConversationID], generation: UInt64) {
        for id in ids where retiredRows[id] == generation {
            rows.removeValue(forKey: id)
            displays.removeValue(forKey: id)
            retiredRows.removeValue(forKey: id)
        }
    }
}

@MainActor
final class MailListHostBridge {
    typealias Scheduler = (@escaping @MainActor () -> Void) -> Void

    private let schedule: Scheduler
    private var pendingViewport: MailViewport?
    private var viewportDeliveryScheduled = false

    init(schedule: @escaping Scheduler = { work in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                work()
            }
        }
    }) {
        self.schedule = schedule
    }

    func bind(
        session: MailSession,
        into subscriptions: inout Set<AnyCancellable>,
        onShown: @escaping @MainActor (MailListShown) -> Void,
        onReveal: @escaping @MainActor (MailConversationID, MailDirection?) -> Void,
        onScrollToTop: @escaping @MainActor () -> Void,
        onRestore: @escaping @MainActor (MailViewport) -> Void
    ) {
        session.feed.$shown.dropFirst().sink { shown in
            onShown(shown)
        }.store(in: &subscriptions)
        session.hostCommands.sink { command in
            switch command {
            case .reveal(let id, let beyond): onReveal(id, beyond)
            case .scrollToTop: onScrollToTop()
            case .restore(let viewport): onRestore(viewport)
            }
        }.store(in: &subscriptions)
    }

    func enqueueViewport(_ viewport: MailViewport, for session: MailSession) {
        enqueueViewport(
            viewport,
            scope: session.scope,
            currentScope: { [weak session] in session?.scope },
            currentViewport: { [weak session] in session?.model.viewport },
            deliver: { [weak session] delivered in session?.send(.scrolled(delivered)) }
        )
    }

    func enqueueViewport(
        _ viewport: MailViewport,
        scope: MailScope,
        currentScope: @escaping @MainActor () -> MailScope?,
        currentViewport: @escaping @MainActor () -> MailViewport?,
        deliver: @escaping @MainActor (MailViewport) -> Void
    ) {
        pendingViewport = viewport
        guard !viewportDeliveryScheduled else { return }
        viewportDeliveryScheduled = true
        schedule { [weak self] in
            guard let self else { return }
            self.viewportDeliveryScheduled = false
            guard let viewport = self.pendingViewport else { return }
            self.pendingViewport = nil
            guard currentScope() == scope, currentViewport() != viewport else { return }
            deliver(viewport)
        }
    }
}

#endif
