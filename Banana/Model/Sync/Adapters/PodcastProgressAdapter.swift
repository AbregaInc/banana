#if BANANA_MODULE_PODCASTS
import Foundation

struct EpisodeProgressRecord: Codable, Equatable, Sendable {
    var position: Double
    var completed: Bool
    var updatedAt: Date?
}

@MainActor
protocol ProgressSyncSource: AnyObject {
    func syncProgressEpisodeIDs() -> [String]
    func syncProgress(_ episodeID: String) -> EpisodeProgressRecord?
    func knowsEpisode(_ id: String) -> Bool
    func applySyncedProgress(_ episodeID: String, _ progress: EpisodeProgressRecord) -> Bool
    func applyingSyncedBatch(_ body: () -> Void)
}

enum PodcastProgressAdapter {
    static let type = "podcast.progress"

    @MainActor
    static func binding(_ source: ProgressSyncSource, now: @escaping @Sendable () -> Date = { Date() }) -> SyncBinding {
        weak var weakSource = source
        func items(_ ids: [String]) -> [String: any Encodable & Sendable] {
            guard let source = weakSource else { return [:] }
            var found: [String: any Encodable & Sendable] = [:]
            for id in ids {
                if let progress = source.syncProgress(id) {
                    found[id] = PreparedItem { try SyncShape.wrapped.encode(progress) }
                }
            }
            return found
        }
        var binding = SyncBinding(
            type: type,
            snapshot: { items(weakSource?.syncProgressEpisodeIDs() ?? []) },
            items: { ids in items(Array(ids)) },
            apply: { records in
                guard let source = weakSource else { return [:] }
                var results: [String: SyncApplied] = [:]
                source.applyingSyncedBatch {
                    for record in records {
                        guard let incoming = try? SyncShape.wrapped.decode(EpisodeProgressRecord.self, from: record.fields) else {
                            results[record.id] = .taken
                            continue
                        }
                        guard source.knowsEpisode(record.id) else {
                            results[record.id] = .notYet
                            continue
                        }
                        if source.applySyncedProgress(record.id, incoming) {
                            results[record.id] = .taken
                        } else if let own = source.syncProgress(record.id), !same(own, incoming),
                                  !isFutureStamped(own, now: now()) {
                            results[record.id] = .keptOwn
                        } else {
                            results[record.id] = .taken
                        }
                    }
                }
                return results
            },
            remove: { _ in })
        binding.seedClock = { weakSource?.syncProgress($0)?.updatedAt }
        binding.seedRank = { weakSource?.syncProgress($0)?.completed == true ? 1 : 0 }
        return binding
    }

    static func isFutureStamped(_ progress: EpisodeProgressRecord, now: Date) -> Bool {
        guard let at = progress.updatedAt else { return false }
        return PlaybackSyncClock.isSkewed(at, now: now)
    }

    static func same(_ a: EpisodeProgressRecord, _ b: EpisodeProgressRecord) -> Bool {
        if a.completed || b.completed { return a.completed == b.completed }
        return abs(a.position - b.position) < 0.5
    }
}
#endif
