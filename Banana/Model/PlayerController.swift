#if BANANA_MODULE_PODCASTS
import AVFoundation
import MediaPlayer
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

@MainActor @Observable
final class PlayerController {
    private(set) var currentPodcastID: UUID?
    private(set) var currentEpisode: Episode?
    private(set) var isPlaying = false
    private(set) var speed: Double = 1.0
    private(set) var activeRoutineID: UUID?

    @ObservationIgnored let clock = PlaybackClock()

    var currentTime: Double {
        get { clock.time }
        set { clock.time = newValue }
    }
    var duration: Double {
        get { clock.duration }
        set { if clock.duration != newValue { clock.duration = newValue } }
    }

    func preciseTime() -> Double {
        if isSeeking { return seekTarget }
        let t = player.currentTime().seconds
        return t.isFinite ? t : clock.time
    }

    static let speedOptions: [Double] = PlaybackSpeeds.options

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private weak var library: PodcastLibrary?
    @ObservationIgnored weak var downloads: DownloadManager?
    @ObservationIgnored weak var history: ListenHistoryStore?
    @ObservationIgnored weak var settings: AppSettings?

    @ObservationIgnored var onStateChange: (() -> Void)?

    @ObservationIgnored var onProgressCommit: ((_ episodeID: String, _ position: Double, _ duration: Double, _ completed: Bool) -> Void)?

    @ObservationIgnored var onTakeOver: (() -> Void)?

    private func reportProgress(completed: Bool) {
        guard let ep = currentEpisode else { return }
        onProgressCommit?(ep.id, preciseTime(), duration, completed)
    }
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    @ObservationIgnored private var stallObserver: NSObjectProtocol?
    @ObservationIgnored private var timeControlObserver: NSKeyValueObservation?
    @ObservationIgnored private var stallRetry: Timer?
    @ObservationIgnored private var recoveryConfirm: Timer?
    @ObservationIgnored private var stallAttempts = 0
    @ObservationIgnored private var stallBegan: Date?
    @ObservationIgnored private var isRebuilding = false
    @ObservationIgnored private var lastControlStatus: AVPlayer.TimeControlStatus = .paused
    @ObservationIgnored private var lastHeartbeatAt = Date()
    @ObservationIgnored private var callbacksSinceHeartbeat = 0
    @ObservationIgnored private var interfaceActive = true
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var seekTarget: Double = 0
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var artworkURL: URL?

    @ObservationIgnored weak var skipPlans: SkipPlanService?

    @ObservationIgnored private var skip = SkipPlaybackEngine()

    private(set) var skipNotice: SkipNotice?
    @ObservationIgnored private var skipNoticeDismissal: Task<Void, Never>?

    @ObservationIgnored private var skipBoundaryObserver: Any?

    struct SkipNotice: Identifiable, Equatable {
        let id: UUID
        var label: String
        var seconds: Double
        var returnTo: Double
        var spans: [SkipSpan]

        var summary: String {
            let rounded = Int(seconds.rounded())
            guard rounded >= 60 else { return "Skipped \(max(1, rounded))s of \(label.lowercased())" }
            let minutes = rounded / 60, seconds = rounded % 60
            let length = seconds == 0 ? "\(minutes)m" : "\(minutes)m \(seconds)s"
            return "Skipped \(length) of \(label.lowercased())"
        }
    }

    init() {
        #if os(iOS)
        interfaceActive = UIApplication.shared.applicationState == .active
        #endif
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.configureAudioSessionIfNeeded()
            self.setupRemoteCommandsIfNeeded()
        }
        installTimeObserver()
        observeTimeControl()
        LaunchClock.mark("player.init")
    }

    @ObservationIgnored private var sessionConfigured = false
    private func configureAudioSessionIfNeeded() {
        guard !sessionConfigured else { return }
        sessionConfigured = true
        configureAudioSession()
    }

    @ObservationIgnored private var remoteCommandsConfigured = false
    private func setupRemoteCommandsIfNeeded() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true
        setupRemoteCommands()
    }

    func attach(library: PodcastLibrary) {
        self.library = library
        library.player = self
    }

    func setInterfaceActive(_ active: Bool) {
        guard interfaceActive != active else { return }
        interfaceActive = active
        if active, hasCurrent { currentTime = preciseTime() }
        installTimeObserver()
    }

    var currentPodcastTitle: String? {
        currentPodcastID.flatMap { library?.podcast($0)?.title }
    }

    var hasCurrent: Bool { currentEpisode != nil }

    #if DEBUG
    var debugSummary: String {
        guard let item = player.currentItem else { return "player:idle" }
        let source = ((item.asset as? AVURLAsset)?.url.isFileURL ?? false) ? "local" : "stream"
        let buffered = item.loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        return String(format: "player:%@/%@ buf:%.0fs t:%.0f/%.0f",
                      isPlaying ? "play" : "pause", source, buffered, currentTime, duration)
    }
    #endif

    #if PERFORMANCE_TESTING
    var performanceIsActuallyPlaying: Bool {
        player.timeControlStatus == .playing
    }

    var performanceSourceIsLocal: Bool {
        (player.currentItem?.asset as? AVURLAsset)?.url.isFileURL ?? false
    }

    private(set) var performancePlaybackStallCount = 0
    #endif

    func takePendingInterruptionResume() -> Bool {
        defer { resumeAfterInterruption = false }
        return resumeAfterInterruption
    }

    func playNext(in podcast: Podcast, autoSleepEligible: Bool = true, routineID: UUID? = nil) {
        guard let episode = podcast.nextEpisode(voiceOf: NarratorVoiceStore.shared.lookup()) else {
            Log.wake.error("playNext: no next episode in \"\(podcast.title, privacy: .public)\" (\(podcast.episodeCount) episodes)")
            return
        }
        play(episode, in: podcast, autoSleepEligible: autoSleepEligible, routineID: routineID)
    }

    func play(_ episode: Episode, in podcast: Podcast, autoSleepEligible: Bool = true,
              routineID: UUID? = nil) {
        Telemetry.shared.record(.feature(.podcastPlayed))
        commitProgress()
        library?.commitLiveProgress()
        reportProgress(completed: false)

        onTakeOver?()

        currentPodcastID = podcast.id
        _ = orderedEpisodes(for: podcast)
        currentEpisode = episode
        activeRoutineID = routineID
        duration = episode.duration ?? 0
        speed = podcast.speed

        pausedByRouteLoss = nil
        cancelStallRecovery()
        activateSession("play")

        let url = downloads?.localURL(for: episode.id) ?? episode.audioURL
        loadSkipPlan(for: episode, in: podcast, streaming: !url.isFileURL)
        PlaybackDiagnostics.shared.log("PLAY \"\(PlaybackDiagnostics.personal(episode.title))\"",
                                       "\(url.isFileURL ? "local" : "STREAM") \(PlaybackDiagnostics.sessionSummary())")
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)
        observeFailure(of: item)
        observeStall(of: item)

        let currentPodcast = library?.podcast(podcast.id) ?? podcast
        var resume = currentPodcast.startPosition(for: episode)
        if currentPodcast.resumePosition(for: episode.id) <= 1,
           skip.supersedesFixedPreRoll(ofSeconds: currentPodcast.autoSkipSeconds) {
            resume = currentPodcast.resumePosition(for: episode.id)
        }
        if resume > 1 {
            player.seek(to: CMTime(seconds: resume, preferredTimescale: 600))
        }
        player.playImmediately(atRate: Float(speed))
        installSkipBoundaries()
        evaluateSkip(reason: "play", at: resume)
        isPlaying = true
        lastHeartbeatAt = Date()
        callbacksSinceHeartbeat = 0
        PlaybackDiagnostics.shared.noteAlive(
            playing: true, at: resume, episode: episode.title,
            podcastID: podcast.id, episodeID: episode.id)
        armRecoveryIfNotPlaying()
        library?.updateProgress(podcastID: podcast.id, episodeID: episode.id, position: resume)
        library?.saveLiveProgressCheckpoint(enqueueCloud: true)
        library?.commitLiveProgress()
        history?.beginSession(podcastID: podcast.id, episodeID: episode.id,
                              podcastTitle: podcast.title, episodeTitle: episode.title,
                              artworkURL: podcast.artworkURL)
        loadArtwork(podcast.artworkURL)
        updateNowPlaying()
        if autoSleepEligible { maybeArmAutoSleepTimer() }
    }

    private func maybeArmAutoSleepTimer() {
        guard let settings, settings.autoSleepTimer, sleepTimerEnd == nil else { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let isNight = hour >= settings.autoSleepAfterHour || hour < 5
        guard isNight else { return }
        Log.wake.notice("auto-arming sleep timer (\(settings.sleepTimerMinutes)m) — night playback")
        startSleepTimer(minutes: settings.sleepTimerMinutes)
    }

    private func loadArtwork(_ url: URL?) {
        guard let url, url != artworkURL else { return }
        artworkURL = url
        artwork = nil
        Task { [weak self] in
            guard let image = await ImageCache.shared.image(for: url) else { return }
            await MainActor.run {
                guard let self, self.artworkURL == url else { return }
                self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.updateNowPlaying()
            }
        }
    }

    func togglePlayPause(reason: String = "user") { setPlaying(!isPlaying, reason: reason) }

    @discardableResult
    func restorePaused(_ recovery: PlaybackDiagnostics.InterruptedPlayback) -> Bool {
        guard !hasCurrent, let library else { return false }
        let exact: (Podcast, Episode)? = {
            guard let podcastID = recovery.podcastID,
                  let episodeID = recovery.episodeID,
                  let podcast = library.podcast(podcastID),
                  let episode = podcast.episode(episodeID)
            else { return nil }
            return (podcast, episode)
        }()
        let fallback: (Podcast, Episode)? = library.podcasts
            .compactMap { podcast -> (Podcast, Episode)? in
                guard let id = podcast.currentEpisodeID,
                      let episode = podcast.episode(id),
                      !podcast.completed.contains(id) else { return nil }
                return (podcast, episode)
            }
            .max { ($0.0.lastPlayedAt ?? .distantPast) < ($1.0.lastPlayedAt ?? .distantPast) }
        guard let (podcast, episode) = exact ?? fallback else { return false }

        currentPodcastID = podcast.id
        _ = orderedEpisodes(for: podcast)
        currentEpisode = episode
        activeRoutineID = nil
        duration = episode.duration ?? 0
        speed = podcast.speed
        let storedPosition = podcast.resumePosition(for: episode.id)
        let position = exact == nil ? storedPosition : max(recovery.position, storedPosition)
        currentTime = position

        let url = downloads?.localURL(for: episode.id) ?? episode.audioURL
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)
        observeFailure(of: item)
        observeStall(of: item)
        if position > 1 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        }
        loadSkipPlan(for: episode, in: podcast, streaming: !url.isFileURL)
        installSkipBoundaries()

        isPlaying = false
        loadArtwork(podcast.artworkURL)
        updateNowPlaying()
        onStateChange?()
        PlaybackDiagnostics.shared.log(
            "RESTORED PAUSED",
            "\"\(PlaybackDiagnostics.personal(episode.title))\" t=\(Int(position))s \(url.isFileURL ? "local" : "STREAM")")
        return true
    }

    func stop(reason: String = "user") {
        let stoppedAt = preciseTime()
        currentTime = stoppedAt
        PlaybackDiagnostics.shared.log("STOP", "by=\(reason) t=\(Int(stoppedAt))s")
        PlaybackDiagnostics.shared.noteAlive(playing: false, at: stoppedAt, episode: "")
        commitProgress()
        library?.commitLiveProgress()
        reportProgress(completed: false)
        history?.endSession()
        isPlaying = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        currentEpisode = nil
        currentPodcastID = nil
        activeRoutineID = nil
        currentTime = 0
        duration = 0
        cancelSleepTimer()
        cancelStallRecovery()
        clearSkipState()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        onStateChange?()
    }

    func setPlaying(_ shouldPlay: Bool, reason: String = "user") {
        guard hasCurrent else { return }
        if shouldPlay {
            guard !isPlaying else { return }
            onTakeOver?()
            if sleepTimerEnd == nil { player.volume = 1 }
            cancelStallRecovery()
            activateSession("resume (\(reason))")
            player.playImmediately(atRate: Float(speed))
            isPlaying = true
            beginCurrentListenSession()
            let resumedAt = preciseTime()
            PlaybackDiagnostics.shared.noteAlive(
                playing: true, at: resumedAt, episode: currentEpisode?.title ?? "?",
                podcastID: currentPodcastID, episodeID: currentEpisode?.id)
            armRecoveryIfNotPlaying()
            PlaybackDiagnostics.shared.log("RESUME", "by=\(reason) t=\(Int(resumedAt))s")
        } else {
            guard isPlaying else { return }
            isPlaying = false
            player.pause()
            cancelStallRecovery()
            commitProgress()
            library?.commitLiveProgress()
            reportProgress(completed: false)
            history?.endSession()
            let pausedAt = preciseTime()
            if interfaceActive { currentTime = pausedAt }
            PlaybackDiagnostics.shared.log("PAUSE", "by=\(reason) t=\(Int(pausedAt))s")
            PlaybackDiagnostics.shared.noteAlive(playing: false, at: pausedAt, episode: "")
        }
        updateNowPlaying()
    }

    private(set) var sleepTimerEnd: Date?
    @ObservationIgnored private var sleepTimer: Timer?
    @ObservationIgnored private var fadeTimer: Timer?

    var sleepTimerRemaining: TimeInterval? {
        sleepTimerEnd.map { max(0, $0.timeIntervalSinceNow) }
    }

    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        guard minutes > 0 else { return }
        sleepTimerEnd = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fadeOutAndPause() }
        }
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate(); sleepTimer = nil
        fadeTimer?.invalidate(); fadeTimer = nil
        sleepTimerEnd = nil
        player.volume = 1
    }

    private func fadeOutAndPause() {
        sleepTimer = nil
        sleepTimerEnd = nil
        let steps = 20
        var i = 0
        let startVolume = player.volume
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                i += 1
                self.player.volume = startVolume * Float(max(0, 1 - Double(i) / Double(steps)))
                if i >= steps {
                    timer.invalidate()
                    self.fadeTimer = nil
                    if self.isPlaying {
                        let pausedAt = self.preciseTime()
                        PlaybackDiagnostics.shared.log("PAUSE", "by=sleep timer t=\(Int(pausedAt))s")
                        PlaybackDiagnostics.shared.noteAlive(playing: false, at: pausedAt, episode: "")
                        self.isPlaying = false
                        self.player.pause()
                        self.commitProgress()
                        self.history?.endSession()
                    }
                    self.player.volume = 1
                    self.updateNowPlaying()
                }
            }
        }
    }

    func setSpeed(_ newSpeed: Double) {
        speed = newSpeed
        if isPlaying { player.rate = Float(newSpeed) }
        if let pid = currentPodcastID { library?.setSpeed(newSpeed, for: pid) }
        updateNowPlaying()
    }

    func skip(by seconds: Double) {
        guard hasCurrent else { return }
        let target = max(0, preciseTime() + seconds)
        seek(to: target)
    }

    func seek(to time: Double) {
        let target = max(0, time)
        noteUserSeek(to: target)
        performSeek(to: target)
    }

    private func performSeek(to target: Double,
                             toleranceBefore: Double = 1,
                             toleranceAfter: Double = 1) {
        isSeeking = true
        seekTarget = target
        currentTime = target
        updateNowPlaying()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: toleranceBefore, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: toleranceAfter, preferredTimescale: 600)) { [weak self] finished in
            Self.runOnMain { [weak self] in
                guard let self, finished, self.seekTarget == target else { return }
                self.isSeeking = false
                if self.pendingSkipRecheck {
                    self.pendingSkipRecheck = false
                    self.evaluateSkip(reason: "after skip", at: target)
                }
            }
        }
    }

    func adoptRemotePosition(_ position: Double) {
        guard hasCurrent, position > preciseTime() + 3 else { return }
        performSeek(to: position)
        commitProgress()
        evaluateSkip(reason: "watch handoff")
    }

    func commitProgress(checkpointOnly: Bool = false) {
        guard let pid = currentPodcastID, let ep = currentEpisode else { return }
        let position = preciseTime()
        if interfaceActive, currentTime != position { currentTime = position }
        library?.updateProgress(podcastID: pid, episodeID: ep.id, position: position)
        if checkpointOnly {
            library?.saveLiveProgressCheckpoint()
        } else {
            library?.savePlaybackTransition()
        }
    }

#if os(iOS)
    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio)
        } catch {
            PlaybackDiagnostics.shared.log("session.setCategory FAILED", "\(error)")
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                               object: session, queue: .main) { [weak self] note in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleInterruption(note) }
        }

        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                               object: session, queue: .main) { [weak self] note in
            guard let self else { return }
            MainActor.assumeIsolated { self.handleRouteChange(note) }
        }

        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                                               object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                PlaybackDiagnostics.shared.log("MEDIA SERVICES RESET", "rebuilding session + player")
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                guard self.isPlaying else { return }
                self.activateSession("media services reset")
                self.rebuildCurrentItem()
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereLostNotification,
                                               object: session, queue: .main) { _ in
            PlaybackDiagnostics.shared.log("MEDIA SERVICES LOST", "audio is dead until they come back")
        }

        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: .main) { _ in
            PlaybackDiagnostics.shared.log("⚠️ MEMORY WARNING", "iOS may kill the app")
        }
    }

    @discardableResult
    private func activateSession(_ why: String) -> Bool {
        configureAudioSessionIfNeeded()
        setupRemoteCommandsIfNeeded()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            return true
        } catch {
            PlaybackDiagnostics.shared.log("session.setActive FAILED (\(why))", "\(error)")
            return false
        }
    }

    @ObservationIgnored private var pausedByRouteLoss: Date?

    private func handleRouteChange(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }

        let previous = (info[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)
            .map { Self.describe($0) } ?? "?"
        let now = Self.describe(AVAudioSession.sharedInstance().currentRoute)

        switch reason {
        case .oldDeviceUnavailable:
            PlaybackDiagnostics.shared.log("route: DEVICE VANISHED → paused", "was \(previous) → now \(now)")
            if isPlaying {
                isPlaying = false
                player.pause()
                history?.endSession()
                pausedByRouteLoss = Date()
                commitProgress()
                reportProgress(completed: false)
                PlaybackDiagnostics.shared.noteAlive(playing: false, at: preciseTime(), episode: "")
                updateNowPlaying()
            }

        case .newDeviceAvailable:
            PlaybackDiagnostics.shared.log("route: device available", "was \(previous) → now \(now)")
            guard let lost = pausedByRouteLoss, Date().timeIntervalSince(lost) < 90,
                  hasCurrent, !isPlaying, !Self.isBuiltInSpeaker(AVAudioSession.sharedInstance().currentRoute)
            else { return }
            pausedByRouteLoss = nil
            PlaybackDiagnostics.shared.log("resuming — headphones came back", "after \(Int(Date().timeIntervalSince(lost)))s")
            setPlaying(true, reason: "headphones reconnected")

        default:
            PlaybackDiagnostics.shared.log("route change (\(Self.routeReason(reason)))", "was \(previous) → now \(now)")
        }
    }

    private static func describe(_ route: AVAudioSessionRouteDescription) -> String {
        let outs = route.outputs.map { "\($0.portName) (\($0.portType.rawValue))" }
        return outs.isEmpty ? "[none]" : outs.joined(separator: ", ")
    }

    private static func isBuiltInSpeaker(_ route: AVAudioSessionRouteDescription) -> Bool {
        route.outputs.allSatisfy { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver }
    }

    private static func routeReason(_ r: AVAudioSession.RouteChangeReason) -> String {
        switch r {
        case .unknown: return "unknown"
        case .newDeviceAvailable: return "new device"
        case .oldDeviceUnavailable: return "old device gone"
        case .categoryChange: return "category change"
        case .override: return "override"
        case .wakeFromSleep: return "wake from sleep"
        case .noSuitableRouteForCategory: return "no suitable route"
        case .routeConfigurationChange: return "route reconfigured"
        @unknown default: return "reason \(r.rawValue)"
        }
    }

    @ObservationIgnored private var resumeAfterInterruption = false

    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        var why = "unspecified"
        if let rawReason = info[AVAudioSessionInterruptionReasonKey] as? UInt,
           let r = AVAudioSession.InterruptionReason(rawValue: rawReason) {
            switch r {
            case .default:         why = "another app took audio"
            case .builtInMicMuted: why = "mic muted"
            case .routeDisconnected: why = "route disconnected"
            default:               why = "reason \(rawReason)"
            }
        }

        switch type {
        case .began:
            resumeAfterInterruption = isPlaying
            PlaybackDiagnostics.shared.log("INTERRUPTION began (\(why))",
                                           "wasPlaying=\(isPlaying) t=\(Int(preciseTime()))s \(PlaybackDiagnostics.sessionSummary())")
            if isPlaying {
                isPlaying = false
                commitProgress()
                library?.commitLiveProgress()
                reportProgress(completed: false)
                history?.endSession()
                PlaybackDiagnostics.shared.noteAlive(
                    playing: false, at: preciseTime(), episode: "")
                updateNowPlaying()
            }
        case .ended:
            PlaybackDiagnostics.shared.log("INTERRUPTION ended (\(why))",
                                           "willResume=\(resumeAfterInterruption) \(PlaybackDiagnostics.sessionSummary())")
            let owed = resumeAfterInterruption || VoiceNoteStore.shared.takeResumeWhenInterruptionEnds()
            resumeAfterInterruption = false
            if owed && hasCurrent {
                if VoiceNoteStore.shared.isRecording {
                    VoiceNoteStore.shared.resumePlaybackWhenDone()
                } else {
                    setPlaying(true, reason: "interruption ended")
                }
            }
        @unknown default:
            break
        }
    }

#else
    private func configureAudioSession() {}

    @discardableResult
    private func activateSession(_ why: String) -> Bool { true }

    @ObservationIgnored private var resumeAfterInterruption = false

    @ObservationIgnored private var pausedByRouteLoss: Date?

#endif

    private func installTimeObserver() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        let seconds = interfaceActive ? 1.0 : 30.0
        let interval = CMTime(seconds: seconds, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            MainActor.assumeIsolated {
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                }
                guard !self.isSeeking else { return }
                if self.interfaceActive {
                    self.currentTime = time.seconds
                }
                self.evaluateSkip(reason: "tick")
                self.callbacksSinceHeartbeat += 1
                let now = Date()
                let wallSeconds = now.timeIntervalSince(self.lastHeartbeatAt)
                if wallSeconds >= 30 {
                    let callbacks = self.callbacksSinceHeartbeat
                    self.lastHeartbeatAt = now
                    self.callbacksSinceHeartbeat = 0
                    self.commitProgress(checkpointOnly: true)
                    PlaybackDiagnostics.shared.log(
                        "… playing",
                        self.playbackTelemetry(wallSeconds: wallSeconds, callbacks: callbacks))
                    PlaybackDiagnostics.shared.noteAlive(playing: true, at: self.preciseTime(),
                                                         episode: self.currentEpisode?.title ?? "?",
                                                         podcastID: self.currentPodcastID,
                                                         episodeID: self.currentEpisode?.id)
                }
            }
        }
    }

    private func playbackTelemetry(wallSeconds: TimeInterval, callbacks: Int) -> String {
        let item = player.currentItem
        let source = ((item?.asset as? AVURLAsset)?.url.isFileURL ?? false) ? "local" : "stream"
        let sample = PerfWatchdog.latestSample()
        let callbackRate = Double(callbacks) / max(wallSeconds, 0.001)
        let status: String
        switch player.timeControlStatus {
        case .playing: status = "playing"
        case .paused: status = "paused"
        case .waitingToPlayAtSpecifiedRate: status = "waiting"
        @unknown default: status = "unknown"
        }
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        return String(
            format: "t=%ds src=%@ speed=%.2fx state=%@ cpu=%.1f%% mem=%.0fMB thermal=%@ lowPower=%@ callbacks=%.2f/s activity=%@ %@",
            Int(preciseTime()), source, speed, status, sample.cpuPercent, MemoryLog.footprintMB(),
            thermal, ProcessInfo.processInfo.isLowPowerModeEnabled ? "yes" : "no",
            callbackRate, sample.activity, PlaybackDiagnostics.sessionSummary())
    }

    private func observeEnd(of item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let expected = self.duration
                let position = self.preciseTime()
                let short = expected > 60 && position < expected - 30
                PlaybackDiagnostics.shared.log(short ? "ENDED EARLY (short/corrupt file?)" : "ended",
                                               "t=\(Int(position))s of \(Int(expected))s")
                PlaybackDiagnostics.shared.noteAlive(playing: false, at: position, episode: "")
                self.episodeFinished()
            }
        }
    }

    private func observeFailure(of item: AVPlayerItem) {
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { note in
            let error = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error) ?? item.error
            PlaybackDiagnostics.shared.log("item FAILED to play to end", "\(String(describing: error))")
        }
    }

    private func observeStall(of item: AVPlayerItem) {
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                #if PERFORMANCE_TESTING
                self.performancePlaybackStallCount += 1
                #endif
                PlaybackDiagnostics.shared.log("STALLED", "t=\(Int(self.preciseTime()))s buffered=\(self.bufferedSeconds())s")
                self.scheduleStallRecovery()
            }
        }
    }

    private func observeTimeControl() {
        timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, change in
            let status = change.newValue ?? player.timeControlStatus
            Self.runOnMain { [weak self] in
                self?.handleTimeControlStatus(status)
            }
        }
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
        defer { lastControlStatus = status }
        let changed = status != lastControlStatus

        switch status {
        case .playing:
            confirmRecoveryIfSustained()
        case .waitingToPlayAtSpecifiedRate:
            if changed {
                let reason = player.reasonForWaitingToPlay?.rawValue ?? "unknown"
                PlaybackDiagnostics.shared.log("waiting", "reason=\(reason) buffered=\(bufferedSeconds())s")
            }
            if isPlaying { scheduleStallRecovery() }
        case .paused:
            if isPlaying, changed, !isRebuilding {
                PlaybackDiagnostics.shared.log("PAUSED BY SOMETHING ELSE",
                                               "t=\(Int(preciseTime()))s \(PlaybackDiagnostics.sessionSummary())")
                scheduleStallRecovery()
            }
        @unknown default:
            break
        }
    }

    nonisolated static func runOnMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { work() }
            }
        }
    }

    private func confirmRecoveryIfSustained() {
        guard stallAttempts > 0, recoveryConfirm == nil else { return }
        let baseline = preciseTime()
        recoveryConfirm = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.recoveryConfirm = nil
                let position = self.preciseTime()
                guard self.player.timeControlStatus == .playing, position > baseline + 2 else { return }
                PlaybackDiagnostics.shared.log("recovered", "after \(self.stallAttempts) attempt(s), t=\(Int(position))s")
                self.cancelStallRecovery()
            }
        }
        recoveryConfirm?.tolerance = 0.5
    }

    private func bufferedSeconds() -> Int {
        guard let item = player.currentItem else { return 0 }
        return Int(item.loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds })
    }

    private func armRecoveryIfNotPlaying() {
        guard isPlaying, player.timeControlStatus != .playing else { return }
        scheduleStallRecovery()
    }

    private func scheduleStallRecovery() {
        guard stallRetry == nil, isPlaying else { return }
        if stallBegan == nil { stallBegan = Date() }

        if let began = stallBegan, Date().timeIntervalSince(began) > 30 * 60 {
            PlaybackDiagnostics.shared.log("giving up after 30m of stall", "t=\(Int(preciseTime()))s")
            setPlaying(false, reason: "unrecoverable stall")
            return
        }

        let delay = min(pow(2.0, Double(stallAttempts)), 30)
        stallRetry = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stallRetry = nil
                guard self.isPlaying, self.player.timeControlStatus != .playing else { return }
                self.stallAttempts += 1
                PlaybackDiagnostics.shared.log("recovery attempt \(self.stallAttempts)",
                                               "after \(Int(delay))s \(PlaybackDiagnostics.sessionSummary())")
                self.activateSession("stall recovery")

                if self.player.currentItem?.status == .failed || self.player.currentItem == nil {
                    self.rebuildCurrentItem()
                } else {
                    self.player.playImmediately(atRate: Float(self.speed))
                }
                self.scheduleStallRecovery()
            }
        }
        stallRetry?.tolerance = min(3, delay * 0.2)
    }

    private func rebuildCurrentItem() {
        guard let episode = currentEpisode else { return }
        let url = downloads?.localURL(for: episode.id) ?? episode.audioURL
        let resumeAt = preciseTime()
        PlaybackDiagnostics.shared.log("rebuilding failed item", "t=\(Int(resumeAt))s \(url.isFileURL ? "local" : "STREAM")")
        isRebuilding = true
        defer { isRebuilding = false }

        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)
        observeFailure(of: item)
        observeStall(of: item)
        if resumeAt > 1 {
            player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
        }
        player.playImmediately(atRate: Float(speed))
        installSkipBoundaries()
    }

    private func cancelStallRecovery() {
        stallRetry?.invalidate()
        stallRetry = nil
        recoveryConfirm?.invalidate()
        recoveryConfirm = nil
        stallAttempts = 0
        stallBegan = nil
    }

    func goToNextEpisode() { moveEpisode(by: +1) }

    @ObservationIgnored private var orderedMemo: (key: String, episodes: [String])?

    private func orderedEpisodes(for podcast: Podcast) -> [String] {
        let key = "\(podcast.id)|\(podcast.direction.rawValue)|\(podcast.episodeRevision)"
        if let memo = orderedMemo, memo.key == key { return memo.episodes }
        let list = podcast.orderedEpisodeIDs()
        orderedMemo = (key, list)
        return list
    }

    private func moveEpisode(by offset: Int) {
        guard let pid = currentPodcastID, let ep = currentEpisode, let podcast = library?.podcast(pid) else { return }
        let ordered = orderedEpisodes(for: podcast)
        guard let idx = ordered.firstIndex(of: ep.id) else { return }
        let roster = podcast.hasVoiceFilter ? podcast.narratorRoster : []
        let voice = NarratorVoiceStore.shared.lookup()
        var target = idx + offset
        while ordered.indices.contains(target) {
            if let episode = podcast.episode(ordered[target]), !podcast.isSkipped(episode, roster: roster, voiceOf: voice) {
                play(episode, in: podcast, routineID: activeRoutineID)
                return
            }
            target += offset
        }
    }

    private func episodeIndex() -> (idx: Int, count: Int)? {
        guard let pid = currentPodcastID, let ep = currentEpisode, let podcast = library?.podcast(pid) else { return nil }
        let ordered = orderedEpisodes(for: podcast)
        guard let idx = ordered.firstIndex(of: ep.id) else { return nil }
        return (idx, ordered.count)
    }
    var hasNextEpisode: Bool { episodeIndex().map { $0.idx + 1 < $0.count } ?? false }

    #if DEBUG
    func showSkipNoticeForPreview() {
        skipNoticeDismissal?.cancel()
        skipNotice = SkipNotice(id: UUID(), label: "Intro", seconds: 3, returnTo: 0, spans: [])
    }

    func loadForPreview(_ episode: Episode, in podcast: Podcast, playing: Bool = false) {
        isPlaying = playing
        currentPodcastID = podcast.id
        _ = orderedEpisodes(for: podcast)
        currentEpisode = episode
    }
    #endif

    func upNext(limit: Int = 25) -> [Episode] {
        guard let pid = currentPodcastID, let ep = currentEpisode, let podcast = library?.podcast(pid) else { return [] }
        let ordered = orderedEpisodes(for: podcast)
        guard let idx = ordered.firstIndex(of: ep.id) else { return [] }
        let roster = podcast.hasVoiceFilter ? podcast.narratorRoster : []
        let voice = NarratorVoiceStore.shared.lookup()
        return Array(ordered.dropFirst(idx + 1)
            .lazy
            .filter { !podcast.completed.contains($0) }
            .compactMap { podcast.episode($0) }
            .filter { !podcast.completed.contains($0.id) && !podcast.isSkipped($0, roster: roster, voiceOf: voice) }
            .prefix(limit))
    }
    var hasPreviousEpisode: Bool { episodeIndex().map { $0.idx > 0 } ?? false }

    private func episodeFinished() {
        guard let pid = currentPodcastID, let ep = currentEpisode else { return }
        let routineID = activeRoutineID
        reportProgress(completed: true)
        library?.markCompleted(podcastID: pid, episodeID: ep.id)
        if let podcast = library?.podcast(pid),
           let next = podcast.nextEpisode(voiceOf: NarratorVoiceStore.shared.lookup()), next.id != ep.id {
            play(next, in: podcast, routineID: routineID)
        } else {
            history?.endSession()
            isPlaying = false
            activeRoutineID = nil
            currentTime = 0
            clearSkipState()
            updateNowPlaying()
        }
    }

    private func beginCurrentListenSession() {
        guard let pid = currentPodcastID, let episode = currentEpisode,
              let podcast = library?.podcast(pid) else { return }
        history?.beginSession(podcastID: pid, episodeID: episode.id,
                              podcastTitle: podcast.title, episodeTitle: episode.title,
                              artworkURL: podcast.artworkURL)
    }

    private func loadSkipPlan(for episode: Episode, in podcast: Podcast, streaming: Bool) {
        clearSkipState()
        skip.isEnabled = podcast.skipsAds(defaultingTo: settings?.automaticAdSkip ?? true)
        guard let skipPlans else { return }
        let bytes = skipPlans.audioByteCount(for: episode.id)
        skip.load(skipPlans.plan(for: episode.id),
                  corrections: skipPlans.corrections,
                  audioByteCount: bytes)
        if streaming {
            skipPlans.probeStream(episode: episode, podcast: podcast, freshOnly: true)
            TranscriptCoordinator.shared.noteStreamedListen(episode.id)
        }
        skipPlans.requestBuild(episode: episode, podcast: podcast, reason: streaming ? "stream" : "play")
    }

    func adoptSkipPlan(for episodeID: String) {
        guard let episode = currentEpisode, episode.id == episodeID, let skipPlans else { return }
        skip.load(skipPlans.plan(for: episodeID),
                  corrections: skipPlans.corrections,
                  audioByteCount: skipPlans.audioByteCount(for: episodeID))
        installSkipBoundaries()
        evaluateSkip(reason: "plan arrived")
    }

    func setAutomaticSkipEnabled(_ enabled: Bool) {
        let resolved = currentPodcastID
            .flatMap { library?.podcast($0) }
            .map { $0.skipsAds(defaultingTo: enabled) } ?? enabled
        guard skip.isEnabled != resolved else { return }
        setSkipEnabledResolved(resolved)
    }

    private func setSkipEnabledResolved(_ enabled: Bool) {
        guard skip.isEnabled != enabled else { return }
        skip.isEnabled = enabled
        installSkipBoundaries()
        if enabled { evaluateSkip(reason: "enabled") } else { skipNotice = nil }
    }

    private func clearSkipState() {
        skip.clear()
        skipNotice = nil
        skipNoticeDismissal?.cancel()
        skipNoticeDismissal = nil
        removeSkipBoundaries()
    }

    private func removeSkipBoundaries() {
        if let skipBoundaryObserver {
            player.removeTimeObserver(skipBoundaryObserver)
            self.skipBoundaryObserver = nil
        }
    }

    @ObservationIgnored private var pendingSkipRecheck = false
    private static let skipLeadIn: Double = 0.4
    private static let skipBackupDelay: Double = 0.6

    private func installSkipBoundaries() {
        removeSkipBoundaries()
        let starts = skip.automaticSpanStarts
        guard !starts.isEmpty else { return }
        let times = starts.flatMap { start -> [NSValue] in
            [max(0, start - Self.skipLeadIn), start + Self.skipBackupDelay].map {
                NSValue(time: CMTime(seconds: $0, preferredTimescale: 600))
            }
        }
        skipBoundaryObserver = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.evaluateSkip(reason: "boundary") }
        }
    }

    private func evaluateSkip(reason: String, at position: Double? = nil) {
        guard hasCurrent, !isSeeking else { return }
        let from = position ?? preciseTime()
        guard let performed = skip.jump(from: from) else { return }
        guard performed.to - performed.from >= SkipPlaybackEngine.minimumAdvance else { return }
        pendingSkipRecheck = true
        performSeek(to: performed.to, toleranceBefore: 0, toleranceAfter: 0.75)
        PlaybackDiagnostics.shared.log(
            "AD SKIP (\(reason))",
            "\(Int(performed.from))s → \(Int(performed.to))s \(performed.label) "
                + performed.spans.map(\.source.rawValue).joined(separator: "+"))
        presentSkipNotice(performed)
    }

    private func presentSkipNotice(_ performed: PerformedSkip) {
        guard let first = performed.spans.first else { return }
        skipNotice = SkipNotice(
            id: UUID(),
            label: performed.label,
            seconds: performed.duration,
            returnTo: min(first.start + 0.01, max(0, performed.to - 0.5)),
            spans: performed.spans)
        skipNoticeDismissal?.cancel()
        skipNoticeDismissal = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.skipNotice = nil
        }
    }

    func dismissSkipNotice() {
        skipNotice = nil
        skipNoticeDismissal?.cancel()
        skipNoticeDismissal = nil
    }

    func undoLastSkip() {
        guard let notice = skipNotice else { return }
        dismissSkipNotice()
        seek(to: notice.returnTo)
    }

    private func noteUserSeek(to target: Double) {
        let visited = skip.noteDeliberateVisit(to: target)
        if !visited.isEmpty {
            installSkipBoundaries()
            if let notice = skipNotice,
               notice.spans.contains(where: { s in visited.contains(where: { $0.id == s.id }) }) {
                dismissSkipNotice()
            }
        }

        guard let span = skip.userSeeked(to: target) else { return }
        let run = skip.collapsedRun(containing: span)
        skip.demoteForSession(run)
        installSkipBoundaries()
        if skipNotice?.spans.contains(where: { $0.id == span.id }) == true { dismissSkipNotice() }
        guard let podcastID = skip.plan?.podcastID else { return }
        skipPlans?.recordCorrection(for: span, podcastID: podcastID)
        PlaybackDiagnostics.shared.log(
            "AD SKIP CORRECTED",
            "rewound into \(span.source.rawValue) at \(Int(target))s — \(span.kind.label)")
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            self?.setPlaying(true, reason: "remote command"); return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.setPlaying(false, reason: "remote command"); return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.togglePlayPause(reason: "remote command"); return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            self?.skip(by: 30); return .success
        }
        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            self?.skip(by: -15); return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, self.hasNextEpisode else { return .noSuchContent }
            self.goToNextEpisode(); return .success
        }
    }

    private func updateNowPlaying(minimal: Bool = false) {
        guard let ep = currentEpisode else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = preciseTime()
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? speed : 0.0
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if !minimal {
            info[MPMediaItemPropertyTitle] = ep.title
            if let pid = currentPodcastID, let name = library?.podcast(pid)?.title {
                info[MPMediaItemPropertyArtist] = name
            }
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        onStateChange?()
    }
}
#endif
