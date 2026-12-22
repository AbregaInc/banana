import Foundation
import CoreMotion
import Combine
import WatchConnectivity
import WidgetKit
import os

private let syncLog = Logger(subsystem: "com.boris.banana", category: "sync")

@MainActor
final class WatchFitnessAccess: ObservableObject {
    static let shared = WatchFitnessAccess()
    @Published private(set) var available = allowed
    private var expiration: Task<Void, Never>?

    private nonisolated static var remaining: TimeInterval? {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return nil }
        let expiry = WCSession.default.receivedApplicationContext["fitnessExpiresAt"] as? Double
        return WorkoutStartGate.remainingAccess(expiresAt: expiry, now: Date())
    }

    nonisolated static var allowed: Bool {
        #if BANANA_BETA
        remaining != nil
        #else
        true
        #endif
    }

    func refresh() {
        #if BANANA_BETA
        expiration?.cancel()
        let remaining = Self.remaining
        let enabled = remaining != nil
        if available != enabled { available = enabled }
        guard let remaining else { return }
        expiration = Task {
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            refresh()
        }
        #endif
    }
}

final class WatchSyncManager: NSObject, WCSessionDelegate {
    static let shared = WatchSyncManager()

    private let diagnosticLock = NSLock()
    private var pendingDiagnosticSnapshots: [(url: URL, id: String, reason: String)] = []

    @MainActor private var lastCalendarItems: [WatchCalendarItem]?

    static let voiceNotes = VoiceNoteHandoff(
        folder: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appending(path: "VoiceNoteOutbox", directoryHint: .isDirectory))

    func sendVoiceNote(id: String, audio: URL, meta: [String: Any]) {
        do {
            try Self.voiceNotes.save(meta, for: id)
        } catch {
            syncLog.error("watch: voice note \(id) kept without its details: \(error.localizedDescription)")
        }
        guard WCSession.isSupported() else { return }
        WCSession.default.transferFile(audio, metadata: meta)
    }

    private func resendVoiceNotes() {
        guard WCSession.default.activationState == .activated else { return }
        let inFlight = Set(WCSession.default.outstandingFileTransfers.compactMap {
            $0.file.metadata?[VoiceNoteHandoff.idKey] as? String
        })
        for item in Self.voiceNotes.items() where !inFlight.contains(item.id) {
            guard VoiceNoteHandoff.id(in: item.meta) != nil,
                  FileManager.default.fileExists(atPath: item.audio.path(percentEncoded: false)) else { continue }
            var meta = item.meta
            meta["type"] = VoiceNoteHandoff.type
            syncLog.notice("watch: re-sending voice note \(item.id) the phone has not stored yet")
            DiagnosticJournal.shared.record(
                operation: "voiceNote.transfer",
                parent: (meta["traceparent"] as? String).flatMap(DiagnosticTraceContext.init(traceparent:)),
                name: "resent_awaiting_phone",
                attributes: ["note_id": item.id.lowercased()])
            WCSession.default.transferFile(item.audio, metadata: meta)
        }
    }

    func activate() {
        guard WCSession.isSupported() else { syncLog.error("watch: WCSession unsupported"); return }
        recoverDiagnosticOutbox()
        WCSession.default.delegate = self
        WCSession.default.activate()
        syncLog.notice("watch: WCSession activate() called")
    }

    func sendWorkoutPlanCompletion(_ completion: WorkoutCompletion) {
        guard WatchFitnessAccess.allowed else { return }
        guard let data = try? JSONEncoder().encode(completion), WCSession.isSupported() else { return }
        WCSession.default.transferUserInfo(["type": "guidedWorkoutCompletion", "completion": data])
    }

    private var toResend: [WorkoutSummary] = []
    private func compressedURL(for id: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "Sessions", directoryHint: .isDirectory)
            .appending(path: "session-\(id).lz")
    }

    func resendPending(_ summaries: [WorkoutSummary]) {
        toResend = summaries
        flushResend()
    }
    private func flushResend() {
        guard WatchFitnessAccess.allowed else { return }
        guard WCSession.default.activationState == .activated else { return }
        let inFlight = Set(WCSession.default.outstandingFileTransfers.compactMap {
            $0.file.metadata?["id"] as? String
        })
        for summary in toResend {
            let idString = summary.id.uuidString
            guard !inFlight.contains(idString) else { continue }
            let url = compressedURL(for: idString)
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                syncLog.notice("watch: re-sending un-acked workout \(idString)")
                sendWorkout(fileURL: url, summary: summary)
            }
        }
    }

    func queueDiagnosticSnapshot(reason: String) {
        guard let temporaryURL = DiagnosticJournal.shared.exportSnapshot() else { return }
        let id = UUID().uuidString.lowercased()
        let outbox = DiagnosticJournal.shared.directory
            .appending(path: "Outbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: outbox,
            withIntermediateDirectories: true)
        let url = outbox.appending(path: id).appendingPathExtension("txt")
        do {
            try FileManager.default.moveItem(at: temporaryURL, to: url)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            return
        }
        diagnosticLock.lock()
        pendingDiagnosticSnapshots.append(
            (url: url, id: id, reason: reason))
        diagnosticLock.unlock()
        flushDiagnosticSnapshots()
    }

    private func recoverDiagnosticOutbox() {
        let outbox = DiagnosticJournal.shared.directory
            .appending(path: "Outbox", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: outbox,
            includingPropertiesForKeys: nil)) ?? []
        diagnosticLock.lock()
        let known = Set(pendingDiagnosticSnapshots.map(\.id))
        for url in files where !known.contains(url.deletingPathExtension().lastPathComponent) {
            pendingDiagnosticSnapshots.append((
                url: url,
                id: url.deletingPathExtension().lastPathComponent,
                reason: "recovered_diagnostic_outbox"))
        }
        diagnosticLock.unlock()
    }

    private func flushDiagnosticSnapshots() {
        guard WCSession.default.activationState == .activated else { return }
        let inFlight = Set(WCSession.default.outstandingFileTransfers.compactMap {
            $0.file.metadata?["snapshotID"] as? String
        })
        diagnosticLock.lock()
        let ready = pendingDiagnosticSnapshots.filter { !inFlight.contains($0.id) }
        pendingDiagnosticSnapshots.removeAll { snapshot in
            ready.contains { $0.id == snapshot.id }
        }
        diagnosticLock.unlock()
        for snapshot in ready {
            WCSession.default.transferFile(snapshot.url, metadata: [
                "type": "diagnostics",
                "source": "watchOS",
                "snapshotID": snapshot.id,
                "reason": snapshot.reason,
            ])
        }
    }

    func announceWorkoutStarted(id: UUID, start: Date) {
        guard WatchFitnessAccess.allowed else { return }
        guard WCSession.isSupported() else { return }
        let payload: [String: Any] = ["type": "workoutStarted", "cmd": "workoutStarted",
                                      "id": id.uuidString, "start": start.timeIntervalSince1970]
        WCSession.default.transferUserInfo(payload)
        if WCSession.default.activationState == .activated && WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
    }

    func announceWorkoutEnded(_ summary: WorkoutSummary) {
        guard WatchFitnessAccess.allowed else { return }
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { return }
        WCSession.default.sendMessage([
            "cmd": "workoutEnded",
            "id": summary.id.uuidString,
            "start": summary.start.timeIntervalSince1970,
            "end": summary.end.timeIntervalSince1970,
        ], replyHandler: nil, errorHandler: nil)
    }

    func sendWorkout(fileURL: URL, summary: WorkoutSummary) {
        guard WatchFitnessAccess.allowed else { return }
        guard WCSession.isSupported() else { return }
        var meta: [String: Any] = [
            "type": "fitness",
            "id": summary.id.uuidString,
            "start": summary.start.timeIntervalSince1970,
            "end": summary.end.timeIntervalSince1970,
            "activity": summary.activity,
            "count": summary.sampleCount,
            "format": "bin-lzfse",
        ]
        if let hr = summary.avgHeartRate { meta["avgHR"] = hr }
        if let e = summary.totalEnergy { meta["energy"] = e }
        if let d = summary.totalDistance { meta["distance"] = d }
        if let lapLength = summary.poolLengthMeters { meta["poolLength"] = lapLength }
        if !summary.lapDurations.isEmpty { meta["lapDurations"] = summary.lapDurations }
        if !summary.pauses.isEmpty { meta["pauses"] = WorkoutPauses.flat(summary.pauses) }
        if let traceparent = summary.traceparent { meta["traceparent"] = traceparent }
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path(percentEncoded: false))[.size] as? Int) ?? 0
        syncLog.notice("watch: transferring workout \(summary.id.uuidString) samples=\(summary.sampleCount) bytes=\(size) activated=\(WCSession.default.activationState == .activated)")
        WCSession.default.transferFile(fileURL, metadata: meta)
    }

    static func sendSkipCorrection(episodeID: String, spanID: String) {
        guard WCSession.default.activationState == .activated else { return }
        WCSession.default.transferUserInfo([
            "type": "skipCorrection", "episodeID": episodeID, "spanID": spanID,
        ])
    }

    static func sendListenProgress(episodeID: String, position: Double, duration: Double, completed: Bool) {
        guard WCSession.default.activationState == .activated else { return }
        WCSession.default.transferUserInfo([
            "type": "listenProgress",
            "episodeID": episodeID,
            "position": position,
            "duration": duration,
            "completed": completed,
            "at": Date().timeIntervalSince1970,
        ])
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        syncLog.notice("watch: activation completed state=\(activationState.rawValue) error=\(error?.localizedDescription ?? "none")")
        Task { @MainActor in
            WatchFitnessAccess.shared.refresh()
            self.flushResend()
        }
        flushDiagnosticSnapshots()
        resendVoiceNotes()
        let ctx = session.receivedApplicationContext
        if !ctx.isEmpty { apply(context: ctx) }
        reportInventory()
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(context: applicationContext)
    }

    static func sendShowSpeed(_ speed: Double, podcast: String) {
        guard WCSession.isSupported() else { return }
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(["cmd": "showSpeed", "podcast": podcast, "speed": speed],
                                          replyHandler: nil) { _ in
                WCSession.default.transferUserInfo(["type": "showSpeed", "podcast": podcast, "speed": speed])
            }
        } else {
            WCSession.default.transferUserInfo(["type": "showSpeed", "podcast": podcast, "speed": speed])
        }
    }

    private func apply(context: [String: Any]) {
        Task { @MainActor in
            #if BANANA_BETA
            let access = WatchFitnessAccess.shared
            let previouslyAllowed = access.available
            access.refresh()
            if !previouslyAllowed && access.available {
                self.resendPending(WorkoutRecorder.shared.savedSessions)
                NightMotionHarvester.shared.harvestIfDue()
            }
            #endif
            if let data = context["guidedWorkoutPlan"] as? Data {
                WatchWorkoutPlanStore.shared.apply(data)
            }
            if context["workoutPodcast"] != nil {
                let title = context["workoutPodcast"] as? String
                let normalized = (title?.isEmpty == false) ? title : nil
                if WatchEpisodeStore.shared.workoutPodcast != normalized {
                    WatchEpisodeStore.shared.workoutPodcast = normalized
                }
            }
            if let pool = context["workoutPodcasts"] as? [String], WatchEpisodeStore.shared.workoutPodcasts != pool {
                WatchEpisodeStore.shared.workoutPodcasts = pool
            }
            if let speeds = context["podcastSpeeds"] as? [String: Double] {
                WatchEpisodeStore.shared.adoptSpeeds(speeds)
                WatchAudioPlayer.shared.speedsChanged()
            }
            if let unit = context["distanceUnit"] as? String {
                let useMiles = (unit == "miles")
                if WatchEpisodeStore.shared.useMiles != useMiles {
                    WatchEpisodeStore.shared.useMiles = useMiles
                }
            }
            if let pool = context["poolLengthMeters"] as? Double, pool > 0, WatchEpisodeStore.shared.poolLengthMeters != pool {
                WatchEpisodeStore.shared.poolLengthMeters = pool
            }
            if let manifest = context["watchEpisodes"] as? [String] {
                let keep = Set(manifest)
                WatchEpisodeStore.shared.pruneNotIn(keep)
                WatchSkipPlanStore.shared.prune(keeping: keep)
            }
            if let payload = context["calendarItems"] as? [[String: Any]] {
                let items = payload.compactMap { value -> WatchCalendarItem? in
                    guard let id = value["id"] as? String,
                          let title = value["title"] as? String,
                          let start = value["start"] as? TimeInterval,
                          let end = value["end"] as? TimeInterval,
                          end > start else { return nil }
                    let location = value["location"] as? String
                    return WatchCalendarItem(
                        id: id,
                        title: title,
                        start: Date(timeIntervalSince1970: start),
                        end: Date(timeIntervalSince1970: end),
                        location: location?.isEmpty == false ? location : nil)
                }.sorted { $0.start < $1.start }
                if lastCalendarItems == nil {
                    lastCalendarItems = WatchCalendarSnapshotStore.load()
                }
                if items != lastCalendarItems {
                    if WatchCalendarSnapshotStore.save(items) {
                        lastCalendarItems = items
                        WidgetCenter.shared.reloadTimelines(ofKind: WatchCalendarSnapshotStore.widgetKind)
                    } else {
                        syncLog.error("watch: could not persist calendar complication snapshot")
                    }
                }
            }
            if let at = context["currentEpisodeAt"] as? TimeInterval {
                let claimed = context["currentEpisodeID"] as? String
                let player = WatchAudioPlayer.shared
                let busyElsewhere = player.isPlaying && player.currentID != nil
                    && player.currentID != claimed
                if busyElsewhere {
                    syncLog.notice("watch: keeping its own current episode; phone's claim arrived mid-playback")
                } else {
                    WatchEpisodeStore.shared.applyRemoteCurrent(
                        claimed, at: Date(timeIntervalSince1970: at))
                }
            }
            WatchPhoneRemote.shared.update(from: context)
        }
    }

    func confirmEpisodeOnWatch(_ episodeID: String) {
        guard WCSession.isSupported() else { return }
        WCSession.default.transferUserInfo(["type": "episodeOnWatch", "episodeID": episodeID])
    }

    func reportInventory() {
        guard WCSession.isSupported() else { return }
        Task { @MainActor in
            guard WCSession.default.activationState == .activated else { return }
            let ids = WatchEpisodeStore.shared.episodes.map(\.id)
            let info = Bundle.main.infoDictionary
            WCSession.default.transferUserInfo([
                "type": "watchInventory",
                "episodeIDs": ids,
                "watchShortVersion": info?["CFBundleShortVersionString"] as? String ?? "?",
                "watchBuild": info?["CFBundleVersion"] as? String ?? "?",
            ])
        }
    }

    func requestFileFallback(_ episodeID: String) {
        guard WCSession.isSupported() else { return }
        WCSession.default.transferUserInfo(["type": "fileFallback", "episodeID": episodeID])
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard message["cmd"] as? String == "stopPlayback" else { return }
        stopLocalPlayback()
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        guard message["cmd"] as? String == "stopPlayback" else { replyHandler([:]); return }
        Task { @MainActor in
            let player = WatchAudioPlayer.shared
            if player.isPlaying, let id = player.currentID {
                replyHandler(["episodeID": id, "position": player.currentPosition])
                syncLog.notice("watch: phone took over playback — stopping local audio")
                player.stop()
            } else {
                replyHandler([:])
            }
        }
    }

    private func stopLocalPlayback(sentAt: Date? = nil) {
        if let sentAt, Date().timeIntervalSince(sentAt) > 120 {
            syncLog.notice("watch: ignoring stale stopPlayback")
            return
        }
        Task { @MainActor in
            guard WatchAudioPlayer.shared.isPlaying else { return }
            syncLog.notice("watch: phone took over playback — stopping local audio")
            WatchAudioPlayer.shared.stop()
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        switch userInfo["type"] as? String {
        case "stopPlayback":
            let at = (userInfo["at"] as? TimeInterval).map { Date(timeIntervalSince1970: $0) }
            stopLocalPlayback(sentAt: at)
        case "downloadEpisode":
            if let id = userInfo["episodeID"] as? String,
               let urlString = userInfo["url"] as? String, let url = URL(string: urlString) {
                let title = userInfo["title"] as? String ?? "Episode"
                let podcast = userInfo["podcast"] as? String ?? ""
                let plan = userInfo["skipPlan"] as? Data
                Task { @MainActor in
                    if let plan { WatchSkipPlanStore.shared.adopt(plan, for: id) }
                    WatchDownloadManager.shared.download(episodeID: id, title: title, podcast: podcast, url: url)
                }
            }
        case "skipPlan":
            if let id = userInfo["episodeID"] as? String, let plan = userInfo["skipPlan"] as? Data {
                Task { @MainActor in WatchSkipPlanStore.shared.adopt(plan, for: id) }
            }
        case "deleteEpisode":
            if let episodeID = userInfo["episodeID"] as? String {
                Task { @MainActor in WatchEpisodeStore.shared.delete(episodeID: episodeID) }
            }
        case "workoutAck":
            if let id = userInfo["id"] as? String {
                try? FileManager.default.removeItem(at: compressedURL(for: id))
                syncLog.notice("watch: workout \(id) acked by phone — deleted local file")
                let parent = (userInfo["traceparent"] as? String)
                    .flatMap(DiagnosticTraceContext.init(traceparent:))
                DiagnosticJournal.shared.record(
                    operation: "workout.transfer",
                    parent: parent,
                    name: "phone_acknowledged",
                    attributes: ["session_id": id.lowercased()])
            }
        case VoiceNoteHandoff.acknowledgement:
            if let id = userInfo[VoiceNoteHandoff.idKey] as? String {
                Self.voiceNotes.remove(id)
                syncLog.notice("watch: voice note \(id) stored by phone — deleted local file")
                DiagnosticJournal.shared.record(
                    operation: "voiceNote.transfer",
                    parent: (userInfo["traceparent"] as? String).flatMap(DiagnosticTraceContext.init(traceparent:)),
                    name: "phone_acknowledged",
                    attributes: ["note_id": id.lowercased()])
            }
        case "listenProgress":
            if let id = userInfo["episodeID"] as? String {
                let position = userInfo["position"] as? Double ?? 0
                let duration = userInfo["duration"] as? Double ?? 0
                let completed = userInfo["completed"] as? Bool ?? false
                let at = Date(timeIntervalSince1970: userInfo["at"] as? TimeInterval ?? 0)
                Task { @MainActor in
                    WatchEpisodeStore.shared.applyRemoteProgress(episodeID: id, position: position, duration: duration, completed: completed, at: at)
                }
            }
        default:
            break
        }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        if (fileTransfer.file.metadata?["type"] as? String) == "fitness" {
            syncLog.notice("watch: workout transfer finished error=\(error?.localizedDescription ?? "none") (awaiting phone ack)")
            let parent = (fileTransfer.file.metadata?["traceparent"] as? String)
                .flatMap(DiagnosticTraceContext.init(traceparent:))
            DiagnosticJournal.shared.record(
                operation: "workout.transfer",
                parent: parent,
                name: error == nil ? "transport_finished_awaiting_ingest" : "transport_failed",
                attributes: error.map { ["error": $0.localizedDescription] } ?? [:])
        } else if (fileTransfer.file.metadata?["type"] as? String) == "voiceNote" {
            let parent = (fileTransfer.file.metadata?["traceparent"] as? String)
                .flatMap(DiagnosticTraceContext.init(traceparent:))
            let acknowledged = VoiceNoteHandoff.id(in: fileTransfer.file.metadata ?? [:]) != nil
            DiagnosticJournal.shared.record(
                operation: "voiceNote.transfer",
                parent: parent,
                name: error != nil ? "transport_failed_kept_for_resend"
                    : acknowledged ? "transport_finished_awaiting_phone" : "transport_finished",
                attributes: error.map { ["error": $0.localizedDescription] } ?? [:])
            if error == nil, !acknowledged {
                try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
            }
        } else if (fileTransfer.file.metadata?["type"] as? String) == "diagnostics" {
            if error == nil {
                try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
            } else {
                diagnosticLock.lock()
                pendingDiagnosticSnapshots.append((
                    url: fileTransfer.file.fileURL,
                    id: fileTransfer.file.metadata?["snapshotID"] as? String
                        ?? UUID().uuidString.lowercased(),
                    reason: fileTransfer.file.metadata?["reason"] as? String
                        ?? "diagnostic_transfer_failed"))
                diagnosticLock.unlock()
            }
        }
    }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        syncLog.notice("watch: didReceive file type=\(file.metadata?["type"] as? String ?? "nil")")
        guard (file.metadata?["type"] as? String) == "episode",
              let episodeID = file.metadata?["episodeID"] as? String else { return }
        syncLog.notice("watch: received episode \(episodeID)")
        let title = file.metadata?["title"] as? String ?? "Episode"
        let podcast = file.metadata?["podcast"] as? String ?? ""
        let skipPlan = file.metadata?["skipPlan"] as? Data
        let ext = file.fileURL.pathExtension.isEmpty ? "mp3" : file.fileURL.pathExtension

        let staged = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        do { try FileManager.default.moveItem(at: file.fileURL, to: staged) } catch { return }

        Task { @MainActor in
            if let skipPlan { WatchSkipPlanStore.shared.adopt(skipPlan, for: episodeID) }
            WatchEpisodeStore.shared.add(episodeID: episodeID, title: title, podcast: podcast,
                                         from: staged, ext: ext)
        }
    }
}

@MainActor final class NightMotionHarvester {
    static let shared = NightMotionHarvester()

    private let pedometer = CMPedometer()
    private let activity = CMMotionActivityManager()
    private var running = false
    private static let lastRunKey = "nightMotionLastRun"
    private static let sentThroughKey = "nightMotionSentThrough"
    private static let log = Logger(subsystem: "com.boris.banana", category: "nightmotion")

    func harvestIfDue(now: Date = Date()) {
        guard WatchFitnessAccess.allowed else { return }
        guard !running, CMPedometer.isStepCountingAvailable(),
              CMPedometer.authorizationStatus() != .denied, CMPedometer.authorizationStatus() != .restricted else { return }
        if let last = UserDefaults.standard.object(forKey: Self.lastRunKey) as? Date,
           now.timeIntervalSince(last) < 2 * 60 { return }
        running = true
        Task {
            await harvest(now: now)
            running = false
        }
    }

    static func windows(now: Date, calendar: Calendar = .current) -> [(start: Date, end: Date)] {
        let today = calendar.startOfDay(for: now)
        return (0..<7).reversed().compactMap { daysAgo -> (Date, Date)? in
            guard let morning = calendar.date(byAdding: .day, value: -daysAgo, to: today),
                  let start = calendar.date(byAdding: .hour, value: -4, to: morning),
                  let end = calendar.date(byAdding: .hour, value: 11, to: morning),
                  start < now else { return nil }
            return (start, min(end, now))
        }
    }

    private func harvest(now: Date) async {
        let sentThrough = UserDefaults.standard.object(forKey: Self.sentThroughKey) as? Date ?? .distantPast
        var report = NightMotionReport(windows: [], probe: nil, generated: now)
        var completeThrough = sentThrough
        for (start, end) in Self.windows(now: now) where end > sentThrough {
            guard let window = await read(start, end) else { continue }
            report.windows.append(window)
            if end < now { completeThrough = max(completeThrough, end) }
        }
        report.probe = await read(now.addingTimeInterval(-2 * 3_600), now)
        guard WatchFitnessAccess.allowed else { return }
        UserDefaults.standard.set(now, forKey: Self.lastRunKey)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              let data = try? JSONEncoder().encode(report) else { return }
        WCSession.default.transferUserInfo(["type": "nightMotion", "report": data])
        UserDefaults.standard.set(completeThrough, forKey: Self.sentThroughKey)
        Self.log.notice("sent \(report.windows.count) night window(s), probe \(report.probe?.minutes.count ?? 0) min with steps")
    }

    private func read(_ start: Date, _ end: Date) async -> NightMotionReport.Window? {
        var minutes: [NightMotionReport.Minute] = []
        var blockStart = start
        var answered = false
        while blockStart < end {
            let blockEnd = min(blockStart.addingTimeInterval(30 * 60), end)
            if let steps = await steps(blockStart, blockEnd) {
                answered = true
                if steps > 0 {
                    var minute = blockStart
                    while minute < blockEnd {
                        let next = min(minute.addingTimeInterval(60), blockEnd)
                        if let s = await self.steps(minute, next), s > 0 {
                            minutes.append(.init(start: minute, steps: s))
                        }
                        minute = next
                    }
                }
            }
            blockStart = blockEnd
        }
        guard answered else { return nil }
        return .init(start: start, end: end, minutes: minutes, walking: await walking(start, end))
    }

    private func steps(_ from: Date, _ to: Date) async -> Int? {
        await withCheckedContinuation { continuation in
            pedometer.queryPedometerData(from: from, to: to) { data, _ in
                continuation.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    private func walking(_ from: Date, _ to: Date) async -> [NightMotionReport.Span] {
        guard CMMotionActivityManager.isActivityAvailable() else { return [] }
        let activities: [CMMotionActivity] = await withCheckedContinuation { continuation in
            activity.queryActivityStarting(from: from, to: to, to: .main) { activities, _ in
                continuation.resume(returning: activities ?? [])
            }
        }
        return activities.indices.compactMap { i in
            let a = activities[i]
            guard a.walking || a.running else { return nil }
            let end = i + 1 < activities.count ? activities[i + 1].startDate : to
            return end > a.startDate ? .init(start: a.startDate, end: min(end, to)) : nil
        }
    }
}
