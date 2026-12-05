#if DEBUG && os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
import UIKit

/// Measures changes underneath a reader who stays at the same hour. Only the isolated
/// stress route starts this display link. It samples presentation geometry, not touch latency.
@MainActor
final class StationaryCalendarProbe: NSObject {
    static private(set) var checkpoint = ""
    static private(set) var result: [String: Double] = [:]
    static let tracksUpdates = ProcessInfo.processInfo.arguments.contains("--stress-calendar-updates")
    static var overflowItem: ((_ day: String, _ id: String) -> (start: Date, count: Int)?)?
    private weak var viewport: CalendarDayCollectionView?
    private let anchor: String
    private var phase = "quiet"
    private var frames: [String: [[String: Double]]] = [:]

    private static weak var observingFocus: StationaryCalendarProbe?
    private let focusIDs = NSMapTable<AnyObject, NSNumber>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private var nextFocusID = 0
    private var focusEvents: [[String: Any]] = []

    private func focusDescription(_ item: (any UIFocusItem)?) -> [String: Any] {
        guard let item else { return ["state": "none"] }
        return describeEnvironment(item)
    }

    private func describeEnvironment(_ item: any UIFocusEnvironment) -> [String: Any] {
        let identity: NSNumber
        if let existing = focusIDs.object(forKey: item) {
            identity = existing
        } else {
            nextFocusID += 1
            identity = NSNumber(value: nextFocusID)
            focusIDs.setObject(identity, forKey: item)
        }
        var description: [String: Any] = ["type": String(describing: type(of: item)), "object": identity]
        var environment: (any UIFocusEnvironment)? = item
        var ancestors: [String] = []
        while let current = environment, ancestors.count < 12 {
            ancestors.append(String(describing: type(of: current)))
            if let view = current as? UIView, let id = view.accessibilityIdentifier, !id.isEmpty {
                description["identifier"] = id
                break
            }
            environment = current.parentFocusEnvironment
        }
        description["ancestry"] = ancestors
        if let view = item as? UIView, let window = view.window {
            let frame = view.convert(view.bounds, to: window)
            description["windowFrame"] = [frame.minX, frame.minY, frame.width, frame.height]
        }
        return description
    }

    static func recordGridPreferences(_ grid: CalendarDayCollectionView, preferences: [any UIFocusEnvironment]) {
        guard let probe = observingFocus, probe.viewport === grid,
              probe.phase == "reminder-completion" || probe.phase == "reminder-undo" else { return }
        probe.focusEvents.append(["phase": probe.phase, "event": "gridPreferences", "time": CACurrentMediaTime(),
                                  "preferences": preferences.map(probe.describeEnvironment)])
    }

    private var actionBoundaries: [[String: Any]] = []

    /// All boundaries share the native touch and display-link clock. Limit recording
    /// to the two real actions and to the grid observed by this isolated fixture.
    static func mark(_ event: String, grid: CalendarDayCollectionView? = nil) {
        guard let probe = observingFocus, grid == nil || grid === probe.viewport,
              probe.phase == "reminder-completion" || probe.phase == "reminder-undo" else { return }
        probe.actionBoundaries.append(["phase": probe.phase, "event": event, "time": CACurrentMediaTime()])
    }

    private func recordFocusBoundary(_ boundary: String) {
        guard let viewport else { return }
        let system = UIFocusSystem.focusSystem(for: viewport)
        focusEvents.append(["phase": phase, "event": boundary, "time": CACurrentMediaTime(),
                            "hasFocusSystem": system != nil, "item": focusDescription(system?.focusedItem)])
    }

    @objc private func focusUpdated(_ notification: Notification) {
        guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
        else { return }
        if let system = notification.object as? UIFocusSystem, let viewport,
           system !== UIFocusSystem.focusSystem(for: viewport) { return }
        focusEvents.append(["phase": phase, "time": CACurrentMediaTime(),
                            "event": notification.name == UIFocusSystem.didUpdateNotification ? "updated" : "movementFailed",
                            "heading": context.focusHeading.rawValue,
                            "previous": focusDescription(context.previouslyFocusedItem),
                            "next": focusDescription(context.nextFocusedItem)])
    }

    private init(viewport: CalendarDayCollectionView, anchor: String) {
        self.viewport = viewport
        self.anchor = anchor
    }

    private var referenceFrames: [String: CGRect] = [:]
    private var referenceOffset: CGPoint = .zero
    private var referenceViewportOrigin: CGPoint = .zero

    @objc private func frame() {
        // A temporarily unmounted viewport also counts as a frame without the meeting.
        var sample = viewport?.stationarySample(anchor: anchor)?.1 ?? ["time": CACurrentMediaTime()]
        if phase.hasPrefix("interleaved-"), let viewport {
            let current = viewport.stationaryMeetingFrames()
            var shift: CGFloat = 0
            var missing = 0
            for (id, before) in referenceFrames {
                guard let after = current[id] else { missing += 1; continue }
                shift = max(shift, abs(before.minX - after.minX), abs(before.minY - after.minY),
                            abs(before.width - after.width), abs(before.height - after.height))
            }
            sample["meetings"] = Double(referenceFrames.count)
            sample["missingMeetings"] = Double(missing)
            sample["meetingFrameShift"] = Double(shift)
            // Completing a reminder can collapse the band above the scroll view. UIKit
            // changes contentOffset by exactly that distance to keep the hour in place.
            let origin = viewport.convert(viewport.bounds.origin, to: viewport.window)
            let dx = viewport.contentOffset.x - referenceOffset.x
            let dy = viewport.contentOffset.y - referenceOffset.y
            sample["contentOffsetDeltaX"] = dx
            sample["contentOffsetDeltaY"] = dy
            sample["viewportDeltaX"] = origin.x - referenceViewportOrigin.x
            sample["viewportDeltaY"] = origin.y - referenceViewportOrigin.y
            sample["uncompensatedScroll"] = Double(max(abs(dx - (origin.x - referenceViewportOrigin.x)),
                                                       abs(dy - (origin.y - referenceViewportOrigin.y))))
        }
        frames[phase, default: []].append(sample)
    }

    private static func grid(in root: UIView) -> CalendarDayCollectionView? {
        if let grid = root as? CalendarDayCollectionView, !grid.bounds.isEmpty { return grid }
        for child in root.subviews where !child.isHidden {
            if let found = grid(in: child) { return found }
        }
        return nil
    }

    enum ForegroundEdit { case rename(String), move(minuteOfDay: Int), addJoinLink }

    /// Publish after returning from Home while the list is open. A second return restores a move.
    static func publishOnForeground(title: String, edit: ForegroundEdit, reportDirectory: URL) async {
        let store = OccurrenceStore.shared
        guard let original = store.occurrences.first(where: { $0.meeting != nil && $0.title == title }) else { return }
        let fixture = store.stationaryCalendarFixture(week: UserDefaults.standard.string(forKey: "planMode") == "week")
        fixture.publish([], false, nil)
        let report = reportDirectory.appendingPathComponent("calendar-foreground-edit.json")
        var stages: [[String: Any]] = []
        func record(_ stage: String, verified: Bool? = nil) {
            var sample: [String: Any] = ["stage": stage, "revision": store.planningWindowRevision]
            if let verified { sample["verified"] = verified }
            stages.append(sample)
            if let data = try? JSONSerialization.data(withJSONObject: stages) {
                try? data.write(to: report, options: .atomic)
            }
        }
        record("ready")
        var moved = false
        for await _ in NotificationCenter.default.notifications(named: UIScene.willEnterForegroundNotification) {
            switch edit {
            case .rename(let newTitle):
                record("renamed", verified: fixture.rename(original.id, newTitle))
                return
            case .addJoinLink:
                var update = original
                update.meeting?.joinURL = URL(string: "https://plan.example/calendar/join")
                fixture.publish([], false, update)
                checkpoint = "meeting-join-added"
                record(checkpoint)
                return
            case .move(let minute):
                if moved {
                    fixture.publish([], false, nil)
                    record("restored")
                    return
                }
                let calendar = Calendar.app
                guard (0..<1440).contains(minute),
                      let start = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: original.start) else { return }
                let delta = start.timeIntervalSince(original.start)
                var update = original
                update.start = start
                update.end = original.end?.addingTimeInterval(delta)
                update.meeting?.start = start
                update.meeting?.end = original.meeting?.end?.addingTimeInterval(delta)
                fixture.publish([], false, update)
                record("moved")
                moved = true
            }
        }
    }

    static func run(reportDirectory: URL) async {
        defer { overflowItem = nil }
        let run = ProcessInfo.processInfo.environment["STATIONARY_CALENDAR_RUN"].flatMap(UUID.init(uuidString:))
        let name = run.map { "stationary-calendar-" + $0.uuidString } ?? "stationary-calendar"
        let url = reportDirectory.appendingPathComponent(name + ".json")
        func save(_ value: [String: Any]) {
            do { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: url, options: .atomic) }
            catch { assertionFailure("Calendar measurement could not be written: \(error)") }
        }
        let store = OccurrenceStore.shared
        let week = UserDefaults.standard.string(forKey: "planMode") == "week"
        let fixture = store.stationaryCalendarFixture(week: week)
        func publish(_ extras: [MeetingInfo], _ completed: Bool, replacing item: Occurrence? = nil) {
            fixture.publish(extras, completed, item)
        }
        let evening = Calendar.current.startOfDay(for: Date()).addingTimeInterval(22 * 3600)
        let meetings = (1...2).map { index in
            MeetingInfo(start: evening, end: evening.addingTimeInterval(1800), coordinate: nil,
                        address: nil, isVirtual: false, title: "Evening review \(index)", eventID: "calendar-audit-\(index)")
        }
        publish(meetings, false)
        let expected = Set(store.occurrences.lazy.filter { $0.meeting != nil }.map(\.id))
        let replay = ProcessInfo.processInfo.environment
        let readingAnchor = replay["STRESS_CALENDAR_READING_ANCHOR"]
        let deadline = CACurrentMediaTime() + 45
        var monitor: StationaryCalendarProbe?
        while monitor == nil, CACurrentMediaTime() < deadline, !Task.isCancelled {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
            for window in windows where window.isKeyWindow {
                if let view = grid(in: window), let (id, sample) = view.stationarySample(anchor: readingAnchor, expected: expected),
                   sample["x"] != nil, sample["y"] != nil {
                    monitor = StationaryCalendarProbe(viewport: view, anchor: id)
                    break
                }
            }
            if monitor == nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard let monitor, let measuredGrid = monitor.viewport else {
            save(["error": "No stationary visible event", "week": week]); return
        }
        if let run {
            // Let the recorder attach to a fully visible, stationary grid before delivering the updates.
            let ready = reportDirectory.appendingPathComponent(name + ".ready")
            let start = reportDirectory.appendingPathComponent(name + ".start")
            try? Data(run.uuidString.utf8).write(to: ready, options: .atomic)
            let deadline = CACurrentMediaTime() + 90
            while !FileManager.default.fileExists(atPath: start.path), CACurrentMediaTime() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard FileManager.default.fileExists(atPath: start.path) else {
                save(["error": "Recorder did not start"]); return
            }
            try? FileManager.default.removeItem(at: ready)
            try? FileManager.default.removeItem(at: start)
        }
        // This delay defines an observation window. The unmodified quiet stage measures the
        // display link and any normal idle layout under identical conditions.
        let link = CADisplayLink(target: monitor, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        let manual = ProcessInfo.processInfo.arguments.contains("--stress-calendar-manual-tick")
        if manual {
            observingFocus = monitor
            for name in [UIFocusSystem.didUpdateNotification, UIFocusSystem.movementDidFailNotification] {
                NotificationCenter.default.addObserver(monitor, selector: #selector(focusUpdated(_:)), name: name, object: nil)
            }
        }
        defer {
            if observingFocus === monitor { observingFocus = nil }
            NotificationCenter.default.removeObserver(monitor)
        }
        var actions: [[String: Any]] = []
        var visibleBeforeCompletion: [String] = []
        func stage(_ name: String, settled: (() -> Bool)? = nil, action: () async -> Void) async {
            monitor.phase = name
            checkpoint = name
            let revision = store.planningWindowRevision
            let bodies = RenderStats.lifetimeCount("WeekView")
            let prepared = RenderStats.lifetimeCount("Calendar.prepareDays")
            if name == "reminder-completion" {
                visibleBeforeCompletion = measuredGrid.stationaryVisibleIDs
                measuredGrid.stationaryDequeues = []
            }
            let before = measuredGrid.stationaryActivity
            let wallTime = Date().timeIntervalSince1970
            let begin = CACurrentMediaTime()
            let observesFocus = manual && (name == "reminder-completion" || name == "reminder-undo")
            if observesFocus { monitor.recordFocusBoundary("before") }
            await action()
            let end = CACurrentMediaTime()
            try? await Task.sleep(for: .milliseconds(450))
            // A publication may precede creation of its visible cell. Keep the move
            // window open until the displayed position changes or the deadline expires.
            if let settled {
                let deadline = end + 2
                while !settled(), CACurrentMediaTime() < deadline, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            // Display callbacks can fall on either side of a new provider notification.
            // Read counters at both stage boundaries, on the same actor that publishes.
            if observesFocus { monitor.recordFocusBoundary("settled") }
            let after = measuredGrid.stationaryActivity
            actions.append(["phase": name, "began": begin, "wallTime": wallTime, "actionMS": (end - begin) * 1000,
                "revisionDelta": store.planningWindowRevision - revision,
                "layouts": after.layouts - before.layouts, "configurations": after.configurations - before.configurations,
                "configurationsByOrigin": ["modelApply": after.modelApply - before.modelApply,
                                           "dequeue": after.dequeue - before.dequeue,
                                           "willDisplay": after.willDisplay - before.willDisplay],
                "bodyEvaluations": RenderStats.lifetimeCount("WeekView") - bodies,
                "preparedWindows": RenderStats.lifetimeCount("Calendar.prepareDays") - prepared,
                "completed": store.occurrences.first { $0.id == fixture.reminder.id }?.completed == true])
        }
        await stage("quiet") {}
        for n in 1...4 { await stage("same-\(n)") { publish(meetings, false) } }
        await stage("same-time-provider-reorder") { publish(Array(meetings.reversed()), false) }
        await stage("provider-removal") { publish([meetings[0]], false) }
        await stage("provider-insertion") { publish(meetings, false) }
        var rescheduleVerified: Bool?
        var rescheduleReachable: Bool?
        var rescheduleGeometry: [String: Any]?
        if ProcessInfo.processInfo.arguments.contains("--stress-calendar-reschedule") {
            // A layout descriptor can exist hours outside the visible grid. Require a
            // displayed editable cell before the update, after the move and on restore.
            guard let view = monitor.viewport else { save(["error": "Calendar viewport closed"]); return }
            let tops = view.stationaryEditableItemTops()
            let calendar = Calendar.app
            let today = calendar.startOfDay(for: Date())
            let anchorDay = monitor.anchor.split(separator: "|", maxSplits: 1).first.map(String.init)
            let dates = (-7...7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
            let columns = Set(tops.keys.compactMap { $0.split(separator: "|", maxSplits: 1).first.map(String.init) })
            let shown = dates.filter { columns.contains(Occurrence.dayKey($0)) }
            func reschedule(in days: [Date], target: String?, updatePhase: String, restorePhase: String) async -> [String: Any]? {
                let tops = view.stationaryEditableItemTops()
                let providerItems = OccurrenceProducers.external(meetings: Array(meetings.reversed()))
                var selected: (Occurrence, String, CGFloat, TimeInterval)?
                for day in days {
                    let key = Occurrence.dayKey(day)
                    let local = store.occurrences(on: day, calendar: calendar).reversed()
                    let candidates = providerItems + local.filter { $0.resolvedEnd.timeIntervalSince($0.start) <= 3600 }
                        + local.filter { $0.resolvedEnd.timeIntervalSince($0.start) > 3600 }
                    for item in candidates where item.meeting != nil && calendar.isDate(item.start, inSameDayAs: day) {
                        let scoped = key + "|" + item.id
                        if scoped != monitor.anchor, (target == nil || item.id == target), let top = tops[scoped] {
                            let delta: TimeInterval = top >= view.bounds.midY ? -3600 : 3600
                            guard calendar.isDate(item.start.addingTimeInterval(delta), inSameDayAs: day) else { continue }
                            selected = (item, key, top, delta)
                            break
                        }
                    }
                    if selected != nil { break }
                }
                guard let (original, key, initialTop, delta) = selected else { return nil }
                var moved = original
                moved.start = original.start.addingTimeInterval(delta)
                moved.end = original.end?.addingTimeInterval(delta)
                moved.meeting?.start = moved.start
                moved.meeting?.end = original.meeting?.end?.addingTimeInterval(delta)
                let addedStart = original.start.addingTimeInterval(900)
                let added = MeetingInfo(start: addedStart, end: addedStart.addingTimeInterval(900),
                                       coordinate: nil, address: nil, isVirtual: false, title: "Evening review 3",
                                       eventID: "calendar-audit-3")
                let scopedID = key + "|" + original.id
                let beforeGeometry = view.stationaryItemGeometry(scopedID)
                func movedOnScreen() -> Bool {
                    guard let top = view.stationaryItemGeometry(scopedID)["visibleTop"] else { return false }
                    return delta < 0 ? top < Double(initialTop) : top > Double(initialTop)
                }
                func movedToOverflow() -> Bool {
                    guard let item = overflowItem?(key, original.id) else { return false }
                    return item.start == moved.start && item.count > 0 && view.stationaryItemGeometry(scopedID)["descriptorPresent"] == 0
                }
                await stage(updatePhase, settled: { movedOnScreen() || movedToOverflow() }) {
                    let updated = meetings.map { source in
                        source.eventID == moved.meeting?.eventID ? (moved.meeting ?? source) : source
                    }
                    publish(updated + [added], false, replacing: moved)
                }
                let changedGeometry = view.stationaryItemGeometry(scopedID)
                let changed = changedGeometry["visibleTop"]
                let overflow = overflowItem?(key, original.id)
                let reachedOverflow = movedToOverflow()
                await stage(restorePhase, settled: {
                    view.stationaryItemGeometry(scopedID)["visibleTop"] == Double(initialTop)
                }) { publish(meetings, false) }
                let restoredGeometry = view.stationaryItemGeometry(scopedID)
                let restored = restoredGeometry["visibleTop"]
                let verified = changed.map { delta < 0 ? $0 < Double(initialTop) : $0 > Double(initialTop) } == true
                    && restored == Double(initialTop)
                let reachable = (verified || reachedOverflow) && restored == Double(initialTop) && overflowItem?(key, original.id) == nil
                var geometry: [String: Any] = ["editedID": original.id, "day": key, "movedAndRestored": verified,
                    "reachableAndRestored": reachable, "movedToOverflow": reachedOverflow,
                    "requestedStart": moved.start.timeIntervalSince1970,
                    "sameColumnAsAnchor": key == anchorDay, "originalTop": initialTop, "timeShiftSeconds": delta,
                    "before": beforeGeometry, "changed": changedGeometry, "restored": restoredGeometry]
                if let overflow {
                    geometry["overflowStart"] = overflow.start.timeIntervalSince1970
                    geometry["overflowCount"] = overflow.count
                }
                if let changed {
                    geometry["movedTop"] = changed
                    if delta < 0 { geometry["earlierTop"] = changed }
                }
                if let restored { geometry["restoredTop"] = restored }
                return geometry
            }
            let sameDay = shown.filter { Occurrence.dayKey($0) == anchorDay }
            guard var geometry = await reschedule(in: sameDay, target: replay["STRESS_CALENDAR_EDITED_ID"],
                                                  updatePhase: "provider-reschedule-and-insert",
                                                  restorePhase: "provider-restore-and-remove") else {
                save(["error": "No second visible editable meeting on the reading day", "week": week,
                      "editableFrames": tops.count, "anchor": monitor.anchor]); return
            }
            var verified = geometry["movedAndRestored"] as? Bool == true
            var reachable = geometry["reachableAndRestored"] as? Bool == true
            if week {
                let otherDays = shown.filter { Occurrence.dayKey($0) != anchorDay }
                guard let other = await reschedule(in: otherDays, target: replay["STRESS_CALENDAR_NEIGHBOUR_ID"],
                                                   updatePhase: "provider-neighbour-reschedule-and-insert",
                                                   restorePhase: "provider-neighbour-restore-and-remove") else {
                    save(["error": "No visible editable meeting on a neighbouring day", "week": week,
                          "editableFrames": tops.count, "anchor": monitor.anchor]); return
                }
                verified = verified && other["movedAndRestored"] as? Bool == true
                reachable = reachable && other["reachableAndRestored"] as? Bool == true
                geometry["neighbouringDay"] = other
            }
            rescheduleVerified = verified
            rescheduleReachable = reachable
            rescheduleGeometry = geometry
        }
        await stage("reminder-completion") {
            if manual {
                let timeout = CACurrentMediaTime() + 30
                while !store.hasHeldTick("stationary-calendar"), CACurrentMediaTime() < timeout {
                    try? await Task.sleep(for: .milliseconds(30))
                }
            } else {
                TaskTick.toggle(fixture.reminder)
            }
        }
        let deliverOverlappingReads = !ProcessInfo.processInfo.arguments.contains("--stress-calendar-overlap-control")
        await stage("read-started-before-tick") { if deliverOverlappingReads { publish(meetings, false) } }
        await stage("read-confirming-tick") { if deliverOverlappingReads { publish(meetings, true) } }
        await stage("reminder-undo") {
            if ProcessInfo.processInfo.arguments.contains("--stress-calendar-manual-undo") {
                let deadline = CACurrentMediaTime() + 20
                while store.hasHeldTick("stationary-calendar"), CACurrentMediaTime() < deadline {
                    try? await Task.sleep(for: .milliseconds(30))
                }
            } else {
                await ToastCenter.shared.performUndo()
            }
            publish(meetings, false)
        }
        var interleavedStates: [Bool] = []
        if ProcessInfo.processInfo.arguments.contains("--stress-calendar-interleavings") {
            // Capture one reference before either ordering so a shift between stages also fails.
            monitor.referenceFrames = measuredGrid.stationaryMeetingFrames()
            monitor.referenceOffset = measuredGrid.contentOffset
            monitor.referenceViewportOrigin = measuredGrid.convert(measuredGrid.bounds.origin, to: measuredGrid.window)
            for refreshFirst in [true, false] {
                let order = refreshFirst ? "refresh-first" : "action-first"
                await stage("interleaved-" + order + "-completion") {
                    if refreshFirst { publish(meetings, false) }
                    TaskTick.toggle(fixture.reminder)
                    if !refreshFirst { publish(meetings, false) }
                }
                interleavedStates.append(store.hasHeldTick("stationary-calendar") &&
                    store.occurrences.first { $0.id == fixture.reminder.id }?.completed == true)
                await stage("interleaved-" + order + "-undo") {
                    if refreshFirst { publish(meetings, true) }
                    await ToastCenter.shared.performUndo()
                    if !refreshFirst { publish(meetings, false) }
                }
                interleavedStates.append(!store.hasHeldTick("stationary-calendar") &&
                    store.occurrences.first { $0.id == fixture.reminder.id }?.completed == false)
            }
        }
        var visibleTitleUpdated: Bool?
        if ProcessInfo.processInfo.arguments.contains("--stress-calendar-visible-title") {
            let id = monitor.anchor.split(separator: "|", maxSplits: 1).last.map(String.init) ?? monitor.anchor
            await stage("visible-provider-title") {
                visibleTitleUpdated = fixture.rename(id, "Updated meeting title")
            }
        }
        let completed = actions.first { $0["phase"] as? String == "reminder-completion" }?["completed"] as? Bool
        let tickAndUndo = completed == true && !store.hasHeldTick("stationary-calendar")
            && store.occurrences.first { $0.id == fixture.reminder.id }?.completed == false
        let samples = monitor.frames.values.flatMap { $0 }
        let stableStages: Set<String> = ["same-1", "same-2", "same-3", "same-4", "same-time-provider-reorder",
                                         "read-started-before-tick", "read-confirming-tick"]
        let stableActions = actions.filter { stableStages.contains($0["phase"] as? String ?? "") }
        let duplicates = stableActions.filter { ($0["phase"] as? String)?.hasPrefix("same-") == true }
        let overlapping = stableActions.filter { ($0["phase"] as? String)?.hasPrefix("read-") == true }
        func total(_ counter: String, in stages: [[String: Any]]) -> Double {
            Double(stages.compactMap { $0[counter] as? Int }.reduce(0, +))
        }
        result = ["missingAnchorFrames": Double(samples.filter { $0["x"] == nil || $0["y"] == nil }.count),
                  "minimumSamplesPerStage": Double(actions.compactMap { $0["phase"] as? String }
                      .map { monitor.frames[$0]?.count ?? 0 }.min() ?? 0),
                  "unchangedLayouts": total("layouts", in: stableActions),
                  "unchangedConfigurations": total("configurations", in: stableActions),
                  "duplicateLayouts": total("layouts", in: duplicates),
                  "duplicateConfigurations": total("configurations", in: duplicates),
                  "overlapLayouts": total("layouts", in: overlapping),
                  "overlapConfigurations": total("configurations", in: overlapping),
                  "overlapReadsDelivered": deliverOverlappingReads ? 1 : 0,
                  "unchangedRevisions": total("revisionDelta", in: duplicates),
                  "confirmationRevisions": Double(actions.first { $0["phase"] as? String == "read-confirming-tick" }?["revisionDelta"] as? Int ?? -1),
                  "unchangedPreparedWindows": total("preparedWindows", in: stableActions),
                  "tickAndUndo": tickAndUndo ? 1 : 0]
        if !interleavedStates.isEmpty {
            let stages = monitor.frames.filter { $0.key.hasPrefix("interleaved-") }
            let frames = stages.values.flatMap { $0 }
            result["interleavedStages"] = Double(stages.count)
            result["verifiedInterleavedStates"] = Double(interleavedStates.filter { $0 }.count)
            result["minimumMeetings"] = frames.compactMap { $0["meetings"] }.min() ?? 0
            result["missingMeetings"] = frames.compactMap { $0["missingMeetings"] }.max() ?? -1
            result["meetingFrameShift"] = frames.compactMap { $0["meetingFrameShift"] }.max() ?? -1
            result["uncompensatedScroll"] = frames.compactMap { $0["uncompensatedScroll"] }.max() ?? -1
        }
        if let reference = monitor.frames["quiet"]?.last, let x = reference["x"], let y = reference["y"],
           let ruler = reference["rulerY"] {
            let maxAnchorShift = samples.compactMap { sample -> Double? in
                guard let nextX = sample["x"], let nextY = sample["y"] else { return nil }
                return max(abs(nextX - x), abs(nextY - y))
            }.max() ?? 0
            result["membershipReloads"] = (samples.compactMap { $0["reloads"] }.max() ?? 0) - (reference["reloads"] ?? 0)
            result["maxAnchorShift"] = maxAnchorShift
            result["maxRulerShift"] = samples.compactMap { $0["rulerY"].map { abs($0 - ruler) } }.max() ?? 0
        }
        if let rescheduleVerified { result["rescheduledItemMovedAndRestored"] = rescheduleVerified ? 1 : 0 }
        if let rescheduleReachable { result["rescheduledItemReachableAndRestored"] = rescheduleReachable ? 1 : 0 }
        link.invalidate()
        checkpoint = "finished"
        var report: [String: Any] = ["mode": week ? "week" : "day", "anchor": monitor.anchor, "manualTap": manual,
              "tickAndUndoObserved": tickAndUndo, "overlapReadsDelivered": deliverOverlappingReads,
              "summary": result, "actions": actions, "frames": monitor.frames]
        if manual {
            report["focusEvents"] = monitor.focusEvents
            report["actionBoundaries"] = monitor.actionBoundaries
        }
        if let rescheduleGeometry { report["rescheduleGeometry"] = rescheduleGeometry }
        report["dequeuedCells"] = measuredGrid.stationaryDequeues
        report["visibleBeforeCompletion"] = visibleBeforeCompletion
        measuredGrid.stationaryDequeues = nil
        if let visibleTitleUpdated { report["visibleTitleUpdated"] = visibleTitleUpdated }
        do { report["cacheTimings"] = try await store.stationaryCacheTimings() }
        catch { report["cacheError"] = error.localizedDescription }
        if ProcessInfo.processInfo.arguments.contains("--stress-calendar-day-index") {
            report["dayIndexTimings"] = store.stationaryDayIndexTimings()
        }
        save(report)
    }
}
#endif
