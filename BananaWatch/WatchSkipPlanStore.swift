import Foundation
import os

@MainActor
final class WatchSkipPlanStore {
    static let shared = WatchSkipPlanStore()

    private static let log = Logger(subsystem: "com.boris.banana", category: "adskip")

    private var plans: [String: EpisodeSkipPlan] = [:]

    private var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Episodes", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private var fileURL: URL { dir.appendingPathComponent("skip-plans.json") }

    private init() { load() }

    func plan(for episodeID: String) -> EpisodeSkipPlan? { plans[episodeID] }

    func adopt(_ payload: Data, for episodeID: String) {
        guard let decoded = try? JSONDecoder().decode(EpisodeSkipPlan.self, from: payload) else {
            Self.log.notice("watch: unreadable skip plan for \(episodeID, privacy: .public); episode will play normally")
            return
        }
        var plan = decoded
        plan.spans = decoded.automaticSpans
        guard !plan.spans.isEmpty else { plans[episodeID] = nil; save(); return }
        plans[episodeID] = plan
        save()
        Self.log.notice("watch: skip plan for \(episodeID, privacy: .public): \(plan.spans.count, privacy: .public) span(s)")
    }

    func forget(_ episodeID: String) {
        guard plans.removeValue(forKey: episodeID) != nil else { return }
        save()
    }

    func prune(keeping episodeIDs: Set<String>) {
        let gone = plans.keys.filter { !episodeIDs.contains($0) }
        guard !gone.isEmpty else { return }
        for id in gone { plans[id] = nil }
        save()
    }

    private func load() {
        switch SnapshotLoader.load(from: fileURL, as: LossyDictionary<EpisodeSkipPlan>.self) {
        case .empty:
            plans = [:]
        case let .loaded(lossy):
            plans = lossy.elements
        case let .corrupt(error, quarantinedTo):
            plans = [:]
            Self.log.notice("watch: skip-plans.json failed to decode (\(String(describing: error), privacy: .public)); \(quarantinedTo?.lastPathComponent ?? "not quarantined", privacy: .public)")
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(plans) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
