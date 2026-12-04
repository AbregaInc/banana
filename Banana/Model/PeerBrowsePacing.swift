#if BANANA_MODULE_PODCASTS
import Foundation

enum PeerBrowsePacing {
    static let linger: TimeInterval = 20
    static let restartGap: TimeInterval = 2

    static func startDelay(now: Date, lastStopped: Date?) -> TimeInterval {
        guard let lastStopped else { return 0 }
        return max(0, restartGap - now.timeIntervalSince(lastStopped))
    }
}
#endif
