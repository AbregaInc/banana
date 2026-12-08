#if BANANA_MODULE_PODCASTS
import Foundation

@MainActor
final class WakeCoordinator {
    static let shared = WakeCoordinator()

    let library = PodcastLibrary()
    let wake = WakeStore.shared
    let downloads = DownloadManager()
    let music = MusicController()
    let player = PlayerController()
    let skipPlans = SkipPlanService()

    private var wakeStartTask: Task<Void, Never>?

    private init() {
        player.attach(library: library)
        player.downloads = downloads
        player.skipPlans = skipPlans
        downloads.library = library
        downloads.skipPlans = skipPlans
        skipPlans.library = library
        skipPlans.downloads = downloads
        let playerRef = player
        let downloadsRef = downloads
        skipPlans.onPlanReady = { episodeID in playerRef.adoptSkipPlan(for: episodeID) }
        skipPlans.onPlanShareable = { episodeID in downloadsRef.pushSkipPlanToWatch(episodeID) }
        LaunchClock.mark("wakegraph.init")
    }

    func startWake(reason: String) async {
        if let wakeStartTask {
            PlaybackDiagnostics.shared.log("WAKE", "join in-flight start reason=\(reason)")
            await wakeStartTask.value
            return
        }

        let task = Task { @MainActor [self] in
            defer { self.wakeStartTask = nil }
            await performStartWake(reason: reason)
        }
        wakeStartTask = task
        await task.value
    }

    private func performStartWake(reason: String) async {
        let diagnostic = DiagnosticJournal.shared.startSpan(
            "alarm.wakePlayback",
            attributes: ["trigger": reason])
        PlaybackDiagnostics.shared.log("WAKE", "start reason=\(reason)")
        await library.whenLoaded()
        DiagnosticJournal.shared.checkpoint(
            diagnostic,
            "podcast_library_loaded")
        await startWakeLoaded(reason: reason)
        let started = player.isPlaying || music.wakePlaying != nil
        DiagnosticJournal.shared.finish(
            diagnostic,
            status: started ? .succeeded : .failed,
            reason: started ? "playback_started" : "no_playback_started",
            attributes: [
                "podcast_playing": player.isPlaying ? "true" : "false",
                "music_playing": music.wakePlaying == nil ? "false" : "true",
            ])
    }

    private func startWakeLoaded(reason: String) async {
        if player.hasCurrent && player.isPlaying {
            Log.wake.notice("startWake(\(reason, privacy: .public)): already playing — skipping")
            return
        }
        if let cue = RoutineStore.shared.wakeCue {
            if let next = library.nextInPool(cue.podcastIDs) {
                Log.wake.notice("startWake(\(reason, privacy: .public)): from Wake cue pool")
                player.play(next.episode, in: next.podcast, routineID: cue.id)
                return
            }
            if let item = cue.musicItem {
                Log.wake.notice("startWake(\(reason, privacy: .public)): from Wake cue Apple Music")
                await music.playWake(item)
                return
            }
        }
        await playLoaded(slot: .wake, reason: reason, sleepTimerMinutes: nil)
    }

    func play(slot: SourceSlot, reason: String, sleepTimerMinutes: Int? = nil,
              routineID: UUID? = nil) async {
        await library.whenLoaded()
        await playLoaded(slot: slot, reason: reason, sleepTimerMinutes: sleepTimerMinutes,
                         routineID: routineID)
    }

    private func playLoaded(slot: SourceSlot, reason: String, sleepTimerMinutes: Int?,
                            routineID: UUID? = nil) async {
        let sourceRoutineID = routineID
            ?? RoutineStore.shared.routines.first(where: { $0.enabled && $0.slot == slot })?.id
        switch wake.source(for: slot) {
        case .podcast(let id):
            guard let podcast = library.podcast(id) else {
                Log.wake.error("play(\(slot.rawValue, privacy: .public)/\(reason, privacy: .public)): podcast not in library")
                return
            }
            Log.wake.notice("play(\(slot.rawValue, privacy: .public)/\(reason, privacy: .public)): \"\(podcast.title, privacy: .public)\"")
            player.playNext(in: podcast, autoSleepEligible: false,
                            routineID: sourceRoutineID)
        case .appleMusic(let item):
            Log.wake.notice("play(\(slot.rawValue, privacy: .public)/\(reason, privacy: .public)): Apple Music")
            await music.playWake(item)
        case nil:
            Log.wake.notice("play(\(slot.rawValue, privacy: .public)/\(reason, privacy: .public)): no source configured")
            return
        }
        if let minutes = sleepTimerMinutes { player.startSleepTimer(minutes: minutes) }
    }
}
#endif
