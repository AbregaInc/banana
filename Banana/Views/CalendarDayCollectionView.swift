#if os(iOS)
import SwiftUI
import UIKit

final class CalendarMovePressRecognizer: UILongPressGestureRecognizer {
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        let allowed = super.canBePrevented(by: preventingGestureRecognizer)
        (view as? CalendarDayCollectionView)?.auditMove(
            "preventedBy \(type(of: preventingGestureRecognizer)) state=\(preventingGestureRecognizer.state.rawValue) allowed=\(allowed)")
        return allowed
    }
}

struct CalendarViewportItem {
    let id: String
    let frame: CGRect
    var focusID: String? = nil
    var zIndex: Int = 0
    var retainsActiveGesture = false
    var allowsHitTesting = true
    var move: CalendarViewportMove? = nil
    var meeting: (() -> CalendarMeetingCell)? = nil
    var openMeeting: (() -> Void)? = nil
    let content: () -> AnyView

    func namespaced(_ day: String) -> Self {
        let prefix = day + "|"
        return Self(id: prefix + id, frame: frame, focusID: focusID, zIndex: zIndex,
                    retainsActiveGesture: retainsActiveGesture, allowsHitTesting: allowsHitTesting,
                    move: move.map {
                        CalendarViewportMove(id: prefix + $0.id, columnWidth: $0.columnWidth,
                                             changed: $0.changed, ended: $0.ended, cancelled: $0.cancelled)
                    }, meeting: meeting, openMeeting: openMeeting, content: content)
    }

    func clipped(to column: CGRect) -> Self? {
        guard !frame.isEmpty else { return nil }
        if column.contains(frame) { return self }
        let clippedFrame = frame.intersection(column)
        guard !clippedFrame.isNull, !clippedFrame.isEmpty else { return nil }
        let clip = CalendarViewportClip(sourceSize: frame.size, visibleSize: clippedFrame.size,
            offset: CGSize(width: frame.minX - clippedFrame.minX, height: frame.minY - clippedFrame.minY))
        return Self(id: id, frame: clippedFrame, focusID: focusID, zIndex: zIndex,
                    retainsActiveGesture: retainsActiveGesture, allowsHitTesting: allowsHitTesting,
                    move: move, meeting: meeting.map { make in {
                        var value = make()
                        value.clip = clip
                        return value
                    } }, openMeeting: openMeeting) {
            AnyView(clip.view(content()))
        }
    }
}

struct CalendarViewportClip: Equatable {
    let sourceSize: CGSize
    let visibleSize: CGSize
    let offset: CGSize

    func view<Content: View>(_ content: Content) -> some View {
        content.frame(width: sourceSize.width, height: sourceSize.height)
            .offset(offset)
            .frame(width: visibleSize.width, height: visibleSize.height, alignment: .topLeading)
            .clipped()
            .contentShape([.interaction, .accessibility], Rectangle())
    }
}

struct CalendarMeetingCell: Equatable {
    let paint: CalendarEventPaint
    let label: String
    let size: CGSize
    let blocked: Bool
    let saving: Bool
    let optimisticStart: Date?
    let sortPriority: Double
    var clip: CalendarViewportClip? = nil
}

struct CalendarViewportMove {
    let id: String
    let columnWidth: CGFloat
    let changed: (CGSize) -> Void
    let ended: (CGSize) -> Bool
    let cancelled: () -> Void
}

private final class CalendarFixedFrameCell: UICollectionViewCell {
    var meetingID: String?
    var meetingContent: CalendarMeetingCell?
    var openMeeting: (() -> Void)?
    #if DEBUG
    private(set) var wasReused = false
    #endif
    override func preferredLayoutAttributesFitting(
        _ attributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes { attributes }

    override func prepareForReuse() {
        super.prepareForReuse()
        #if DEBUG
        wasReused = true
        #endif
        CalendarDayCollectionView.retireContent(of: self)
    }
}

private final class CalendarCellEnvironment: ObservableObject {
    @Published var values = EnvironmentValues()
}

private struct CalendarHostedMeeting: View {
    let content: CalendarMeetingCell
    @ObservedObject var inherited: CalendarCellEnvironment
    let open: () -> Void

    var body: some View {
        content.view(open: open)
            .environment(\.self, inherited.values)
            .environment(\.calendarNativeCell, true)
    }
}

private final class CalendarDayCollectionLayout: UICollectionViewLayout {
    private(set) var attributes: [UICollectionViewLayoutAttributes] = []
    private(set) var items: [CalendarViewportItem] = []

    @discardableResult
    func replaceItems(_ next: [CalendarViewportItem]) -> Bool {
        let changed = CalendarViewportAttributes.update(&attributes, from: items, to: next,
            sameGeometry: { $0.frame == $1.frame && $0.zIndex == $1.zIndex && $0.retainsActiveGesture == $1.retainsActiveGesture }
        ) { index, item in
            let attribute = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            attribute.frame = item.frame
            attribute.zIndex = item.zIndex
            attribute.alpha = item.retainsActiveGesture ? 0.75 : 1
            return attribute
        }
        items = next
        return changed
    }

    var height: CGFloat = 0
    var contentWidth: CGFloat?
    var activeItem: Int?

    override var collectionViewContentSize: CGSize {
        CGSize(width: contentWidth ?? collectionView?.bounds.width ?? 0, height: height)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        CalendarViewportAttributes.visible(attributes, items: items, rect: rect, active: activeItem, frame: { $0.frame })
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        attributes.indices.contains(indexPath.item) ? attributes[indexPath.item] : nil
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != collectionView?.bounds.size
    }
}

final class CalendarDayCollectionView: UICollectionView, UICollectionViewDataSource {
    private enum ConfigurationOrigin { case modelApply, dequeue, willDisplay }
    #if DEBUG && os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        let preferences = super.preferredFocusEnvironments
        StationaryCalendarProbe.recordGridPreferences(self, preferences: preferences)
        return preferences
    }
    var stationaryDequeues: [[String: Any]]?
    var stationaryVisibleIDs: [String] {
        indexPathsForVisibleItems.compactMap { items.indices.contains($0.item) ? items[$0.item].id : nil }.sorted()
    }
    #endif
    #if DEBUG
    private static let preservesHostingContent = ProcessInfo.processInfo.arguments.contains("--calendar-preserve-cell-host")
    private var dequeuedReusedCells = 0
    private var dequeuedWithHostingContent = 0
    private var reusedHostingViews = 0
    #endif

    static func retireContent(of cell: UICollectionViewCell) {
        if let fixed = cell as? CalendarFixedFrameCell {
            fixed.meetingID = nil
            fixed.meetingContent = nil
            fixed.openMeeting = nil
        }
        #if DEBUG
        if preservesHostingContent { return }
        #endif
        cell.contentConfiguration = nil
    }

    private static let viewportAuditEnabled: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--calendar-viewport-audit")
        #else
        false
        #endif
    }()
    private static let auditEnabled: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--calendar-native-move-audit")
        #else
        false
        #endif
    }()
    private var moveAudit: [String] = []
    private var droppedAuditEvents = 0
    #if DEBUG
    private var pageApplications = 0
    private var membershipReloads = 0
    private var configurationsByOrigin = (modelApply: 0, dequeue: 0, willDisplay: 0)
    private var cellConfigurations: Int {
        configurationsByOrigin.modelApply + configurationsByOrigin.dequeue + configurationsByOrigin.willDisplay
    }
    private func recordConfiguration(_ origin: ConfigurationOrigin) {
        guard Self.viewportAuditEnabled else { return }
        switch origin {
        case .modelApply: configurationsByOrigin.modelApply += 1
        case .dequeue: configurationsByOrigin.dequeue += 1
        case .willDisplay: configurationsByOrigin.willDisplay += 1
        }
    }
    private var layoutPasses = 0
    private var rulerChanges: [[String: Double]] = []
    var pageAudit: (() -> [String: Any])?

    #if targetEnvironment(simulator) || STRESS_DEVICE_AUDIT
    var stationaryActivity: (layouts: Int, configurations: Int, modelApply: Int, dequeue: Int, willDisplay: Int) {
        (layoutPasses, cellConfigurations, configurationsByOrigin.modelApply,
         configurationsByOrigin.dequeue, configurationsByOrigin.willDisplay)
    }

    private var stationaryReadableBounds: CGRect {
        guard let window else { return .null }
        return bounds.inset(by: UIEdgeInsets(top: 1, left: gutterWidth, bottom: 1, right: 1))
            .intersection(convert(window.bounds, from: window))
    }

    func stationaryEditableItemTops() -> [String: CGFloat] {
        let readable = stationaryReadableBounds
        var result: [String: CGFloat] = [:]
        for path in indexPathsForVisibleItems where items.indices.contains(path.item) {
            let item = items[path.item]
            guard item.move != nil, let cell = cellForItem(at: path), !cell.isHidden else { continue }
            let frame = cell.layer.presentation()?.frame ?? cell.frame
            let visible = readable.intersection(frame)
            if visible.width > 2, visible.height > 2 { result[item.id] = frame.minY }
        }
        return result
    }

    func stationaryMeetingFrames() -> [String: CGRect] {
        guard let display = window?.layer.presentation() else { return [:] }
        let readable = stationaryReadableBounds
        var frames: [String: CGRect] = [:]
        for path in indexPathsForVisibleItems where items.indices.contains(path.item) {
            let item = items[path.item]
            guard item.move != nil, let cell = cellForItem(at: path), !cell.isHidden,
                  let layer = cell.layer.presentation(), readable.intersects(layer.frame) else { continue }
            frames[item.id] = layer.convert(layer.bounds, to: display)
        }
        return frames
    }

    func stationaryItemGeometry(_ id: String) -> [String: Double] {
        let readable = stationaryReadableBounds
        var state = ["viewportTop": Double(readable.minY), "viewportBottom": Double(readable.maxY),
                     "viewportLeft": Double(readable.minX), "viewportRight": Double(readable.maxX)]
        guard !readable.isNull, let index = items.firstIndex(where: { $0.id == id }) else {
            return ["descriptorPresent": 0]
        }
        let item = items[index]
        state["descriptorPresent"] = 1
        state["descriptorTop"] = Double(item.frame.minY)
        state["descriptorLeft"] = Double(item.frame.minX)
        state["descriptorWidth"] = Double(item.frame.width)
        state["descriptorHeight"] = Double(item.frame.height)
        guard let cell = cellForItem(at: IndexPath(item: index, section: 0)), !cell.isHidden else { return state }
        let frame = cell.layer.presentation()?.frame ?? cell.frame
        let intersection = frame.intersection(readable)
        state["cellTop"] = Double(frame.minY)
        if intersection.width > 2, intersection.height > 2 { state["visibleTop"] = Double(frame.minY) }
        return state
    }

    func stationarySample(anchor: String?, expected: Set<String> = []) -> (String, [String: Double])? {
        guard let window else { return nil }
        let paths = indexPathsForVisibleItems.filter { items.indices.contains($0.item) }
        let path: IndexPath?
        if let anchor {
            path = paths.first { items[$0.item].id == anchor }
        } else {
            let readable = bounds.inset(by: UIEdgeInsets(top: 1, left: gutterWidth, bottom: 1, right: 1))
            path = paths.compactMap { path -> (IndexPath, CGFloat)? in
                let item = items[path.item]
                let id = item.id.split(separator: "|", maxSplits: 1).last.map(String.init) ?? item.id
                let visible = readable.intersection(item.frame)
                guard item.move != nil, expected.contains(id), !visible.isNull, !visible.isEmpty else { return nil }
                return (path, abs(visible.midY - readable.midY) + abs(visible.midX - readable.midX))
            }.min { $0.1 < $1.1 }?.0
        }
        let ruler = convert(CGPoint.zero, to: window).y
        var sample: [String: Double] = ["time": CACurrentMediaTime(), "rulerY": ruler,
            "scrollY": contentOffset.y, "layouts": Double(layoutPasses), "reloads": Double(membershipReloads),
            "configurations": Double(cellConfigurations), "applies": Double(pageApplications)]
        if let path, let cell = cellForItem(at: path), let layer = cell.layer.presentation(),
           let displayedWindow = window.layer.presentation() {
            let frame = layer.convert(layer.bounds, to: displayedWindow)
            sample["x"] = frame.minX; sample["y"] = frame.minY
            sample["width"] = frame.width; sample["height"] = frame.height
            return (items[path.item].id, sample)
        }
        return anchor.map { ($0, sample) }
    }
    #endif
    #endif

    func auditMove(_ message: @autoclosure () -> String) {
        guard Self.auditEnabled else { return }
        if moveAudit.count < 128 { moveAudit.append(message()) }
        else { droppedAuditEvents += 1 }
    }

    override var accessibilityValue: String? {
        get {
            if Self.viewportAuditEnabled {
                var payload: [String: Any] = ["x": contentOffset.x, "y": contentOffset.y,
                    "width": bounds.width, "height": bounds.height,
                    "contentWidth": contentSize.width, "contentHeight": contentSize.height,
                    "gutterX": frozenGutter?.frame.minX ?? 0,
                    "visibleCells": visibleCells.count, "descriptors": items.count,
                    "visibleIDs": indexPathsForVisibleItems.filter { items.indices.contains($0.item) }
                        .sorted().map { items[$0.item].id }]
                #if DEBUG
                let columns = CGRect(x: bounds.minX + gutterWidth, y: 0,
                                     width: max(0, bounds.width - gutterWidth), height: contentSize.height)
                payload["displayedColumnDescriptors"] = items.filter { !$0.frame.intersection(columns).isEmpty }.count
                payload["columnSelection"] = columnSelectionAudit?()
                payload["applies"] = pageApplications
                payload["reloads"] = membershipReloads
                payload["cellConfigurations"] = cellConfigurations
                payload["dequeuedReusedCells"] = dequeuedReusedCells
                payload["dequeuedWithHostingContent"] = dequeuedWithHostingContent
                payload["reusedHostingViews"] = reusedHostingViews
                payload["layouts"] = layoutPasses
                payload["rulerChanges"] = rulerChanges
                #if targetEnvironment(simulator) || STRESS_DEVICE_AUDIT
                if !StationaryCalendarProbe.checkpoint.isEmpty {
                    payload["stationaryUpdate"] = StationaryCalendarProbe.checkpoint
                    payload["stationaryResult"] = StationaryCalendarProbe.result
                }
                #endif
                let origin = convert(bounds, to: window).origin
                payload["windowX"] = origin.x
                payload["windowY"] = origin.y
                if let pageAudit { payload.merge(pageAudit()) { _, latest in latest } }
                #endif
                return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
                    .flatMap { String(data: $0, encoding: .utf8) }
            }
            return Self.auditEnabled ? "nativeMoves=\(Self.nativeMovementEnabled);localFeedback=\(Self.localMovementFeedbackEnabled);dropped=\(droppedAuditEvents);" + moveAudit.joined(separator: ";")
                : super.accessibilityValue
        }
        set { super.accessibilityValue = newValue }
    }
    static let nativeMovementEnabled: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--calendar-swiftui-day-move")
        #else
        true
        #endif
    }()
    static let simultaneousMovementEnabled: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--calendar-move-exclusive")
        #else
        true
        #endif
    }()
    static let localMovementFeedbackEnabled: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--calendar-parent-move-feedback")
        #else
        true
        #endif
    }()
    private let deferredCells = NSHashTable<UICollectionViewCell>.weakObjects()
    private let calendarLayout = CalendarDayCollectionLayout()
    private var items: [CalendarViewportItem] { calendarLayout.items }
    private let meetingEnvironment = CalendarCellEnvironment()
    weak var calendarBackground: UIView?
    weak var frozenGutter: UIView?
    var gutterWidth: CGFloat = 0
    #if DEBUG
    var columnSelectionAudit: (() -> String)?
    #endif

    func updatePinnedGutter() {
        guard let frozenGutter else { return }
        frozenGutter.frame = CGRect(x: contentOffset.x, y: 0, width: gutterWidth, height: calendarLayout.height)
        bringSubviewToFront(frozenGutter)
    }
    private var previewID: String?
    private var previewOffset = CGSize.zero
    private var previewFinishing = false
    private weak var previewCell: UICollectionViewCell?

    private static let prefetchesCells: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--calendar-prefetch-cells")
        #else
        false
        #endif
    }()

    init() {
        super.init(frame: .zero, collectionViewLayout: calendarLayout)
        register(CalendarFixedFrameCell.self, forCellWithReuseIdentifier: "event")
        dataSource = self
        isPrefetchingEnabled = Self.prefetchesCells
        selfSizingInvalidation = .disabled
        accessibilityIdentifier = "calendar.nativeDay.viewport"
        NotificationCenter.default.addObserver(self, selector: #selector(handleAccessibleFocus(_:)),
                                               name: UIAccessibility.elementFocusedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)),
                                               name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    #if STRESS_DEVICE_AUDIT && !BANANA_PUBLIC
    override func didMoveToWindow() {
        super.didMoveToWindow()
        StressPresentationClock.attach(to: self, surface: .calendar)
    }
    #endif

    func moveTarget(at point: CGPoint) -> CalendarViewportMove? {
        guard frozenGutter?.frame.contains(point) != true else { return nil }
        let target = items.last { $0.move != nil && $0.frame.contains(point) }?.move
        auditMove("hit \(point) -> \(target?.id ?? "none") of \(items.count)")
        return target
    }

    func containsMoveTarget(_ id: String) -> Bool {
        items.contains { $0.move?.id == id }
    }

    func beginMovePreview(_ target: CalendarViewportMove) {
        cancelMovePreview()
        previewID = target.id
        calendarLayout.activeItem = items.firstIndex { $0.id == target.id }
        calendarLayout.invalidateLayout()
        bindMovePreview()
    }

    func updateMovePreview(_ target: CalendarViewportMove, translation: CGSize) {
        guard previewID == target.id else { return }
        previewOffset = CGSize(width: (translation.width / max(1, target.columnWidth)).rounded() * target.columnWidth,
                               height: translation.height)
        applyMovePreview()
    }

    func finishMovePreview() { previewFinishing = true }

    func cancelMovePreview() {
        previewCell?.transform = .identity
        previewCell?.alpha = 1
        previewCell?.layer.shadowOpacity = 0
        previewCell?.layer.zPosition = 0
        previewCell = nil
        previewID = nil
        calendarLayout.activeItem = nil
        calendarLayout.invalidateLayout()
        previewOffset = .zero
        previewFinishing = false
    }

    private func bindMovePreview() {
        guard let previewID, let index = items.firstIndex(where: { $0.id == previewID }) else { return }
        previewCell = cellForItem(at: IndexPath(item: index, section: 0))
        applyMovePreview()
    }

    private func applyMovePreview() {
        previewCell?.transform = CGAffineTransform(translationX: previewOffset.width, y: previewOffset.height)
        previewCell?.alpha = 0.75
        previewCell?.layer.zPosition = 1
        previewCell?.layer.shadowColor = UIColor.black.cgColor
        previewCell?.layer.shadowOpacity = 0.25
        previewCell?.layer.shadowRadius = 6
        previewCell?.layer.shadowOffset = CGSize(width: 0, height: 3)
    }

    private struct MembershipEdits {
        var removed: [IndexPath]
        var inserted: [IndexPath]
        var moved: [(from: IndexPath, to: IndexPath)] = []
    }

    private func membershipEdits(to next: [CalendarViewportItem]) -> MembershipEdits? {
        let oldIDs = items.map(\.id)
        let newIDs = next.map(\.id)
        let oldSet = Set(oldIDs), newSet = Set(newIDs)
        guard oldSet.count == oldIDs.count, newSet.count == newIDs.count, !oldSet.isDisjoint(with: newSet)
        else { return nil }
        let removed = oldIDs.indices.filter { !newSet.contains(oldIDs[$0]) }.map { IndexPath(item: $0, section: 0) }
        let inserted = newIDs.indices.filter { !oldSet.contains(newIDs[$0]) }.map { IndexPath(item: $0, section: 0) }
        var edits = MembershipEdits(removed: removed, inserted: inserted)
        if !oldIDs.lazy.filter(newSet.contains).elementsEqual(newIDs.lazy.filter(oldSet.contains)) {
            #if DEBUG && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
            if ProcessInfo.processInfo.arguments.contains("--calendar-reload-reordered-cells") { return nil }
            #endif
            let destination = Dictionary(uniqueKeysWithValues: zip(newIDs, newIDs.indices))
            for (source, id) in oldIDs.enumerated() {
                guard let target = destination[id], target != source else { continue }
                edits.moved.append((IndexPath(item: source, section: 0), IndexPath(item: target, section: 0)))
            }
        }
        return edits
    }

    func apply(_ next: [CalendarViewportItem], height: CGFloat, width: CGFloat? = nil,
               environment: EnvironmentValues, preservesActiveGesture: Bool, samePage: Bool = false) {
        #if DEBUG && os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
        StationaryCalendarProbe.mark("gridApplyBegin", grid: self)
        defer { StationaryCalendarProbe.mark("gridApplyEnd", grid: self) }
        #endif
        #if DEBUG
        if Self.viewportAuditEnabled { pageApplications += 1 }
        #endif
        if previewFinishing || (previewID != nil && !next.contains(where: { $0.id == previewID })) {
            cancelMovePreview()
        }
        RenderStats.note("Grid.push")
        let membershipChanged = !items.elementsEqual(next) { $0.id == $1.id }
        meetingEnvironment.values = environment
        let activeItem = next.firstIndex { $0.id == previewID || $0.retainsActiveGesture }
        func updateLayout() {
            let changedFrames = calendarLayout.replaceItems(next)
            if changedFrames { RenderStats.note("Grid.relayout") }
            if changedFrames || calendarLayout.height != height || calendarLayout.contentWidth != width ||
                calendarLayout.activeItem != activeItem {
                calendarLayout.height = height
                calendarLayout.contentWidth = width
                calendarLayout.activeItem = activeItem
                calendarLayout.invalidateLayout()
            }
        }
        let edits = membershipChanged && samePage && window != nil && numberOfItems(inSection: 0) == items.count
            ? membershipEdits(to: next) : nil
        if let edits {
            UIView.performWithoutAnimation {
                performBatchUpdates {
                    updateLayout()
                    self.deleteItems(at: edits.removed)
                    self.insertItems(at: edits.inserted)
                    for move in edits.moved { self.moveItem(at: move.from, to: move.to) }
                }
            }
        } else {
            updateLayout()
            if membershipChanged {
                #if DEBUG
                if Self.viewportAuditEnabled { membershipReloads += 1 }
                #endif
                RenderStats.note("Grid.reload")
                reloadData()
            }
        }
        if (!membershipChanged || edits != nil), !preservesActiveGesture && previewID == nil {
            for path in indexPathsForVisibleItems {
                if let cell = cellForItem(at: path) { configure(cell, at: path, origin: .modelApply) }
            }
        }
        calendarBackground?.frame = CGRect(x: 0, y: 0, width: width ?? bounds.width, height: height)
        updatePinnedGutter()
        for path in indexPathsForVisibleItems {
            guard items.indices.contains(path.item), let cell = cellForItem(at: path) else { continue }
            cell.layer.shadowColor = UIColor.black.cgColor
            cell.layer.shadowOpacity = items[path.item].retainsActiveGesture ? 0.25 : 0
            cell.layer.shadowRadius = 6
            cell.layer.shadowOffset = CGSize(width: 0, height: 3)
        }
        bindMovePreview()
    }

    var prepareOpeningPosition: ((CalendarDayCollectionView) -> Void)?

    private struct RulerPosition {
        var viewport: CGRect
        var windowSize: CGSize
        var topInWindow: CGFloat
        var offset: CGFloat
        var contentHeight: CGFloat
    }
    private weak var rulerWindow: UIWindow?
    private var rulerPosition: RulerPosition?
    var openingRulerOffset: CGFloat?
    var onRulerRepositioned: ((CGFloat) -> Void)?

    private var footerHeight: CGFloat = 0
    private var editCover: CGFloat = 0
    private var currentRequest: CalendarTitleFrame?
    private var focusedTitle: CalendarTitleFrame?
    private var lastViewport: CGSize = .zero

    func configureViewport(footer: CGFloat, title: CalendarTitleFrame?, editCover: CGFloat = 0) {
        guard footer != footerHeight || title != currentRequest || self.editCover != editCover else { return }
        footerHeight = footer
        self.editCover = editCover
        if currentRequest != title {
            if title?.request != currentRequest?.request || focusedTitle?.request == currentRequest?.request {
                focusedTitle = title
                lastViewport = .zero
            }
            currentRequest = title
        }
        setNeedsLayout()
    }

    func stopFollowingTitle() {
        focusedTitle = nil
        openingRulerOffset = nil
    }

    @objc private func keyboardFrameChanged(_ note: Notification) {
        if window != nil { setNeedsLayout() }
    }

    @objc private func handleAccessibleFocus(_ note: Notification) {
        guard window != nil else { return }
        var candidate = note.userInfo?[UIAccessibility.focusedElementUserInfoKey]
        for _ in 0..<12 {
            if let view = candidate as? UIView {
                followCell(containing: view)
                return
            }
            guard let element = candidate as? UIAccessibilityElement else { return }
            candidate = element.accessibilityContainer
        }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let view = context.nextFocusedView { followCell(containing: view) }
    }

    private func followCell(containing view: UIView) {
        guard view.isDescendant(of: self) else { return }
        var ancestor: UIView? = view
        while let node = ancestor, node !== self {
            if let cell = node as? CalendarFixedFrameCell, let path = indexPath(for: cell),
               items.indices.contains(path.item), items[path.item].focusID != nil {
                let frame = items[path.item].frame
                focusedTitle = CalendarTitleFrame(request: UUID(), top: frame.minY, height: frame.height)
                lastViewport = .zero
                setNeedsLayout()
                return
            }
            ancestor = node.superview
        }
    }

    private func measureBottomControls() {
        guard let window, !bounds.isEmpty, !isDragging, !isDecelerating else { return }
        let keyboard = window.keyboardLayoutGuide.layoutFrame
        let covered = keyboard.height > window.safeAreaInsets.bottom + 1
        let extra = CalendarTitleFrame.bottomInset(viewBottom: convert(bounds, to: window).maxY,
            safeBottom: window.safeAreaLayoutGuide.layoutFrame.maxY, keyboardTop: covered ? keyboard.minY : nil,
            footer: footerHeight, automatic: adjustedContentInset.bottom - contentInset.bottom,
            sheetTop: editCover > 0 ? max(0, window.bounds.maxY - editCover) : nil)
        if abs(contentInset.bottom - extra) >= 0.5 {
            contentInset.bottom = extra
            verticalScrollIndicatorInsets.bottom = extra
        }
    }

    private func revealFocusedTitle() {
        guard let focusedTitle, !isTracking, !isDragging, !isDecelerating, window != nil,
              calendarViewportHeight > 0, contentSize.height > 0 else { return }
        let viewport = CGSize(width: bounds.width, height: calendarViewportHeight)
        guard lastViewport != viewport else { return }
        lastViewport = viewport
        openingRulerOffset = nil
        let target = focusedTitle.reveal(from: contentOffset.y, viewport: viewport.height, content: contentSize.height)
        if abs(contentOffset.y - target) >= 0.5 {
            contentOffset.y = target
            onRulerRepositioned?(target)
        }
    }

    private func preserveRulerWhenResized() {
        guard let window, !bounds.isEmpty else { rulerPosition = nil; return }
        if isTracking || isDragging { openingRulerOffset = nil }
        let viewport = frame
        let windowSize = window.bounds.size
        let top = convert(bounds, to: window).minY
        if let previous = rulerPosition, rulerWindow === window,
           previous.viewport == viewport, previous.windowSize == windowSize, previous.topInWindow == top {
            rulerPosition?.offset = contentOffset.y
            rulerPosition?.contentHeight = contentSize.height
            return
        }
        #if DEBUG
        if Self.viewportAuditEnabled, rulerChanges.count < 24 {
            rulerChanges.append(["time": ProcessInfo.processInfo.systemUptime, "top": top,
                "height": bounds.height, "offset": contentOffset.y,
                "previousOffset": rulerPosition?.offset ?? -1, "previousTop": rulerPosition?.topInWindow ?? -1,
                "visibleLayer": layer.presentation() == nil ? 0 : 1, "content": contentSize.height])
        }
        #endif
        if let openingRulerOffset, layer.presentation() == nil, !isTracking, !isDragging {
            let target = min(max(0, openingRulerOffset), max(0, contentSize.height - calendarViewportHeight))
            if contentOffset.y != target { contentOffset.y = target }
        } else if let previous = rulerPosition, rulerWindow === window,
           previous.windowSize == windowSize, previous.viewport.width == viewport.width,
           previous.contentHeight == contentSize.height, !isTracking, !isDragging, !isDecelerating,
           previous.offset >= 0 {
            openingRulerOffset = nil
            let maximum = max(0, contentSize.height - calendarViewportHeight)
            let target = previous.offset == 0 ? 0 : min(maximum, max(0, previous.offset + top - previous.topInWindow))
            if abs(target - contentOffset.y) > 0.1 {
                contentOffset.y = target
                onRulerRepositioned?(target)
            }
        }
        rulerWindow = window
        rulerPosition = RulerPosition(viewport: viewport, windowSize: windowSize, topInWindow: top,
                                      offset: contentOffset.y, contentHeight: contentSize.height)
    }

    override func layoutSubviews() {
        #if DEBUG && os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
        StationaryCalendarProbe.mark("gridLayoutBegin", grid: self)
        defer { StationaryCalendarProbe.mark("gridLayoutEnd", grid: self) }
        #endif
        super.layoutSubviews()
        #if DEBUG
        if Self.viewportAuditEnabled { layoutPasses += 1 }
        #endif
        if bounds.width > 0, bounds.height > 0, let prepareOpeningPosition {
            self.prepareOpeningPosition = nil
            prepareOpeningPosition(self)
        }
        measureBottomControls()
        preserveRulerWhenResized()
        revealFocusedTitle()
        #if DEBUG
        if window != nil { RenderStats.noteGridFrame(convert(bounds, to: nil), offset: contentOffset.y) }
        #endif
        if deferredCells.count > 0 {
            for cell in deferredCells.allObjects {
                guard let path = indexPath(for: cell), items.indices.contains(path.item),
                      shouldHost(items[path.item]) else { continue }
                configure(cell, at: path, origin: .willDisplay)
            }
        }
        if let calendarBackground {
            calendarBackground.frame = CGRect(x: 0, y: 0, width: calendarLayout.collectionViewContentSize.width, height: calendarLayout.height)
            sendSubviewToBack(calendarBackground)
        }
        bindMovePreview()
        updatePinnedGutter()
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = dequeueReusableCell(withReuseIdentifier: "event", for: indexPath)
        #if DEBUG && os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
        if let count = stationaryDequeues?.count, count < 512, items.indices.contains(indexPath.item) {
            let item = items[indexPath.item]
            stationaryDequeues?.append(["time": CACurrentMediaTime(), "id": item.id,
                "item": indexPath.item, "frame": [item.frame.minX, item.frame.minY, item.frame.width, item.frame.height],
                "bounds": [bounds.minX, bounds.minY, bounds.width, bounds.height]])
        }
        #endif
        #if DEBUG
        var previousHost: UIView?
        if Self.viewportAuditEnabled, (cell as? CalendarFixedFrameCell)?.wasReused == true {
            dequeuedReusedCells += 1
            if cell.contentConfiguration != nil {
                dequeuedWithHostingContent += 1
                previousHost = cell.contentView
            }
        }
        #endif
        configure(cell, at: indexPath, origin: .dequeue)
        #if DEBUG
        if let previousHost, cell.contentView === previousHost { reusedHostingViews += 1 }
        #endif
        return cell
    }

    func prepareForDisplay(_ cell: UICollectionViewCell, at path: IndexPath) {
        guard items.indices.contains(path.item) else { return }
        if cell.contentConfiguration == nil ||
            (items[path.item].meeting != nil && (cell as? CalendarFixedFrameCell)?.meetingID != items[path.item].id) {
            configure(cell, at: path, origin: .willDisplay)
        }
    }

    func endedDisplaying(_ cell: UICollectionViewCell) {
        deferredCells.remove(cell)
        Self.retireContent(of: cell)
    }

    private func shouldHost(_ item: CalendarViewportItem) -> Bool {
        if item.retainsActiveGesture || item.id == previewID { return true }
        let upcoming = isDragging || isTracking || isDecelerating
            ? bounds.insetBy(dx: -bounds.width / 4, dy: -bounds.height / 4) : bounds
        return upcoming.intersects(item.frame)
    }

    private func configure(_ cell: UICollectionViewCell, at path: IndexPath, origin: ConfigurationOrigin) {
        guard items.indices.contains(path.item) else { return }
        let item = items[path.item]
        if !shouldHost(item) {
            if cell.contentConfiguration != nil { Self.retireContent(of: cell) }
            deferredCells.add(cell)
            return
        }
        deferredCells.remove(cell)
        if previewCell === cell { previewCell = nil }
        cell.transform = .identity
        cell.alpha = item.retainsActiveGesture ? 0.75 : 1
        cell.layer.shadowOpacity = item.retainsActiveGesture ? 0.25 : 0
        cell.layer.zPosition = CGFloat(item.zIndex)
        let fixed = cell as? CalendarFixedFrameCell
        fixed?.openMeeting = item.openMeeting
        if let fixed, let meeting = item.meeting?() {
            if fixed.meetingID != item.id || fixed.meetingContent != meeting || cell.contentConfiguration == nil {
                fixed.meetingContent = meeting
                fixed.meetingID = item.id
                let inherited = meetingEnvironment
                let id = item.id
                cell.contentConfiguration = UIHostingConfiguration {
                    CalendarHostedMeeting(content: meeting, inherited: inherited, open: { [weak fixed] in
                        fixed?.openMeeting?()
                    }).id(id)
                }.margins(.all, 0).minSize(width: 0, height: 0)
                #if DEBUG
                recordConfiguration(origin)
                #endif
            }
        } else {
            fixed?.meetingID = nil
            fixed?.meetingContent = nil
            let environment = meetingEnvironment.values
            cell.contentConfiguration = UIHostingConfiguration {
                item.content()
                    .environment(\.self, environment)
                    .environment(\.calendarNativeCell, true)
                    .id(item.id)
            }.margins(.all, 0).minSize(width: 0, height: 0)
            #if DEBUG
            recordConfiguration(origin)
            #endif
        }
        cell.backgroundColor = .clear
        cell.isUserInteractionEnabled = item.allowsHitTesting
        cell.clipsToBounds = false
        cell.contentView.clipsToBounds = false
        if item.id == previewID {
            previewCell = cell
            applyMovePreview()
        }
    }
}
#endif
