#if BANANA_MODULE_PODCASTS
import Foundation

enum PlaybackSyncClock {
    static let tolerance: TimeInterval = 5

    static func received(_ at: Date, now: Date = Date()) -> Date { min(at, now) }

    static func isSkewed(_ at: Date, now: Date = Date()) -> Bool {
        at > now.addingTimeInterval(tolerance)
    }
}
#endif
