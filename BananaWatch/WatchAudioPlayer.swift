import Foundation
import SwiftUI
import AVFoundation
import MediaPlayer
import os

@MainActor
final class WatchPlaybackClock: ObservableObject {
    @Published fileprivate(set) var time: TimeInterval = 0
}

@MainActor
final class WatchAudioPlayer: NSObject, ObservableObject {
    static let shared = WatchAudioPlayer()

    @Published private(set) var currentID: String?
    @Published private(set) var currentTitle: String?
    private var currentPodcast = ""
    @Published private(set) var speed: Double = 1
    @Published private(set) var isPlaying = false
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var needsHeadphones = false
    let clock = WatchPlaybackClock()

    var currentTime: TimeInterval {
        get { clock.time }
        set {
            guard clock.time != newValue else { return }
            clock.time = newValue
        }
    }

    private var player: AVAudioPlayer?
    private var ticker: Timer?
    private var interfaceActive = true
    private var lastLocalCheckpoint = Date.distantPast
    private var resumeAfterInterruption = false
    private var remoteCommandsConfigured = false

    private var skipPlan: EpisodeSkipPlan?
    private var skipWatcher = SkipRewindWatcher()
    private var skipTimer: Timer?

    private static let log = Logger(subsystem: "com.boris.banana", category: "watchaudio")

    private override init() {
        super.init()
        setupRemoteCommandsIfNeeded()
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 99
                Self.log.notice("interruption type=\(raw, privacy: .public)")
                guard let type = AVAudioSession.InterruptionType(rawValue: raw), let self else { return }
                switch type {
                case .began:
                    self.resumeAfterInterruption = self.isPlaying
                    self.systemPaused(reason: "interruption")
                case .ended:
                    self.resumeIfNeededAfterInterruption()
                @unknown default:
                    break
                }
            }
        }
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 99
                let prev = (note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)
                    .map(Self.describe) ?? "?"
                let now = Self.describe(AVAudioSession.sharedInstance().currentRoute)
                Self.log.notice("routeChange reason=\(raw, privacy: .public) prev=[\(prev, privacy: .public)] now=[\(now, privacy: .public)]")
                let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
                let lostOutput = self?.isPlaying == true
                    && !Self.hasHeadphoneOutput(AVAudioSession.sharedInstance().currentRoute)
                if reason == .oldDeviceUnavailable || lostOutput {
                    self?.systemPaused(reason: "route lost (reason \(raw))")
                }
                if Self.hasHeadphoneOutput(AVAudioSession.sharedInstance().currentRoute) {
                    self?.needsHeadphones = false
                }
            }
        }
    }

    private static func describe(_ route: AVAudioSessionRouteDescription) -> String {
        route.outputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ",")
    }
    private static let builtInOutputs: Set<String> = [
        AVAudioSession.Port.builtInSpeaker.rawValue, AVAudioSession.Port.builtInReceiver.rawValue,
    ]

    private static func hasHeadphoneOutput(_ route: AVAudioSessionRouteDescription) -> Bool {
        WorkoutMediaRouting.reachesHeadphones(outputs: route.outputs.map(\.portType.rawValue),
                                              builtIn: builtInOutputs)
    }

    func sessionReachesHeadphones(announce: Bool = true) -> Bool {
        configureSession()
        let route = AVAudioSession.sharedInstance().currentRoute
        if Self.hasHeadphoneOutput(route) {
            needsHeadphones = false
            return true
        }
        Self.log.notice("no headphones (route=[\(Self.describe(route), privacy: .public)]); not playing from the Watch speaker")
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if announce { needsHeadphones = true }
        return false
    }

    func dismissHeadphonesPrompt() { needsHeadphones = false }

    private func systemPaused(reason: String) {
        guard isPlaying else { return }
        Self.log.notice("system paused: \(reason, privacy: .public); willResume=\(self.resumeAfterInterruption)")
        player?.pause()
        isPlaying = false
        ticker?.invalidate(); ticker = nil
        skipTimer?.invalidate(); skipTimer = nil
        reportProgress(completed: false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func resumeIfNeededAfterInterruption() {
        defer { resumeAfterInterruption = false }
        guard resumeAfterInterruption, let player, currentID != nil else {
            Self.log.notice("interruption ended; no playback to resume")
            return
        }
        guard sessionReachesHeadphones(announce: false) else { return }
        guard player.play() else {
            Self.log.error("interruption ended; AVAudioPlayer refused resume")
            return
        }
        isPlaying = true
        startTicker()
        scheduleNextSkip()
        updateNowPlaying()
        Self.log.notice("interruption ended; resumed at \(Int(player.currentTime))s")
    }

    private func setupRemoteCommandsIfNeeded() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            self?.setPlayingFromRemote(true) == true ? .success : .commandFailed
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.setPlayingFromRemote(false) == true ? .success : .commandFailed
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            return self.setPlayingFromRemote(!self.isPlaying) ? .success : .commandFailed
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            guard let self, self.player != nil else { return .noSuchContent }
            self.skip(by: 30)
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            guard let self, self.player != nil else { return .noSuchContent }
            self.skip(by: -15)
            return .success
        }
    }

    @discardableResult
    private func setPlayingFromRemote(_ shouldPlay: Bool) -> Bool {
        guard let player else { return false }
        if shouldPlay {
            if !player.isPlaying {
                resumeAfterInterruption = false
                guard sessionReachesHeadphones() else { return false }
                guard player.play() else { return false }
                isPlaying = true
                startTicker()
                scheduleNextSkip()
            }
        } else if player.isPlaying {
            pause()
        }
        updateNowPlaying()
        return true
    }

    private func updateNowPlaying() {
        guard let title = currentTitle else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = title
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player?.currentTime ?? currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? speed : 0.0
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyMediaType] = MPMediaType.podcast.rawValue
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func play(_ episode: WatchEpisode, url: URL, announce: Bool = true) {
        resumeAfterInterruption = false
        guard sessionReachesHeadphones(announce: announce) else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.enableRate = true
            currentPodcast = episode.podcast
            speed = WatchEpisodeStore.shared.speed(forPodcast: episode.podcast)
            p.rate = Float(speed)
            player = p
            currentID = episode.id
            currentTitle = episode.title
            duration = p.duration
            WatchEpisodeStore.shared.setLocalCurrent(episode.id)
            let resume = WatchEpisodeStore.shared.position(for: episode.id)
            if resume > 5, resume < p.duration - 5 { p.currentTime = resume }
            skipPlan = WatchSkipPlanStore.shared.plan(for: episode.id)
            skipWatcher = SkipRewindWatcher()
            applySkipIfNeeded(reason: "play")
            currentTime = p.currentTime
            p.play()
            isPlaying = true
            lastLocalCheckpoint = Date()
            startTicker()
            scheduleNextSkip()
            updateNowPlaying()
            WatchPhoneRemote.shared.send("pause")
        } catch {
            isPlaying = false
        }
    }

    func playWorkout(preferredPodcasts: [String], episodes: [WatchEpisode], store: WatchEpisodeStore) {
        func inProgress(_ e: WatchEpisode) -> Bool {
            store.currentEpisodeID == e.id || store.position(for: e.id) > 30
        }

        for title in preferredPodcasts {
            let started = episodes.filter { $0.podcast == title && inProgress($0) }
                .sorted { a, b in
                    if (store.currentEpisodeID == a.id) != (store.currentEpisodeID == b.id) {
                        return store.currentEpisodeID == a.id
                    }
                    return store.position(for: a.id) > store.position(for: b.id)
                }
            if let ep = started.first { play(ep, url: store.localURL(for: ep), announce: false); return }
        }
        let match = preferredPodcasts.lazy.compactMap { title in episodes.first { $0.podcast == title } }.first
            ?? episodes.first
        guard let episode = match else { return }
        play(episode, url: store.localURL(for: episode), announce: false)
    }

    #if DEBUG
    func debugSeedNowPlaying() {
        currentID = "debug-preview-episode"
        currentTitle = "Acquired — Microsoft Volume II"
        duration = 12_600
        currentTime = 4_890
        isPlaying = true
    }
    #endif

    func pause() {
        #if DEBUG
        if player == nil, currentID != nil { isPlaying = false; return }
        #endif
        resumeAfterInterruption = false
        guard let player, player.isPlaying else { return }
        player.pause(); isPlaying = false
        ticker?.invalidate(); ticker = nil
        skipTimer?.invalidate(); skipTimer = nil
        reportProgress(completed: false)
        updateNowPlaying()
    }

    func togglePlayPause() {
        #if DEBUG
        if player == nil, currentID != nil { isPlaying.toggle(); return }
        #endif
        guard let player else { return }
        if player.isPlaying {
            pause()
        } else {
            guard sessionReachesHeadphones() else { return }
            player.play(); isPlaying = true; startTicker(); scheduleNextSkip(); updateNowPlaying()
        }
    }

    func setInterfaceActive(_ active: Bool) {
        guard interfaceActive != active else { return }
        interfaceActive = active
        if let player {
            currentTime = player.currentTime
        }
        if isPlaying { startTicker() }
    }

    var currentPosition: TimeInterval { player?.currentTime ?? currentTime }

    func cycleSpeed() {
        setSpeed(PlaybackSpeeds.next(after: speed, in: PlaybackSpeeds.watchOptions))
        if !currentPodcast.isEmpty { WatchEpisodeStore.shared.setSpeed(speed, forPodcast: currentPodcast) }
    }

    func speedsChanged() {
        guard currentID != nil, !currentPodcast.isEmpty else { return }
        let wanted = WatchEpisodeStore.shared.speed(forPodcast: currentPodcast)
        if abs(wanted - speed) > 0.001 { setSpeed(wanted) }
    }

    private func setSpeed(_ newSpeed: Double) {
        speed = PlaybackSpeeds.onWatch(newSpeed)
        player?.rate = Float(speed)
        scheduleNextSkip()
        updateNowPlaying()
    }

    private func reportProgress(completed: Bool) {
        guard let id = currentID else { return }
        let pos = player?.currentTime ?? currentTime
        WatchEpisodeStore.shared.setLocalProgress(id, position: pos, duration: duration, completed: completed)
        WatchSyncManager.sendListenProgress(episodeID: id, position: pos, duration: duration, completed: completed)
    }

    func skip(by seconds: TimeInterval) {
        guard let player else { return }
        player.currentTime = min(max(0, player.currentTime + seconds), player.duration)
        currentTime = player.currentTime
        noteUserSeek(to: player.currentTime)
        scheduleNextSkip()
        updateNowPlaying()
    }

    private func applySkipIfNeeded(reason: String) {
        guard let player, let plan = skipPlan else { return }
        let from = player.currentTime
        guard let destination = plan.destination(from: from), destination > from,
              destination < player.duration - 0.5 else { return }
        for span in plan.automaticSpans where span.end > from && span.end <= destination + 0.001 {
            skipWatcher.recordSkip(span, now: Date())
        }
        player.currentTime = destination
        currentTime = destination
        Self.log.notice("watch: ad skip (\(reason, privacy: .public)) \(Int(from), privacy: .public)s -> \(Int(destination), privacy: .public)s")
        updateNowPlaying()
    }

    private func scheduleNextSkip() {
        skipTimer?.invalidate(); skipTimer = nil
        guard let player, let plan = skipPlan else { return }
        let now = player.currentTime
        guard let next = plan.automaticSpans.map(\.start).filter({ $0 > now + 0.05 }).min(),
              let wait = PlaybackSpeeds.wallClock(from: now, to: next, rate: speed) else { return }
        skipTimer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.applySkipIfNeeded(reason: "boundary")
                self.scheduleNextSkip()
            }
        }
        skipTimer?.tolerance = 0.1
    }

    private func noteUserSeek(to time: TimeInterval) {
        suppressDeliberateVisit(to: time)

        guard let span = skipWatcher.userSeeked(to: time, now: Date()), let plan = skipPlan else { return }
        let run = Self.collapsedRun(containing: span, in: plan)
        let ids = Set(run.map(\.id))
        var demoted = plan
        demoted.spans = plan.spans.map { candidate in
            guard ids.contains(candidate.id) else { return candidate }
            var offered = candidate
            offered.confidence = .offered
            return offered
        }
        skipPlan = demoted
        if let episodeID = currentID {
            WatchSyncManager.sendSkipCorrection(episodeID: episodeID, spanID: span.id)
        }
        Self.log.notice("watch: rewound into a skipped \(span.source.rawValue, privacy: .public); telling the phone")
    }

    private func suppressDeliberateVisit(to time: TimeInterval) {
        guard let plan = skipPlan else { return }
        let aimedAt = plan.automaticSpans.filter { span in
            span.contains(time) || (span.start > time && span.start - time <= 3.0)
        }
        guard let first = aimedAt.min(by: { $0.start < $1.start }) else { return }
        let ids = Set(Self.collapsedRun(containing: first, in: plan).map(\.id))
        var demoted = plan
        demoted.spans = plan.spans.map { candidate in
            guard ids.contains(candidate.id) else { return candidate }
            var offered = candidate
            offered.confidence = .offered
            return offered
        }
        skipPlan = demoted
    }

    private static func collapsedRun(containing span: SkipSpan, in plan: EpisodeSkipPlan) -> [SkipSpan] {
        let ordered = plan.automaticSpans.sorted { $0.start < $1.start }
        var run: [SkipSpan] = []
        for candidate in ordered {
            if let previous = run.last, candidate.start - previous.end > 0.75 {
                if run.contains(where: { $0.id == span.id }) { return run }
                run = []
            }
            run.append(candidate)
        }
        return run.contains(where: { $0.id == span.id }) ? run : [span]
    }

    func stop() {
        resumeAfterInterruption = false
        reportProgress(completed: false)
        ticker?.invalidate(); ticker = nil
        skipTimer?.invalidate(); skipTimer = nil
        skipPlan = nil
        player?.stop()
        player = nil
        isPlaying = false
        currentID = nil
        currentTitle = nil
        currentTime = 0
        updateNowPlaying()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startTicker() {
        ticker?.invalidate()
        let interval: TimeInterval = interfaceActive ? 1 : 60
        ticker = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                if self.interfaceActive {
                    self.currentTime = player.currentTime
                    if self.isPlaying != player.isPlaying { self.isPlaying = player.isPlaying }
                }
                if player.isPlaying,
                   Date().timeIntervalSince(self.lastLocalCheckpoint) >= 60,
                   let id = self.currentID {
                    self.lastLocalCheckpoint = Date()
                    WatchEpisodeStore.shared.saveLocalCheckpoint(
                        id, position: player.currentTime, duration: player.duration, completed: false)
                }
            }
        }
        ticker?.tolerance = interfaceActive ? 0.15 : 10
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
    }
}

extension WatchAudioPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.reportProgress(completed: true)
            self.ticker?.invalidate(); self.ticker = nil
            self.skipTimer?.invalidate(); self.skipTimer = nil
            self.skipPlan = nil
            self.player = nil
            self.isPlaying = false
            self.currentID = nil
            self.currentTitle = nil
            self.currentTime = 0
            self.updateNowPlaying()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
