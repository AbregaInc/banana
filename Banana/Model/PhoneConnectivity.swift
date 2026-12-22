#if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
#if os(iOS)
import Foundation
import SwiftUI
import WatchConnectivity
import Combine

@MainActor
final class PhoneConnectivity: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = PhoneConnectivity()

    @Published private(set) var episodesInFlight = 0
    @Published private(set) var watchVersion: String?

    static var phoneVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    func refreshTransferCount() {
        guard WCSession.isSupported() else { return }
        episodesInFlight = WCSession.default.outstandingFileTransfers.filter {
            ($0.file.metadata?["type"] as? String) == "episode"
        }.count
    }

    weak var fitnessStore: FitnessStore?
    weak var downloads: DownloadManager?
    weak var skipPlans: SkipPlanService?
    weak var wake: WakeStore?
    weak var library: PodcastLibrary?

    func sendDownloadInstruction(episodeID: String, title: String, podcast: String, url: URL,
                                 skipPlan: Data? = nil) {
        guard WCSession.isSupported() else { return }
        var info: [String: Any] = [
            "type": "downloadEpisode", "episodeID": episodeID, "title": title,
            "podcast": podcast, "url": url.absoluteString,
        ]
        if let skipPlan { info["skipPlan"] = skipPlan }
        WCSession.default.transferUserInfo(info)
        Log.sync.notice("phone: sent download instruction for \(episodeID, privacy: .public)")
    }

    func sendSkipPlan(episodeID: String, payload: Data) {
        guard WCSession.isSupported() else { return }
        WCSession.default.transferUserInfo([
            "type": "skipPlan", "episodeID": episodeID, "skipPlan": payload,
        ])
    }

    func deleteEpisode(_ episodeID: String) {
        guard WCSession.isSupported() else { return }
        WCSession.default.transferUserInfo(["type": "deleteEpisode", "episodeID": episodeID])
    }

    private var fitnessObservation: AnyCancellable?
    private var lastWorkoutTitles: [String]?

    func syncWorkoutSource() {
        let ids = FeatureAccessStore.fitnessAllowed ? RoutineStore.shared.workoutCue?.podcastIDs ?? [] : []
        let titles = ids.compactMap { library?.podcast($0)?.title }
        guard titles != lastWorkoutTitles else { return }
        lastWorkoutTitles = titles
        mergeContext(["workoutPodcasts": titles, "workoutPodcast": titles.first ?? ""])
    }

    weak var settings: AppSettings?

    func syncSettings() {
        mergeContext([
            "distanceUnit": (settings?.distanceUnit ?? .miles).rawValue,
            "poolLengthMeters": (settings?.poolLength ?? .yards25).meters,
        ])
    }

    func syncWorkoutPlan() {
        let plan = Features.guidedPlans && FeatureAccessStore.fitnessAllowed ? WellnessStore.shared.latestWorkoutPlan : nil
        let data = plan.flatMap { try? JSONEncoder().encode($0) } ?? Data()
        mergeContext(["guidedWorkoutPlan": data])
    }

    func syncWatchManifest(_ episodeIDs: [String]) {
        mergeContext(["watchEpisodes": episodeIDs])
    }

    weak var player: PlayerController?
    private var pausedForRemoteNote = false
    private var appContext: [String: Any] = [:]
    private var lastNowPlaying: (title: String, playing: Bool, speed: Double)?
    private var calendarCancellable: AnyCancellable?

    private func mergeContext(_ updates: [String: Any]) {
        var changed = false
        for (key, value) in updates {
            if let old = appContext[key], (old as AnyObject).isEqual(value) { continue }
            appContext[key] = value
            changed = true
        }
        guard changed, WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        try? WCSession.default.updateApplicationContext(appContext)
    }

    func bindCalendarComplication(to store: OccurrenceStore) {
        calendarCancellable = store.$occurrences
            .map { Self.watchCalendarItems(from: $0) }
            .removeDuplicates()
            .sink { [weak self] items in self?.syncCalendarComplication(items) }
    }

    private static func watchCalendarItems(
        from occurrences: [Occurrence],
        now: Date = Date()
    ) -> [WatchCalendarItem] {
        occurrences
            .filter {
                $0.behavior == .event
                    && $0.hasScheduledTime
                    && !$0.skipped
                    && $0.resolvedEnd > now
            }
            .sorted { $0.start < $1.start }
            .prefix(8)
            .map {
                WatchCalendarItem(
                    id: $0.id,
                    title: $0.title,
                    start: $0.start,
                    end: $0.resolvedEnd,
                    location: $0.meeting?.address)
            }
    }

    private func syncCalendarComplication(_ items: [WatchCalendarItem]) {
        let payload: [[String: Any]] = items.map {
            [
                "id": $0.id,
                "title": $0.title,
                "start": $0.start.timeIntervalSince1970,
                "end": $0.end.timeIntervalSince1970,
                "location": $0.location ?? "",
            ]
        }
        mergeContext(["calendarItems": payload])
    }

    func sendNoteStart(parent: DiagnosticTraceContext? = nil) {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        var message: [String: Any] = ["cmd": "noteStart"]
        if let parent { message["traceparent"] = parent.traceparent }
        WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: { _ in })
    }
    func sendNoteStop(parent: DiagnosticTraceContext? = nil) {
        guard WCSession.isSupported(), WCSession.default.isReachable else { return }
        var message: [String: Any] = ["cmd": "noteStop"]
        if let parent { message["traceparent"] = parent.traceparent }
        WCSession.default.sendMessage(message, replyHandler: nil, errorHandler: { _ in })
    }

    func publishNoteRecording() {
        mergeContext(["noteRecording": VoiceNoteStore.shared.isRecording])
    }

    private var lastCurrentPush: (id: String, at: Date)?

    func syncCurrentEpisode() {
        guard let target = library?.resumeTarget() else { return }
        if let last = lastCurrentPush, last.id == target.episodeID, last.at == target.at { return }
        lastCurrentPush = (target.episodeID, target.at)
        mergeContext([
            "currentEpisodeID": target.episodeID,
            "currentEpisodeAt": target.at.timeIntervalSince1970,
        ])
    }

    func sendNowPlaying() {
        guard WCSession.isSupported() else { return }
        syncCurrentEpisode()
        syncPodcastSpeeds()
        let title = player?.currentEpisode?.title
        let playing = player?.isPlaying ?? false
        let speed = player?.speed ?? 1
        if let last = lastNowPlaying, last.title == (title ?? ""), last.playing == playing, last.speed == speed { return }
        lastNowPlaying = (title ?? "", playing, speed)
        var podcast = ""
        if let pid = player?.currentPodcastID { podcast = library?.podcast(pid)?.title ?? "" }
        mergeContext([
            "npActive": title != nil,
            "npTitle": title ?? "",
            "npPodcast": podcast,
            "npPlaying": playing,
            "npSpeed": speed,
        ])
    }

    private var lastPodcastSpeeds: [String: Double]?

    func syncPodcastSpeeds() {
        guard let library else { return }
        let speeds = PlaybackSpeeds.nonDefault(library.podcasts.map { ($0.title, $0.speed) })
        guard speeds != lastPodcastSpeeds else { return }
        lastPodcastSpeeds = speeds
        mergeContext(["podcastSpeeds": speeds])
    }

    private func adoptSpeedFromWatch(_ speed: Double, podcastTitle: String) {
        guard PlaybackSpeeds.options.contains(where: { abs($0 - speed) < 0.001 }),
              let podcast = library?.podcasts.first(where: { $0.title == podcastTitle }) else { return }
        if player?.currentPodcastID == podcast.id {
            player?.setSpeed(speed)
        } else {
            library?.setSpeed(speed, for: podcast.id)
        }
        syncPodcastSpeeds()
    }

    func stopWatchPlayback() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let queued: () -> Void = {
            WCSession.default.transferUserInfo(["type": "stopPlayback", "at": Date().timeIntervalSince1970])
        }
        guard WCSession.default.isReachable else { queued(); return }
        WCSession.default.sendMessage(["cmd": "stopPlayback"], replyHandler: { [weak self] reply in
            guard let episodeID = reply["episodeID"] as? String,
                  let position = reply["position"] as? Double else { return }
            Task { @MainActor in self?.adoptWatchPosition(episodeID: episodeID, position: position) }
        }, errorHandler: { _ in queued() })
    }

    private func adoptWatchPosition(episodeID: String, position: Double) {
        guard let player, player.currentEpisode?.id == episodeID else { return }
        Log.sync.notice("phone: adopting Watch playhead \(Int(position))s for \(episodeID, privacy: .public)")
        player.adoptRemotePosition(position)
    }

    func activate() {
        guard DeviceRole.current.isHub, WCSession.isSupported() else { Log.sync.error("phone: WCSession unsupported"); return }
        #if BANANA_BETA && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        fitnessObservation = FeatureAccessStore.shared.$fitnessDeadline.sink { [weak self] deadline in
            self?.mergeContext(["fitnessExpiresAt": deadline?.timeIntervalSince1970 ?? 0.0])
            self?.syncWorkoutSource()
            self?.syncWorkoutPlan()
        }
        #endif
        WCSession.default.delegate = self
        WCSession.default.activate()
        Log.sync.notice("phone: WCSession activate() called")
        VoiceNoteStore.shared.ingestWatchInbox()
    }

    var isActivated: Bool {
        WCSession.isSupported() && WCSession.default.activationState == .activated
    }

    func sendEpisode(fileURL: URL, episodeID: String, title: String, podcast: String,
                     cleanup: Bool = false, skipPlan: Data? = nil) {
        guard isActivated else {
            Log.sync.error("phone: sendEpisode dropped — session not activated (\(episodeID, privacy: .public))")
            return
        }
        if WCSession.default.outstandingFileTransfers.contains(where: {
            ($0.file.metadata?["episodeID"] as? String) == episodeID
        }) {
            Log.sync.notice("phone: episode \(episodeID, privacy: .public) already in the transfer queue — skipping")
            if cleanup { try? FileManager.default.removeItem(at: fileURL) }
            return
        }
        Log.sync.notice("phone: transferring episode \(episodeID, privacy: .public) reachable=\(WCSession.default.isReachable)")
        var meta: [String: Any] = [
            "type": "episode",
            "episodeID": episodeID,
            "title": title,
            "podcast": podcast,
        ]
        if cleanup { meta["cleanup"] = true }
        if let skipPlan { meta["skipPlan"] = skipPlan }
        WCSession.default.transferFile(fileURL, metadata: meta)
        refreshTransferCount()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Log.sync.notice("phone: activation completed state=\(activationState.rawValue) error=\(error?.localizedDescription ?? "none", privacy: .public)")
        Task { @MainActor in
            self.refreshTransferCount()
            if activationState == .activated, !self.appContext.isEmpty {
                try? session.updateApplicationContext(self.appContext)
            }
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    private nonisolated func completeWorkoutRoutine(_ payload: [String: Any]) {
        guard let stamp = payload["start"] as? Double, stamp.isFinite, stamp > 0,
              stamp <= Date().timeIntervalSince1970 + 60 else { return }
        let start = Date(timeIntervalSince1970: stamp)
        Task { @MainActor in
            guard FeatureAccessStore.fitnessAllowed else { return }
            ExceptionStore.shared.completeWorkoutRoutines(startedAt: start, routines: RoutineStore.shared.routines)
            await OccurrenceStore.shared.recompute()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let cmd = message["cmd"] as? String else { return }
        if cmd == "workoutStarted" { completeWorkoutRoutine(message); return }
        if cmd == "workoutEnded", let start = message["start"] as? Double, let end = message["end"] as? Double {
            Task { @MainActor in
                guard FeatureAccessStore.fitnessAllowed else { return }
                PlaybackDiagnostics.shared.log("🏋️ workout", "the Watch says one ended at \(Date(timeIntervalSince1970: end).formatted(date: .omitted, time: .shortened))")
                AnchoredTimingHub.shared.workoutEnded(start: Date(timeIntervalSince1970: start),
                                                      end: Date(timeIntervalSince1970: end))
            }
            return
        }
        let parent = (message["traceparent"] as? String)
            .flatMap(DiagnosticTraceContext.init(traceparent:))
        Task { @MainActor in
            switch cmd {
            case "play":     self.player?.setPlaying(true, reason: "Watch message")
            case "pause":    self.player?.setPlaying(false, reason: "Watch message")
            case "toggle":   self.player?.togglePlayPause(reason: "Watch message")
            case "skipBack": self.player?.skip(by: -15)
            case "skipFwd":  self.player?.skip(by: 30)
            case "speed":
                if let speed = message["speed"] as? Double,
                   PlaybackSpeeds.options.contains(where: { abs($0 - speed) < 0.001 }) {
                    self.player?.setSpeed(speed)
                    self.sendNowPlaying()
                }
            case "showSpeed":
                if let speed = message["speed"] as? Double, let title = message["podcast"] as? String {
                    self.adoptSpeedFromWatch(speed, podcastTitle: title)
                }
            case "noteStart":
                DiagnosticJournal.shared.record(
                    operation: "voiceNote.remoteControl",
                    parent: parent,
                    name: "watch_capture_started")
                if self.player?.isPlaying == true {
                    self.pausedForRemoteNote = true
                    VoiceNoteStore.shared.snapshotContextForRemoteNote()
                    self.player?.setPlaying(false, reason: "Watch voice note")
                }
            case "noteStop":
                DiagnosticJournal.shared.record(
                    operation: "voiceNote.remoteControl",
                    parent: parent,
                    name: "watch_capture_stopped")
                if self.pausedForRemoteNote {
                    self.pausedForRemoteNote = false
                    self.player?.setPlaying(true, reason: "Watch voice note done")
                }
            case "phoneNoteStart":
                VoiceNoteStore.shared.beginCapture(
                    kind: .podcastCapture,
                    parent: parent)
                self.publishNoteRecording()
            case "phoneNoteStop":
                if VoiceNoteStore.shared.isRecording { VoiceNoteStore.shared.finishCapture() }
                self.publishNoteRecording()
            default: break
            }
            self.sendNowPlaying()
        }
    }

    nonisolated private static func journal(_ report: NightMotionReport) {
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        for window in report.windows {
            let steps = window.minutes.reduce(0) { $0 + $1.steps }
            PlaybackDiagnostics.shared.log("🌙 night motion",
                "\(window.start.formatted(.dateTime.month().day().hour().minute()))–\(window.end.formatted(time)): \(window.minutes.count) min with steps, \(steps) steps, \(window.walking.count) walking spans")
        }
        if let probe = report.probe {
            let minutes = probe.minutes.map { "\($0.start.formatted(time))=\($0.steps)" }.joined(separator: " ")
            let walking = probe.walking.map { "\($0.start.formatted(time))–\($0.end.formatted(time))" }.joined(separator: " ")
            PlaybackDiagnostics.shared.log("🚶 motion probe",
                "\(probe.start.formatted(time))–\(probe.end.formatted(time)) minutes: \(minutes.isEmpty ? "none" : minutes) · walking: \(walking.isEmpty ? "none" : walking)")
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        if userInfo["type"] as? String == "workoutStarted" { completeWorkoutRoutine(userInfo); return }
        if userInfo["type"] as? String == "guidedWorkoutCompletion",
           let data = userInfo["completion"] as? Data,
           let completion = try? JSONDecoder().decode(WorkoutCompletion.self, from: data) {
            Task { @MainActor in
                guard FeatureAccessStore.fitnessAllowed else { return }
                WellnessStore.shared.recordWorkoutCompletion(completion)
            }
            return
        }
        if userInfo["type"] as? String == "showSpeed",
           let speed = userInfo["speed"] as? Double, let title = userInfo["podcast"] as? String {
            Task { @MainActor in self.adoptSpeedFromWatch(speed, podcastTitle: title) }
            return
        }
        if userInfo["type"] as? String == "nightMotion", FeatureAccessStore.fitnessAllowed,
           let data = userInfo["report"] as? Data,
           let report = try? JSONDecoder().decode(NightMotionReport.self, from: data) {
            Self.journal(report)
            Task { @MainActor in NightMotionStore.shared.merge(report) }
            return
        }
        if userInfo["type"] as? String == "watchInventory" {
            let ids = Set(userInfo["episodeIDs"] as? [String] ?? [])
            let short = userInfo["watchShortVersion"] as? String
            let build = userInfo["watchBuild"] as? String
            Log.sync.notice("phone: Watch reports \(ids.count, privacy: .public) episode(s), version \(short ?? "?", privacy: .public) (\(build ?? "?", privacy: .public))")
            Task { @MainActor in
                self.downloads?.reconcileWatchInventory(ids)
                if let short, let build {
                    self.watchVersion = "\(short) (\(build))"
                    HubStatusStore.shared.update { $0.watchVersion = "\(short) (\(build))" }
                }
            }
            return
        }
        guard let id = userInfo["episodeID"] as? String else { return }
        switch userInfo["type"] as? String {
        case "episodeOnWatch":
            Log.sync.notice("phone: episode \(id, privacy: .public) confirmed on Watch")
            Task { @MainActor in self.downloads?.markTransferred(id) }
        case "fileFallback":
            Log.sync.notice("phone: Watch requested file fallback for \(id, privacy: .public)")
            Task { @MainActor in
                await self.library?.whenLoaded()
                self.downloads?.sendFileFallback(id)
            }
        case "skipCorrection":
            guard let spanID = userInfo["spanID"] as? String else { return }
            Log.sync.notice("phone: Watch reports a wrong skip in \(id, privacy: .public)")
            Task { @MainActor in self.skipPlans?.recordWatchCorrection(episodeID: id, spanID: spanID) }
        case "listenProgress":
            let position = userInfo["position"] as? Double ?? 0
            let completed = userInfo["completed"] as? Bool ?? false
            let rawAt = Date(timeIntervalSince1970: userInfo["at"] as? TimeInterval ?? 0)
            Task { @MainActor in
                let at = PlaybackSyncClock.received(rawAt)
                await self.library?.whenLoaded()
                let makeCurrent = self.library?
                    .remoteReportShouldTakeCurrent(episodeID: id, at: at) ?? false
                if !makeCurrent, self.player?.currentEpisode?.id != id {
                    Log.sync.notice("phone: keeping its own current episode; Watch report for \(id, privacy: .public) is older")
                }
                self.library?.applyRemoteProgress(episodeID: id, position: position, completed: completed,
                                                  at: at, makeCurrent: makeCurrent)
            }
        default:
            break
        }
    }

    func sendListenProgress(episodeID: String, position: Double, duration: Double, completed: Bool) {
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

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard (fileTransfer.file.metadata?["type"] as? String) == "episode",
              let episodeID = fileTransfer.file.metadata?["episodeID"] as? String else { return }
        if error == nil {
            Task { @MainActor in self.downloads?.markTransferred(episodeID) }
        }
        Task { @MainActor in self.refreshTransferCount() }
        if (fileTransfer.file.metadata?["cleanup"] as? Bool) == true {
            try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        Log.sync.notice("phone: didReceive file type=\(file.metadata?["type"] as? String ?? "nil", privacy: .public)")

        if (file.metadata?["type"] as? String) == "diagnostics" {
            do {
                try DiagnosticJournal.shared.ingestPeerSnapshot(
                    fileURL: file.fileURL,
                    source: file.metadata?["source"] as? String ?? "watchOS")
                DiagnosticJournal.shared.record(
                    operation: "diagnostics.transfer",
                    name: "peer_snapshot_ingested",
                    attributes: [
                        "source": file.metadata?["source"] as? String ?? "watchOS",
                        "reason": file.metadata?["reason"] as? String ?? "unknown",
                    ])
            } catch {
                DiagnosticJournal.shared.record(
                    operation: "diagnostics.transfer",
                    name: "peer_snapshot_ingest_failed",
                    attributes: ["error": error.localizedDescription])
            }
            return
        }

        if (file.metadata?["type"] as? String) == VoiceNoteHandoff.type {
            let meta = file.metadata ?? [:]
            let parent = (meta["traceparent"] as? String).flatMap(DiagnosticTraceContext.init(traceparent:))
            do {
                let id = try VoiceNoteStore.watchInbox.take(file.fileURL, meta: meta)
                if VoiceNoteHandoff.id(in: meta) != nil {
                    session.transferUserInfo([
                        "type": VoiceNoteHandoff.acknowledgement,
                        VoiceNoteHandoff.idKey: id,
                        "traceparent": parent?.traceparent ?? "",
                    ])
                }
                DiagnosticJournal.shared.record(
                    operation: "voiceNote.transfer",
                    parent: parent,
                    name: "stored_on_phone",
                    attributes: ["note_id": id.lowercased()])
            } catch {
                DiagnosticJournal.shared.record(
                    operation: "voiceNote.transfer",
                    parent: parent,
                    name: "store_on_phone_failed",
                    attributes: ["error": error.localizedDescription])
                PlaybackDiagnostics.shared.log("voice note", "a Watch note could not be stored, the Watch keeps it: \(error.localizedDescription)")
            }
            Task { @MainActor in VoiceNoteStore.shared.ingestWatchInbox() }
            return
        }

        guard FeatureAccessStore.fitnessAllowed else { return }
        guard (file.metadata?["type"] as? String) == "fitness",
              let meta = file.metadata,
              let idString = meta["id"] as? String, let id = UUID(uuidString: idString),
              let start = meta["start"] as? Double, let end = meta["end"] as? Double,
              let activity = meta["activity"] as? String else {
            Log.sync.error("phone: didReceive fitness guard failed / unreadable")
            return
        }
        let parentTrace = (meta["traceparent"] as? String)
            .flatMap(DiagnosticTraceContext.init(traceparent:))
        let ingestTrace = DiagnosticJournal.shared.startSpan(
            "workout.ingest",
            parent: parentTrace,
            attributes: [
                "session_id": idString.lowercased(),
                "declared_sample_count": String(meta["count"] as? Int ?? 0),
                "format": meta["format"] as? String ?? "legacy",
            ])

        let staged = FileManager.default.temporaryDirectory
            .appending(path: "\(id.uuidString)-watch.samples")
        try? FileManager.default.removeItem(at: staged)
        let samples: [FitnessSample]
        switch meta["format"] as? String {
        case "bin-lzfse":
            guard let data = try? Data(contentsOf: file.fileURL) else {
                Log.sync.error("phone: compressed workout unreadable")
                DiagnosticJournal.shared.finish(
                    ingestTrace,
                    status: .failed,
                    reason: "compressed_file_unreadable")
                return
            }
            guard let bin = try? (data as NSData).decompressed(using: .lzfse) as Data else {
                Log.sync.error("phone: workout decompression failed")
                DiagnosticJournal.shared.finish(
                    ingestTrace,
                    status: .failed,
                    reason: "decompression_failed",
                    attributes: ["compressed_bytes": String(data.count)])
                return
            }
            samples = FitnessSample.decodeBinary(bin)
            try? bin.write(to: staged, options: .atomic)
        case "bin":
            guard let data = try? Data(contentsOf: file.fileURL) else {
                Log.sync.error("phone: binary workout unreadable")
                DiagnosticJournal.shared.finish(
                    ingestTrace,
                    status: .failed,
                    reason: "binary_file_unreadable")
                return
            }
            samples = FitnessSample.decodeBinary(data)
            try? data.write(to: staged, options: .atomic)
        default:
            guard let data = try? Data(contentsOf: file.fileURL) else {
                Log.sync.error("phone: legacy workout unreadable")
                DiagnosticJournal.shared.finish(
                    ingestTrace,
                    status: .failed,
                    reason: "legacy_file_unreadable")
                return
            }
            let decoder = JSONDecoder()
            samples = data.split(separator: 0x0a).compactMap { try? decoder.decode(FitnessSample.self, from: $0) }
            try? FitnessSample.encodeBinary(samples).write(to: staged, options: .atomic)
        }
        let declaredCount = meta["count"] as? Int ?? 0
        guard declaredCount == 0 || !samples.isEmpty else {
            DiagnosticJournal.shared.finish(
                ingestTrace,
                status: .failed,
                reason: "decoded_sample_set_empty",
                attributes: ["declared_sample_count": String(declaredCount)])
            return
        }

        Log.sync.notice("phone: received workout \(idString, privacy: .public) format=\(meta["format"] as? String ?? "jsonl", privacy: .public) samples=\(samples.count)")
        Task { @MainActor in
            let startedAt = Date(timeIntervalSince1970: start)
            let firstOutdoorLocation = samples.first { $0.kind == .location && $0.v2 != nil }
            let outdoorConditions = firstOutdoorLocation.flatMap {
                WeatherStore.shared.outdoorConditions(lat: $0.v1, lon: $0.v2!, at: startedAt)
            }
            let fitnessSession = FitnessSession(
                id: id, start: startedAt, end: Date(timeIntervalSince1970: end), activity: activity,
                avgHeartRate: meta["avgHR"] as? Double, totalEnergy: meta["energy"] as? Double,
                totalDistance: meta["distance"] as? Double, poolLengthMeters: meta["poolLength"] as? Double,
                laps: ((meta["lapDurations"] as? [Double]) ?? []).enumerated().map {
                    FitnessLap(number: $0.offset + 1, duration: $0.element)
                }, outdoorConditions: outdoorConditions,
                pauses: WorkoutPauses.fromFlat((meta["pauses"] as? [Double]) ?? []), samples: samples)
            let stagedURL = FileManager.default.fileExists(atPath: staged.path(percentEncoded: false)) ? staged : nil
            let accepted = await self.fitnessStore?.ingestFromWatch(
                fitnessSession, stagedSamplesURL: stagedURL) ?? false
            Log.sync.notice("phone: ingested workout (store=\(self.fitnessStore == nil ? "nil!" : "ok", privacy: .public) accepted=\(accepted))")
            if accepted {
                AnchoredTimingHub.shared.workoutEnded(start: fitnessSession.start, end: fitnessSession.end)
                WCSession.default.transferUserInfo([
                    "type": "workoutAck",
                    "id": idString,
                    "traceparent": ingestTrace.context.traceparent,
                ])
                DiagnosticJournal.shared.finish(
                    ingestTrace,
                    status: .succeeded,
                    reason: "durably_ingested_and_acknowledged",
                    attributes: ["decoded_sample_count": String(samples.count)])
            } else if let stagedURL {
                try? FileManager.default.removeItem(at: stagedURL)
                DiagnosticJournal.shared.finish(
                    ingestTrace,
                    status: .failed,
                    reason: self.fitnessStore == nil
                        ? "fitness_store_unavailable"
                        : "fitness_store_rejected",
                    attributes: ["decoded_sample_count": String(samples.count)])
            } else {
                DiagnosticJournal.shared.finish(
                    ingestTrace,
                    status: .failed,
                    reason: "staged_samples_unavailable",
                    attributes: ["decoded_sample_count": String(samples.count)])
            }
        }
    }
}
#endif
#endif
