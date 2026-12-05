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

/// Geometry is supplied by the same calendar rules as the reference renderer. Only cells
/// intersecting UIKit's requested viewport instantiate their SwiftUI event content.
struct CalendarViewportItem {
    let id: String
    let frame: CGRect
    var zIndex: Int = 0
    var retainsActiveGesture = false
    var allowsHitTesting = true
    var move: CalendarViewportMove? = nil
    var meeting: (() -> CalendarMeetingCell)? = nil
    var openMeeting: (() -> Void)? = nil
    let content: () -> AnyView

    /// One overnight occurrence can have cells in multiple visible day columns.
    /// Namespace viewport tracking only; callbacks still act on the original occurrence.
    func namespaced(_ day: String) -> Self {
        let prefix = day + "|"
        return Self(id: prefix + id, frame: frame, zIndex: zIndex,
                    retainsActiveGesture: retainsActiveGesture, allowsHitTesting: allowsHitTesting,
                    move: move.map {
                        CalendarViewportMove(id: prefix + $0.id, columnWidth: $0.columnWidth,
                                             changed: $0.changed, ended: $0.ended, cancelled: $0.cancelled)
                    }, meeting: meeting, openMeeting: openMeeting, content: content)
    }

    /// Match the reference column's clipping without relaying out a partially visible title.
    func clipped(to column: CGRect) -> Self? {
        guard !frame.isEmpty else { return nil }
        if column.contains(frame) { return self }
        let clippedFrame = frame.intersection(column)
        guard !clippedFrame.isNull, !clippedFrame.isEmpty else { return nil }
        let clip = CalendarViewportClip(sourceSize: frame.size, visibleSize: clippedFrame.size,
            offset: CGSize(width: frame.minX - clippedFrame.minX, height: frame.minY - clippedFrame.minY))
        return Self(id: id, frame: clippedFrame, zIndex: zIndex,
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

/// The displayed state of a confirmed meeting. A tap can use newer provider details
/// while the tile's artwork, accessibility label and geometry stay the same.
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
    /// True when committing or asking about recurrence schedules a model/UI publication.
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

/// Only the hosted tiles subscribe. Reading the current environment while configuring
/// another UIKit cell must never subscribe the representable that publishes it.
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

/// This is the scroll view itself, not a full-day collection nested inside another scroll.
/// UIKit therefore sees the actual viewport and can recycle offscreen event cells.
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

    /// Retirement and reuse go through the same policy. Clearing the configuration releases
    /// the artwork lease. The opt-in comparison lets UIKit update its existing content view.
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
    // Cumulative counts let a test compare a swipe with the preceding quiet screen.
    // They do not require a display link or another timer in the measured app.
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

    /// Window-space presentation rectangles for the visible appointments in the audit.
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

    /// A persistent cell, its displayed frame and the clock ruler in window coordinates.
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
                // Include the full height of the displayed columns. An adjacent preloaded
                // day may have events even when the selected day is empty for a create gesture.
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
        // Experiment: UIKit cell prefetching prepares cells ahead of display. Off in production
        // until matched frame, memory and reverse-scroll evidence says otherwise.
        isPrefetchingEnabled = Self.prefetchesCells
        selfSizingInvalidation = .disabled
        accessibilityIdentifier = "calendar.nativeDay.viewport"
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
        // Match paint order, ignoring the noninteractive current-time line/travel decoration.
        // This uses prepared rectangles, never lane allocation or text layout at touch time.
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
        // Pointer updates change only this cell's compositor transform. No SwiftUI parent
        // publication, lane allocation, text layout or snapshot replacement on the move path.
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

    /// UIKit keeps surviving cells on the same page, including when an edited start time
    /// moves an event past its neighbors. Batch coordinates refer to the old and new arrays.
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
            // Insertions and removals alone shift indices automatically. For a permutation,
            // place every surviving ID whose absolute position changes. The rest are already
            // at their destination. A dense provider update takes one pass over each array.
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
        let membershipChanged = !items.elementsEqual(next) { $0.id == $1.id }
        meetingEnvironment.values = environment
        let activeItem = next.firstIndex { $0.id == previewID || $0.retainsActiveGesture }
        func updateLayout() {
            let changedFrames = calendarLayout.replaceItems(next)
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
                reloadData()
            }
        }
        if (!membershipChanged || edits != nil), !preservesActiveGesture && previewID == nil {
            // Preserve the hosting subtree that owns an in-flight event drag. Its native
            // frame still follows the drag; the latest semantic content is applied on release.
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

    /// When a row above the grid appears or a recovery bar takes space below it, keep
    /// the same hour under the reader's eye. At midnight, keep the start of the day.
    private func preserveRulerWhenResized() {
        guard let window, !bounds.isEmpty else { rulerPosition = nil; return }
        // The opening hour applies until the person scrolls; after that their position wins.
        if isTracking || isDragging { openingRulerOffset = nil }
        let viewport = frame
        let windowSize = window.bounds.size
        // A reminder band can move the grid's ancestor without changing the collection's
        // own frame. Compare its actual top on the screen before reusing the old offset.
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
        // SwiftUI can measure the navigation and all-day rows again before this grid
        // first reaches the screen. Clamp the requested opening hour to the final bounds.
        // Once presented, a resize instead preserves the hour already visible in the window.
        if let openingRulerOffset, layer.presentation() == nil, !isTracking, !isDragging {
            let target = min(max(0, openingRulerOffset), max(0, contentSize.height - bounds.height))
            if contentOffset.y != target { contentOffset.y = target }
        } else if let previous = rulerPosition, rulerWindow === window,
           previous.windowSize == windowSize, previous.viewport.width == viewport.width,
           previous.contentHeight == contentSize.height, !isTracking, !isDragging, !isDecelerating,
           previous.offset >= 0 {
            openingRulerOffset = nil
            let maximum = max(0, contentSize.height - bounds.height)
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
        preserveRulerWhenResized()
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
        // Native movement can hold a tile outside its model frame. While scrolling,
        // prepare the leading edge early enough to display it on a quick reversal.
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
