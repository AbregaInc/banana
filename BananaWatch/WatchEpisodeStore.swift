import Foundation
import SwiftUI

struct WatchEpisode: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var podcast: String
    var filename: String
}

private struct WatchPlayheadCheckpoint: Codable {
    var episodeID: String
    var position: Double
    var duration: Double
    var completed: Bool
    var at: Date
}

@MainActor
final class WatchEpisodeStore: ObservableObject {
    static let shared = WatchEpisodeStore()

    @Published private(set) var episodes: [WatchEpisode] = []
    @Published var workoutPodcast: String?
    @Published var workoutPodcasts: [String] = []
    @Published private(set) var podcastSpeeds: [String: Double] =
        UserDefaults.standard.dictionary(forKey: WatchEpisodeStore.speedsKey) as? [String: Double] ?? [:]
    private static let speedsKey = "watchPodcastSpeeds"

    func speed(forPodcast title: String) -> Double {
        PlaybackSpeeds.onWatch(podcastSpeeds[title] ?? 1)
    }

    func adoptSpeeds(_ speeds: [String: Double]) {
        guard speeds != podcastSpeeds else { return }
        podcastSpeeds = speeds
        UserDefaults.standard.set(speeds, forKey: Self.speedsKey)
    }

    func setSpeed(_ speed: Double, forPodcast title: String) {
        guard !title.isEmpty else { return }
        var speeds = podcastSpeeds
        speeds[title] = abs(speed - 1) < 0.001 ? nil : speed
        adoptSpeeds(speeds)
        WatchSyncManager.sendShowSpeed(speed, podcast: title)
    }
    @Published var useMiles: Bool = (Locale.current.measurementSystem != .metric)
    @Published var poolLengthMeters: Double = 22.86

    @Published private(set) var positions: [String: Double] = [:]
    @Published private(set) var durations: [String: Double] = [:]
    private var progressSyncedAt: [String: Date] = [:]
    private static let checkpointKey = "watchPlayheadCheckpoint"

    @Published private(set) var currentEpisodeID: String?
    private var currentEpisodeAt: Date = .distantPast
    private static let currentIDKey = "watchCurrentEpisode"
    private static let currentAtKey = "watchCurrentEpisodeAt"

    var orderedEpisodes: [WatchEpisode] {
        let rank = Dictionary(workoutPodcasts.enumerated().map { ($0.element, $0.offset) },
                              uniquingKeysWith: { first, _ in first })
        return episodes.enumerated().sorted { a, b in
            let ra = rank[a.element.podcast] ?? Int.max
            let rb = rank[b.element.podcast] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    func progress(for episodeID: String) -> Double? {
        guard let pos = positions[episodeID], let dur = durations[episodeID], dur > 0 else { return nil }
        return min(1, max(0, pos / dur))
    }

    private var dir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Episodes", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private var indexURL: URL { dir.appendingPathComponent("index.json") }

    init() {
        load()
        positions = UserDefaults.standard.dictionary(forKey: "watchPositions") as? [String: Double] ?? [:]
        durations = UserDefaults.standard.dictionary(forKey: "watchDurations") as? [String: Double] ?? [:]
        progressSyncedAt = (UserDefaults.standard.dictionary(forKey: "watchProgressAt") as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
        currentEpisodeID = UserDefaults.standard.string(forKey: Self.currentIDKey)
        currentEpisodeAt = UserDefaults.standard.object(forKey: Self.currentAtKey)
            .flatMap { ($0 as? Double).map(Date.init(timeIntervalSince1970:)) } ?? .distantPast
        restoreCheckpoint()
        pruneStaleProgress()
    }

    private func pruneStaleProgress() {
        let known = Set(episodes.map(\.id))
        let cutoff = Date().addingTimeInterval(-90 * 24 * 3600)
        var dirty = false
        for (id, at) in progressSyncedAt where !known.contains(id) && at < cutoff {
            progressSyncedAt[id] = nil
            positions[id] = nil
            durations[id] = nil
            dirty = true
        }
        if dirty { persistProgress(); persistDurations() }
    }

    func localURL(for episode: WatchEpisode) -> URL {
        dir.appendingPathComponent(episode.filename)
    }

    func position(for episodeID: String) -> Double { positions[episodeID] ?? 0 }

    func setLocalProgress(_ episodeID: String, position: Double, duration: Double, completed: Bool) {
        let now = Date()
        progressSyncedAt[episodeID] = now
        positions[episodeID] = completed ? nil : position
        if completed {
            if currentEpisodeID == episodeID {
                currentEpisodeAt = now
                currentEpisodeID = nil
                persistCurrent()
            }
        } else {
            setLocalCurrent(episodeID)
        }
        if duration > 0, durations[episodeID] != duration {
            durations[episodeID] = duration
            persistDurations()
        }
        persistProgress()
        clearCheckpoint(for: episodeID, through: now)
    }

    func setLocalCurrent(_ episodeID: String) {
        currentEpisodeAt = Date()
        currentEpisodeID = episodeID
        persistCurrent()
    }

    func applyRemoteCurrent(_ episodeID: String?, at rawAt: Date) {
        let at = PlaybackSyncClock.received(rawAt)
        guard at > currentEpisodeAt else { return }
        currentEpisodeAt = at
        currentEpisodeID = episodeID
        persistCurrent()
    }

    private func persistCurrent() {
        UserDefaults.standard.set(currentEpisodeID, forKey: Self.currentIDKey)
        UserDefaults.standard.set(currentEpisodeAt.timeIntervalSince1970, forKey: Self.currentAtKey)
    }

    func saveLocalCheckpoint(_ episodeID: String, position: Double, duration: Double, completed: Bool) {
        let checkpoint = WatchPlayheadCheckpoint(
            episodeID: episodeID,
            position: position,
            duration: duration,
            completed: completed,
            at: Date())
        guard let data = try? JSONEncoder().encode(checkpoint) else { return }
        UserDefaults.standard.set(data, forKey: Self.checkpointKey)
    }

    func applyRemoteProgress(episodeID: String, position: Double, duration: Double, completed: Bool, at rawAt: Date) {
        if duration > 0, durations[episodeID] != duration {
            durations[episodeID] = duration
            persistDurations()
        }
        let at = PlaybackSyncClock.received(rawAt)
        if let prev = progressSyncedAt[episodeID], prev >= at { return }
        progressSyncedAt[episodeID] = at
        positions[episodeID] = completed ? nil : position
        if completed, currentEpisodeID == episodeID {
            currentEpisodeAt = at
            currentEpisodeID = nil
            persistCurrent()
        }
        persistProgress()
        clearCheckpoint(for: episodeID, through: at)
    }

    private func restoreCheckpoint() {
        guard let data = UserDefaults.standard.data(forKey: Self.checkpointKey),
              let checkpoint = try? JSONDecoder().decode(WatchPlayheadCheckpoint.self, from: data),
              progressSyncedAt[checkpoint.episodeID, default: .distantPast] < checkpoint.at else {
            return
        }
        progressSyncedAt[checkpoint.episodeID] = checkpoint.at
        positions[checkpoint.episodeID] = checkpoint.completed ? nil : checkpoint.position
        if checkpoint.duration > 0 {
            durations[checkpoint.episodeID] = checkpoint.duration
        }
    }

    private func clearCheckpoint(for episodeID: String, through date: Date = .distantFuture) {
        guard let data = UserDefaults.standard.data(forKey: Self.checkpointKey),
              let checkpoint = try? JSONDecoder().decode(WatchPlayheadCheckpoint.self, from: data),
              checkpoint.episodeID == episodeID,
              checkpoint.at <= date else { return }
        UserDefaults.standard.removeObject(forKey: Self.checkpointKey)
    }

    private func persistProgress() {
        UserDefaults.standard.set(positions, forKey: "watchPositions")
        UserDefaults.standard.set(progressSyncedAt.mapValues(\.timeIntervalSince1970), forKey: "watchProgressAt")
    }
    private func persistDurations() {
        UserDefaults.standard.set(durations, forKey: "watchDurations")
    }

    @discardableResult
    func add(episodeID: String, title: String, podcast: String, from tempURL: URL, ext: String) -> Bool {
        let filename = "\(UUID().uuidString).\(ext)"
        let dest = dir.appendingPathComponent(filename)
        do {
            try FileManager.default.moveItem(at: tempURL, to: dest)
        } catch { return false }

        let replaced = episodes.filter { $0.id == episodeID }
        episodes.removeAll { $0.id == episodeID }
        episodes.insert(WatchEpisode(id: episodeID, title: title, podcast: podcast, filename: filename), at: 0)
        for old in replaced { try? FileManager.default.removeItem(at: localURL(for: old)) }
        save()
        return true
    }

    func delete(_ episode: WatchEpisode) {
        try? FileManager.default.removeItem(at: localURL(for: episode))
        episodes.removeAll { $0.id == episode.id }
        if positions[episode.id] != nil || progressSyncedAt[episode.id] != nil {
            positions[episode.id] = nil
            progressSyncedAt[episode.id] = nil
            persistProgress()
        }
        if durations[episode.id] != nil {
            durations[episode.id] = nil
            persistDurations()
        }
        if currentEpisodeID == episode.id {
            currentEpisodeAt = Date()
            currentEpisodeID = nil
            persistCurrent()
        }
        clearCheckpoint(for: episode.id)
        WatchSkipPlanStore.shared.forget(episode.id)
        save()
    }

    func delete(episodeID: String) {
        guard let episode = episodes.first(where: { $0.id == episodeID }) else { return }
        delete(episode)
    }

    func pruneNotIn(_ keep: Set<String>) {
        guard !keep.isEmpty else { return }
        for episode in episodes where !keep.contains(episode.id) { delete(episode) }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([WatchEpisode].self, from: data) else { return }
        episodes = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(episodes) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
