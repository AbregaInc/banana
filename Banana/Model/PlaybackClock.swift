#if BANANA_MODULE_PODCASTS
import Foundation

@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}
#endif
