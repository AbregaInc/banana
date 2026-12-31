#if os(macOS)
import AppKit
import SwiftUI

enum CalendarMacCellGraphPolicy {
    static let retainsGraph = true
}

struct CalendarMacViewportItem {
    let id: String
    let frame: CGRect
    var zIndex: Int = 0
    var protectsTitle = false
    var allowsHitTesting = true
    var contentKey: AnyHashable? = nil
    let content: () -> AnyView
}

struct CalendarMacEnvironmentToken: Equatable, Hashable {
    let colorScheme: ColorScheme
    let colorSchemeContrast: ColorSchemeContrast
    let dynamicTypeSize: DynamicTypeSize
    let layoutDirection: LayoutDirection
    let legibilityWeight: LegibilityWeight?
    let reduceTransparency: Bool
    let reduceMotion: Bool
    let differentiateWithoutColor: Bool
    let displayScale: CGFloat
    let localeIdentifier: String
    let timeZoneIdentifier: String
    let calendarIdentifier: Calendar.Identifier
    let firstWeekday: Int

    init(_ environment: EnvironmentValues) {
        colorScheme = environment.colorScheme
        colorSchemeContrast = environment.colorSchemeContrast
        dynamicTypeSize = environment.dynamicTypeSize
        layoutDirection = environment.layoutDirection
        legibilityWeight = environment.legibilityWeight
        reduceTransparency = environment.accessibilityReduceTransparency
        reduceMotion = environment.accessibilityReduceMotion
        differentiateWithoutColor = environment.accessibilityDifferentiateWithoutColor
        displayScale = environment.displayScale
        localeIdentifier = environment.locale.identifier
        timeZoneIdentifier = environment.timeZone.identifier
        calendarIdentifier = environment.calendar.identifier
        firstWeekday = environment.calendar.firstWeekday
    }
}

struct CalendarMacSlotAction {
    let title: String
    let perform: () -> Void
}

final class CalendarMacCollectionLayout: NSCollectionViewLayout {
    private(set) var attributes: [NSCollectionViewLayoutAttributes] = []
    private(set) var items: [CalendarMacViewportItem] = []

    @discardableResult
    func replaceItems(_ next: [CalendarMacViewportItem]) -> Bool {
        let changed = CalendarViewportAttributes.update(&attributes, from: items, to: next,
            sameGeometry: { $0.frame == $1.frame && $0.zIndex == $1.zIndex }
        ) { index, item in
            let attribute = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
            attribute.frame = item.frame
            attribute.zIndex = item.zIndex
            return attribute
        }
        items = next
        return changed
    }

    var size: CGSize = .zero
    var activeIndex: Int?

    override var collectionViewContentSize: NSSize { size }
    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        CalendarViewportAttributes.visible(attributes, items: items, rect: rect, active: activeIndex, frame: { $0.frame })
    }
    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.section == 0, attributes.indices.contains(indexPath.item) else { return nil }
        return attributes[indexPath.item]
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
    }
}

private final class CalendarMacCellView: NSView {
    var acceptsInput = true
    override func hitTest(_ point: NSPoint) -> NSView? {
        acceptsInput ? super.hitTest(point) : nil
    }
}

private final class CalendarMacPassthroughHostingView: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct CalendarMacPeriodSwipe {
    private var accumulatedX: CGFloat = 0
    private var didMove = false
    private var lastTimestamp: TimeInterval = 0

    mutating func page(x: CGFloat, y: CGFloat, phase: NSEvent.Phase, momentum: NSEvent.Phase,
                       timestamp: TimeInterval) -> Int? {
        guard momentum.isEmpty, !phase.contains(.cancelled) else { return nil }
        if phase.contains(.began) || (phase.isEmpty && timestamp - lastTimestamp > 0.45) {
            accumulatedX = 0
            didMove = false
        }
        lastTimestamp = timestamp
        guard !didMove, abs(x) > abs(y) * 1.2 else { return nil }
        accumulatedX += x
        guard abs(accumulatedX) >= 60 else { return nil }
        didMove = true
        return accumulatedX > 0 ? 1 : -1
    }
}
final class CalendarMacScrollView: NSScrollView {
    var onDiscreteScrollEnd: () -> Void = {}
    var initialOffset: CGFloat?
    private var initializedOffset = false
    private var appliedTitle: UUID?
    var titleToReveal: CalendarTitleFrame?

    override func layout() {
        super.layout()
        applyInitialOffset()
        revealTitle()
        #if DEBUG
        if window != nil { RenderStats.noteGridFrame(convert(bounds, to: nil), offset: contentView.bounds.minY) }
        #endif
    }

    func applyInitialOffset() {
        guard !initializedOffset, let initialOffset, let documentView, contentView.bounds.height > 0 else { return }
        initializedOffset = true
        let maximum = max(0, documentView.frame.height - contentView.bounds.height)
        contentView.scroll(to: CGPoint(x: 0, y: min(max(0, initialOffset), maximum)))
        reflectScrolledClipView(contentView)
    }

    func revealTitle() {
        guard let titleToReveal, titleToReveal.request != appliedTitle,
              let documentView, contentView.bounds.height > 0, documentView.frame.height > 0 else { return }
        appliedTitle = titleToReveal.request
        let current = contentView.bounds.minY
        let target = titleToReveal.reveal(from: current, viewport: contentView.bounds.height, content: documentView.frame.height)
        if abs(target - current) >= 0.5 {
            contentView.scroll(to: CGPoint(x: contentView.bounds.minX, y: target))
            reflectScrolledClipView(contentView)
        }
    }

    private var idleTimer: Timer?
    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if event.phase.isEmpty && event.momentumPhase.isEmpty { scheduleDiscreteScrollEnd() }
    }
    func scheduleDiscreteScrollEnd() {
        let deadline = Date(timeIntervalSinceNow: 0.15)
        if let idleTimer { idleTimer.fireDate = deadline; return }
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.idleTimer = nil
            self.onDiscreteScrollEnd()
        }
        idleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    func stopScrollCallbacks() {
        idleTimer?.invalidate()
        idleTimer = nil
        onDiscreteScrollEnd = {}
    }
    deinit { idleTimer?.invalidate() }
}

final class CalendarMacEventItem: NSCollectionViewItem {
    private var hosting: NSHostingView<AnyView>?
    var hostedContent: AnyView? { hosting?.rootView }
    private(set) var hostedID: String?
    private(set) var hostedContentKey: AnyHashable?
    private(set) var hostedEnvironment: CalendarMacEnvironmentToken?
    private(set) var hostAssignments = 0

    override func loadView() { view = CalendarMacCellView(frame: .zero) }
    func setHitTesting(_ enabled: Bool) { (view as? CalendarMacCellView)?.acceptsInput = enabled }
    func matches(id: String, contentKey: AnyHashable?, environment: CalendarMacEnvironmentToken) -> Bool {
        guard hosting != nil, let contentKey else { return false }
        return hostedID == id && hostedContentKey == contentKey && hostedEnvironment == environment
    }
    func setContent(_ content: AnyView, id: String, contentKey: AnyHashable?,
                    environment: CalendarMacEnvironmentToken) {
        if let hosting { hosting.rootView = content }
        else {
            let host = NSHostingView(rootView: content)
            host.sizingOptions = []
            host.frame = view.bounds
            host.autoresizingMask = [.width, .height]
            view.addSubview(host)
            hosting = host
        }
        hostedID = id
        hostedContentKey = contentKey
        hostedEnvironment = environment
        hostAssignments += 1
    }
}

struct CalendarMacCollectionViewport: NSViewRepresentable {
    let items: [CalendarMacViewportItem]
    let contentSize: CGSize
    let background: AnyView
    var backgroundKey: AnyHashable? = nil
    var overlay: AnyView = AnyView(EmptyView())
    var overlayKey: AnyHashable? = nil
    let initialOffset: CGFloat?
    var titleToReveal: CalendarTitleFrame? = nil
    var activeID: String?
    let onOffset: (CGFloat) -> Void
    var onScrollEnd: () -> Void = {}
    var slotActions: (CGPoint) -> [CalendarMacSlotAction] = { _ in [] }
    @Environment(\.self) private var environment

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(self, environment: environment)
    }
    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    final class Coordinator: NSObject, NSCollectionViewDataSource {
        let scroll = CalendarMacScrollView()
        private let collection = NSCollectionView()
        private let layout = CalendarMacCollectionLayout()
        private let backgroundHost = NSHostingView(rootView: AnyView(EmptyView()))
        private let overlayHost = CalendarMacPassthroughHostingView(rootView: AnyView(EmptyView()))
        private var items: [CalendarMacViewportItem] { layout.items }
        private var environment = EnvironmentValues()
        private var environmentToken = CalendarMacEnvironmentToken(EnvironmentValues())
        private var movingContent: [String: (key: AnyHashable, view: AnyView)] = [:]
        private var renderedBackgroundKey: AnyHashable?
        private var renderedBackgroundSize: CGSize?
        private var renderedBackgroundEnvironment: CalendarMacEnvironmentToken?
        private var renderedOverlayKey: AnyHashable?
        private var renderedOverlaySize: CGSize?
        private var renderedOverlayEnvironment: CalendarMacEnvironmentToken?
        private(set) var backgroundAssignments = 0
        private var observer: NSObjectProtocol?
        private var scrollEndObserver: NSObjectProtocol?
        private var slotMenuMonitor: Any?
        private var slotActions: (CGPoint) -> [CalendarMacSlotAction] = { _ in [] }
        private var onOffset: (CGFloat) -> Void = { _ in }
        private var onScrollEnd: () -> Void = {}
        private static let reuseID = NSUserInterfaceItemIdentifier("calendar.event")

        override init() {
            super.init()
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = false
            scroll.drawsBackground = false
            scroll.setAccessibilityIdentifier("mac.week.timeGrid")
            collection.setAccessibilityIdentifier("mac.calendar.viewport")
            collection.collectionViewLayout = layout
            collection.dataSource = self
            collection.isSelectable = false
            collection.backgroundColors = [.clear]
            collection.register(CalendarMacEventItem.self, forItemWithIdentifier: Self.reuseID)
            backgroundHost.sizingOptions = []
            collection.backgroundView = backgroundHost
            collection.backgroundViewScrollsWithContent = true
            overlayHost.sizingOptions = []
            overlayHost.wantsLayer = true
            overlayHost.layer?.zPosition = 100
            collection.addSubview(overlayHost)
            scroll.documentView = collection
            scroll.contentView.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.onOffset(max(0, self.scroll.contentView.bounds.minY))
            }
            scrollEndObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main
            ) { [weak self] _ in self?.onScrollEnd() }
            scroll.onDiscreteScrollEnd = { [weak self] in self?.onScrollEnd() }
            slotMenuMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
                guard event.type == .rightMouseDown || event.modifierFlags.contains(.control),
                      let self else { return event }
                return self.handleSlotMenu(event)
            }
        }
        func stopObserving() {
            if let slotMenuMonitor { NSEvent.removeMonitor(slotMenuMonitor) }
            slotMenuMonitor = nil
            slotActions = { _ in [] }
            scroll.stopScrollCallbacks()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if let scrollEndObserver { NotificationCenter.default.removeObserver(scrollEndObserver) }
            scrollEndObserver = nil
        }
        deinit {
            if let slotMenuMonitor { NSEvent.removeMonitor(slotMenuMonitor) }
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let scrollEndObserver { NotificationCenter.default.removeObserver(scrollEndObserver) }
        }

        func update(_ input: CalendarMacCollectionViewport, environment: EnvironmentValues) {
            let nextEnvironmentToken = CalendarMacEnvironmentToken(environment)
            let changedIDs = !items.elementsEqual(input.items) { $0.id == $1.id }
            let edits = changedIDs && collection.numberOfSections > 0
                && collection.numberOfItems(inSection: 0) == items.count
                ? CalendarViewportMembershipEdits.diff(from: items.map(\.id), to: input.items.map(\.id))
                : nil
            RenderStats.note("Grid.push")
            self.environment = environment
            self.environmentToken = nextEnvironmentToken
            onOffset = input.onOffset
            onScrollEnd = input.onScrollEnd
            slotActions = input.slotActions
            let shouldUpdateBackground: Bool
            if let backgroundKey = input.backgroundKey {
                shouldUpdateBackground = renderedBackgroundKey != backgroundKey
                    || renderedBackgroundSize != input.contentSize
                    || renderedBackgroundEnvironment != nextEnvironmentToken
            } else {
                shouldUpdateBackground = true
            }
            if shouldUpdateBackground {
                backgroundHost.rootView = AnyView(input.background
                    .frame(width: input.contentSize.width, height: input.contentSize.height, alignment: .topLeading)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.self, environment))
                renderedBackgroundKey = input.backgroundKey
                renderedBackgroundSize = input.contentSize
                renderedBackgroundEnvironment = nextEnvironmentToken
                backgroundAssignments += 1
                RenderStats.note("Grid.background")
            }
            let shouldUpdateOverlay: Bool
            if let overlayKey = input.overlayKey {
                shouldUpdateOverlay = renderedOverlayKey != overlayKey
                    || renderedOverlaySize != input.contentSize
                    || renderedOverlayEnvironment != nextEnvironmentToken
            } else {
                shouldUpdateOverlay = renderedOverlayKey != nil
            }
            if shouldUpdateOverlay {
                overlayHost.frame = CGRect(origin: .zero, size: input.contentSize)
                overlayHost.rootView = AnyView(input.overlay
                    .frame(width: input.contentSize.width, height: input.contentSize.height, alignment: .topLeading)
                    .environment(\.self, environment))
                renderedOverlayKey = input.overlayKey
                renderedOverlaySize = input.contentSize
                renderedOverlayEnvironment = nextEnvironmentToken
            } else if overlayHost.frame.size != input.contentSize {
                overlayHost.frame = CGRect(origin: .zero, size: input.contentSize)
            }
            let activeIndex = input.activeID.flatMap { id in input.items.firstIndex { $0.id.hasSuffix("|" + id) } }
            func updateLayout() {
                let changedFrames = layout.replaceItems(input.items)
                if changedFrames { RenderStats.note("Grid.relayout") }
                if changedFrames || layout.size != input.contentSize || layout.activeIndex != activeIndex {
                    layout.size = input.contentSize
                    layout.activeIndex = activeIndex
                    collection.setFrameSize(input.contentSize)
                    layout.invalidateLayout()
                }
            }
            movingContent.removeAll(keepingCapacity: true)
            if let edits {
                for case let cell as CalendarMacEventItem in collection.visibleItems() {
                    guard cell.hostedEnvironment == environmentToken, let id = cell.hostedID,
                          let key = cell.hostedContentKey, let view = cell.hostedContent else { continue }
                    movingContent[id] = (key, view)
                }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    collection.performBatchUpdates {
                        updateLayout()
                        if !edits.removed.isEmpty { collection.deleteItems(at: Set(edits.removed)) }
                        if !edits.inserted.isEmpty { collection.insertItems(at: Set(edits.inserted)) }
                        for move in edits.moved { collection.moveItem(at: move.from, to: move.to) }
                    }
                }
            } else {
                updateLayout()
                if changedIDs {
                    RenderStats.note("Grid.reload")
                    collection.reloadData()
                }
            }
            if !changedIDs || edits != nil {
                for index in collection.indexPathsForVisibleItems() where items.indices.contains(index.item) {
                    if let cell = collection.item(at: index) as? CalendarMacEventItem {
                        configure(cell, at: index.item)
                    }
                }
            }
            scroll.initialOffset = input.initialOffset
            scroll.titleToReveal = input.titleToReveal
            scroll.applyInitialOffset()
            scroll.revealTitle()
        }
        private func handleSlotMenu(_ event: NSEvent) -> NSEvent? {
            guard let window = scroll.window, event.window === window,
                  let parent = collection.superview else { return event }
            let scrollPoint = scroll.convert(event.locationInWindow, from: nil)
            guard scroll.contentView.frame.contains(scrollPoint) else { return event }
            let hit = collection.hitTest(parent.convert(event.locationInWindow, from: nil))
            let isBackground = hit === backgroundHost || hit?.isDescendant(of: backgroundHost) == true
            guard isBackground else { return event }
            let actions = slotActions(collection.convert(event.locationInWindow, from: nil))
            guard !actions.isEmpty else { return event }
            let menu = NSMenu()
            for action in actions {
                let item = NSMenuItem(title: action.title, action: #selector(performSlotAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = action
                menu.addItem(item)
            }
            NSMenu.popUpContextMenu(menu, with: event, for: scroll)
            return nil
        }
        @objc private func performSlotAction(_ sender: NSMenuItem) {
            (sender.representedObject as? CalendarMacSlotAction)?.perform()
        }
        private func content(at index: Int) -> AnyView {
            AnyView(items[index].content().environment(\.self, environment)
                .environment(\.calendarNativeCell, true))
        }
        private func configure(_ item: CalendarMacEventItem, at index: Int) {
            let entry = items[index]
            item.setHitTesting(entry.allowsHitTesting)
            if item.matches(id: entry.id, contentKey: entry.contentKey, environment: environmentToken) {
                return
            }
            let view: AnyView
            if let moving = movingContent[entry.id], moving.key == entry.contentKey {
                view = moving.view
            } else {
                view = content(at: index)
            }
            item.setContent(view, id: entry.id, contentKey: entry.contentKey,
                            environment: environmentToken)
            RenderStats.note("Grid.cellHost")
        }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: Self.reuseID, for: indexPath) as! CalendarMacEventItem
            configure(item, at: indexPath.item)
            return item
        }
    }
}
#endif
