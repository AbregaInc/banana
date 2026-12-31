#if !BANANA_PUBLIC
#if os(macOS)
import SwiftUI
import AppKit
import Combine

struct MailListHost: NSViewRepresentable {
    let session: MailSession
    let style: MailRowStyle
    let opensOnTap: Bool

    func makeCoordinator() -> MailListCoordinator {
        MailListCoordinator(session: session, style: style, opensOnTap: opensOnTap)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.opensOnTap = opensOnTap
        context.coordinator.setStyle(style)
    }
}

final class MailHostingCell: NSTableCellView {
    private var hosting: NSHostingView<EquatableView<MailRowView>>?

    func set(_ row: MailRowView) {
        let content = EquatableView(content: row)
        if let hosting {
            hosting.rootView = content
        } else {
            let made = NSHostingView(rootView: content)
            made.sizingOptions = []
            made.autoresizingMask = [.width, .height]
            made.frame = bounds
            addSubview(made)
            hosting = made
        }
    }
}

@MainActor
final class MailListCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let scrollView = NSScrollView()

    private let session: MailSession
    private var style: MailRowStyle
    var opensOnTap: Bool
    private let table = NSTableView()
    private var state = MailListHostState()
    private let bridge = MailListHostBridge()
    private var subscriptions: Set<AnyCancellable> = []
    private lazy var statusCell: NSView = {
        let session = self.session
        let view = NSHostingView(rootView: MailListStatusRow(feed: session.feed, navigation: session.navigation) { session.retryPaging() })
        view.sizingOptions = []
        view.identifier = Self.statusID
        return view
    }()
    private let rowMenu = NSMenu()
    private var menuTargetID: MailConversationID?
    private static let cellID = NSUserInterfaceItemIdentifier("mail.row")
    private static let statusID = NSUserInterfaceItemIdentifier("mail.status")

    init(session: MailSession, style: MailRowStyle, opensOnTap: Bool) {
        self.session = session
        self.style = style
        self.opensOnTap = opensOnTap
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = style.height
        table.usesAutomaticRowHeights = false
        table.intercellSpacing = .zero
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.doubleAction = #selector(rowDoubleClicked)
        rowMenu.delegate = self
        table.menu = rowMenu
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)

        state = MailListHostState(shown: session.feed.shown)
        load(session.feed.shown.rows)
        table.reloadData()
        bridge.bind(
            session: session,
            into: &subscriptions,
            onShown: { [weak self] shown in self?.show(shown) },
            onReveal: { [weak self] id, beyond in self?.reveal(id, beyond: beyond) },
            onScrollToTop: { [weak self] in self?.scrollToTop() },
            onRestore: { [weak self] viewport in self?.restore(viewport) }
        )

        if let viewport = session.model.restorableViewport {
            DispatchQueue.main.async { [weak self] in self?.restore(viewport) }
        } else if let cursor = session.model.cursor {
            DispatchQueue.main.async { [weak self] in self?.reveal(cursor, beyond: nil) }
        }
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshDatesIfNeeded() }
            }.store(in: &subscriptions)
    }

    private func refreshDatesIfNeeded() {
        guard state.needsDateRefresh(now: session.displayNow) else { return }
        apply(session.feed.shown.rows)
    }

    @discardableResult
    private func load(_ shown: [MailRow]) -> MailListHostState.Update {
        state.update(shown, now: session.displayNow, inDrafts: session.scope.isDrafts)
    }

    private func apply(_ shown: [MailRow]) {
        let update = load(shown)
        var removals = IndexSet()
        var insertions = IndexSet()
        for change in state.order.difference(from: update.previousOrder) {
            switch change {
            case .remove(let offset, _, _): removals.insert(offset)
            case .insert(let offset, _, _): insertions.insert(offset)
            }
        }
        table.beginUpdates()
        table.removeRows(at: removals, withAnimation: [])
        table.insertRows(at: insertions, withAnimation: [])
        table.endUpdates()
        let changed = Set(update.changed)
        let stale = IndexSet(state.order.enumerated().filter { changed.contains($0.element) }.map(\.offset))
        if !stale.isEmpty { table.reloadData(forRowIndexes: stale, columnIndexes: IndexSet(integer: 0)) }
    }

    private func show(_ shown: MailListShown) {
        switch state.classify(shown) {
        case .resetView:
            load(shown.rows)
            table.reloadData()
            scrollToTop()
        case .incremental:
            apply(shown.rows)
        case .shiftWindow:
            let visible = table.visibleRect
            let range = table.rows(in: visible)
            let anchor = state.order.indices.contains(range.location)
                ? (id: state.order[range.location], fromTop: table.rect(ofRow: range.location).minY - visible.minY) : nil
            apply(shown.rows)
            guard let anchor, let row = state.order.firstIndex(of: anchor.id) else { return }
            let y = table.rect(ofRow: row).minY - anchor.fromTop
            if abs(y - visible.minY) > 0.5 {
                scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: y))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }

    func setStyle(_ new: MailRowStyle) {
        guard new != style else { return }
        style = new
        table.rowHeight = new.height
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { state.order.count + 1 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row == state.order.count { return statusCell }
        guard state.order.indices.contains(row), let display = state.displays[state.order[row]] else { return nil }
        let cell = (tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? MailHostingCell) ?? {
            let made = MailHostingCell()
            made.identifier = Self.cellID
            return made
        }()
        let id = state.order[row]
        cell.set(MailRowView(id: id, display: display,
                             style: style, height: style.height,
                             mark: session.marks.mark(for: id)))
        return cell
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard row >= 0, state.order.indices.contains(row), let item = state.rows[state.order[row]] else {
            menuTargetID = nil
            return
        }
        let id = state.order[row]
        menuTargetID = id

        let command = MailArchiveCommand(item)
        let archive = NSMenuItem(title: command.title, action: #selector(menuArchive(_:)), keyEquivalent: "")
        archive.representedObject = command.action
        archive.target = self
        archive.isEnabled = session.canPerform(command.action, on: id)
        menu.addItem(archive)

        let toggleRead = NSMenuItem(title: item.isUnread ? "Mark as Read" : "Mark as Unread",
                                    action: #selector(menuToggleRead), keyEquivalent: "")
        toggleRead.target = self
        toggleRead.isEnabled = session.canPerform(.toggleRead, on: id)
        menu.addItem(toggleRead)

        if session.canPerform(.snooze(until: .distantFuture, ifNoReply: false), on: id), !session.scope.isWriting {
            let snoozeRoot = NSMenuItem(title: "Snooze", action: nil, keyEquivalent: "")
            let snoozeMenu = NSMenu()
            for preset in MailTimePresets.snoozeRows(now: session.now) {
                let entry = NSMenuItem(title: preset.title, action: #selector(menuSnoozePreset(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = preset.date
                snoozeMenu.addItem(entry)
            }
            let pickTime = NSMenuItem(title: "Choose Date & Time…", action: #selector(menuSnoozeCustom), keyEquivalent: "")
            pickTime.target = self
            snoozeMenu.addItem(NSMenuItem.separator())
            snoozeMenu.addItem(pickTime)
            snoozeRoot.submenu = snoozeMenu
            menu.addItem(snoozeRoot)
        }

        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if FeatureAccessStore.shared.whatsAppAvailable,
           MessagesInboxLane.canMove(in: session.scope) {
            let targetLane = MessagesInboxController.shared.lane(for: id).other
            let move = NSMenuItem(title: "Move to \(targetLane.title)", action: #selector(menuMoveLane), keyEquivalent: "")
            move.target = self
            menu.addItem(move)
        }
        #endif

        if !id.isWhatsApp {
            if let kind = session.marks.overnightKind(for: id) {
                menu.addItem(NSMenuItem.separator())
                let dismissTitle = kind == .questions ? "Dismiss Overnight Question" : "Dismiss Overnight Note"
                let dismissItem = NSMenuItem(title: dismissTitle, action: #selector(menuDismissOvernight), keyEquivalent: "")
                dismissItem.target = self
                menu.addItem(dismissItem)
            }
            menu.addItem(NSMenuItem.separator())
            let star = NSMenuItem(title: item.isStarred ? "Remove Star" : "Add Star",
                                  action: #selector(menuToggleStar), keyEquivalent: "")
            star.target = self
            star.isEnabled = session.canPerform(.toggleStar, on: id)
            menu.addItem(star)

            let inSpam = session.scope.place == .mailbox(.spam)
            let spamAction: MailAction = inSpam ? .notSpam : .spam
            let spam = NSMenuItem(title: inSpam ? "Not Spam" : "Mark as Spam",
                                  action: #selector(menuSpam), keyEquivalent: "")
            spam.target = self
            spam.isEnabled = session.canPerform(spamAction, on: id)
            menu.addItem(spam)

            let trash = NSMenuItem(title: "Move to Trash", action: #selector(menuTrash), keyEquivalent: "")
            trash.target = self
            trash.isEnabled = session.canPerform(.trash, on: id)
            menu.addItem(trash)
        }
    }

    @objc private func menuArchive(_ sender: NSMenuItem) {
        guard let id = menuTargetID, let action = sender.representedObject as? MailAction else { return }
        session.send(.place(id))
        session.act(action, on: id)
    }

    @objc private func menuToggleRead() {
        guard let id = menuTargetID else { return }
        session.send(.place(id))
        session.act(.toggleRead, on: id)
    }

    @objc private func menuDismissOvernight() {
        guard let id = menuTargetID else { return }
        session.dismissOvernightOutcome(for: id)
    }

    @objc private func menuSnoozePreset(_ sender: NSMenuItem) {
        guard let id = menuTargetID, let date = sender.representedObject as? Date else { return }
        session.send(.place(id))
        session.act(.snooze(until: date, ifNoReply: false), on: id)
    }

    @objc private func menuSnoozeCustom() {
        guard let id = menuTargetID else { return }
        session.send(.place(id))
        session.askToSnooze(id)
    }

    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @objc private func menuMoveLane() {
        guard FeatureAccessStore.shared.whatsAppAvailable, let id = menuTargetID else { return }
        let targetLane = MessagesInboxController.shared.lane(for: id).other
        MessagesInboxController.shared.move(id, to: targetLane)
    }
    #endif

    @objc private func menuToggleStar() {
        guard let id = menuTargetID else { return }
        session.send(.place(id))
        session.act(.toggleStar, on: id)
    }

    @objc private func menuSpam() {
        guard let id = menuTargetID else { return }
        session.send(.place(id))
        session.act(session.scope.place == .mailbox(.spam) ? .notSpam : .spam, on: id)
    }

    @objc private func menuTrash() {
        guard let id = menuTargetID else { return }
        session.send(.place(id))
        session.act(.trash, on: id)
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard state.order.indices.contains(row) else { return }
        if opensOnTap { session.open(state.order[row]) } else { session.select(state.order[row]) }
    }

    @objc private func rowDoubleClicked() {
        let row = table.clickedRow
        guard state.order.indices.contains(row) else { return }
        session.open(state.order[row])
    }

    @objc private func clipBoundsChanged(_ notification: Notification) {
        let visible = table.visibleRect
        let range = table.rows(in: visible)
        guard range.length > 0, state.order.indices.contains(range.location),
              let row = state.rows[state.order[range.location]] else { return }
        let viewport = MailViewport(firstRow: row.id, key: row.key,
                                    offset: Int((table.rect(ofRow: range.location).minY - visible.minY).rounded()),
                                    rowsOnScreen: min(range.length, state.order.count - range.location))
        bridge.enqueueViewport(viewport, for: session)
    }

    private func scrollToTop() {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func restore(_ viewport: MailViewport) {
        guard let row = state.order.firstIndex(of: viewport.firstRow) else { return }
        let highest = max(0, table.bounds.height - scrollView.contentView.bounds.height)
        let target = min(max(table.rect(ofRow: row).minY - CGFloat(viewport.offset), 0), highest)
        guard abs(target - scrollView.contentView.bounds.minY) > 0.5 else { return }
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func reveal(_ id: MailConversationID, beyond: MailDirection?) {
        guard let row = state.order.firstIndex(of: id) else { return }
        if let beyond {
            let next = row + (beyond == .older ? 1 : -1)
            if state.order.indices.contains(next) { table.scrollRowToVisible(next) }
        }
        table.scrollRowToVisible(row)
    }
}
#endif

#endif
