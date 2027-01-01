#if BANANA_AI
import Combine
import Foundation
#if os(macOS)
import AppKit
#endif

@MainActor
final class MorningBriefingStore: ObservableObject, MorningBriefingSyncSource {
    static let shared = MorningBriefingStore()

    @Published private(set) var briefingsByDay: [String: MorningBriefingSnapshot] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastError: String?
    @Published private(set) var lastTrace: MorningBriefingTrace?

    private let directory: URL
    private var activeRefresh: Task<MorningBriefingSnapshot?, Never>?
    #if os(macOS)
    private var schedulerStarted = false
    private var schedulerTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    #endif

    init(directory: URL = AppSupport.directory.appending(path: "MorningBriefing", directoryHint: .isDirectory)) {
        self.directory = directory
        self.briefingsByDay = Self.loadFromDisk(directory: directory)
        self.lastTrace = Self.loadTraceFromDisk(directory: directory)
    }

    private var fileURL: URL {
        directory.appending(path: "briefings.json")
    }

    private var traceFileURL: URL {
        directory.appending(path: "last-run.json")
    }

    func debugTraceJSON() -> String? {
        guard let trace = lastTrace else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(trace) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    func briefing(for date: Date = Date(), calendar: Calendar = .app) -> MorningBriefingSnapshot? {
        let key = MorningBriefingTiming.dayKey(for: date, calendar: calendar)
        return briefingsByDay[key]
    }

    func refreshIfNeeded(force: Bool = false, now: Date = Date()) async {
        let key = MorningBriefingTiming.dayKey(for: now, calendar: .app)
        if !force, let existing = briefingsByDay[key], existing.isFresh(for: key, now: now) {
            return
        }
        if let activeRefresh {
            _ = await activeRefresh.value
            return
        }
        isRefreshing = true
        lastError = nil
        let task = Task<MorningBriefingSnapshot?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            let generated = await self.generateBriefing(for: now)
            if let generated {
                self.store(generated, notifySync: true)
            }
            return generated
        }
        activeRefresh = task
        _ = await task.value
        activeRefresh = nil
        isRefreshing = false
    }

    #if os(macOS)
    func startScheduler() {
        guard !schedulerStarted else { return }
        schedulerStarted = true
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
        reschedule()
    }

    private func reschedule() {
        schedulerTask?.cancel()
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                let now = Date()
                let calendar = Calendar.app
                let todayKey = MorningBriefingTiming.dayKey(for: now, calendar: calendar)
                let lastKey = self.briefingsByDay[todayKey]?.dayKey
                let wakeTime = self.estimatedWakeTime(on: now, calendar: calendar)
                let nextRun = MorningBriefingTiming.nextPreWakeRun(
                    now: now,
                    wakeTime: wakeTime,
                    lastGeneratedDayKey: lastKey,
                    calendar: calendar
                )
                let wait = nextRun.timeIntervalSince(now)
                if wait > 1 {
                    do { try await Task.sleep(for: .seconds(wait)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                #if !BANANA_PUBLIC
                if ModuleStore.shared.includes(.email), MailPushWake.mailWasOpened {
                    _ = await MailPushWake.catchUp(budget: .seconds(10))
                }
                #endif
                await self.refreshIfNeeded(force: false, now: Date())
                do { try await Task.sleep(for: .seconds(15 * 60)) }
                catch { return }
            }
        }
    }

    private func estimatedWakeTime(on now: Date, calendar: Calendar) -> Date? {
        let minutes = SmartScheduleStore.shared.settings.defaultWakeMinutes
        guard minutes > 0 && minutes < 24 * 60 else { return nil }
        let startOfToday = calendar.startOfDay(for: now)
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: startOfToday)
    }
    #endif

    private func generateBriefing(for now: Date) async -> MorningBriefingSnapshot? {
        let startedAt = Date()
        var droppedNotes: [String] = []
        let input = await collectInput(now: now, droppedNotes: &droppedNotes)
        guard input.hasAnySignal else {
            recordTrace(
                dayKey: input.dayKey,
                startedAt: startedAt,
                sourceLabel: nil,
                status: .noSignal,
                errorMessage: nil,
                inputSnapshotJSON: nil,
                rawResponseEnvelope: nil,
                parsedSnapshot: nil,
                droppedNotes: droppedNotes
            )
            return nil
        }
        var snapshotJSON: String?
        var sourceLabel: String?
        var envelope: String?
        do {
            let built = try MorningBriefingCodec.buildRequestWithSnapshot(input: input)
            snapshotJSON = built.snapshotJSON
            let result = try await runInference(requestJSON: built.requestJSON)
            envelope = result.envelope
            sourceLabel = result.sourceLabel
            guard let parsed = MorningBriefingCodec.parseResponse(
                envelopeJSON: result.envelope,
                dayKey: input.dayKey,
                sourceLabel: result.sourceLabel,
                targets: built.targets,
                generatedAt: now,
                hasSleep: input.sleep != nil,
                notes: &droppedNotes
            ) else {
                lastError = "Couldn’t prepare today’s briefing."
                recordTrace(
                    dayKey: input.dayKey,
                    startedAt: startedAt,
                    sourceLabel: sourceLabel,
                    status: .parseFailed,
                    errorMessage: lastError,
                    inputSnapshotJSON: snapshotJSON,
                    rawResponseEnvelope: envelope,
                    parsedSnapshot: nil,
                    droppedNotes: droppedNotes
                )
                return nil
            }
            recordTrace(
                dayKey: input.dayKey,
                startedAt: startedAt,
                sourceLabel: sourceLabel,
                status: .ok,
                errorMessage: nil,
                inputSnapshotJSON: snapshotJSON,
                rawResponseEnvelope: envelope,
                parsedSnapshot: parsed,
                droppedNotes: droppedNotes
            )
            return parsed
        } catch {
            lastError = nil
            recordTrace(
                dayKey: input.dayKey,
                startedAt: startedAt,
                sourceLabel: sourceLabel,
                status: .error,
                errorMessage: error.localizedDescription,
                inputSnapshotJSON: snapshotJSON,
                rawResponseEnvelope: envelope,
                parsedSnapshot: nil,
                droppedNotes: droppedNotes
            )
            return nil
        }
    }

    private func recordTrace(
        dayKey: String,
        startedAt: Date,
        sourceLabel: String?,
        status: MorningBriefingTrace.Status,
        errorMessage: String?,
        inputSnapshotJSON: String?,
        rawResponseEnvelope: String?,
        parsedSnapshot: MorningBriefingSnapshot?,
        droppedNotes: [String]
    ) {
        let finishedAt = Date()
        let durationMS = max(0, Int((finishedAt.timeIntervalSince(startedAt) * 1_000).rounded()))
        let trace = MorningBriefingTrace(
            dayKey: dayKey,
            startedAt: startedAt,
            finishedAt: finishedAt,
            durationMS: durationMS,
            sourceLabel: sourceLabel,
            status: status,
            errorMessage: errorMessage,
            inputSnapshotJSON: inputSnapshotJSON,
            rawResponseEnvelope: rawResponseEnvelope,
            parsedSnapshot: parsedSnapshot,
            droppedNotes: droppedNotes
        )
        lastTrace = trace
        saveTraceToDisk(trace)
        let model = sourceLabel ?? "none"
        let notesSummary = droppedNotes.isEmpty ? "" : " notes=\(droppedNotes.count)"
        let errSummary = errorMessage.map { " err=\($0)" } ?? ""
        PlaybackDiagnostics.shared.log(
            "☀️ briefing",
            "\(dayKey) \(status.rawValue) model=\(model) \(durationMS)ms\(notesSummary)\(errSummary)"
        )
    }

    private func runInference(requestJSON: String) async throws -> (envelope: String, sourceLabel: String) {
        #if os(macOS)
        let inference = MacLocalInference.shared
        if let resolved = inference.resolvedConfiguration(), inference.memoryAllows(resolved) {
            do {
                let output = try await inference.generate(requestJSON)
                return (output, resolved.name)
            } catch {
            }
        }
        let output = try await AppleFoundationModel.generate(requestJSON)
        return (output, "Apple Intelligence")
        #else
        #if !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        let link = DesktopAssistantLink.shared
        if link.isPaired, let peerModel = await link.model() {
            do {
                let output = try await link.generate(requestJSON)
                return (output, peerModel.name)
            } catch {
            }
        }
        #endif
        let output = try await AppleFoundationModel.generate(requestJSON)
        return (output, "Apple Intelligence")
        #endif
    }

    private func collectInput(now: Date, droppedNotes: inout [String]) async -> MorningBriefingInput {
        let calendar = Calendar.app
        let dayKey = MorningBriefingTiming.dayKey(for: now, calendar: calendar)
        let dayStart = calendar.startOfDay(for: now)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)

        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = Locale(identifier: "en_US_POSIX")
        weekdayFormatter.timeZone = calendar.timeZone
        weekdayFormatter.dateFormat = "EEEE"

        let clockFormatter = DateFormatter()
        clockFormatter.locale = Locale(identifier: "en_US_POSIX")
        clockFormatter.timeZone = calendar.timeZone
        clockFormatter.dateFormat = "h:mm a"

        let store = OccurrenceStore.shared
        await store.recomputeIfStale(reason: "morning briefing")

        let dayItems = store.planningWindow(from: dayStart, to: dayEnd)
        let events: [MorningBriefingInput.EventItem] = dayItems
            .filter { ($0.behavior == .event || $0.behavior == .allDay) && $0.meeting?.isAvailabilityOnly != true && !$0.skipped }
            .prefix(12)
            .map { item in
                MorningBriefingInput.EventItem(
                    id: item.meeting?.eventID ?? item.id,
                    title: item.title,
                    startISO: item.start.ISO8601Format(),
                    endISO: (item.end ?? item.resolvedEnd).ISO8601Format(),
                    allDay: item.behavior == .allDay,
                    location: item.meeting?.address
                )
            }

        let openTasks = store.occurrences
            .filter { $0.behavior == .task && !$0.completed }
            .sorted { ($0.overdue ? 0 : 1, $0.start) < ($1.overdue ? 0 : 1, $1.start) }
        let tasks: [MorningBriefingInput.TaskItem] = openTasks
            .filter { $0.overdue || calendar.isDate($0.start, inSameDayAs: dayStart) }
            .prefix(10)
            .map { task in
                MorningBriefingInput.TaskItem(
                    id: task.reminderID ?? task.id,
                    title: task.title,
                    overdue: task.overdue,
                    dueISO: task.start.ISO8601Format()
                )
            }

        let smart = SmartScheduleStore.shared
        let eligibleFlights = smart.flightLegs.filter {
            MorningBriefingTiming.isTodayOrUpcomingSoon($0.flightStart, now: now, calendar: calendar)
        }
        if eligibleFlights.count < smart.flightLegs.count {
            droppedNotes.append("skipped \(smart.flightLegs.count - eligibleFlights.count) non-today flight(s)")
        }
        let flights: [MorningBriefingInput.FlightItem] = eligibleFlights.prefix(3).map { leg in
            MorningBriefingInput.FlightItem(
                destination: leg.destCode,
                departureISO: leg.flightStart.ISO8601Format(),
                leaveByISO: leg.leaveBy?.ISO8601Format()
            )
        }
        let eligibleCommutes = smart.commuteLegs.filter {
            MorningBriefingTiming.isTodayOrUpcomingSoon($0.leaveBy, now: now, calendar: calendar)
        }
        if eligibleCommutes.count < smart.commuteLegs.count {
            droppedNotes.append("skipped \(smart.commuteLegs.count - eligibleCommutes.count) non-today commute(s)")
        }
        let commutes: [MorningBriefingInput.CommuteItem] = eligibleCommutes.prefix(4).map { leg in
            MorningBriefingInput.CommuteItem(
                title: leg.title,
                leaveByISO: leg.leaveBy.ISO8601Format(),
                travelMinutes: leg.travelMinutes
            )
        }

        let weather = WeatherStore.shared
        let (locatedDays, locatedPlace) = weather.located(at: dayStart)
        let weatherInfo: MorningBriefingInput.WeatherInfo? = {
            guard let today = locatedDays.first(where: { calendar.isDate($0.date, inSameDayAs: dayStart) }) ?? locatedDays.first else {
                return nil
            }
            let wetHours = today.hours.filter { $0.precip >= 0.30 }
            let rainWindow: String?
            if let first = wetHours.min(by: { $0.date < $1.date }),
               let last = wetHours.max(by: { $0.date < $1.date }) {
                let clock = DateFormatter()
                clock.locale = Locale(identifier: "en_US_POSIX")
                clock.timeZone = calendar.timeZone
                clock.dateFormat = "h:mm a"
                rainWindow = "\(clock.string(from: first.date))–\(clock.string(from: last.date))"
            } else {
                rainWindow = nil
            }
            return MorningBriefingInput.WeatherInfo(
                place: locatedPlace ?? weather.placeName,
                condition: today.condition,
                highF: Int(today.highF.rounded()),
                lowF: Int(today.lowF.rounded()),
                rainWindow: rainWindow
            )
        }()

        var dueTaken: [String] = []
        #if BANANA_MODULE_FOOD
        if FeatureAccessStore.fitnessAllowed {
            await WellnessStore.shared.whenLoaded()
            let sups = WellnessStore.shared.supplements.filter(\.enabled)
            dueTaken = sups
                .filter { WellnessStore.shared.supplementStatus($0.id, on: dayStart, calendar: calendar) == nil }
                .map(\.name)
        }
        #endif

        var sleepInfo: MorningBriefingInput.SleepInfo? = nil
        #if BANANA_MODULE_WORKOUTS
        if FeatureAccessStore.fitnessAllowed, let health = store.health, let lastNight = health.trends.nights.last {
            if MorningBriefingTiming.isRecentSleep(night: lastNight.night, wake: lastNight.wake, now: now, calendar: calendar) {
                let hours = ((Double(lastNight.asleepMinutes) / 60.0) * 10.0).rounded() / 10.0
                let rhr = health.trends.restingHR.last.map { Int($0.value.rounded()) }
                let hrv = health.trends.hrv.last.map { Int($0.value.rounded()) }
                sleepInfo = MorningBriefingInput.SleepInfo(hours: hours, restingHR: rhr, hrv: hrv)
            } else {
                droppedNotes.append("skipped stale sleep from \(MorningBriefingTiming.dayKey(for: lastNight.night, calendar: calendar))")
            }
        }
        #endif

        var emails: [MorningBriefingInput.EmailItem] = []
        var overnightDraftCount = 0
        #if !BANANA_PUBLIC
        if ModuleStore.shared.includes(.email),
           FeatureAccessStore.shared.mailContext != nil,
           let session = await MailApplication.shared.readySession(),
           let source = session.source.liveMailSource {
            let unread = await source.briefingUnreadThreads(limit: 10)
            let cutoff = now.addingTimeInterval(-7 * 86_400)
            let recentUnread = unread.filter { $0.receivedAt >= cutoff }
            if recentUnread.count < unread.count {
                droppedNotes.append("skipped \(unread.count - recentUnread.count) unread email(s) older than 7 days")
            }
            emails = recentUnread.map { thread in
                MorningBriefingInput.EmailItem(
                    account: thread.account,
                    threadID: thread.thread,
                    sender: thread.sender,
                    subject: thread.subject,
                    snippet: thread.snippet,
                    receivedAtISO: thread.receivedAt.ISO8601Format()
                )
            }
        }
        #if os(macOS)
        if let summary = MailOvernightDraftScheduler.shared.visibleRunSummary {
            overnightDraftCount = summary.drafted
        }
        #endif
        #endif

        var whatsApps: [MorningBriefingInput.WhatsAppItem] = []
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if FeatureAccessStore.shared.whatsAppAvailable {
            let chats = await AssistantCapabilities.loadWhatsAppChatRecords(limit: 25)
            whatsApps = chats
                .filter { $0.unread && !$0.archived }
                .prefix(8)
                .map { chat in
                    MorningBriefingInput.WhatsAppItem(
                        jid: chat.jid,
                        title: chat.title,
                        preview: chat.preview,
                        isGroup: chat.isGroup
                    )
                }
        }
        #endif

        return MorningBriefingInput(
            dayKey: dayKey,
            weekday: weekdayFormatter.string(from: now),
            timeZoneID: calendar.timeZone.identifier,
            currentTimeISO: now.ISO8601Format(),
            currentTimeLocal: clockFormatter.string(from: now),
            events: events,
            tasks: tasks,
            emails: emails,
            whatsApps: whatsApps,
            overnightDraftCount: overnightDraftCount,
            flights: flights,
            commutes: commutes,
            weather: weatherInfo,
            dueTaken: dueTaken,
            sleep: sleepInfo
        )
    }

    private func store(_ briefing: MorningBriefingSnapshot, notifySync: Bool) {
        var next = briefingsByDay
        next[briefing.dayKey] = briefing
        briefingsByDay = Self.pruned(next)
        saveToDisk()
        if notifySync {
            MoveOver.changed(type: MorningBriefingAdapter.type, ids: [briefing.dayKey])
        }
    }

    private static func pruned(_ map: [String: MorningBriefingSnapshot]) -> [String: MorningBriefingSnapshot] {
        guard map.count > 3 else { return map }
        let keptKeys = map.keys.sorted(by: >).prefix(3)
        var out: [String: MorningBriefingSnapshot] = [:]
        for key in keptKeys { out[key] = map[key] }
        return out
    }

    private func saveToDisk() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(briefingsByDay)
            try data.write(to: fileURL, options: .atomic)
        } catch {
        }
    }

    private func saveTraceToDisk(_ trace: MorningBriefingTrace) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(trace)
            try data.write(to: traceFileURL, options: .atomic)
        } catch {
        }
    }

    private static func loadTraceFromDisk(directory: URL) -> MorningBriefingTrace? {
        let url = directory.appending(path: "last-run.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MorningBriefingTrace.self, from: data)
    }

    private static func loadFromDisk(directory: URL) -> [String: MorningBriefingSnapshot] {
        let url = directory.appending(path: "briefings.json")
        guard let data = try? Data(contentsOf: url),
              let loaded = try? JSONDecoder().decode([String: MorningBriefingSnapshot].self, from: data) else {
            return [:]
        }
        return pruned(loaded)
    }

    func syncSnapshotBriefings() -> [String: MorningBriefingSnapshot] {
        briefingsByDay
    }

    func syncBriefingSeedClock(for dayKey: String) -> Date? {
        briefingsByDay[dayKey]?.generatedAt
    }

    func adoptSyncedBriefingsFromCloud(_ incoming: [MorningBriefingSnapshot]) -> [String: SyncApplied] {
        var next = briefingsByDay
        var changed = false
        var outcomes: [String: SyncApplied] = [:]
        for item in incoming {
            if let existing = next[item.dayKey], existing.updatedAt >= item.updatedAt {
                outcomes[item.dayKey] = .taken
                continue
            }
            next[item.dayKey] = item
            changed = true
            outcomes[item.dayKey] = .taken
        }
        if changed {
            briefingsByDay = Self.pruned(next)
            saveToDisk()
        }
        return outcomes
    }

    func removeSyncedBriefingsFromCloud(_ ids: [String]) {
        var next = briefingsByDay
        var changed = false
        for id in ids where next.removeValue(forKey: id) != nil {
            changed = true
        }
        if changed {
            briefingsByDay = next
            saveToDisk()
        }
    }
}
#endif
