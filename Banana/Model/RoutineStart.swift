#if BANANA_MODULE_PODCASTS
import Foundation

@MainActor
enum RoutineStart {
    enum Source: Equatable {
        case episode(String)
        case music
        case slot
        case nothing
    }

    static func source(of routine: Routine, library: PodcastLibrary) -> Source {
        if let next = library.nextInPool(routine.podcastIDs) { return .episode(next.episode.title) }
        if routine.musicItem != nil { return .music }
        guard let slot = routine.slot, WakeStore.shared.source(for: slot) != nil else { return .nothing }
        return .slot
    }

    static func summary(of routine: Routine, library: PodcastLibrary) -> String? {
        switch source(of: routine, library: library) {
        case .episode(let title): return RoutineWording.plays(episode: title, music: false, slot: false)
        case .music: return RoutineWording.plays(episode: nil, music: true, slot: false)
        case .slot: return RoutineWording.plays(episode: nil, music: false, slot: true)
        case .nothing: return nil
        }
    }

    static func start(_ routine: Routine, library: PodcastLibrary, player: PlayerController, music: MusicController) {
        Telemetry.shared.record(.feature(.routineStarted))
        if let next = library.nextInPool(routine.podcastIDs) {
            player.play(next.episode, in: next.podcast, routineID: routine.id)
            if let minutes = routine.sleepTimerMinutes { player.startSleepTimer(minutes: minutes) }
        } else if let item = routine.musicItem {
            Task { await music.playWake(item) }
        } else if let slot = routine.slot {
            Task {
                await WakeCoordinator.shared.play(slot: slot, reason: "cue:\(routine.name)",
                                                  sleepTimerMinutes: routine.sleepTimerMinutes,
                                                  routineID: routine.id)
            }
        }
    }
}
#endif
