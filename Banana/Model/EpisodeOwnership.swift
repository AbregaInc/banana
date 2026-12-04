#if BANANA_MODULE_PODCASTS
import Foundation

enum EpisodeOwnership {
    static func unclaimed(_ episodes: [Episode], feedURL: URL, among others: [Podcast]) -> (kept: [Episode], dropped: Int) {
        var claimed = Set<String>()
        for other in others where other.feedURL != feedURL {
            claimed.formUnion(other.episodeIDs())
            claimed.formUnion(other.positions.keys)
            claimed.formUnion(other.completed)
        }
        guard !claimed.isEmpty else { return (episodes, 0) }
        let kept = episodes.filter { !claimed.contains($0.id) }
        return (kept, episodes.count - kept.count)
    }
}
#endif
