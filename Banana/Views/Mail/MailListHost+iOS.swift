#if !BANANA_PUBLIC
#if os(iOS)
import SwiftUI
import UIKit
import GameController
import Combine

struct MailListHost: UIViewRepresentable {
    let session: MailSession
    let style: MailRowStyle
    let opensOnTap: Bool
    @Environment(\.toastBottomInset) private var bottomOverlayHeight
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.sectionInFront) private var inFront
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.scenePhase) private var scenePhase

    static func dismantleUIView(_ uiView: UICollectionView, coordinator: MailListCoordinator) {
        coordinator.stopSearchTravel()
    }

    func makeCoordinator() -> MailListCoordinator {
        MailListCoordinator(session: session, style: style, opensOnTap: opensOnTap)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let view = context.coordinator.collectionView
        view.bottomEdgeEffect.style = bottomBarShell ? .soft : .automatic
        return view
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        uiView.bottomEdgeEffect.style = bottomBarShell ? .soft : .automatic
        context.coordinator.compactSearch = inFront && bottomBarShell && widthClass == .compact && opensOnTap
            && !voiceOver && !switchControl && typeSize <= .xLarge && scenePhase == .active
        context.coordinator.opensOnTap = opensOnTap
        context.coordinator.setStyle(style)
        if let list = uiView as? MailRestoringCollectionView {
            list.bottomOverlayHeight = bottomOverlayHeight
        }
    }
}

final class MailRestoringCollectionView: UICollectionView {
    #if STRESS_DEVICE_AUDIT
    override func didMoveToWindow() {
        super.didMoveToWindow()
        StressPresentationClock.attach(to: self, surface: .mail)
    }
    #endif
    var pendingRestore: (() -> Void)?
    var bottomOverlayHeight: CGFloat = 0 {
        didSet { if abs(oldValue - bottomOverlayHeight) >= 0.5 { setNeedsLayout() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let window {
            let keyboard = window.keyboardLayoutGuide.layoutFrame
            let overlayBottom = min(window.safeAreaLayoutGuide.layoutFrame.maxY,
                keyboard.height > window.safeAreaInsets.bottom + 1 ? keyboard.minY : window.bounds.maxY)
            let extra = CGFloat(MailPaging.bottomOverlayInset(viewBottom: Double(convert(bounds, to: window).maxY),
                safeBottom: Double(window.safeAreaLayoutGuide.layoutFrame.maxY),
                overlayBottom: Double(overlayBottom), overlayHeight: Double(bottomOverlayHeight)))
            if abs(contentInset.bottom - extra) >= 0.5 {
                contentInset.bottom = extra
                verticalScrollIndicatorInsets.bottom = extra
                PlaybackDiagnostics.shared.log("mail viewport", "bottomInset=\(extra) overlay=\(bottomOverlayHeight)")
            }
        }
        if let restore = pendingRestore, bounds.height > 0, contentSize.height > 0 {
            pendingRestore = nil
            restore()
            super.layoutSubviews()
            restore()
            super.layoutSubviews()
        }
    }

}

final class MailFixedHeightCell: UICollectionViewListCell {
    var fixedHeight: CGFloat = DS.Mail.oneLineRow

    override func preferredLayoutAttributesFitting(
        _ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard let copy = attributes.copy() as? UICollectionViewLayoutAttributes else { return attributes }
        copy.size.height = fixedHeight
        return copy
    }
}

@MainActor
private final class MailSwipeSource {
    weak var coordinator: MailListCoordinator?
}

@MainActor
final class MailListCoordinator: NSObject, UICollectionViewDelegate {
    let collectionView: MailRestoringCollectionView

    private let session: MailSession
    private var style: MailRowStyle
    private var rowHeight: CGFloat
    var opensOnTap: Bool
    private var dataSource: UICollectionViewDiffableDataSource<Int, MailConversationID>!
    private var state = MailListHostState()
    private let bridge = MailListHostBridge()
    private var subscriptions: Set<AnyCancellable> = []
    private let scrollOwner = UUID()
    private var travel = MailSearchTravel()
    var compactSearch = false {
        didSet { if oldValue && !compactSearch { stopSearchTravel() } }
    }

    init(session: MailSession, style: MailRowStyle, opensOnTap: Bool) {
        self.session = session
        self.style = style
        rowHeight = style.height
        self.opensOnTap = opensOnTap

        let swipes = MailSwipeSource()
        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.showsSeparators = false
        config.backgroundColor = .clear
        config.footerMode = .supplementary
        config.leadingSwipeActionsConfigurationProvider = { path in swipes.coordinator?.leadingSwipes(at: path) }
        config.trailingSwipeActionsConfigurationProvider = { path in swipes.coordinator?.trailingSwipes(at: path) }
        let listConfig = config
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let section = NSCollectionLayoutSection.list(using: listConfig, layoutEnvironment: environment)
            for item in section.boundarySupplementaryItems { item.pinToVisibleBounds = false }
            return section
        }
        collectionView = MailRestoringCollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.automaticallyAdjustsScrollIndicatorInsets = false
        collectionView.selfSizingInvalidation = .disabled
        super.init()
        swipes.coordinator = self
        collectionView.delegate = self
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pulledToRefresh(_:)), for: .valueChanged)
        collectionView.refreshControl = refresh

        let registration = UICollectionView.CellRegistration<MailFixedHeightCell, MailConversationID> {
            [unowned self] cell, _, id in
            cell.fixedHeight = self.rowHeight
            guard let display = self.state.displays[id] else { return }
            let view = MailRowView(id: id, display: display,
                                   style: self.style, height: self.rowHeight,
                                   mark: self.session.marks.mark(for: id))
            cell.contentConfiguration = UIHostingConfiguration { view.equatable() }.margins(.all, 0)
            cell.backgroundConfiguration = .clear()
        }
        dataSource = UICollectionViewDiffableDataSource<Int, MailConversationID>(
            collectionView: collectionView) { view, path, id in
            view.dequeueConfiguredReusableCell(using: registration, for: path, item: id)
        }
        let status = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionFooter) { [unowned self] cell, _, _ in
            let session = self.session
            cell.contentConfiguration = UIHostingConfiguration {
                MailListStatusRow(feed: session.feed, navigation: session.navigation) { session.retryPaging() }
            }.margins(.all, 0)
            cell.backgroundConfiguration = .clear()
        }
        dataSource.supplementaryViewProvider = { view, _, path in
            view.dequeueConfiguredReusableSupplementary(using: status, for: path)
        }

        session.model.markChanges.sink { [weak self] _ in self?.stopSearchTravel() }.store(in: &subscriptions)
        session.navigation.$reader.dropFirst().sink { [weak self] _ in self?.stopSearchTravel() }.store(in: &subscriptions)
        for name in [Notification.Name.GCKeyboardDidConnect, UIAccessibility.assistiveTouchStatusDidChangeNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.stopSearchTravel() }
                }.store(in: &subscriptions)
        }
        ShellChrome.shared.$tuckedSearchOwner.removeDuplicates()
            .sink { [weak self] owner in
                guard let self else { return }
                collectionView.bottomEdgeEffect.isHidden = owner == scrollOwner
                if owner != scrollOwner { travel = MailSearchTravel() }
            }.store(in: &subscriptions)
        updateAccessibilityCount(session.feed.shown)
        state = MailListHostState(shown: session.feed.shown)
        apply(session.feed.shown.rows, animated: false)
        bridge.bind(
            session: session,
            into: &subscriptions,
            onShown: { [weak self] shown in self?.show(shown) },
            onReveal: { [weak self] id, beyond in self?.reveal(id, beyond: beyond) },
            onScrollToTop: { [weak self] in self?.scrollToTop() },
            onRestore: { [weak self] viewport in self?.restore(viewport) }
        )

        if let viewport = session.model.restorableViewport {
            collectionView.pendingRestore = { [weak self] in self?.restore(viewport) }
        } else if let cursor = session.model.cursor {
            collectionView.pendingRestore = { [weak self] in self?.reveal(cursor, beyond: nil) }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(textSizeChanged),
                                               name: UIContentSizeCategory.didChangeNotification, object: nil)
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshDatesIfNeeded() }
            }.store(in: &subscriptions)
    }

    @objc private func pulledToRefresh(_ control: UIRefreshControl) {
        Task { @MainActor [session] in
            if let report = await session.refreshNow() {
                PlaybackDiagnostics.shared.log("📥 refresh", report.journal)
            }
            control.endRefreshing()
        }
    }

    private func refreshDatesIfNeeded() {
        guard state.needsDateRefresh(now: session.displayNow) else { return }
        apply(session.feed.shown.rows, animated: false)
    }

    @objc private func textSizeChanged() {
        rowHeight = style.height
        redrawRows()
    }

    private func updateAccessibilityCount(_ shown: MailListShown) {
        if session.isSearching {
            collectionView.accessibilityValue = shown.searchCountLabel
            return
        }
        let total = shown.total
        collectionView.accessibilityValue = shown.hasDelivered
            ? MailToastText.number(total.value) + (total.isAtLeast ? "+" : "")
            : nil
    }

    private func show(_ shown: MailListShown) {
        updateAccessibilityCount(shown)
        switch state.classify(shown) {
        case .resetView:
            apply(shown.rows, animated: false)
            scrollToTop()
        case .incremental:
            apply(shown.rows, animated: true)
        case .shiftWindow:
            let anchor = firstRowOnScreen()
            apply(shown.rows, animated: false)
            guard let anchor else { return }
            collectionView.layoutIfNeeded()
            guard let path = dataSource.indexPath(for: anchor.id),
                  let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
            let target = frame.minY - anchor.fromTop
            if abs(target - collectionView.contentOffset.y) > 0.5 {
                collectionView.contentOffset = CGPoint(x: collectionView.contentOffset.x, y: target)
            }
        }
    }

    private func firstRowOnScreen() -> (id: MailConversationID, fromTop: CGFloat)? {
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let visible = collectionView.indexPathsForVisibleItems.filter {
            (collectionView.layoutAttributesForItem(at: $0)?.frame.maxY ?? -.infinity) > top
        }
        guard let path = visible.min(), let id = dataSource.itemIdentifier(for: path),
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
        return (id, frame.minY - collectionView.contentOffset.y)
    }

    private func apply(_ shown: [MailRow], animated: Bool) {
        let update = state.update(shown, now: session.displayNow, inDrafts: session.scope.isDrafts, deferRetirement: true)
        var snapshot = NSDiffableDataSourceSnapshot<Int, MailConversationID>()
        snapshot.appendSections([0])
        snapshot.appendItems(state.order)
        snapshot.reconfigureItems(update.changed)
        dataSource.apply(snapshot, animatingDifferences: animated && update.removed) { [weak self] in
            self?.state.pruneRetired(update.retired, generation: update.generation)
        }
    }

    func setStyle(_ new: MailRowStyle) {
        guard new != style else { return }
        style = new
        rowHeight = new.height
        redrawRows()
    }

    private func redrawRows() {
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        collectionView.collectionViewLayout.invalidateLayout()
    }

    func stopSearchTravel() {
        travel = MailSearchTravel()
        guard ShellChrome.shared.tuckedSearchOwner == scrollOwner else { return }
        Task { @MainActor [scrollOwner] in
            ShellChrome.shared.setSearchTucked(false, owner: scrollOwner)
        }
    }

    private var mayTuck: Bool {
        compactSearch && collectionView.window?.isKeyWindow == true && ShellChrome.shared.allowsSearchTuck &&
            session.navigation.open == nil && session.composer == nil && session.scope.filters.isEmpty &&
            !session.isSearching && session.model.selection.isEmpty && GCKeyboard.coalesced == nil &&
            !UIAccessibility.isVoiceOverRunning && !UIAccessibility.isSwitchControlRunning &&
            !UIAccessibility.isAssistiveTouchRunning && !UIResponder.isTyping
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard mayTuck else { stopSearchTravel(); return }
        travel.begin(at: Double(scrollView.contentOffset.y + scrollView.adjustedContentInset.top),
                     alreadyTucked: ShellChrome.shared.tuckedSearchOwner == scrollOwner)
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        stopSearchTravel()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        if compactSearch && (scrollView.isDragging || scrollView.isDecelerating) {
            let inset = scrollView.adjustedContentInset
            let last = scrollView.contentSize.height + inset.top + inset.bottom - scrollView.bounds.height
            if let tuck = travel.move(to: Double(top), maximum: Double(last)) {
                if !tuck || mayTuck {
                    ShellChrome.shared.setSearchTucked(tuck, owner: scrollOwner)
                } else { stopSearchTravel() }
            }
        }
        let visible = collectionView.indexPathsForVisibleItems.filter {
            (collectionView.layoutAttributesForItem(at: $0)?.frame.maxY ?? -.infinity) > top
        }
        guard let path = visible.min(), let id = dataSource.itemIdentifier(for: path),
              let row = state.rows[id], let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
        let viewport = MailViewport(firstRow: id, key: row.key, offset: Int((frame.minY - top).rounded()),
                                    rowsOnScreen: visible.count)
        bridge.enqueueViewport(viewport, for: session)
    }

    private func scrollToTop() {
        stopSearchTravel()
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
    }

    private func restore(_ viewport: MailViewport) {
        guard let path = dataSource.indexPath(for: viewport.firstRow),
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
        let inset = collectionView.adjustedContentInset
        let highest = max(-inset.top, collectionView.contentSize.height + inset.bottom - collectionView.bounds.height)
        let target = min(max(frame.minY - CGFloat(viewport.offset) - inset.top, -inset.top), highest)
        if abs(target - collectionView.contentOffset.y) > 0.5 {
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: target), animated: false)
        }
    }

    private func reveal(_ id: MailConversationID, beyond: MailDirection?) {
        guard let path = dataSource.indexPath(for: id) else { return }
        var paths = [path]
        if let beyond {
            let next = IndexPath(item: path.item + (beyond == .older ? 1 : -1), section: 0)
            if next.item >= 0, next.item < state.order.count { paths.append(next) }
        }
        let frames = paths.compactMap { collectionView.layoutAttributesForItem(at: $0)?.frame }
        guard var wanted = frames.first else { return }
        for frame in frames.dropFirst() { wanted = wanted.union(frame) }

        let inset = collectionView.adjustedContentInset
        let offset = collectionView.contentOffset.y
        let top = offset + inset.top
        let bottom = offset + collectionView.bounds.height - inset.bottom
        var target = offset
        if wanted.minY < top {
            target = wanted.minY - inset.top
        } else if wanted.maxY > bottom {
            target = wanted.maxY - collectionView.bounds.height + inset.bottom
        }
        let lowest = -inset.top
        let highest = max(lowest, collectionView.contentSize.height - collectionView.bounds.height + inset.bottom)
        target = min(max(target, lowest), highest)
        if abs(target - offset) > 0.5 {
            collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        #if STRESS_DEVICE_AUDIT
        StressPresentationClock.recordSelection()
        #endif
        if opensOnTap { session.open(id) } else { session.select(id) }
    }

    fileprivate func trailingSwipes(at path: IndexPath) -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: path) else { return nil }
        let archive = MailArchiveCommand(state.rows[id])
        guard session.canPerform(archive.action, on: id) else { return nil }
        let done = UIContextualAction(style: .destructive, title: archive.title) { [weak self] _, _, finished in
            self?.session.send(.place(id))
            self?.session.act(archive.action, on: id)
            finished(true)
        }
        done.image = UIImage(systemName: archive.icon)
        done.backgroundColor = UIColor(DS.Palette.success)
        let configuration = UISwipeActionsConfiguration(actions: [done])
        configuration.performsFirstActionWithFullSwipe = true
        return configuration
    }

    func collectionView(_ collectionView: UICollectionView,
                        contextMenuConfigurationForItemAt indexPath: IndexPath,
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let archive = MailArchiveCommand(self.state.rows[id])
            let unread = self.state.rows[id]?.isUnread ?? false
            var children: [UIMenuElement] = [
                UIAction(title: archive.title, image: UIImage(systemName: archive.icon),
                         attributes: self.session.canPerform(archive.action, on: id) ? [] : [.disabled]) { [weak self] _ in
                    self?.session.send(.place(id))
                    self?.session.act(archive.action, on: id)
                },
                UIAction(title: unread ? "Mark as Read" : "Mark as Unread",
                         image: UIImage(systemName: unread ? "envelope.open" : "envelope.badge"),
                         attributes: self.session.canPerform(.toggleRead, on: id) ? [] : [.disabled]) { [weak self] _ in
                    self?.session.send(.place(id))
                    self?.session.act(.toggleRead, on: id)
                }
            ]
            if self.session.canPerform(.snooze(until: .distantFuture, ifNoReply: false), on: id),
               !self.session.scope.isWriting {
                children.append(UIAction(title: "Snooze", image: UIImage(systemName: "clock")) { [weak self] _ in
                    self?.session.send(.place(id))
                    self?.session.askToSnooze(id)
                })
            }
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if FeatureAccessStore.shared.whatsAppAvailable,
               MessagesInboxLane.canMove(in: self.session.scope) {
                let targetLane = MessagesInboxController.shared.lane(for: id).other
                children.append(UIAction(
                    title: "Move to \(targetLane.title)",
                    image: UIImage(systemName: targetLane == .secondary ? "tray.and.arrow.down" : "tray")
                ) { _ in
                    MessagesInboxController.shared.move(id, to: targetLane)
                })
            }
            #endif
            if !id.isWhatsApp {
                let inSpam = self.session.scope.place == .mailbox(.spam)
                let spam: MailAction = inSpam ? .notSpam : .spam
                let emailEntries: [(String, String, MailAction)] = [
                    (inSpam ? "Not spam" : "Mark as spam", "exclamationmark.shield", spam),
                    ("Move to Trash", "trash", .trash)
                ]
                children.append(contentsOf: emailEntries.map { title, icon, action in
                    UIAction(title: title, image: UIImage(systemName: icon),
                             attributes: self.session.canPerform(action, on: id) ? [] : [.disabled]) { [weak self] _ in
                        self?.session.send(.place(id))
                        self?.session.act(action, on: id)
                    }
                })
            }
            return UIMenu(children: children)
        }
    }

    fileprivate func leadingSwipes(at path: IndexPath) -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: path), let row = state.rows[id] else { return nil }
        let reading = UIContextualAction(style: .normal, title: row.isUnread ? "Read" : "Unread") {
            [weak self] _, _, finished in
            self?.session.act(.toggleRead, on: id)
            finished(true)
        }
        reading.image = UIImage(systemName: row.isUnread ? "envelope.open" : "envelope.badge")
        reading.backgroundColor = UIColor(DS.Palette.info)
        var actions: [UIContextualAction] = []
        if session.canPerform(.snooze(until: .distantFuture, ifNoReply: false), on: id) && !session.scope.isWriting {
            let snooze = UIContextualAction(style: .normal, title: "Snooze") { [weak self] _, _, finished in
                self?.session.send(.place(id))
                self?.session.askToSnooze(id)
                finished(true)
            }
            snooze.image = UIImage(systemName: "clock")
            snooze.backgroundColor = UIColor(DS.Palette.warning)
            actions.append(snooze)
        }
        actions.append(reading)
        if !id.isWhatsApp {
            let star = UIContextualAction(style: .normal, title: row.isStarred ? "Unstar" : "Star") {
                [weak self] _, _, finished in
                self?.session.act(.toggleStar, on: id)
                finished(true)
            }
            star.image = UIImage(systemName: row.isStarred ? "star.slash" : "star")
            star.backgroundColor = UIColor(DS.Mail.star)
            actions.append(star)
        }
        let configuration = UISwipeActionsConfiguration(actions: actions)
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }
}
#endif

#endif
