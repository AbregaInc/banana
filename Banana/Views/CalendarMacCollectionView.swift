#if os(macOS)
import AppKit
import SwiftUI

private enum CalendarMacCellGraphPolicy {
    static let retainsGraph: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--calendar-stable-cell-graph")
        #else
        false
        #endif
    }()
}

struct CalendarMacViewportItem {
    let id: String
    let frame: CGRect
    var zIndex: Int = 0
    var allowsHitTesting = true
    let content: () -> AnyView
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

    override func layout() {
        super.layout()
        applyInitialOffset()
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

private final class CalendarMacEventItem: NSCollectionViewItem {
    private var hosting: NSHostingView<AnyView>?
    override func loadView() { view = CalendarMacCellView(frame: .zero) }
    func setHitTesting(_ enabled: Bool) { (view as? CalendarMacCellView)?.acceptsInput = enabled }
    func setContent(_ content: AnyView) {
        if let hosting { hosting.rootView = content }
        else {
            let host = NSHostingView(rootView: content)
            host.sizingOptions = []
            host.frame = view.bounds
            host.autoresizingMask = [.width, .height]
            view.addSubview(host)
            hosting = host
        }
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        if !CalendarMacCellGraphPolicy.retainsGraph {
            hosting?.rootView = AnyView(EmptyView())
        }
    }
}

struct CalendarMacCollectionViewport: NSViewRepresentable {
    let items: [CalendarMacViewportItem]
    let contentSize: CGSize
    let background: AnyView
    let initialOffset: CGFloat?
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
        private var items: [CalendarMacViewportItem] { layout.items }
        private var environment = EnvironmentValues()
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
            let changedIDs = !items.elementsEqual(input.items) { $0.id == $1.id }
            let changedFrames = layout.replaceItems(input.items)
            RenderStats.note("Grid.push")
            if changedFrames { RenderStats.note("Grid.relayout") }
            if changedIDs { RenderStats.note("Grid.reload") }
            self.environment = environment
            onOffset = input.onOffset
            onScrollEnd = input.onScrollEnd
            slotActions = input.slotActions
            backgroundHost.rootView = AnyView(input.background
                .frame(width: input.contentSize.width, height: input.contentSize.height, alignment: .topLeading)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .environment(\.self, environment))
            let activeIndex = input.activeID.flatMap { id in items.firstIndex { $0.id.hasSuffix("|" + id) } }
            if changedFrames || layout.size != input.contentSize || layout.activeIndex != activeIndex {
                layout.size = input.contentSize
                layout.activeIndex = activeIndex
                collection.setFrameSize(input.contentSize)
                layout.invalidateLayout()
            }
            if changedIDs { collection.reloadData() }
            else {
                for index in collection.indexPathsForVisibleItems() where items.indices.contains(index.item) {
                    let cell = collection.item(at: index) as? CalendarMacEventItem
                    cell?.setHitTesting(items[index.item].allowsHitTesting)
                    cell?.setContent(content(at: index.item))
                }
            }
            scroll.initialOffset = input.initialOffset
            scroll.applyInitialOffset()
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
            let content = items[index].content().environment(\.self, environment)
                .environment(\.calendarNativeCell, true)
            if CalendarMacCellGraphPolicy.retainsGraph { return AnyView(content) }
            return AnyView(content.id(items[index].id))
        }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: Self.reuseID, for: indexPath) as! CalendarMacEventItem
            item.setHitTesting(items[indexPath.item].allowsHitTesting)
            item.setContent(content(at: indexPath.item))
            return item
        }
    }
}
#endif
