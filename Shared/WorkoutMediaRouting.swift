#if BANANA_MODULE_PODCASTS
import Foundation

enum WorkoutMediaRouting {
    enum Source: Equatable {
        case watch
        case phone
        case none
    }

    static func source(hasWatchEpisode: Bool, hasPhoneEpisode: Bool) -> Source {
        if hasWatchEpisode { return .watch }
        if hasPhoneEpisode { return .phone }
        return .none
    }

    static func shouldAutoStartOnWatch(
        hasWatchEpisode: Bool,
        phoneIsPlaying: Bool,
        hasHeadphones: @autoclosure () -> Bool
    ) -> Bool {
        !hasWatchEpisode && !phoneIsPlaying && hasHeadphones()
    }

    static func reachesHeadphones(outputs: [String], builtIn: Set<String>) -> Bool {
        outputs.contains { !builtIn.contains($0) }
    }
}
#endif
