import Foundation
import Combine
import CoreLocation
#if canImport(UserNotifications)
import UserNotifications
#endif
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
final class OccurrenceStore: ObservableObject {
    #if DEBUG
    private(set) var usesInjectedPlanningWindows = false
    #endif
    static let shared = OccurrenceStore()

    @Published private(set) var occurrences: [Occurrence] = [] {
        didSet {
            rangeIndex = nil
            cachedPlanAttentionIndex = nil
            cachedPlanSearchIndex = nil
            planSearchIndexTask = nil
            occurrencesRevision &+= 1
            let bands = TravelBands(occurrences,
                                    isOutbound: { $0.behavior == .block && $0.title.hasPrefix("Travel to ") },
                                    isReturn: { $0.behavior == .block && $0.title == "Travel home" },
                                    span: { ($0.start, $0.resolvedEnd) })
            if bands != travelBands { travelBands = bands }
        }
    }
    @Published private(set) var travelBands = TravelBands<Occurrence>()
    private var rangeIndex: TimeRangeIndex<Int>?
    private var occurrencesRevision = 0
    var availabilityRevision: Int { occurrencesRevision }
    private var cachedPlanAttentionIndex: PlanAttentionIndex?
    var planAttentionIndex: PlanAttentionIndex {
        if let cachedPlanAttentionIndex { return cachedPlanAttentionIndex }
        let index = PlanAttentionIndex(occurrences)
        cachedPlanAttentionIndex = index
        return index
    }
    private var cachedPlanSearchIndex: PlanSearchIndex?
    private var planSearchIndexTask: Task<PlanSearchIndex, Never>?
    var planSearchIndex: PlanSearchIndex {
        if let cachedPlanSearchIndex { return cachedPlanSearchIndex }
        let index = PlanSearchIndex(occurrences)
        cachedPlanSearchIndex = index
        planSearchIndexTask = nil
        return index
    }

    func currentPlanSearchSnapshot() -> PlanSearchSnapshot {
        PlanSearchSnapshot(occurrences: occurrences, index: planSearchIndex)
    }

    func planSearchSnapshot() async -> PlanSearchSnapshot {
        let source = occurrences
        if let cachedPlanSearchIndex {
            return PlanSearchSnapshot(occurrences: source, index: cachedPlanSearchIndex)
        }
        let revision = occurrencesRevision
        let task: Task<PlanSearchIndex, Never>
        if let existing = planSearchIndexTask {
            task = existing
        } else {
            let created = Task.detached(priority: .userInitiated) {
                PlanSearchIndex(source)
            }
            planSearchIndexTask = created
            task = created
        }
        let index = await task.value
        if occurrencesRevision == revision {
            cachedPlanSearchIndex = index
            planSearchIndexTask = nil
        }
        return PlanSearchSnapshot(occurrences: source, index: index)
    }

    private var alertCandidateCache = AlertCandidateCache()
    func outboundTravel(endingAt date: Date) -> Occurrence? { travelBands.outbound(endingAt: date) }
    func returnTravel(startingAt date: Date) -> Occurrence? { travelBands.returning(startingAt: date) }

    private var timelineIndex: TimeRangeIndex<Int> {
        if let rangeIndex { return rangeIndex }
        let source = occurrences
        let index = TimeRangeIndex(Array(source.indices), start: { source[$0].start }, end: {
            let item = source[$0]
            return item.hasScheduledTime ? item.resolvedEnd
                : Date(timeIntervalSinceReferenceDate: item.start.timeIntervalSinceReferenceDate.nextUp)
        })
        rangeIndex = index
        return index
    }

    private func indexedOccurrences(from start: Date, to end: Date) -> [Occurrence] {
        timelineIndex.overlapping(from: start, to: end).map { occurrences[$0] }
    }

    private func publishCompletionChanges(_ updated: [Occurrence]) {
        let index = rangeIndex
        occurrences = updated
        rangeIndex = index
    }

    var overdueTasks: [Occurrence] {
        planAttentionIndex.overdueReminderOffsets.map { occurrences[$0] }
    }

    func hideAllDay(titleKey: String) {
        occurrences.removeAll { $0.behavior == .allDay && AllDayEvents.titleKey($0.title) == titleKey }
        for (key, entry) in planningWindows {
            guard let allDay = entry.googleAllDay,
                  allDay.contains(where: { AllDayEvents.titleKey($0.title) == titleKey }) else { continue }
            var next = entry
            next.googleAllDay = allDay.filter { AllDayEvents.titleKey($0.title) != titleKey }
            publishPlanningWindow(next, key: key)
        }
    }

    func showAvailability(eventID: String, busy: Bool) {
        for index in occurrences.indices where occurrences[index].meeting?.eventID == eventID {
            occurrences[index].meeting?.showsAsFree = !busy
        }
    }

    let pendingWrites = PendingCalendarWriteStore()
    private var lastPendingSignature = ""
    var currentPendingSignature: String {
        pendingWrites.pending
            .map { "\($0.id.uuidString)|\($0.state.rawValue)" }
            .joined(separator: ",") + "|" + pendingEdits.signature
    }
    let pendingEdits = PendingEventEditStore()
    private var editOriginals: [AppItemID: Occurrence] = [:]

    @Published private(set) var planningWindowRevision = 0
    #if DEBUG
    @Published private(set) var performanceRecomputeCount = 0
    #endif

    private static let snapshotURL: URL = {
        let dir = AppSupport.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "occurrences-snapshot.json")
    }()
    private var lastTimelineSnapshot: [Occurrence]?

    private typealias PlanningWindowEntry = PlanningWindow<Occurrence, MeetingInfo>

    private struct PlanningWindowCacheFile: Codable {
        let version: Int
        let entries: [PlanningWindowEntry]
    }

    private static let planningWindowCacheVersion = 2
    private static let maxPersistedPlanningWindows = 12
    #if DEBUG
    private static var simulatedPlanningProviderDelayMilliseconds: Int? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--simulate-planning-provider-delay-ms"),
              arguments.indices.contains(flag + 1),
              let value = Int(arguments[flag + 1]),
              value > 0 else { return nil }
        return min(value, 30_000)
    }
    #endif
    private static let planningWindowCacheURL: URL = {
        let dir = AppSupport.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "planning-windows.json")
    }()
    private var planningWindows: [String: PlanningWindowEntry] = [:]
    private var planningWindowTasks: [String: Task<Void, Never>] = [:]
    private var planningWindowCacheWriteTask: Task<Void, Never>?
    private var planningWindowCacheNeedsWrite = false

    #if DEBUG
    private var churnTimer: Timer?
    private func startChurnIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("--redraw-churn") else { return }
        churnTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { OccurrenceStore.shared.planningWindowRevision &+= 1 }
        }
    }
    #endif

    private var hiddenWatch: AnyCancellable?
    private var moduleWatch: AnyCancellable?
    private var writeWatches: [AnyCancellable] = []

    private init() {
        #if DEBUG
        defer { startChurnIfRequested() }
        #endif
        defer {
            hiddenWatch = ToastCenter.shared.$hiddenIDs.dropFirst().removeDuplicates()
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.planningWindowRevision &+= 1
                }
            moduleWatch = ModuleStore.shared.$choice.removeDuplicates().combineLatest(ModuleStore.shared.$fitnessEligible).dropFirst()
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.modulesDidChange() }
            startPendingWrites()
        }
        if let data = try? Data(contentsOf: Self.snapshotURL),
           let decoded = try? JSONDecoder().decode([Occurrence].self, from: data) {
            lastTimelineSnapshot = decoded
            occurrences = decoded
            LaunchClock.mark("occurrences.snapshot")
        }
        if let data = try? Data(contentsOf: Self.planningWindowCacheURL),
           let decoded = try? JSONDecoder().decode(PlanningWindowCacheFile.self, from: data),
           decoded.version == Self.planningWindowCacheVersion {
            planningWindows = Dictionary(
                uniqueKeysWithValues: decoded.entries
                    .filter { $0.end > $0.start }
                    .map { (Self.planningWindowKey(from: $0.start, to: $0.end), $0) }
            )
            LaunchClock.mark("planningWindows.snapshot")
        }
    }

    private let snapshotLane = LatestWorkLane<[Occurrence]>(run: { source in
        let url = OccurrenceStore.snapshotURL
        await Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(source) else { return }
            try? data.write(to: url, options: .atomic)
        }.value
    })

    private func saveSnapshot(_ source: [Occurrence]) async {
        snapshotLane.submit(source)
        await snapshotLane.idle()
    }

    private func savePlanningWindowCache() {
        planningWindowCacheNeedsWrite = true
        guard planningWindowCacheWriteTask == nil else { return }
        planningWindowCacheWriteTask = Task { @MainActor in
            while planningWindowCacheNeedsWrite {
                planningWindowCacheNeedsWrite = false
                let file = planningWindowCacheFile()
                let url = Self.planningWindowCacheURL
                await Task.detached(priority: .utility) {
                    if let data = try? JSONEncoder().encode(file) { try? data.write(to: url, options: .atomic) }
                }.value
            }
            planningWindowCacheWriteTask = nil
        }
    }

    private func planningWindowCacheFile() -> PlanningWindowCacheFile {
        let entries = planningWindows.values.sorted { $0.mostRecentUpdate > $1.mostRecentUpdate }
        return PlanningWindowCacheFile(version: Self.planningWindowCacheVersion,
                                       entries: Array(entries.prefix(Self.maxPersistedPlanningWindows)))
    }

    weak var routines: RoutineStore?
    weak var smart: SmartScheduleStore?
    weak var alarms: AlarmStore?
    #if BANANA_MODULE_WORKOUTS
    weak var health: HealthKitStore?
    #endif
    weak var settings: AppSettings?

    private let reminders = RemindersService()

    @Published private(set) var remindersAuthorized: Bool = RemindersService.isAuthorized

    #if DEBUG
    func markRemindersAuthorizedForAudit() { remindersAuthorized = true }
    #endif

    func syncRemindersAuthorization() async {
        let current = reminders.authorized
        guard current != remindersAuthorized else { return }
        remindersAuthorized = current
        await recompute()
    }

    @discardableResult
    func requestRemindersAccess() async -> Bool {
        _ = await reminders.requestAccess()
        let granted = reminders.authorized
        remindersAuthorized = granted
        await recompute()
        return granted
    }

    var horizonDays = OccurrenceStore.writeBackTravelHorizonDays

    static let writeBackTravelHorizonDays = 90

    private(set) var lastComputed: Date?
    private var recomputeTask: Task<Void, Never>?
    private var recomputeAgain = false
    private var lastPassWasCutShort = false
    private var shownGeneration = 0
    private var pendingTaskCompletions: [String: Bool] = [:]
    private var pendingTaskDueMoves: [String: Date] = [:]
    private var heldTaskCompletions: [String: Bool] = [:]
    private var heldTaskDueMoves: [String: Date] = [:]
    private var heldTickBefore: [String: [String: (completed: Bool, at: Date?)]] = [:]
    private var taskCompletionFlush: Task<Void, Never>?
    private var taskCompletionReconcile: Task<Void, Never>?
    private var taskCompletionGeneration = 0
    private var settlingTicks: [String: TaskTicks.Tick] = [:]
    private var tickDisagreements: [String: Occurrence] = [:]

    func recomputeIfStale(maxAge: TimeInterval = 45, reason: String = "stale") async {
        if let recomputeTask {
            await recomputeTask.value
            return
        }
        if !lastPassWasCutShort, let last = lastComputed, Date().timeIntervalSince(last) < maxAge, !occurrences.isEmpty { return }
        await recompute(reason: reason)
    }

    private var pendingRequest: Task<Void, Never>?

    func requestRecompute(reason: String = "") {
        pendingRequest?.cancel()
        pendingRequest = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.pendingRequest = nil
            await self?.recompute(reason: reason.isEmpty ? "request" : reason)
        }
    }

    private var plannedRoutines: [Routine] {
        let list = routines?.routines ?? RoutineStore.shared.routines
        let choice = ModuleStore.shared.effectiveChoice
        return list.filter { $0.triggerKind.isOn(in: choice) }
    }

    private func modulesDidChange() {
        planningWindows.removeAll()
        planningWindowRevision &+= 1
        savePlanningWindowCache()
        requestRecompute(reason: "modules changed")
    }

    func calendarSourceDidChange() {
        planningWindows.removeAll()
        planningWindowRevision &+= 1
        savePlanningWindowCache()
        requestRecompute(reason: "calendar source changed")
    }

    private var queuedReasons: [String] = []
    private var currentPassPhases = ""

    private struct PassTail {
        let generation: Int
        let started: Date
        let reasons: String
        let base: [Occurrence]
        let shown: [Occurrence]
        let carriesTravel: Bool
        let travelMeetings: [MeetingInfo]
        let travelEvents: [TravelEvent]
        let syncedTravelBlocks: [CalendarSyncedTravelBlock]
        let existingBusyIntervals: [CalendarBusyInterval]
        let calendarSourcesHealthy: Bool
        let remindersWereRead: Bool
        let excludedCalendarIDs: Set<String>
        let horizonStart: Date
        let bypassForegroundGate: Bool
        var phases: RecomputePhases
    }

    private var lastTailWritten = 0

    private lazy var tailLane = LatestWorkLane<PassTail>(
        run: { [weak self] tail in
            guard let self else { return }
            self.lastTailWritten = await self.finishPass(tail)
        },
        superseded: { tail in Self.journal(tail.phases, reasons: tail.reasons, started: tail.started, note: "a newer pass takes over") })

    private static func journal(_ phases: RecomputePhases, reasons: String, started: Date, note: String? = nil) {
        PlaybackDiagnostics.shared.log(
            "📅 recompute", "\(Int(Date().timeIntervalSince(started) * 1000))ms — \(reasons) — \(phases.summary)" + (note.map { " — \($0)" } ?? ""))
    }

    private struct RecomputePhases {
        private var last = Date()
        private var parts: [String] = []

        mutating func mark(_ name: String) {
            let now = Date()
            parts.append("\(name) \(Int(now.timeIntervalSince(last) * 1000))")
            last = now
        }

        var summary: String { parts.joined(separator: " · ") }
    }

    func reminderAnchoring(_ tasks: [TaskInfo], now: Date) -> (TaskInfo, Date) -> AnchoredTiming.Due? {
        let rules = ReminderAnchors.shared
        guard !rules.rules.isEmpty else { return { _, _ in nil } }
        let calendar = Calendar.current
        var signals = AnchoredTimingHub.shared.signals(now: now)
        for task in tasks where task.isCompleted {
            guard let at = task.completedAt, calendar.isDate(at, inSameDayAs: now) else { continue }
            for key in [task.externalID, task.title.lowercased()].compactMap({ $0 }) {
                signals.ticked[key] = signals.ticked[key].map { min($0, at) } ?? at
            }
        }
        let frozen = signals
        return { task, due in
            guard let anchor = rules.anchor(externalID: task.externalID, title: task.title) else { return nil }
            let usual = rules.usualMinutes(externalID: task.externalID, title: task.title)
                .flatMap { calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: due) } ?? due
            return AnchoredTiming.due(anchor, usual: usual, signals: frozen, now: now, calendar: calendar)
        }
    }

    private func rollMissedRepeats(_ tasks: [TaskInfo], now: Date) -> [TaskInfo] {
        let missed = MissedRepeats.shared
        return tasks.map { task in
            guard !task.isCompleted, let stored = task.due else { return task }
            let rolled = ReminderRollover.current(storedDue: stored, recurrence: task.recurrence, now: now)
            guard rolled.missed > 0, reminders.moveDue(task.id, to: rolled.due, commit: true) else { return task }
            let earlier = missed.count(externalID: task.externalID, title: task.title, on: stored) ?? 0
            missed.record(earlier + rolled.missed, standingAt: rolled.due, externalID: task.externalID, title: task.title)
            PlaybackDiagnostics.shared.log("↻ missed", "\(PlaybackDiagnostics.personal(task.title)): moved on to \(rolled.due.formatted(date: .abbreviated, time: .shortened)), \(earlier + rolled.missed) missed")
            var moved = task
            moved.due = rolled.due
            return moved
        }
    }

    private func keepRemindersInStep(_ tasks: [TaskInfo], anchoring: (TaskInfo, Date) -> AnchoredTiming.Due?, now: Date) {
        let rules = ReminderAnchors.shared
        guard !rules.rules.isEmpty else { return }
        let calendar = Calendar.current
        for task in tasks where !task.isCompleted && task.hasTime {
            guard let stored = task.due, let anchor = rules.anchor(externalID: task.externalID, title: task.title) else { continue }
            if rules.usualMinutes(externalID: task.externalID, title: task.title) == nil {
                rules.setUsual(calendar.component(.hour, from: stored) * 60 + calendar.component(.minute, from: stored),
                               externalID: task.externalID, title: task.title)
            }
            let today = calendar.isDate(stored, inSameDayAs: now) ? anchoring(task, stored) : nil
            guard let target = AnchoredTiming.reminderMove(
                storedDue: stored, hasTime: true,
                usualMinutes: rules.usualMinutes(externalID: task.externalID, title: task.title),
                today: today, now: now, calendar: calendar) else { continue }
            reminders.reschedule(task.id, to: target)
            let toMoment: Bool
            if case .at(let moment)? = today { toMoment = moment == target } else { toMoment = false }
            if toMoment { Self.ring(task.title, label: AnchoredTiming.label(anchor), at: target, now: now) }
            PlaybackDiagnostics.shared.log("⏱ anchored", "\(PlaybackDiagnostics.personal(task.title)): \(toMoment ? "due at its moment" : "back to its own time"), \(target.formatted(date: .abbreviated, time: .shortened))")
        }
    }

    private static func ring(_ title: String, label: String, at: Date, now: Date) {
        #if canImport(UserNotifications)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = label
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let when = max(at, now.addingTimeInterval(2))
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: when)
        let id = "banana.reminderAnchor.\(title.lowercased()).\(Int(Calendar.current.startOfDay(for: now).timeIntervalSince1970))"
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        #endif
    }

    func markSkipped(key: String, _ skipped: Bool) {
        let updated = occurrences.map { occurrence in
            guard occurrence.occurrenceKey == key else { return occurrence }
            var marked = occurrence
            marked.skipped = skipped
            return marked
        }
        occurrences = updated
    }

    func refreshCueOverrides() {
        let updated = withCurrentSkips(occurrences)
        occurrences = updated
    }

    private func withCurrentSkips(_ base: [Occurrence]) -> [Occurrence] {
        let overrides = ExceptionStore.shared.overrides
        guard !overrides.isEmpty || base.contains(where: { $0.skipped || $0.behavior == .cue && $0.completed }) else { return base }
        return base.map { occurrence in
            guard let key = occurrence.occurrenceKey else { return occurrence }
            let skipped = overrides[key] == .skip
            var current = occurrence
            current.skipped = skipped
            if occurrence.behavior == .cue {
                if case .completed(let at, _)? = overrides[key] { current.completed = true; current.completedAt = at }
                else { current.completed = false; current.completedAt = nil }
            }
            return current
        }
    }

    func recompute(reason: String = "direct") async {
        #if DEBUG
        if previewPinned || AppSupport.isPiSampleWorkspace { return }
        #endif
        let completionGenerationAtStart = taskCompletionGeneration
        taskCompletionFlush?.cancel()
        taskCompletionFlush = nil
        flushTaskCompletions()
        taskCompletionReconcile?.cancel()
        taskCompletionReconcile = nil

        pendingRequest?.cancel()
        pendingRequest = nil
        recomputeAgain = true
        queuedReasons.append(reason)
        if let recomputeTask {
            await recomputeTask.value
            if taskCompletionGeneration == completionGenerationAtStart {
                retireTaskTicks()
            }
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainRecomputeRequests()
        }
        recomputeTask = task
        await task.value
        if taskCompletionGeneration == completionGenerationAtStart {
            retireTaskTicks()
        }
    }

    private func retireTaskTicks() {
        let waiting = Set(heldTaskCompletions.keys).union(pendingTaskCompletions.keys)
        guard !settlingTicks.isEmpty else { return }
        let sorted = TaskTicks.retiring(settlingTicks, waiting: waiting)
        guard !sorted.retire.isEmpty else { return }
        settlingTicks = sorted.keep
        let back = tickDisagreements.filter { $0.value.reminderID.map { !waiting.contains($0) } ?? true }
        if !back.isEmpty {
            tickDisagreements = tickDisagreements.filter { back[$0.key] == nil }
            let restored = occurrences.map { back[$0.id] ?? $0 }
            occurrences = restored
            PlaybackDiagnostics.shared.log("☑️ tick", "\(back.count) not kept by Reminders: back to what it says")
        }
        planningWindowRevision &+= 1
    }

    private func withTaskTicks(_ items: [Occurrence]) -> [Occurrence] {
        TaskTicks.applied(to: items, ticks: settlingTicks, reminderID: \.reminderID, id: \.id,
                          completed: \.completed) { item, completed, at in
            var item = item
            item.completed = completed
            item.completedAt = at
            return item
        }
    }

    private func drainRecomputeRequests() async {
        while recomputeAgain {
            recomputeAgain = false
            let reasons = Set(queuedReasons).sorted().joined(separator: ", ")
            queuedReasons.removeAll()
            let started = Date()
            let watchdog = slowPassWatchdog(reasons: reasons) { [weak self] in self?.currentPassPhases ?? "" }
            let tail = await showPass(reasons: reasons, started: started)
            watchdog.cancel()
            if let tail { tailLane.submit(tail) }
        }
        recomputeTask = nil
    }

    private func slowPassWatchdog(reasons: String, progress: @escaping @MainActor () -> String) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            let done = progress()
            PlaybackDiagnostics.shared.log(
                "📅 recompute slow", "20 s in — \(reasons) — done so far: \(done.isEmpty ? "still in the Google read" : done)")
        }
    }

    #if os(iOS)
    @discardableResult
    func performBackgroundWriteBack() async -> Int {
        if let recomputeTask {
            await recomputeTask.value
        }
        await tailLane.idle()
        guard let tail = await showPass(reasons: "background write-back", started: Date(), bypassForegroundGate: true) else { return 0 }
        lastTailWritten = 0
        tailLane.submit(tail)
        await tailLane.idle()
        return lastTailWritten
    }
    #endif

    #if PERFORMANCE_TESTING && os(iOS)
    func recomputeReadOnlyForPerformance() async {
        _ = await showPass(reasons: "performance", started: Date(), allowsExternalWrites: false)
    }
    #endif

    private func showPass(
        reasons: String,
        started: Date,
        allowsExternalWrites: Bool = true,
        bypassForegroundGate: Bool = false
    ) async -> PassTail? {
        let sp = Signpost.begin("recompute")
        var phases = RecomputePhases() {
            didSet { currentPassPhases = phases.summary }
        }
        currentPassPhases = ""
        defer { Signpost.end(sp) }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--slow-occurrence-recompute-regression") {
            performanceRecomputeCount += 1
            try? await Task.sleep(for: .seconds(5))
        }
        #endif
        #if PERFORMANCE_TESTING && os(iOS)
        let externalWritesEnabled = allowsExternalWrites
            && !ProcessInfo.processInfo.arguments.contains("--perf-scenario")
        #else
        let externalWritesEnabled = allowsExternalWrites
        #endif
        let now = Date()
        let cal = Calendar.current
        let routineList = plannedRoutines
        let effectiveSmart = smart ?? SmartScheduleStore.shared

        var wakeByDay: [Date: Date] = [:]
        if let plan = smart?.plan {
            for d in plan.days where d.wake != nil { wakeByDay[cal.startOfDay(for: d.date)] = d.wake }
        }

        var authored = OccurrenceProducers.authored(routines: routineList, wakeByDay: wakeByDay,
                                                    horizonDays: horizonDays, now: now)
        authored += ExceptionStore.shared.extraOccurrences(routines: routineList)
        authored = ExceptionStore.shared.apply(to: authored)

        var result = authored
        result += OccurrenceProducers.derived(plan: smart?.plan)
        result += OccurrenceProducers.oneOffAlarms(alarms?.oneOffAlarms ?? [])
        let excludedCalendarIDs = effectiveSmart.settings.excludedCalendarIDs
        var existingBusyIntervals: [CalendarBusyInterval] = []
        var travelMeetings: [MeetingInfo] = []
        var travelEvents: [TravelEvent] = []
        var syncedTravelBlocks: [CalendarSyncedTravelBlock] = []
        var calendarSourcesHealthy = false

        let horizonStart = cal.startOfDay(for: now)
        var mainFetch: GoogleWindowFetch?
        var mainHorizon: (start: Date, end: Date)?
        if let horizonEnd = cal.date(byAdding: .day, value: horizonDays, to: horizonStart) {
            let fetch = await GoogleCalendarService.shared.windowFetch(
                from: horizonStart,
                to: horizonEnd,
                excluding: excludedCalendarIDs,
                allDay: effectiveSmart.settings.allDayChoice
            )
            phases.mark("google")
            mainFetch = fetch
            mainHorizon = (horizonStart, horizonEnd)
            let window = fetch.window
            calendarSourcesHealthy = fetch.isComplete
            let meetings = window.meetings
            travelMeetings = meetings
            travelEvents = window.travelEvents
            syncedTravelBlocks = window.syncedTravelBlocks
            existingBusyIntervals = window.busyIntervals
            result += OccurrenceProducers.external(meetings: meetings)
            result += OccurrenceProducers.allDay(window.allDayEvents)
            if !fetch.isComplete {
                result += Self.carriedOver(from: occurrences, covered: fetch.covered, excluded: excludedCalendarIDs,
                                           keeping: Set(result.map(\.id)),
                                           from: horizonStart, to: horizonEnd)
            }
            let bound = OccurrenceProducers.calendarBoundCues(routines: routineList, meetings: meetings)
            result += ExceptionStore.shared.apply(to: bound)

            result += OccurrenceProducers.syncedTravelBlocks(
                Self.validSyncedTravelBlocks(window.syncedTravelBlocks, meetings: window.meetings))
        }

        var remindersWereRead = false
        if reminders.authorized {
            let due = await reminders.dueTasks(within: horizonDays)
            let completed = await reminders.completedTodayTasks()
            remindersWereRead = due != nil && completed != nil
            let tasks = rollMissedRepeats(due ?? [], now: now) + (completed ?? [])
            let anchoring = reminderAnchoring(tasks, now: now)
            let missed = MissedRepeats.shared
            result += OccurrenceProducers.tasks(tasks, horizonDays: horizonDays, now: now, anchored: anchoring,
                                                missedBefore: { task in
                task.due.flatMap { missed.count(externalID: task.externalID, title: task.title, on: $0) }
            })
            keepRemindersInStep(tasks, anchoring: anchoring, now: now)
        }
        phases.mark("reminders")

        let carried = externalWritesEnabled && effectiveSmart.settings.blockTravelTime
            ? carriedTravel(meetings: travelMeetings, blocks: syncedTravelBlocks, now: now) : []
        shownGeneration += 1
        let generation = shownGeneration
        let shown = await publish(CarriedTravel.replacing(result, with: carried, id: \.id),
                                  mainFetch: mainFetch, mainHorizon: mainHorizon)
        phases.mark("shown")
        refreshRecentPlanningWindows()

        guard externalWritesEnabled else {
            passFinished(phases, reasons: reasons, started: started)
            return nil
        }
        #if os(iOS)
        guard bypassForegroundGate || AppVisibility.shared.isActive else {
            passCutShort(phases, reasons: reasons, started: started)
            return nil
        }
        #endif

        if !bypassForegroundGate {
            await armWake(shown)
        } else {
            #if os(iOS)
            await followWakeInBackground(shown, sourcesHealthy: calendarSourcesHealthy)
            #endif
        }
        phases.mark("alarms")
        lastComputed = Date()
        lastPassWasCutShort = false
        return PassTail(
            generation: generation, started: started, reasons: reasons, base: result, shown: shown,
            carriesTravel: !carried.isEmpty, travelMeetings: travelMeetings, travelEvents: travelEvents,
            syncedTravelBlocks: syncedTravelBlocks, existingBusyIntervals: existingBusyIntervals,
            calendarSourcesHealthy: calendarSourcesHealthy, remindersWereRead: remindersWereRead,
            excludedCalendarIDs: excludedCalendarIDs,
            horizonStart: horizonStart, bypassForegroundGate: bypassForegroundGate, phases: phases)
    }

    @discardableResult
    private func finishPass(_ tail: PassTail) async -> Int {
        let sp = Signpost.begin("recompute.tail")
        defer { Signpost.end(sp) }
        var phases = tail.phases
        phases.mark("waited")
        let watchdog = slowPassWatchdog(reasons: tail.reasons) { phases.summary }
        defer { watchdog.cancel() }
        let effectiveSmart = smart ?? SmartScheduleStore.shared
        let travelCutoff = Calendar.current.date(
            byAdding: .day, value: Self.writeBackTravelHorizonDays, to: tail.horizonStart) ?? tail.horizonStart
        let localTravel = await effectiveSmart.calendarTravelOccurrences(
            meetings: tail.travelMeetings.filter { $0.start < travelCutoff },
            travelEvents: tail.travelEvents.filter { $0.start < travelCutoff },
            fallingBackTo: tail.syncedTravelBlocks.filter { $0.start < travelCutoff })
        var sorted = tail.shown
        if let complete = CarriedTravel.rechecked(tail.base, travel: localTravel, carried: tail.carriesTravel, id: \.id) {
            sorted = shownGeneration == tail.generation
                ? await publish(complete) : complete.sorted(by: Occurrence.planningOrder)
        }
        phases.mark("travel")

        #if os(iOS)
        guard tail.bypassForegroundGate || AppVisibility.shared.isActive else {
            passCutShort(phases, reasons: tail.reasons, started: tail.started)
            return 0
        }
        #endif
        let written = await CalendarWriteBack.shared.sync(
            sorted,
            existingBusyIntervals: tail.existingBusyIntervals,
            excluding: tail.excludedCalendarIDs.union(
                effectiveSmart.settings.writeBackExcludedCalendarIDs),
            includingShared: effectiveSmart.settings.writeBackSharedCalendarIDs,
            reserveTaskTime: effectiveSmart.settings.reserveTaskTime,
            sourcesHealthy: tail.calendarSourcesHealthy,
            remindersWereRead: tail.remindersWereRead,
            sourceExcluding: tail.excludedCalendarIDs
        )
        phases.mark("write-back")
        let reads = CalendarWriteBack.shared.ownedReads
        passFinished(phases, reasons: tail.reasons, started: tail.started, note: "blocks read on \(reads.read) of \(reads.of) calendars")
        return written
    }

    private func passFinished(_ phases: RecomputePhases, reasons: String, started: Date, note: String? = nil) {
        lastComputed = Date()
        lastPassWasCutShort = false
        UserDefaults.standard.set(Date(), forKey: CalendarRefreshPace.lastFullPassKey)
        Self.journal(phases, reasons: reasons, started: started, note: note)
    }

    private func passCutShort(_ phases: RecomputePhases, reasons: String, started: Date) {
        lastPassWasCutShort = true
        Self.journal(phases, reasons: reasons, started: started, note: "left for when the app is open")
    }

    private func carriedTravel(meetings: [MeetingInfo], blocks: [CalendarSyncedTravelBlock], now: Date) -> [Occurrence] {
        CarriedTravel.rows(
            from: occurrences,
            isLocalTravel: { $0.source == .derived && $0.id.hasPrefix("travel-") },
            id: \.id, span: { ($0.start, $0.resolvedEnd) }, blockIDs: Set(blocks.map(\.appItemID)),
            meetings: meetings.filter(\.hasPhysicalLocation).map { ($0.start, $0.end ?? $0.start) }, after: now)
    }

    @discardableResult
    static func carriedOver(from previous: [Occurrence], covered: Set<String>, excluded: Set<String> = [], keeping existing: Set<AppItemID>,
                            from start: Date, to end: Date) -> [Occurrence] {
        previous.filter { occurrence in
            guard occurrence.source == .external, let meeting = occurrence.meeting else { return false }
            return GoogleEventSync.keepsThroughIncompleteRead(
                calendarID: meeting.calendarID, covered: covered, excluded: excluded, replaced: existing.contains(occurrence.id),
                start: occurrence.start, end: occurrence.end, window: (start, end))
        }
    }

    static func validSyncedTravelBlocks(
        _ blocks: [CalendarSyncedTravelBlock],
        meetings: [MeetingInfo]
    ) -> [CalendarSyncedTravelBlock] {
        let physicalStarts = meetings
            .filter { $0.hasPhysicalLocation }
            .map(\.start)
            .sorted()
        return blocks.filter { block in
            guard block.title == "Travel home" else { return true }
            let next = physicalStarts.first { $0 > block.start }
            return TravelBlockPolicy.syncedReturnHomeIsStillValid(
                blockStart: block.start, blockEnd: block.end, nextMeetingStart: next)
        }
    }

    func calendarNotificationSettingsChanged() {
        scheduleEventAlerts(from: occurrences)
    }

    private func scheduleEventAlerts(from occurrences: [Occurrence]) {
        let leads = settings?.eventAlertLeads ?? EventAlertPlan.defaultLeads
        let candidates = Self.alertCandidates(from: occurrences, muted: mutedAlertCalendarIDs)
        let quiet = Self.skippedAlertEvents(from: occurrences)
        Task { await NotificationService.scheduleEventAlerts(candidates, leads: leads, quiet: quiet) }
    }

    private static func skippedAlertEvents(from occurrences: [Occurrence], now: Date = Date()) -> [String] {
        occurrences.compactMap { occurrence -> String? in
            guard occurrence.source == .external, occurrence.behavior == .event, occurrence.hasScheduledTime,
                  occurrence.skipped, occurrence.start > now, let info = occurrence.externalEventID else { return nil }
            return BananaService.alertEvent(infoID: info)
        }
    }

    private var mutedAlertCalendarIDs: Set<String> {
        let settings = (smart ?? SmartScheduleStore.shared).settings
        return settings.mutedCalendarIDs.union(settings.excludedCalendarIDs)
    }

    private var currentAlertCandidates: [EventAlertPlan.Candidate] {
        let muted = mutedAlertCalendarIDs
        return alertCandidateCache.candidates(revision: occurrencesRevision, muted: muted) {
            Self.alertCandidates(from: occurrences, muted: muted)
        }
    }

    static func alertCandidates(from occurrences: [Occurrence], muted: Set<String>) -> [EventAlertPlan.Candidate] {
        let filter = EventAlertPlan.CalendarMuteFilter(muted: muted)
        var decodedIDs: [String: String] = [:]
        return occurrences.compactMap { occurrence -> EventAlertPlan.Candidate? in
            guard occurrence.source == .external, occurrence.behavior == .event,
                  occurrence.hasScheduledTime, !occurrence.skipped, occurrence.meeting?.isAvailabilityOnly != true,
                  filter.allows(calendarID: occurrence.meeting?.calendarID,
                                alsoOn: occurrence.meeting?.alsoOnCalendarIDs ?? [],
                                cache: &decodedIDs) else { return nil }
            return EventAlertPlan.Candidate(
                id: occurrence.externalEventID ?? occurrence.id,
                title: occurrence.title,
                start: occurrence.start)
        }
    }

    private static let alertTime: DateFormatter = {
        let time = DateFormatter(); time.timeStyle = .short; time.dateStyle = .none
        return time
    }()

    var nextAlertSample: (title: String, body: String)? {
        NextAlertSample.sample(candidates: currentAlertCandidates,
                               leads: settings?.eventAlertLeads ?? EventAlertPlan.defaultLeads,
                               now: Date(), formatter: Self.alertTime)
    }

    func pendingWritesDidChange() {
        let real = occurrences.filter { $0.pendingWriteID == nil }
        let merged = pendingEdits.applied(to: (real + pendingWrites.optimisticOccurrences))
            .sorted(by: Occurrence.planningOrder)
        lastPendingSignature = currentPendingSignature
        occurrences = merged
        planningWindowRevision &+= 1
    }

    func beginEventEdit(_ edit: PendingEventEdit) {
        pendingEdits.begin(edit)
        eventEditsDidChange()
    }

    func endEventEdit(_ eventID: String) {
        pendingEdits.end(eventID)
        eventEditsDidChange()
    }

    private func eventEditsDidChange() {
        let restored = occurrences.map { editOriginals[$0.id] ?? $0 }
        rememberEditOriginals(in: restored)
        let overlaid = pendingEdits.applied(to: restored).sorted(by: Occurrence.planningOrder)
        lastPendingSignature = currentPendingSignature
        occurrences = overlaid
        planningWindowRevision &+= 1
    }

    private func rememberEditOriginals(in list: [Occurrence]) {
        editOriginals = [:]
        guard !pendingEdits.edits.isEmpty else { return }
        for occurrence in list {
            if let id = occurrence.externalEventID, pendingEdits.edits[id] != nil {
                editOriginals[occurrence.id] = occurrence
            }
        }
    }

    private func publish(_ result: [Occurrence], mainFetch: GoogleWindowFetch? = nil,
                         mainHorizon: (start: Date, end: Date)? = nil) async -> [Occurrence] {
        let sorted = result.sorted(by: Occurrence.planningOrder)
        if let mainFetch, let mainHorizon {
            refreshPlanningWindows(withMainRead: mainFetch, from: mainHorizon.start, to: mainHorizon.end)
        }
        let retiredAny = pendingWrites.reconcile(
            against: sorted,
            extraConfirmedIDs: mainFetch?.confirmedEventIDs ?? [],
            coveredRange: mainFetch != nil ? mainHorizon : nil,
            coveredCalendarIDs: mainFetch?.freshlyCovered,
            readWasComplete: mainFetch?.isComplete ?? false
        )
        scheduleEventAlerts(from: sorted)
        tickDisagreements = TaskTicks.disagreements(in: sorted, ticks: settlingTicks, reminderID: \.reminderID,
                                                    id: \.id, completed: \.completed)
        let sourceChanged = lastTimelineSnapshot != sorted
        let pendingSignature = currentPendingSignature
        let pendingChanged = retiredAny || pendingSignature != lastPendingSignature
        lastPendingSignature = pendingSignature
        if sourceChanged || pendingChanged {
            rememberEditOriginals(in: sorted)
        }
        let optimistic = pendingWrites.optimisticOccurrences
        let merged = optimistic.isEmpty && pendingEdits.edits.isEmpty && settlingTicks.isEmpty
            ? sorted
            : withTaskTicks(pendingEdits.applied(to: sorted + optimistic)).sorted(by: Occurrence.planningOrder)
        if occurrences != merged { occurrences = merged }
        if pendingChanged { planningWindowRevision &+= 1 }
        if sourceChanged {
            lastTimelineSnapshot = sorted
            #if DEBUG
            if selfCheckRunning { return sorted }
            #endif
            await saveSnapshot(sorted)
        }
        return sorted
    }

    private func armWake(_ currentOccurrences: [Occurrence]) async {
        guard let alarms else { return }
        guard smart?.settings.enabled == true else { return }
        guard let dates = wakeDates(currentOccurrences) else { await alarms.scheduleWakeOccurrences([]); return }
        await alarms.scheduleWakeOccurrences(dates)
    }

    private func wakeDates(_ currentOccurrences: [Occurrence]) -> [Date]? {
        let list = plannedRoutines
        let wakeIDs = Set(list.filter { $0.triggerKind == .earliestMeeting && $0.enabled }.map(\.id))
        guard !wakeIDs.isEmpty else { return nil }
        let cal = Calendar.current
        let now = Date()
        let wakeDays = Set((smart?.plan?.days ?? []).filter { $0.wake != nil }.map { cal.startOfDay(for: $0.date) })
        let dates = currentOccurrences
            .filter { $0.behavior == .cue && !$0.skipped && !$0.completed && ($0.routineID.map(wakeIDs.contains) ?? false) }
            .map(\.start)
            .filter { $0 > now && wakeDays.contains(cal.startOfDay(for: $0)) }
            .sorted()
        return Array(dates.prefix(20))
    }

    #if os(iOS)
    private func followWakeInBackground(_ currentOccurrences: [Occurrence], sourcesHealthy: Bool) async {
        guard let alarms, smart?.settings.enabled == true, let dates = wakeDates(currentOccurrences) else { return }
        let changes = WakeFollow.changes(armed: alarms.wakeAlarmTimes, computed: dates,
                                         sourcesHealthy: sourcesHealthy, now: Date())
        guard !changes.isEmpty else { return }
        let armed = await alarms.applyInBackground(changes)
        PlaybackDiagnostics.shared.log("wake: followed the calendar in the background",
                                       "\(armed) of \(changes.count) armed")
    }
    #endif

    @discardableResult
    func toggleTask(_ occurrence: Occurrence, holdingWrite: Bool = false) -> Bool? {
        #if DEBUG && os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
        StationaryCalendarProbe.mark("modelToggleBegin")
        defer { StationaryCalendarProbe.mark("modelToggleEnd") }
        #endif
        guard let id = occurrence.reminderID else { return nil }
        guard occurrence.id.hasPrefix("task:\(id):"), !occurrence.completed,
              let due = occurrence.schedule.constraints?.deadline else {
            return toggleTask(reminderID: id, holdingWrite: holdingWrite)
        }
        if holdingWrite { heldTaskDueMoves[id] = due } else { pendingTaskDueMoves[id] = due }
        completeTask(reminderID: id, completed: true, onlyOccurrence: occurrence.id, holdingWrite: holdingWrite)
        return true
    }

    @discardableResult
    func toggleTask(reminderID: String, holdingWrite: Bool = false) -> Bool? {
        guard let offset = planAttentionIndex.reminderOffsets[reminderID]?.first
        else { return nil }
        let current = occurrences[offset].completed
        completeTask(reminderID: reminderID, completed: !current, holdingWrite: holdingWrite)
        return !current
    }

    func hasHeldTick(_ reminderID: String) -> Bool { heldTaskCompletions[reminderID] != nil }

    func commitHeldTick(_ reminderID: String) {
        guard let completed = heldTaskCompletions.removeValue(forKey: reminderID) else { return }
        taskCompletionGeneration += 1
        if let due = heldTaskDueMoves.removeValue(forKey: reminderID) { pendingTaskDueMoves[reminderID] = due }
        heldTickBefore[reminderID] = nil
        pendingTaskCompletions[reminderID] = completed
        scheduleTaskCompletionFlush()
    }

    func undoHeldTick(_ reminderID: String) {
        #if DEBUG && os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
        StationaryCalendarProbe.mark("modelUndoBegin")
        defer { StationaryCalendarProbe.mark("modelUndoEnd") }
        #endif
        guard heldTaskCompletions.removeValue(forKey: reminderID) != nil else { return }
        heldTaskDueMoves[reminderID] = nil
        let before = heldTickBefore.removeValue(forKey: reminderID) ?? [:]
        taskCompletionGeneration += 1
        settlingTicks[reminderID] = nil
        var updated = occurrences
        for index in planAttentionIndex.reminderOffsets[reminderID] ?? [] {
            guard let was = before[updated[index].id] else { continue }
            updated[index].completed = was.completed
            updated[index].completedAt = was.at
        }
        publishCompletionChanges(updated)
        planningWindowRevision &+= 1
        PlaybackDiagnostics.shared.log("☑️ tick", "undone: \(reminderID) is as it was, nothing written")
    }

    func completeTask(reminderID: String, completed: Bool = true, onlyOccurrence: String? = nil,
                      holdingWrite: Bool = false) {
        taskCompletionGeneration += 1
        let at = completed ? Date() : nil
        settlingTicks[reminderID] = TaskTicks.Tick(completed: completed, onlyOccurrence: onlyOccurrence, at: at)
        let attention = planAttentionIndex
        let overdueBefore = attention.overdueReminders
        let offsets = attention.reminderOffsets[reminderID] ?? []
        var updated = occurrences
        var changed = false
        var before: [String: (completed: Bool, at: Date?)] = [:]
        for index in offsets where onlyOccurrence == nil || updated[index].id == onlyOccurrence {
            guard updated[index].completed != completed else { continue }
            before[updated[index].id] = (updated[index].completed, updated[index].completedAt)
            updated[index].completed = completed
            updated[index].completedAt = at
            changed = true
        }
        if changed {
            publishCompletionChanges(updated)
        }
        planningWindowRevision &+= 1
        let title = offsets.first.map { updated[$0].title } ?? reminderID
        PlaybackDiagnostics.shared.log("☑️ tick", "\(PlaybackDiagnostics.personal(title)) → \(completed ? "done" : "not done")\(changed ? "" : " (not in the timeline)") · overdue \(overdueBefore) → \(planAttentionIndex.overdueReminders)")

        if holdingWrite {
            heldTaskCompletions[reminderID] = completed
            if heldTickBefore[reminderID] == nil { heldTickBefore[reminderID] = before }
            pendingTaskCompletions[reminderID] = nil
        } else {
            heldTaskCompletions[reminderID] = nil
            heldTaskDueMoves[reminderID] = nil
            heldTickBefore[reminderID] = nil
            pendingTaskCompletions[reminderID] = completed
            scheduleTaskCompletionFlush()
        }
    }

    private func scheduleTaskCompletionFlush() {
        taskCompletionFlush?.cancel()
        taskCompletionFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            taskCompletionFlush = nil
            flushTaskCompletions()
        }

        taskCompletionReconcile?.cancel()
        taskCompletionReconcile = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self else { return }
            taskCompletionReconcile = nil
            await recompute()
        }
    }

    func completeTaskNow(reminderID: String) -> String? {
        completeTask(reminderID: reminderID)
        taskCompletionFlush?.cancel()
        taskCompletionFlush = nil
        return flushTaskCompletions()[reminderID]
    }

    @discardableResult
    private func flushTaskCompletions() -> [String: String] {
        guard !pendingTaskCompletions.isEmpty else { return [:] }
        let changes = pendingTaskCompletions
        let dueMoves = pendingTaskDueMoves
        pendingTaskCompletions.removeAll(keepingCapacity: true)
        pendingTaskDueMoves.removeAll()
        let failures = reminders.applyCompleted(changes, dueMoves: dueMoves)
        guard !failures.isEmpty else { return [:] }
        let attention = planAttentionIndex
        var toastMessage: String?
        for id in failures.keys.sorted() {
            let title = attention.reminderOffsets[id]?.first.map { occurrences[$0].title }
            let reason = failures[id] ?? "Couldn\u{2019}t save changes."
            PlaybackDiagnostics.shared.log("☑️ tick", "\(PlaybackDiagnostics.personal(title ?? id)) save failed: \(reason)")
            if toastMessage == nil {
                toastMessage = TaskTicks.failureMessage(title: title ?? "Reminder", reason: reason)
            }
        }
        if let toastMessage {
            ToastCenter.shared.notify(toastMessage)
        }
        return failures
    }

    func markMissed(_ occurrence: Occurrence) async {
        guard occurrence.canBeMarkedMissed, let id = occurrence.reminderID, let instance = occurrence.instanceDue
        else { return }
        guard let moved = reminders.moveOn(id, past: instance) else {
            ToastCenter.shared.notify(TaskTicks.failureMessage(title: occurrence.title, reason: TaskTicks.notSaved))
            return
        }
        let ledger = MissedRepeats.shared
        let title = occurrence.title, externalID = occurrence.reminderExternalID
        let earlier = occurrence.missed?.count
        ledger.record((earlier ?? 0) + 1, standingAt: moved.now, externalID: externalID, title: title)
        PlaybackDiagnostics.shared.log("↻ missed", "\(PlaybackDiagnostics.personal(title)): marked missed, on to \(moved.now.formatted(date: .abbreviated, time: .shortened))")
        await recompute()
        await ToastCenter.shared.offerUndo(TaskTicks.missedMessage(title: title)) { [weak self] in
            guard let self, self.reminders.restoreDue(id, to: moved.before) else {
                return "Reminders didn\u{2019}t take it back."
            }
            ledger.record(earlier, standingAt: instance, externalID: externalID, title: title)
            await self.recompute()
            return nil
        }
    }

    func rescheduleTask(reminderID: String, to newDue: Date) async {
        guard reminders.reschedule(reminderID, to: newDue) else {
            let title = planAttentionIndex.reminderOffsets[reminderID]?.first.map { occurrences[$0].title }
            ToastCenter.shared.notify(TaskTicks.failureMessage(title: title ?? "Reminder", reason: TaskTicks.notSaved))
            return
        }
        await recompute()
    }

    func deleteTask(reminderID: String) async throws {
        guard try reminders.deleteTask(reminderID) else {
            throw NSError(domain: "Banana.Reminders", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "That reminder could not be found.",
            ])
        }
        TaskDurationStore.shared.set(reminderID, minutes: nil)
        await recompute()
    }

    @discardableResult
    func createTask(
        title: String,
        due: Date,
        hasTime: Bool,
        durationMinutes: Int,
        listID: String? = nil,
        notes: String? = nil,
        priority: Int = 0,
        recurrence: CalendarItemRecurrence = .never
    ) async throws -> String {
        let created = try await reminders.createTask(
            title: title,
            due: due,
            hasTime: hasTime,
            listID: listID,
            notes: notes,
            priority: priority,
            recurrence: recurrence
        )
        TaskDurationStore.shared.set(
            created.id,
            externalID: created.externalID,
            minutes: durationMinutes
        )
        requestRecompute(reason: "task created")
        return created.id
    }

    var writableEventCalendars: [CalendarSourceInfo] {
        GoogleCalendarService.shared.writableCalendarInfos
    }

    var writableReminderLists: [RemindersService.ReminderListInfo] {
        reminders.writableLists()
    }

    func editableTask(_ reminderID: String) -> RemindersService.EditableTask? {
        reminders.editableTask(reminderID)
    }

    func updateTask(
        reminderID: String,
        title: String,
        due: Date,
        hasTime: Bool,
        durationMinutes: Int,
        listID: String?,
        notes: String?,
        priority: Int,
        recurrence: CalendarItemRecurrence
    ) async throws {
        let updated = try reminders.updateTask(
            reminderID,
            title: title,
            due: due,
            hasTime: hasTime,
            listID: listID,
            notes: notes,
            priority: priority,
            recurrence: recurrence
        )
        if updated.id != reminderID {
            TaskDurationStore.shared.set(reminderID, minutes: nil)
        }
        TaskDurationStore.shared.set(
            updated.id,
            externalID: updated.externalID,
            minutes: durationMinutes
        )
        requestRecompute(reason: "task edited")
    }

    func eventAuthoringTemplates() async -> [CalendarEventTemplate] {
        let now = Date()
        let defaults = UserDefaults.standard
        if let cached = templateCache, now.timeIntervalSince(cached.loadedAt) < 10 * 60 {
            return cached.templates
        }
        if let loadedAt = defaults.object(forKey: Self.templateCacheDateKey) as? Date,
           now.timeIntervalSince(loadedAt) < 6 * 60 * 60,
           let data = defaults.data(forKey: Self.templateCacheKey),
           let persisted = try? JSONDecoder().decode([CalendarEventTemplate].self, from: data) {
            templateCache = (loadedAt, persisted)
            return persisted
        }
        let cal = Calendar.current
        guard let start = cal.date(byAdding: .month, value: -6, to: now),
              let end = cal.date(byAdding: .day, value: 14, to: now) else { return [] }
        let google = GoogleCalendarService.shared
        let fetch = await google.windowFetch(from: start, to: end, excluding: [])
        let templates = CalendarEventTemplate.build(
            from: fetch.window.meetings,
            writableCalendarIDs: Set(google.writableCalendarInfos.map(\.id)))
        guard fetch.isComplete || !templates.isEmpty else { return templateCache?.templates ?? [] }
        templateCache = (now, templates)
        if let data = try? JSONEncoder().encode(templates) {
            defaults.set(data, forKey: Self.templateCacheKey)
            defaults.set(now, forKey: Self.templateCacheDateKey)
        }
        return templates
    }

    private var templateCache: (loadedAt: Date, templates: [CalendarEventTemplate])?
    private static let templateCacheKey = "eventAuthoringTemplates.google.v1"
    private static let templateCacheDateKey = "eventAuthoringTemplatesLoadedAt.google.v1"

    private func writeCalendarEventWithTarget(
        input: CalendarEventInput,
        calendarID: String?
    ) async throws -> (remoteID: String, calendarInfoID: String) {
        let google = GoogleCalendarService.shared
        if calendarID.map(GoogleCalendarService.isGoogleCalendarInfoID) != true { try await google.ensureCalendars() }
        guard let target = calendarID.flatMap({ GoogleCalendarService.isGoogleCalendarInfoID($0) ? $0 : nil })
                ?? google.writableCalendarInfos.first(where: \.isDefault)?.id
                ?? google.writableCalendarInfos.first?.id else {
            throw CalendarEventCreationError.noDefaultCalendar
        }
        let remoteID = try await google.createEvent(input, calendarInfoID: target)
        return (remoteID, target)
    }

    func createCalendarEventOptimistically(input: CalendarEventInput, calendarID: String?) throws {
        Telemetry.shared.record(.feature(.eventCreated))
        _ = try pendingWrites.enqueue(input: input, calendarID: calendarID)
        pendingWritesDidChange()
        pendingWrites.resume()
    }

    func retryPendingWrite(_ ticket: UUID) {
        guard pendingWrites.entry(ticket) != nil else { return }
        pendingWrites.retry(ticket)
        pendingWritesDidChange()
    }

    func discardPendingWrite(_ ticket: UUID) {
        pendingWrites.discard(ticket)
        pendingWritesDidChange()
    }

    private func startPendingWrites() {
        pendingWrites.start(.init(
            write: { [weak self] entry in
                guard let self else { throw CancellationError() }
                return try await writeCalendarEventWithTarget(input: entry.input, calendarID: entry.calendarID)
            },
            outcome: { GoogleCalendarService.pendingResult(of: $0) },
            status: CalendarWriteJournal.status(of:),
            written: { [weak self] entry, remoteID, calendarInfoID in
                self?.pendingWriteLanded(entry, remoteID: remoteID, calendarInfoID: calendarInfoID)
            },
            changed: { [weak self] in self?.pendingWritesDidChange() },
            journal: CalendarWriteJournal.record))
        #if os(iOS)
        let active = UIApplication.didBecomeActiveNotification
        #else
        let active = NSApplication.didBecomeActiveNotification
        #endif
        writeWatches = [
            NetworkMonitor.shared.$isOnline.removeDuplicates().filter { $0 }
                .sink { [weak self] _ in self?.pendingWrites.resume() },
            NotificationCenter.default.publisher(for: active)
                .sink { [weak self] _ in self?.pendingWrites.resume() },
        ]
    }

    private func pendingWriteLanded(_ entry: PendingCalendarWrite, remoteID: String, calendarInfoID: String) {
        let excluded = (smart ?? SmartScheduleStore.shared).settings.excludedCalendarIDs
        if excluded.contains(calendarInfoID) {
            pendingWrites.reconcile(confirmedRemoteIDs: [remoteID],
                                    confirmedSignatures: [],
                                    readWasComplete: false)
        }
        requestRecompute(reason: "calendar event created")
        guard !excluded.contains(calendarInfoID) else { return }
        let start = entry.input.start
        let end = entry.input.end
        Task { @MainActor [weak self] in
            await self?.refreshOverlappingPlanningWindows(from: start, to: end)
        }
    }

    func occurrences(on day: Date, calendar cal: Calendar = .current) -> [Occurrence] {
        guard let interval = cal.dateInterval(of: .day, for: day) else { return [] }
        let day = withCurrentSkips(timelineIndex.starting(from: interval.start, to: interval.end).map { occurrences[$0] })
        return PendingRemovals.visible(day, id: { $0.meeting?.eventID }, start: \.start,
                                       hiding: ToastCenter.shared.hiddenIDs)
    }

    func next(after now: Date = Date()) -> Occurrence? {
        occurrences.first { $0.start >= now }
    }

    func planningWindow(from start: Date, to end: Date) -> [Occurrence] {
        visiblePlanningItems(planningWindowBody(from: start, to: end), from: start, to: end)
    }

    private func visiblePlanningItems(_ items: [Occurrence], from start: Date, to end: Date) -> [Occurrence] {
        withPendingWrites(in: start, to: end, withTaskTicks(withCurrentSkips(items)))
    }

    private func withPendingWrites(in start: Date, to end: Date, _ base: [Occurrence]) -> [Occurrence] {
        let edited = pendingEdits.applied(to: base)
        let pending = pendingWrites.optimisticOccurrences.filter { $0.start < end && $0.resolvedEnd > start }
        guard !pending.isEmpty else { return pendingEdits.edits.isEmpty ? base : edited.sorted(by: Occurrence.planningOrder) }
        return (edited + pending).sorted(by: Occurrence.planningOrder)
    }

    private func planningWindowBody(from start: Date, to end: Date) -> [Occurrence] {
        guard end > start else { return [] }
        let cal = Calendar.current
        let startDay = cal.startOfDay(for: start)
        if AppSupport.isPiSampleWorkspace {
            return occurrences.filter {
                $0.start < end && ($0.hasScheduledTime ? $0.resolvedEnd > startDay : $0.start >= startDay)
            }
        }
        let key = Self.planningWindowKey(from: startDay, to: end)
        if let entry = planningWindows[key] {
            return renderedPlanningWindow(entry)
        }
        let fallback = indexedOccurrences(from: startDay, to: end)
        let overlapping = planningWindows.values
            .filter { $0.start < end && $0.end > startDay }
            .sorted { $0.mostRecentUpdate < $1.mostRecentUpdate }
        guard !overlapping.isEmpty else { return fallback }

        var merged: [AppItemID: Occurrence] = [:]
        for occurrence in fallback { merged[occurrence.id] = occurrence }
        for entry in overlapping {
            for occurrence in renderedPlanningWindow(entry)
            where occurrence.start < end
                && (occurrence.hasScheduledTime
                    ? occurrence.resolvedEnd > startDay
                    : occurrence.start >= startDay) {
                merged[occurrence.id] = occurrence
            }
        }
        return merged.values.sorted(by: Occurrence.planningOrder)
    }

    func refreshPlanningWindow(from start: Date, to end: Date, ensuringFreshRead: Bool = false) async {
        guard !AppSupport.isPiSampleWorkspace else { return }
        guard end > start else { return }
        let startDay = Calendar.current.startOfDay(for: start)
        let key = Self.planningWindowKey(from: startDay, to: end)
        recentPlanningRequests.removeAll { $0.key == key }
        recentPlanningRequests.append((key, startDay, end))
        if recentPlanningRequests.count > 3 { recentPlanningRequests.removeFirst() }
        if let existing = planningWindowTasks[key] {
            await existing.value
            guard ensuringFreshRead else { return }
            if let replacement = planningWindowTasks[key] {
                await replacement.value
                return
            }
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.planningWindowTasks[key] = nil }
            await self.performPlanningWindowRefresh(from: startDay, to: end, key: key)
        }
        planningWindowTasks[key] = task
        await task.value
    }

    func refreshOverlappingPlanningWindows(from start: Date, to end: Date) async {
        let effectiveEnd = max(end, start.addingTimeInterval(1))
        let windows = recentPlanningRequests.filter { $0.start < effectiveEnd && $0.end > start }
        for window in windows {
            await refreshPlanningWindow(from: window.start, to: window.end, ensuringFreshRead: true)
        }
    }

    private func performPlanningWindowRefresh(from startDay: Date, to end: Date, key: String) async {
        #if DEBUG
        let cacheBackfillRegression = ProcessInfo.processInfo.arguments
            .contains("--day-cache-backfill-regression")
        if cacheBackfillRegression, planningWindows[key] != nil { return }
        #endif
        let existing = planningWindows[key]
            ?? bestOverlappingPlanningWindow(from: startDay, to: end)
        let initial = PlanningWindowEntry.opening(
            from: startDay, to: end, base: planningWindowBase(from: startDay, to: end), keeping: existing)
        publishPlanningWindow(initial, key: key)

        #if DEBUG
        if cacheBackfillRegression {
            await performDayCacheBackfillRegression(from: startDay, key: key)
            return
        }
        #endif

        let excluded = smart?.settings.excludedCalendarIDs ?? []
        #if DEBUG
        let simulatedDelayMilliseconds = Self.simulatedPlanningProviderDelayMilliseconds ?? 0
        #endif
        let localTask = Task { @MainActor [weak self] in
            guard let self else { return }
            #if DEBUG
            if simulatedDelayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(simulatedDelayMilliseconds))
                guard !Task.isCancelled else { return }
            }
            #endif
            let tasks = await self.reminders.dueTasks(from: startDay, to: end)
            self.applyLocalPlanningWindow(
                tasks: tasks,
                from: startDay,
                to: end,
                key: key
            )
        }
        let googleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            #if DEBUG
            if simulatedDelayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(simulatedDelayMilliseconds))
                guard !Task.isCancelled else { return }
            }
            #endif
            let fetch = await GoogleCalendarService.shared.windowFetch(
                from: startDay,
                to: end,
                excluding: excluded,
                allDay: (self.smart ?? SmartScheduleStore.shared).settings.allDayChoice
            )
            guard var entry = self.planningWindows[key] else { return }
            let isCurrent = fetch.readSequence == 0 || fetch.readSequence >= entry.googleReadSequence
            if isCurrent {
                entry.googleMeetings = self.keepingUncovered(fetch.window.meetings, in: entry.googleMeetings,
                                                             allDay: false, fetch: fetch, from: startDay, to: end)
                entry.googleAllDay = self.keepingUncovered(fetch.window.allDayEvents, in: entry.googleAllDay ?? [],
                                                           allDay: true, fetch: fetch, from: startDay, to: end)
                entry.googleExtras = OccurrenceProducers.syncedTravelBlocks(fetch.window.syncedTravelBlocks)
                entry.googleUpdatedAt = Date()
                entry.googleReadSequence = max(entry.googleReadSequence, fetch.readSequence)
            }
            let retiredAny = isCurrent && self.pendingWrites.reconcile(
                against: self.renderedPlanningWindow(entry),
                extraConfirmedIDs: fetch.confirmedEventIDs,
                coveredRange: (startDay, end),
                coveredCalendarIDs: fetch.freshlyCovered,
                readWasComplete: fetch.isComplete
            )
            self.publishPlanningWindow(entry, key: key)
            self.savePlanningWindowCache()
            if retiredAny { self.pendingWritesDidChange() }
        }

        await localTask.value
        await googleTask.value
        savePlanningWindowCache()
    }

    private func planningWindowBase(from startDay: Date, to end: Date) -> [Occurrence] {
        let cal = Calendar.current
        let dayCount = max(1, cal.dateComponents([.day], from: startDay, to: end).day ?? 7)
        let routineList = plannedRoutines

        var wakeByDay: [Date: Date] = [:]
        if let plan = smart?.plan {
            for day in plan.days where day.wake != nil {
                wakeByDay[cal.startOfDay(for: day.date)] = day.wake
            }
        }

        var base = OccurrenceProducers.authored(
            routines: routineList,
            wakeByDay: wakeByDay,
            horizonDays: dayCount,
            now: startDay
        )
        base += ExceptionStore.shared.extraOccurrences(routines: routineList)
        base = ExceptionStore.shared.apply(to: base)
        base += OccurrenceProducers.derived(plan: smart?.plan)
        base += OccurrenceProducers.oneOffAlarms(alarms?.oneOffAlarms ?? [])
        return base
            .filter { $0.start >= startDay && $0.start < end }
            .sorted { $0.start < $1.start }
    }

    private func applyLocalPlanningWindow(
        tasks: [TaskInfo],
        from startDay: Date,
        to end: Date,
        key: String
    ) {
        guard var entry = planningWindows[key] else { return }
        let dayCount = max(
            1,
            Calendar.current.dateComponents([.day], from: startDay, to: end).day ?? 7
        )
        entry.localMeetings = []
        entry.localExtras = OccurrenceProducers.tasks(tasks, horizonDays: dayCount, now: startDay,
                                                      anchored: reminderAnchoring(tasks, now: Date()))
        entry.localUpdatedAt = Date()
        publishPlanningWindow(entry, key: key)
        savePlanningWindowCache()
    }

    private func renderedPlanningWindow(_ entry: PlanningWindowEntry) -> [Occurrence] {
        let routineList = plannedRoutines
        let meetings = MeetingInfo.merging(
            primary: entry.googleMeetings,
            additional: entry.localMeetings
        )
        var result = entry.base + entry.localExtras + entry.googleExtras
        result += OccurrenceProducers.external(meetings: meetings)
        result += OccurrenceProducers.allDay(entry.googleAllDay ?? [])
        result += ExceptionStore.shared.apply(to:
            OccurrenceProducers.calendarBoundCues(routines: routineList, meetings: meetings)
        )
        return result
            .filter {
                $0.start < entry.end
                    && ($0.hasScheduledTime ? $0.resolvedEnd > entry.start : $0.start >= entry.start)
            }
            .sorted(by: Occurrence.planningOrder)
    }

    private var recentPlanningRequests: [(key: String, start: Date, end: Date)] = []

    private func refreshPlanningWindows(withMainRead fetch: GoogleWindowFetch, from start: Date, to end: Date) {
        let window = fetch.window
        let travel = OccurrenceProducers.syncedTravelBlocks(window.syncedTravelBlocks)
        var changed = false
        for (key, entry) in planningWindows where entry.start < end && entry.end > start {
            if fetch.readSequence > 0 && entry.googleReadSequence > fetch.readSequence { continue }
            let lo = max(entry.start, start)
            let hi = min(entry.end, end)
            var next = entry
            let meetings = keepingUncovered(window.meetings, in: entry.googleMeetings, allDay: false,
                                            fetch: fetch, from: lo, to: hi)
            let allDay = keepingUncovered(window.allDayEvents, in: entry.googleAllDay ?? [], allDay: true,
                                          fetch: fetch, from: lo, to: hi)
            next.googleMeetings = PlanningWindowSlice.replacing(
                entry.googleMeetings, with: meetings.filter { $0.start < entry.end }, from: lo, to: hi,
                span: { ($0.start, $0.end) })
            next.googleExtras = PlanningWindowSlice.replacing(
                entry.googleExtras, with: travel, from: lo, to: hi,
                span: { ($0.start, $0.resolvedEnd) })
            next.googleAllDay = PlanningWindowSlice.replacing(
                entry.googleAllDay ?? [], with: allDay.filter { $0.start < entry.end }, from: lo, to: hi,
                span: { ($0.start, $0.end) })
            next.googleUpdatedAt = Date()
            next.googleReadSequence = max(entry.googleReadSequence, fetch.readSequence)
            publishPlanningWindow(next, key: key)
            changed = true
        }
        if changed { savePlanningWindowCache() }
    }

    private func keepingUncovered(_ fresh: [MeetingInfo], in cached: [MeetingInfo], allDay: Bool,
                                  fetch: GoogleWindowFetch, from lo: Date, to hi: Date) -> [MeetingInfo] {
        guard !fetch.isComplete else { return fresh }
        let onTimeline = occurrences.compactMap { occurrence -> MeetingInfo? in
            guard occurrence.source == .external, (occurrence.behavior == .allDay) == allDay else { return nil }
            return occurrence.meeting
        }
        return PlanningWindowSlice.keepingUncovered(
            fresh, known: cached + onTimeline, complete: false, covered: fetch.covered, from: lo, to: hi,
            calendarID: \.calendarID, id: \.eventID, span: { ($0.start, $0.end) })
    }

    private func refreshRecentPlanningWindows() {
        let windows = recentPlanningRequests
        guard !windows.isEmpty else { return }
        Task { @MainActor [weak self] in
            for window in windows { await self?.refreshPlanningWindow(from: window.start, to: window.end) }
        }
    }

    private func publishPlanningWindow(_ entry: PlanningWindowEntry, key: String) {
        let previous = planningWindows.updateValue(entry, forKey: key)
        if let previous {
            guard !previous.hasSameContent(as: entry) else { return }
            let before = visiblePlanningItems(renderedPlanningWindow(previous), from: previous.start, to: previous.end)
            let after = visiblePlanningItems(renderedPlanningWindow(entry), from: entry.start, to: entry.end)
            guard before != after else { return }
        }
        planningWindowRevision &+= 1
    }

    private func bestOverlappingPlanningWindow(
        from start: Date,
        to end: Date
    ) -> PlanningWindowEntry? {
        planningWindows.values
            .filter { $0.start < end && $0.end > start }
            .max { lhs, rhs in
                let lhsOverlap = min(lhs.end, end).timeIntervalSince(max(lhs.start, start))
                let rhsOverlap = min(rhs.end, end).timeIntervalSince(max(rhs.start, start))
                if lhsOverlap != rhsOverlap { return lhsOverlap < rhsOverlap }
                return lhs.mostRecentUpdate < rhs.mostRecentUpdate
            }
    }

    private static func planningWindowKey(from start: Date, to end: Date) -> String {
        "\(Int(start.timeIntervalSinceReferenceDate)):\(Int(end.timeIntervalSinceReferenceDate))"
    }

    #if DEBUG
    func republishWithOffscreenChange(round: Int) {
        let id = "travel-offscreen-regression"
        let cal = Calendar.current
        guard let far = cal.date(byAdding: .day, value: 30, to: cal.startOfDay(for: Date()))?
            .addingTimeInterval(15 * 3_600) else { return }
        let minutes: TimeInterval = round.isMultiple(of: 2) ? 10 : 5
        let block = Occurrence(
            id: id, seriesID: nil, slotID: nil, source: .derived, behavior: .block,
            schedule: OccurrenceSchedule(mode: .derived, moveable: false), writePolicy: .busy,
            title: "Travel to Regression", icon: "car.fill", tint: .orange,
            start: far.addingTimeInterval(-minutes * 60), end: far, hasScheduledTime: true)
        let next = (occurrences.filter { $0.id != id } + [block]).sorted { $0.start < $1.start }
        occurrences = next
        planningWindowRevision &+= 1
    }

    private var selfCheckRunning = false

    func tickSelfCheck() async -> [String] {
        for _ in 0..<50 where !previewPinned { try? await Task.sleep(for: .milliseconds(100)) }
        guard previewPinned else { return ["SKIP not a preview launch"] }
        let cal = Calendar.current
        let now = Date()
        let start = cal.startOfDay(for: now)
        guard let end = cal.date(byAdding: .day, value: 7, to: start) else { return ["SKIP no week"] }
        let reminder = Occurrence(
            id: "task:self-check", seriesID: nil, slotID: nil, source: .authored, behavior: .task,
            schedule: OccurrenceSchedule(mode: .flexible, moveable: true,
                                         constraints: OccurrenceConstraints(duration: 15 * 60, deadline: now.addingTimeInterval(-3600))),
            writePolicy: .none, title: "Self-check", icon: "checklist", tint: .green,
            start: now, end: now.addingTimeInterval(15 * 60), hasScheduledTime: true, overdue: true,
            reminderID: "self-check")
        selfCheckRunning = true
        defer { selfCheckRunning = false }
        occurrences = [reminder]
        planningWindows = [Self.planningWindowKey(from: start, to: end): PlanningWindowEntry(
            start: start, end: end, base: [reminder], localMeetings: [], googleMeetings: [], localExtras: [],
            localUpdatedAt: now, googleUpdatedAt: now)]
        func inWindow() -> Occurrence? { planningWindow(from: start, to: end).first { $0.id == reminder.id } }
        func inTimeline() -> Occurrence? { occurrences.first { $0.id == reminder.id } }
        var lines: [String] = []
        func check(_ name: String, _ passed: Bool) { lines.append("\(passed ? "PASS" : "FAIL") \(name)") }

        check("before: the cached window has it, not done", inWindow()?.completed == false)
        let revision = planningWindowRevision
        completeTask(reminderID: "self-check")
        check("ticked: done in the timeline at once", inTimeline()?.completed == true)
        check("ticked: done in the cached window at once", inWindow()?.completed == true)
        check("ticked: the grids are told to read again", planningWindowRevision != revision)
        check("ticked: no longer counted as overdue", occurrences.filter(\.isOverdueReminder).isEmpty)
        taskCompletionFlush?.cancel()
        taskCompletionFlush = nil
        taskCompletionReconcile?.cancel()
        taskCompletionReconcile = nil
        pendingTaskCompletions.removeAll()

        var older = reminder
        older.start = now.addingTimeInterval(60)
        _ = await publish([older])
        check("an older read arrives: still done in the timeline", inTimeline()?.completed == true)
        check("an older read arrives: still done in the window", inWindow()?.completed == true)

        retireTaskTicks()
        check("Reminders didn't take it: back to not done in the timeline", inTimeline()?.completed == false)
        check("Reminders didn't take it: back to not done in the window", inWindow()?.completed == false)

        check("held: ticked to done", toggleTask(reminderID: "self-check", holdingWrite: true) == true)
        check("held: done in the timeline at once", inTimeline()?.completed == true)
        check("held: done in the window at once", inWindow()?.completed == true)
        check("held: nothing queued for Reminders", pendingTaskCompletions.isEmpty && taskCompletionFlush == nil)
        check("held: known as held", hasHeldTick("self-check"))
        _ = await publish([older])
        retireTaskTicks()
        check("held, a read says not done: still done in the timeline", inTimeline()?.completed == true)
        check("held, a read says not done: still done in the window", inWindow()?.completed == true)
        undoHeldTick("self-check")
        check("undone: not done in the timeline", inTimeline()?.completed == false)
        check("undone: not done in the window", inWindow()?.completed == false)
        check("undone: nothing queued for Reminders", pendingTaskCompletions.isEmpty && !hasHeldTick("self-check"))
        check("undone: overdue again", occurrences.filter(\.isOverdueReminder).count == 1)

        toggleTask(reminderID: "self-check", holdingWrite: true)
        let generation = taskCompletionGeneration
        commitHeldTick("self-check")
        check("committed: queued for Reminders", pendingTaskCompletions == ["self-check": true])
        check("committed: no longer held", !hasHeldTick("self-check"))
        check("committed: a read already under way can't retire it", taskCompletionGeneration != generation)
        check("committed: still done on screen", inTimeline()?.completed == true && inWindow()?.completed == true)
        taskCompletionFlush?.cancel()
        taskCompletionReconcile?.cancel()
        pendingTaskCompletions.removeAll()
        undoHeldTick("self-check")
        check("committed: Undo has nothing left to take back", inTimeline()?.completed == true)
        return lines
    }

    func injectDayCacheBackfillRegression() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        guard let start = cal.date(byAdding: .day, value: -1, to: today),
              let end = cal.date(byAdding: .day, value: 3, to: today),
              let neighbor = cal.date(byAdding: .hour, value: 4,
                                      to: cal.date(byAdding: .day, value: 1, to: today) ?? today)
        else { return }
        let cached = MeetingInfo(
            start: neighbor,
            end: neighbor.addingTimeInterval(45 * 60),
            coordinate: nil,
            address: nil,
            isVirtual: true,
            title: "Cached neighbor",
            eventID: "cache-neighbor"
        )
        let entry = PlanningWindowEntry(
            start: start,
            end: end,
            base: [],
            localMeetings: [cached],
            googleMeetings: [],
            localExtras: [],
            localUpdatedAt: Date(),
            googleUpdatedAt: nil
        )
        planningWindows = [Self.planningWindowKey(from: start, to: end): entry]
        planningWindowRevision &+= 1
    }

    private func performDayCacheBackfillRegression(
        from startDay: Date,
        key: String
    ) async {
        let delayMilliseconds = Self.simulatedPlanningProviderDelayMilliseconds ?? 1_250
        try? await Task.sleep(for: .milliseconds(delayMilliseconds))
        guard !Task.isCancelled, var entry = planningWindows[key] else { return }
        let cal = Calendar.current
        let visibleDay = cal.date(byAdding: .day, value: 1, to: startDay) ?? startDay
        let freshStart = cal.date(byAdding: .hour, value: 5, to: visibleDay) ?? visibleDay
        entry.localMeetings.append(MeetingInfo(
            start: freshStart,
            end: freshStart.addingTimeInterval(45 * 60),
            coordinate: nil,
            address: nil,
            isVirtual: false,
            title: "Fresh neighbor",
            eventID: "fresh-neighbor"
        ))
        entry.localUpdatedAt = Date()
        publishPlanningWindow(entry, key: key)
    }

    func injectSampleForPreview(
        meetings: [MeetingInfo],
        lateCueHour: Int? = nil,
        anchoredToBusinessHours: Bool = false,
        denseDayEventCount: Int = 0,
        now: Date = Date()
    ) {
        let cal = Calendar.current
        let storeCapture = SmartScheduleStore.isStoreCapture
        let anchoredToBusinessHours = anchoredToBusinessHours || storeCapture
        var seeded = OccurrenceProducers.authored(
            routines: plannedRoutines,
            wakeByDay: [:],
            horizonDays: 7,
            now: now)
        if let lateCueHour {
            seeded = seeded.map { occurrence in
                guard occurrence.title == "Wind down",
                      let shiftedStart = cal.date(
                        bySettingHour: lateCueHour,
                        minute: cal.component(.minute, from: occurrence.start),
                        second: 0,
                        of: occurrence.start)
                else { return occurrence }
                var shifted = occurrence
                let duration = occurrence.resolvedEnd.timeIntervalSince(occurrence.start)
                shifted.start = shiftedStart
                shifted.end = shiftedStart.addingTimeInterval(duration)
                return shifted
            }
        }
        var previewMeetings = meetings
        if denseDayEventCount > 0 {
            for dayOffset in -2...2 {
                guard let day = cal.date(byAdding: .day, value: dayOffset, to: now) else { continue }
                let dayStart = cal.startOfDay(for: day)
                for index in 0..<denseDayEventCount {
                    let minute = 6 * 60 + (index * 17) % (16 * 60)
                    let start = cal.date(byAdding: .minute, value: minute, to: dayStart) ?? dayStart
                    previewMeetings.append(MeetingInfo(
                        start: start,
                        end: start.addingTimeInterval(Double(20 + index % 5 * 10) * 60),
                        coordinate: nil,
                        address: nil,
                        isVirtual: index.isMultiple(of: 2),
                        title: "Dense calendar item \(dayOffset)-\(index)",
                        eventID: "dense-\(dayOffset)-\(index)"
                    ))
                }
            }
        }
        let onsiteMeetings = previewMeetings.filter { $0.hasPhysicalLocation && cal.isDate($0.start, inSameDayAs: now) }
        var travelHomeMeetings = previewMeetings
        var anchorMeeting = onsiteMeetings.first {
            let departure = $0.end ?? $0.start
            return departure <= now && departure.addingTimeInterval(20 * 60) > now
        }
        if storeCapture {
            anchorMeeting = onsiteMeetings.max { ($0.end ?? $0.start) < ($1.end ?? $1.start) }
        } else if anchorMeeting == nil {
            let demo = MeetingInfo(
                start: now.addingTimeInterval(-20 * 60), end: now.addingTimeInterval(-5 * 60),
                coordinate: CLLocationCoordinate2D(latitude: 37.7955, longitude: -122.3937),
                address: "1 Ferry Building", isVirtual: false,
                title: "Vendor walkthrough", eventID: "preview-demo-onsite")
            travelHomeMeetings.append(demo)
            anchorMeeting = demo
        }
        seeded += OccurrenceProducers.external(meetings: travelHomeMeetings)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--all-day-preview") {
            let today = cal.startOfDay(for: now)
            func days(_ from: Int, _ count: Int) -> (Date, Date) {
                let start = cal.date(byAdding: .day, value: from, to: today) ?? today
                return (start, cal.date(byAdding: .day, value: count, to: start) ?? start)
            }
            let (tripStart, tripEnd) = days(0, 1)
            let (offsiteStart, offsiteEnd) = days(1, 2)
            seeded += OccurrenceProducers.allDay([
                MeetingInfo(start: tripStart, end: tripEnd, isVirtual: false, title: "Sam & Ana Fun Day Trip",
                            eventID: "preview-allday-trip", calendarID: "google:preview", showsAsFree: false,
                            myResponse: .accepted, isAllDay: true),
                MeetingInfo(start: tripStart, end: tripEnd, isVirtual: false, title: "Sergio Nunez\u{2019}s birthday",
                            eventID: "preview-allday-birthday", showsAsFree: true, isAllDay: true),
                MeetingInfo(start: offsiteStart, end: offsiteEnd, isVirtual: false, title: "Team offsite",
                            eventID: "preview-allday-offsite", showsAsFree: true, isAllDay: true),
            ], calendar: cal)
            if ProcessInfo.processInfo.arguments.contains("--all-day-crowded") {
                seeded += OccurrenceProducers.allDay([
                    MeetingInfo(start: tripStart, end: tripEnd, isVirtual: false, title: "Out of office",
                                eventID: "preview-allday-ooo", calendarID: "google:preview-work", showsAsFree: false,
                                myResponse: .accepted, isAllDay: true),
                    MeetingInfo(start: tripStart, end: tripEnd, isVirtual: false, title: "Rosh Hashanah",
                                eventID: "preview-allday-holiday", showsAsFree: true, isAllDay: true),
                    MeetingInfo(start: tripStart, end: tripEnd, isVirtual: false, title: "Mum\u{2019}s birthday",
                                eventID: "preview-allday-mum", showsAsFree: true, isAllDay: true),
                    MeetingInfo(start: tripStart, end: tripEnd, isVirtual: false, title: "Bins out",
                                eventID: "preview-allday-bins", showsAsFree: true, isAllDay: true),
                ], calendar: cal)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--day-long-preview") {
            let today = cal.startOfDay(for: now)
            func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
                cal.date(byAdding: .minute, value: hour * 60 + minute, to: cal.date(byAdding: .day, value: day, to: today) ?? today) ?? today
            }
            seeded += OccurrenceProducers.external(meetings: [
                MeetingInfo(start: at(-70, 0), end: at(100, 0), isVirtual: false, title: "Busy",
                            eventID: "preview-long-span", isAvailabilityOnly: true, calendarBlocksTime: false),
            ] + (-6...6).flatMap { day in [
                MeetingInfo(start: at(day, 9), end: at(day, 10), isVirtual: true, title: "Design review",
                            eventID: "preview-long-a\(day)"),
                MeetingInfo(start: at(day, 9, 30), end: at(day, 10, 30), isVirtual: true, title: "Budget call",
                            eventID: "preview-long-b\(day)"),
            ] })
        }
        #endif
        if let anchorMeeting {
            let departure = anchorMeeting.end ?? anchorMeeting.start
            seeded.append(Occurrence(
                id: "preview:travel-home",
                seriesID: nil, slotID: nil,
                source: .derived, behavior: .block,
                schedule: OccurrenceSchedule(mode: .derived, moveable: false),
                writePolicy: .busy,
                title: "Travel home", icon: "car.fill", tint: .orange,
                start: departure, end: departure.addingTimeInterval(20 * 60),
                hasScheduledTime: true))
        }

        let previewTasks = [
            ("launch-notes", "Review launch notes"),
            ("send-recap", "Send project recap"),
            ("book-travel", "Book team travel"),
        ]
        for (index, task) in previewTasks.enumerated() {
            let businessHours = storeCapture ? [(10, 0), (14, 0), (17, 15)] : [(10, 0), (13, 30), (16, 30)]
            let taskStart: Date
            if anchoredToBusinessHours {
                let (hour, minute) = businessHours[index]
                taskStart = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
            } else {
                taskStart = now.addingTimeInterval((2.25 + Double(index) * 0.5) * 3600)
            }
            seeded.append(Occurrence(
                id: "preview:task:\(task.0)",
                seriesID: nil,
                slotID: nil,
                source: .authored,
                behavior: .task,
                schedule: OccurrenceSchedule(
                    mode: .flexible,
                    moveable: true,
                    constraints: OccurrenceConstraints(duration: 30 * 60)),
                writePolicy: .none,
                title: task.1,
                icon: "checklist",
                tint: .green,
                start: taskStart,
                end: taskStart.addingTimeInterval(30 * 60),
                reminderID: "preview-reminder-\(task.0)"))
        }

        if storeCapture {
            let yesterday = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: now)) ?? now
            for (index, (title, due)) in [("Renew passport", Optional(yesterday)), ("Water the plants", nil)].enumerated() {
                seeded.append(Occurrence(
                    id: "preview:store-line:\(index)", seriesID: nil, slotID: nil,
                    source: .authored, behavior: .task,
                    schedule: OccurrenceSchedule(mode: .flexible, moveable: true,
                                                 constraints: due.map { OccurrenceConstraints(duration: 30 * 60, deadline: $0) }),
                    writePolicy: .none, title: title, icon: "checklist", tint: .green,
                    start: now, end: nil, hasScheduledTime: false, overdue: due != nil,
                    reminderID: "preview-store-line-\(index)"))
            }
            let today = cal.startOfDay(for: now)
            seeded += OccurrenceProducers.allDay([
                MeetingInfo(start: today, end: cal.date(byAdding: .day, value: 1, to: today) ?? today, isVirtual: false,
                            title: "Sam\u{2019}s birthday", eventID: "preview-store-birthday",
                            calendarID: "google:store-home", showsAsFree: true, isAllDay: true),
            ], calendar: cal)
        }

        if ProcessInfo.processInfo.arguments.contains("--untimed-reminders") {
            let yesterday = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: now)) ?? now
            let earlierToday = cal.startOfDay(for: now)
            let reminders: [(String, Date?)] = [("Creatine", yesterday), ("Workout", earlierToday), ("Water the plants", nil)]
            for (index, (title, due)) in reminders.enumerated() {
                seeded.append(Occurrence(
                    id: "preview:untimed:\(index)", seriesID: nil, slotID: nil,
                    source: .authored, behavior: .task,
                    schedule: OccurrenceSchedule(mode: .flexible, moveable: true,
                                                 constraints: due.map { OccurrenceConstraints(duration: 30 * 60, deadline: $0) }),
                    writePolicy: .none, title: title, icon: "checklist", tint: .green,
                    start: now, end: nil, hasScheduledTime: false, overdue: due != nil,
                    reminderID: "preview-untimed-\(index)"))
            }
        }

        if ProcessInfo.processInfo.arguments.contains("--outstanding-reminders") {
            let today = cal.startOfDay(for: now)
            let late: [(String, Date)] = [
                ("Call the plumber", cal.date(byAdding: .hour, value: -39, to: today) ?? now),
                ("Renew passport", cal.date(byAdding: .day, value: -8, to: today) ?? now),
                ("Take vitamin D", cal.date(byAdding: .minute, value: 5, to: today) ?? now),
            ]
            for (index, (title, due)) in late.enumerated() {
                seeded.append(Occurrence(
                    id: "preview:outstanding:\(index)", seriesID: nil, slotID: nil,
                    source: .authored, behavior: .task,
                    schedule: OccurrenceSchedule(mode: .flexible, moveable: true,
                                                 constraints: OccurrenceConstraints(duration: 15 * 60, deadline: due)),
                    writePolicy: .none, title: title, icon: "checklist", tint: .green,
                    start: due, end: due.addingTimeInterval(15 * 60), hasScheduledTime: true, overdue: true,
                    reminderID: "preview-outstanding-\(index)"))
            }
        }

        if ProcessInfo.processInfo.arguments.contains("--empty-create-grid-preview") {
            seeded = []
            for id in pendingWrites.pending.map(\.id) { pendingWrites.discard(id) }
        }
        let sorted = ExceptionStore.shared.apply(to: seeded).sorted { $0.start < $1.start }
        occurrences = sorted
        lastComputed = now
        previewPinned = true
        planningWindowRevision &+= 1
    }

    #if PI_DEVELOPMENT
    func verifySampleCalendarWindows() async -> Bool {
        guard AppSupport.isPiSampleWorkspace else { return false }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var days = [today, cal.date(byAdding: .day, value: 1, to: today)!]
        if let flight = occurrences.first(where: { $0.meeting?.eventID == "sample-flight-outbound" }), let end = flight.end {
            days.append(cal.startOfDay(for: end))
        }
        for start in days {
            let end = cal.date(byAdding: .day, value: 1, to: start)!
            let key = Self.planningWindowKey(from: start, to: end)
            let previous = planningWindows[key]
            planningWindows[key] = PlanningWindowEntry(start: start, end: end, base: [],
                localMeetings: [], googleMeetings: [], localExtras: [])
            let expected = Set(occurrences.filter { $0.meeting != nil && $0.start < end && $0.resolvedEnd > start }.map(\.id))
            let before = Set(planningWindow(from: start, to: end).filter { $0.meeting != nil }.map(\.id))
            await refreshPlanningWindow(from: start, to: end)
            await recompute(reason: "sample calendar regression")
            let after = Set(planningWindow(from: start, to: end).filter { $0.meeting != nil }.map(\.id))
            planningWindows[key] = previous
            guard !expected.isEmpty, expected.isSubset(of: before), before == after else { return false }
        }
        return true
    }
    #endif

    #if targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT
    func injectStress(_ meetings: [MeetingInfo], allDay: [MeetingInfo] = []) {
        usesInjectedPlanningWindows = false
        var installed = OccurrenceProducers.external(meetings: meetings)
        if !allDay.isEmpty { installed.append(contentsOf: OccurrenceProducers.allDay(allDay)) }
        occurrences = installed.sorted { $0.start < $1.start }
        planningWindows.removeAll()
        previewPinned = true
    }
    #endif

    #if os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
    func stationaryCalendarFixture(week: Bool) -> (reminder: Occurrence,
            publish: ([MeetingInfo], Bool, Occurrence?) -> Void, rename: (String, String) -> Bool) {
        precondition(previewPinned && ScaleStress.days != nil)
        usesInjectedPlanningWindows = true
        let calendar = Calendar.app
        let today = calendar.startOfDay(for: Date())
        let first = week ? calendar.dateInterval(of: .weekOfYear, for: today)!.start : today
        let start = week ? first : calendar.date(byAdding: .day, value: -1, to: first)!
        let end = calendar.date(byAdding: .day, value: week ? 7 : 3, to: first)!
        let due = calendar.date(byAdding: .day, value: -1, to: today)!
        let reminder = Occurrence(id: "task:stationary-calendar", source: .authored, behavior: .task,
            schedule: .init(mode: .flexible), writePolicy: .none, title: "Review the itinerary",
            icon: "checklist", tint: .green, start: due, hasScheduledTime: true, overdue: true,
            reminderID: "stationary-calendar")
        let index = occurrences.firstIndex { $0.start >= due } ?? occurrences.endIndex
        occurrences.insert(reminder, at: index)
        let base = indexedOccurrences(from: start, to: end)
        let key = Self.planningWindowKey(from: start, to: end)
        return (reminder, { extras, completed, replacement in
            var input = base
            if let replacement, let index = input.firstIndex(where: { $0.id == replacement.id }) {
                input[index] = replacement
            }
            if completed, let index = input.firstIndex(where: { $0.id == reminder.id }) {
                input[index].completed = true
                input[index].completedAt = self.settlingTicks["stationary-calendar"]?.at
            }
            let entry = PlanningWindowEntry(start: start, end: end, base: input, localMeetings: [],
                                           googleMeetings: extras, localExtras: [], googleUpdatedAt: Date())
            self.publishPlanningWindow(entry, key: key)
        }, { id, title in
            guard var entry = self.planningWindows[key], let index = entry.base.firstIndex(where: { $0.id == id }) else {
                return false
            }
            entry.base[index].title = title
            entry.base[index].meeting?.title = title
            self.publishPlanningWindow(entry, key: key)
            return self.planningWindow(from: start, to: end).first { $0.id == id }?.title == title
        })
    }

    func stationaryCacheTimings() async throws -> [[String: Double]] {
        precondition(previewPinned && ScaleStress.days != nil)
        var samples: [[String: Double]] = []
        let source = planningWindowCacheFile().entries.flatMap(\.base).sorted(by: Occurrence.planningOrder)
        let initialBytes = try JSONEncoder().encode(source)
        let reread = try JSONDecoder().decode([Occurrence].self, from: initialBytes)
        for _ in 0..<7 {
            let start = ProcessInfo.processInfo.systemUptime
            let expected = planningWindowCacheFile()
            let baseline = try JSONEncoder().encode(expected)
            let encoded = ProcessInfo.processInfo.systemUptime
            savePlanningWindowCache()
            let queued = ProcessInfo.processInfo.systemUptime
            await planningWindowCacheWriteTask?.value
            let saved = ProcessInfo.processInfo.systemUptime
            let data = try Data(contentsOf: Self.planningWindowCacheURL)
            let restored = try JSONDecoder().decode(PlanningWindowCacheFile.self, from: data)
            let same = restored.version == expected.version && restored.entries.count == expected.entries.count
                && zip(restored.entries, expected.entries).allSatisfy { lhs, rhs in
                    lhs.hasSameContent(as: rhs) && lhs.googleUpdatedAt == rhs.googleUpdatedAt
                        && lhs.localUpdatedAt == rhs.localUpdatedAt
                }
            guard same else { throw CocoaError(.fileReadCorruptFile) }
            let rawStart = ProcessInfo.processInfo.systemUptime
            let duplicateBytes = try JSONEncoder().encode(reread)
            let byteMatch = duplicateBytes == initialBytes
            let rawEncoded = ProcessInfo.processInfo.systemUptime
            guard reread == source else { throw CocoaError(.fileReadCorruptFile) }
            let compared = ProcessInfo.processInfo.systemUptime
            samples.append(["synchronousEncodingMS": (encoded - start) * 1000,
                            "queuedMS": (queued - encoded) * 1000, "durableMS": (saved - encoded) * 1000,
                            "bytes": Double(baseline.count), "timelineRows": Double(source.count),
                            "priorTimelineEncodingMS": (rawEncoded - rawStart) * 1000,
                            "timelineEqualityMS": (compared - rawEncoded) * 1000, "priorBytesMatched": byteMatch ? 1 : 0])
        }
        return samples
    }

    func stationaryDayIndexTimings() -> [[String: Double]] {
        precondition(previewPinned && ScaleStress.days != nil)
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date())
        let source = occurrences
        let originalIndex = rangeIndex
        defer { rangeIndex = originalIndex }
        var samples: [[String: Double]] = []
        for trial in 0..<5 {
            var sample: [String: Double] = ["sourceRows": Double(source.count)]
            var expected: [Occurrence] = []
            var actual: [Occurrence] = []
            func prior() {
                let start = ProcessInfo.processInfo.systemUptime
                let byDay = Dictionary(grouping: source) { calendar.startOfDay(for: $0.start) }
                let built = ProcessInfo.processInfo.systemUptime
                expected = byDay[day] ?? []
                sample["bucketBuildMS"] = (built - start) * 1000
                sample["bucketLookupMS"] = (ProcessInfo.processInfo.systemUptime - built) * 1000
            }
            func indexed() {
                rangeIndex = nil
                let start = ProcessInfo.processInfo.systemUptime
                actual = occurrences(on: day, calendar: calendar)
                let first = ProcessInfo.processInfo.systemUptime
                let warm = occurrences(on: day, calendar: calendar)
                sample["firstIndexedReadMS"] = (first - start) * 1000
                sample["warmIndexedReadMS"] = (ProcessInfo.processInfo.systemUptime - first) * 1000
                precondition(actual == warm)
            }
            if trial.isMultiple(of: 2) {
                prior()
                indexed()
            } else {
                indexed()
                prior()
            }
            precondition(expected == actual)
            sample["dayRows"] = Double(actual.count)
            samples.append(sample)
        }
        return samples
    }
    #endif

    #if targetEnvironment(simulator)
    func verifyStressPlanAttentionReplacement(_ original: [Occurrence], edited: [Occurrence], at time: Date) {
        precondition(previewPinned && ScaleStress.days != nil)
        let fixture = occurrences
        defer {
            occurrences = fixture
            ActionBadges.shared.recount()
        }
        occurrences = original
        ActionBadges.shared.recount(now: time)
        precondition(ActionBadges.shared.counts.plan == 2)
        precondition(PlanAttentionSnapshot.make(now: time).routines.map(\.id) == [original[0].id])
        occurrences = edited
        ActionBadges.shared.recount(now: time)
        precondition(ActionBadges.shared.counts.plan == 0)
        precondition(PlanAttentionSnapshot.make(now: time).routines.isEmpty)
    }

    func verifyStressPlanSearchReplacement(
        _ initial: [Occurrence],
        added: [Occurrence],
        edited: [Occurrence],
        removed: [Occurrence],
        at time: Date
    ) {
        precondition(previewPinned && ScaleStress.days != nil)
        let fixture = occurrences
        defer { occurrences = fixture }
        occurrences = initial
        precondition(ShellSearch.matchingPlanOccurrences("zircon", limit: 5, now: time).isEmpty)
        precondition(cachedPlanSearchIndex != nil)
        occurrences = added
        precondition(cachedPlanSearchIndex == nil)
        precondition(ShellSearch.matchingPlanOccurrences("zircon", limit: 5, now: time).map(\.id) == [added.last!.id])
        occurrences = edited
        precondition(cachedPlanSearchIndex == nil)
        precondition(ShellSearch.matchingPlanOccurrences("zircon", limit: 5, now: time).isEmpty)
        precondition(ShellSearch.matchingPlanOccurrences("opal", limit: 5, now: time).map(\.id) == [edited.last!.id])
        occurrences = removed
        precondition(cachedPlanSearchIndex == nil)
        precondition(ShellSearch.matchingPlanOccurrences("opal", limit: 5, now: time).isEmpty)
    }
    #endif

    func publishProbeCalendarChange(_ step: Int) {
        var changed = occurrences
        guard let index = changed.lastIndex(where: { $0.meeting != nil }) else { return }
        changed[index].end = changed[index].resolvedEnd.addingTimeInterval(step.isMultiple(of: 2) ? 60 : -60)
        occurrences = changed
        planningWindowRevision &+= 1
    }

    private(set) var previewPinned = false
    #endif
}
