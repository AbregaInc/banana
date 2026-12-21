#if BANANA_MODULE_PODCASTS
import Foundation
import Observation

@MainActor @Observable
final class PlaybackClock {
    var time: Double = 0
    var duration: Double = 0
}
#endif
