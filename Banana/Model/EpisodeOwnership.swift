#if BANANA_MODULE_PODCASTS
import Foundation

enum EpisodeOwnership {
    static func unclaimed(_ episodes: [Episode], feedURL: URL, among others: [Podcast]) throws -> (kept: [Episode], dropped: Int) {
        let wanted = Set(episodes.map(\.id))
        var claimed = Set<String>()
        var catalogs: [ObjectIdentifier: (store: PodcastCatalog, snapshots: [String])] = [:]
        for other in others where other.feedURL != feedURL {
            if let snapshot = other.episodeSnapshot {
                let key = ObjectIdentifier(snapshot.store)
                catalogs[key, default: (snapshot.store, [])].snapshots.append(snapshot.id)
            } else {
                claimed.formUnion(other.episodeIDs().intersection(wanted))
            }
            if other.positions.count < wanted.count {
                claimed.formUnion(other.positions.keys.filter(wanted.contains))
            } else {
                claimed.formUnion(wanted.filter { other.positions[$0] != nil })
            }
            claimed.formUnion(other.completed.intersection(wanted))
        }
        for catalog in catalogs.values {
            claimed.formUnion(try catalog.store.owners(of: wanted, in: catalog.snapshots))
        }
        let kept = episodes.filter { !claimed.contains($0.id) }
        return (kept, episodes.count - kept.count)
    }
}

struct EpisodeReservations {
    struct Claim: Sendable {
        let feed: URL
        let ids: Set<String>
    }
    private var owners: [String: (feed: URL, count: Int)] = [:]
    var isEmpty: Bool { owners.isEmpty }
    mutating func reserve(_ episodes: [Episode], for feed: URL) -> (kept: [Episode], claim: Claim) {
        let kept = episodes.filter { owners[$0.id].map { $0.feed == feed } ?? true }
        let ids = Set(kept.map(\.id))
        for id in ids { owners[id, default: (feed, 0)].count += 1 }
        return (kept, Claim(feed: feed, ids: ids))
    }
    mutating func release(_ claim: Claim) {
        for id in claim.ids where owners[id]?.feed == claim.feed {
            if owners[id]?.count == 1 { owners[id] = nil } else { owners[id]?.count -= 1 }
        }
    }
}
#endif
