#if BANANA_MODULE_PODCASTS
import Foundation
import os

enum PlayDirection: String, Codable, CaseIterable, Identifiable {
    case newestFirst
    case oldestFirst

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newestFirst: return "Newest first"
        case .oldestFirst: return "Oldest first"
        }
    }

    var detail: String {
        switch self {
        case .newestFirst: return "Play the most recent episode, working backwards."
        case .oldestFirst: return "Start from the beginning, working forwards."
        }
    }
}

enum DownloadRule: Codable, Equatable, Hashable {
    case off
    case latest(Int)

    var label: String {
        switch self {
        case .off: return "Off"
        case .latest(let n): return "Latest \(n) unplayed"
        }
    }

    static let presets: [DownloadRule] = [.off, .latest(1), .latest(3), .latest(5)]

    var count: Int {
        switch self {
        case .off: return 0
        case .latest(let n): return n
        }
    }
}

struct EpisodeTranscriptSource: Codable, Hashable, Sendable {
    var url: URL
    var type: String?
    var language: String?
}

struct Episode: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var audioURL: URL
    var pubDate: Date?
    var duration: Double?
    var season: Int?
    var episodeNumber: Int?
    var summary: String?
    var transcriptURL: URL?
    var transcriptSources: [EpisodeTranscriptSource] = []

    var availableTranscriptSources: [EpisodeTranscriptSource] {
        if !transcriptSources.isEmpty { return transcriptSources }
        return transcriptURL.map { [EpisodeTranscriptSource(url: $0, type: nil, language: nil)] } ?? []
    }
}

extension Episode {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        audioURL = try c.decode(URL.self, forKey: .audioURL)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? audioURL.absoluteString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Episode"
        pubDate = try c.decodeIfPresent(Date.self, forKey: .pubDate)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        season = try c.decodeIfPresent(Int.self, forKey: .season)
        episodeNumber = try c.decodeIfPresent(Int.self, forKey: .episodeNumber)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        transcriptURL = try c.decodeIfPresent(URL.self, forKey: .transcriptURL)
        transcriptSources = try c.decodeIfPresent([EpisodeTranscriptSource].self, forKey: .transcriptSources) ?? []
    }
}

struct Podcast: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var feedURL: URL
    var title: String
    var author: String?
    var artworkURL: URL?
    var direction: PlayDirection = .newestFirst
    var speed: Double = 1.0
    var autoSkipSeconds: Int = 0
    var downloadRule: DownloadRule = .off
    var syncToWatch: Bool = false
    var watchAudioQuality: WatchAudioQuality?
    var skipsAdsAutomatically: Bool?
    var mutedNarrators: Set<String> = []
    var mutedVoiceGenders: Set<VoiceGender> = []

    func skipsAds(defaultingTo globalDefault: Bool) -> Bool {
        skipsAdsAutomatically ?? globalDefault
    }
    private var memoryEpisodes: [Episode] = []
    var episodeSnapshot: EpisodeSnapshot?
    var episodes: [Episode] {
        get {
            guard let episodeSnapshot else { return memoryEpisodes }
            do { return try episodeSnapshot.all() }
            catch { Self.catalogLog.error("Episode read failed: \(error.localizedDescription, privacy: .public)"); return [] }
        }
        set { memoryEpisodes = newValue; episodeSnapshot = nil }
    }
    mutating func adoptEpisodes(from other: Podcast) {
        memoryEpisodes = other.memoryEpisodes
        episodeSnapshot = other.episodeSnapshot
    }
    private static let catalogLog = Logger(subsystem: "com.boris.banana", category: "episodeCatalog")
    var episodeCount: Int { episodeSnapshot?.count ?? memoryEpisodes.count }
    var latestEpisodeDate: Date? { episodeSnapshot?.latest ?? memoryEpisodes.compactMap(\.pubDate).max() }
    var episodeRevision: String { episodeSnapshot?.id ?? "memory-\(memoryEpisodes.hashValue)" }
    func episode(_ id: String) -> Episode? {
        if let episodeSnapshot { return try? episodeSnapshot.episode(id) }
        return memoryEpisodes.first { $0.id == id }
    }
    func episodeIDs() -> Set<String> {
        if let episodeSnapshot { return (try? episodeSnapshot.ids()) ?? [] }
        return Set(memoryEpisodes.map(\.id))
    }
    func episodeIDs(matching ids: Set<String>) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        if let episodeSnapshot { return try episodeSnapshot.ids(matching: ids) }
        return memoryEpisodes.compactMap { ids.contains($0.id) ? $0.id : nil }
    }
    func episodes(matching ids: Set<String>) throws -> [Episode] {
        guard !ids.isEmpty else { return [] }
        if let episodeSnapshot { return try episodeSnapshot.episodes(matching: ids) }
        return memoryEpisodes.filter { ids.contains($0.id) }
    }
    func orderedEpisodeIDs() -> [String] {
        if let episodeSnapshot { return (try? episodeSnapshot.orderedIDs(newest: direction == .newestFirst)) ?? [] }
        return ordered().map(\.id)
    }
    func episodePage(offset: Int = 0, limit: Int = 100) throws -> [Episode] {
        if let episodeSnapshot {
            return try episodeSnapshot.page(newest: direction == .newestFirst,
                                            reverseTies: direction == .newestFirst, offset: offset, limit: limit)
        }
        return Array(ordered().dropFirst(max(0, offset)).prefix(max(0, limit)))
    }

    var etag: String?
    var lastModified: String?

    var currentEpisodeID: String?
    var positions: [String: Double] = [:]
    var completed: Set<String> = []
    var lastPlayedAt: Date?

    init(id: UUID = UUID(), feedURL: URL, title: String, author: String? = nil,
         artworkURL: URL? = nil, direction: PlayDirection = .newestFirst, speed: Double = 1.0,
         autoSkipSeconds: Int = 0, downloadRule: DownloadRule = .off,
         syncToWatch: Bool = false, episodes: [Episode] = []) {
        self.id = id
        self.feedURL = feedURL
        self.title = title
        self.author = author
        self.artworkURL = artworkURL
        self.direction = direction
        self.speed = speed
        self.autoSkipSeconds = autoSkipSeconds
        self.downloadRule = downloadRule
        self.syncToWatch = syncToWatch
        self.episodes = episodes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        feedURL = try c.decode(URL.self, forKey: .feedURL)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled Podcast"
        author = try c.decodeIfPresent(String.self, forKey: .author)
        artworkURL = try c.decodeIfPresent(URL.self, forKey: .artworkURL)
        direction = try c.decodeIfPresent(PlayDirection.self, forKey: .direction) ?? .newestFirst
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1.0
        autoSkipSeconds = try c.decodeIfPresent(Int.self, forKey: .autoSkipSeconds) ?? 0
        downloadRule = try c.decodeIfPresent(DownloadRule.self, forKey: .downloadRule) ?? .off
        syncToWatch = try c.decodeIfPresent(Bool.self, forKey: .syncToWatch) ?? false
        watchAudioQuality = try c.decodeIfPresent(WatchAudioQuality.self, forKey: .watchAudioQuality)
        skipsAdsAutomatically = try c.decodeIfPresent(Bool.self, forKey: .skipsAdsAutomatically)
        mutedNarrators = try c.decodeIfPresent(Set<String>.self, forKey: .mutedNarrators) ?? []
        mutedVoiceGenders = try c.decodeIfPresent(Set<VoiceGender>.self, forKey: .mutedVoiceGenders) ?? []
        episodes = try c.decodeIfPresent([Episode].self, forKey: .episodes) ?? []
        etag = try c.decodeIfPresent(String.self, forKey: .etag)
        lastModified = try c.decodeIfPresent(String.self, forKey: .lastModified)
        currentEpisodeID = try c.decodeIfPresent(String.self, forKey: .currentEpisodeID)
        positions = try c.decodeIfPresent([String: Double].self, forKey: .positions) ?? [:]
        completed = try c.decodeIfPresent(Set<String>.self, forKey: .completed) ?? []
        lastPlayedAt = try c.decodeIfPresent(Date.self, forKey: .lastPlayedAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id, feedURL, title, author, artworkURL, direction, speed, autoSkipSeconds, downloadRule, syncToWatch, watchAudioQuality, skipsAdsAutomatically, mutedNarrators, mutedVoiceGenders, episodes, etag, lastModified, currentEpisodeID, positions, completed, lastPlayedAt
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(feedURL, forKey: .feedURL)
        try c.encode(title, forKey: .title)
        try c.encode(author, forKey: .author)
        try c.encode(artworkURL, forKey: .artworkURL)
        try c.encode(direction, forKey: .direction)
        try c.encode(speed, forKey: .speed)
        try c.encode(autoSkipSeconds, forKey: .autoSkipSeconds)
        try c.encode(downloadRule, forKey: .downloadRule)
        try c.encode(syncToWatch, forKey: .syncToWatch)
        try c.encode(watchAudioQuality, forKey: .watchAudioQuality)
        try c.encode(skipsAdsAutomatically, forKey: .skipsAdsAutomatically)
        try c.encode(mutedNarrators, forKey: .mutedNarrators)
        try c.encode(mutedVoiceGenders, forKey: .mutedVoiceGenders)
        if encoder.userInfo[.podcastMetadataOnly] as? Bool != true {
            try c.encode(episodeSnapshot.map { try $0.all() } ?? memoryEpisodes, forKey: .episodes)
        }
        try c.encode(etag, forKey: .etag)
        try c.encode(lastModified, forKey: .lastModified)
        try c.encode(currentEpisodeID, forKey: .currentEpisodeID)
        try c.encode(positions, forKey: .positions)
        try c.encode(completed, forKey: .completed)
        try c.encode(lastPlayedAt, forKey: .lastPlayedAt)
    }

    func ordered() -> [Episode] {
        if let episodeSnapshot {
            return (try? episodeSnapshot.page(newest: direction == .newestFirst,
                                               reverseTies: direction == .newestFirst, limit: episodeCount)) ?? []
        }
        let chronological = memoryEpisodes.sorted { lhs, rhs in
            (lhs.pubDate ?? .distantPast) < (rhs.pubDate ?? .distantPast)
        }
        return direction == .oldestFirst ? chronological : chronological.reversed()
    }

    func nextEpisode(voiceOf: (_ episodeID: String, _ narrator: String?) -> VoiceGender? = { _, _ in nil }) -> Episode? {
        let roster = hasVoiceFilter ? narratorRoster : []
        func skipped(_ episode: Episode) -> Bool { isSkipped(episode, roster: roster, voiceOf: voiceOf) }
        if let current = currentEpisodeID,
           let episode = episode(current),
           !completed.contains(current), !skipped(episode) {
            return episode
        }
        return unplayed(1, roster: roster, voiceOf: voiceOf).first ?? selectedEpisodes(1, newest: direction == .newestFirst, reverseTies: direction == .newestFirst) {
            !skipped($0)
        }.first ?? selectedEpisodes(1, newest: direction == .newestFirst, reverseTies: direction == .newestFirst) { _ in true }.first
    }

    private func selectedEpisodes(_ limit: Int, newest: Bool, reverseTies: Bool,
                                  where include: (Episode) -> Bool) -> [Episode] {
        guard limit > 0 else { return [] }
        if let episodeSnapshot {
            var result: [Episode] = []
            var offset = 0
            do {
                while offset < episodeCount && result.count < limit {
                    let page = try episodeSnapshot.page(newest: newest, reverseTies: reverseTies,
                                                        offset: offset, limit: completed.isEmpty && !hasVoiceFilter ? min(64, limit - result.count) : 64)
                    guard !page.isEmpty else { break }
                    for episode in page where include(episode) {
                        result.append(episode)
                        if result.count == limit { break }
                    }
                    offset += page.count
                }
            } catch { Self.catalogLog.error("Episode selection failed: \(error.localizedDescription, privacy: .public)"); return [] }
            return result
        }
        let episodes = memoryEpisodes
        func precedes(_ lhs: Int, _ rhs: Int) -> Bool {
            let left = episodes[lhs].pubDate ?? .distantPast
            let right = episodes[rhs].pubDate ?? .distantPast
            if left == right { return reverseTies ? lhs > rhs : lhs < rhs }
            return newest ? left > right : left < right
        }
        if limit > 32 {
            return episodes.indices.filter { include(episodes[$0]) }
                .sorted(by: precedes).prefix(limit).map { episodes[$0] }
        }
        var best: [Int] = []
        best.reserveCapacity(limit)
        for index in episodes.indices {
            if best.count == limit, let last = best.last, !precedes(index, last) { continue }
            guard include(episodes[index]) else { continue }
            let position = best.firstIndex { precedes(index, $0) } ?? best.endIndex
            best.insert(index, at: position)
            if best.count > limit { best.removeLast() }
        }
        return best.map { episodes[$0] }
    }

    var hasVoiceFilter: Bool { !(mutedNarrators.isEmpty && mutedVoiceGenders.isEmpty) }

    func isSkipped(_ episode: Episode, roster: Set<String>,
                   voiceOf: (_ episodeID: String, _ narrator: String?) -> VoiceGender?) -> Bool {
        guard hasVoiceFilter else { return false }
        let narrator = NarratorCredit.name(in: episode.summary)
            .map { NarratorCredit.canonical($0, among: roster) }
        return isMuted(episode, voice: voiceOf(episode.id, narrator), roster: roster)
    }

    func resumePosition(for episodeID: String) -> Double {
        positions[episodeID] ?? 0
    }

    func startPosition(for episode: Episode, at now: Date = Date()) -> Double {
        let saved = resumePosition(for: episode.id)
        if saved > 1 {
            if let lastPlayedAt, now.timeIntervalSince(lastPlayedAt) > 12 * 3_600 {
                return max(0, saved - 30)
            }
            return saved
        }
        guard saved <= 1, autoSkipSeconds > 0 else { return saved }
        let skipped = Double(autoSkipSeconds)
        guard episode.duration.map({ skipped < $0 }) ?? true else { return saved }
        return skipped
    }

    func newestEpisodes(_ n: Int) -> [Episode] {
        selectedEpisodes(n, newest: true, reverseTies: false) { _ in true }
    }

    func nextUnplayed(
        _ n: Int,
        voiceOf: (_ episodeID: String, _ narrator: String?) -> VoiceGender? = { _, _ in nil }
    ) -> [Episode] {
        let roster = hasVoiceFilter ? narratorRoster : []
        return unplayed(n, roster: roster, voiceOf: voiceOf)
    }

    private func unplayed(_ limit: Int, roster: Set<String>,
                          voiceOf: (_ episodeID: String, _ narrator: String?) -> VoiceGender?) -> [Episode] {
        let newest = direction == .newestFirst
        guard limit > 0 else { return [] }
        if let snapshot = episodeSnapshot, !completed.isEmpty, !hasVoiceFilter {
            do {
                let first = try snapshot.page(newest: newest, reverseTies: newest, limit: min(limit, 64))
                if (first.count == limit || first.count == snapshot.count), first.allSatisfy({ !completed.contains($0.id) }) {
                    return first
                }
                let excluded = String(decoding: try JSONEncoder().encode(completed), as: UTF8.self)
                return try snapshot.browsePage(newest: newest, excludingJSON: excluded, offset: 0, limit: limit)
            } catch {
                Self.catalogLog.error("Episode selection failed: \(error.localizedDescription, privacy: .public)")
                return []
            }
        }
        return selectedEpisodes(limit, newest: newest, reverseTies: newest) {
            !completed.contains($0.id) && !isSkipped($0, roster: roster, voiceOf: voiceOf)
        }
    }

    func isMuted(_ episode: Episode, voice: VoiceGender? = nil, roster: Set<String>? = nil) -> Bool {
        if mutedNarrators.isEmpty && mutedVoiceGenders.isEmpty { return false }
        if let credit = NarratorCredit.name(in: episode.summary) {
            let name = NarratorCredit.canonical(credit, among: roster ?? narratorRoster)
            if mutedNarrators.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return true }
            guard let voice else { return false }
            return mutedVoiceGenders.contains(voice)
        }
        guard let voice else { return false }
        return mutedVoiceGenders.contains(voice)
    }

    var narratorRoster: Set<String> {
        guard let episodeSnapshot else { return Set(memoryEpisodes.compactMap { NarratorCredit.name(in: $0.summary) }) }
        var names: Set<String> = []
        for offset in stride(from: 0, to: episodeCount, by: 100) {
            guard let page = try? episodeSnapshot.page(offset: offset, limit: 100) else { return names }
            for episode in page {
                if let name = NarratorCredit.name(in: episode.summary) { names.insert(name) }
            }
        }
        return names
    }
}

struct PodcastSettings: Codable, Equatable {
    var direction: PlayDirection
    var speed: Double
    var autoSkipSeconds: Int
    var downloadRule: DownloadRule
    var syncToWatch: Bool
    var watchAudioQuality: WatchAudioQuality?
    var skipsAdsAutomatically: Bool?
    var mutedNarrators: Set<String>
    var mutedVoiceGenders: Set<VoiceGender>

    init(_ podcast: Podcast) {
        direction = podcast.direction
        speed = podcast.speed
        autoSkipSeconds = podcast.autoSkipSeconds
        downloadRule = podcast.downloadRule
        syncToWatch = podcast.syncToWatch
        watchAudioQuality = podcast.watchAudioQuality
        skipsAdsAutomatically = podcast.skipsAdsAutomatically
        mutedNarrators = podcast.mutedNarrators
        mutedVoiceGenders = podcast.mutedVoiceGenders
    }

    func applied(to podcast: Podcast) -> Podcast {
        var podcast = podcast
        podcast.direction = direction
        podcast.speed = speed
        podcast.autoSkipSeconds = autoSkipSeconds
        podcast.downloadRule = downloadRule
        podcast.syncToWatch = syncToWatch
        podcast.watchAudioQuality = watchAudioQuality
        podcast.skipsAdsAutomatically = skipsAdsAutomatically
        podcast.mutedNarrators = mutedNarrators
        podcast.mutedVoiceGenders = mutedVoiceGenders
        return podcast
    }
}

struct PodcastSubscription: Codable, Equatable {
    var feedURL: URL
    var title: String
    var author: String?
    var artworkURL: URL?

    init(_ podcast: Podcast) {
        feedURL = podcast.feedURL
        title = podcast.title
        author = podcast.author
        artworkURL = podcast.artworkURL
    }

    func podcast(id: UUID) -> Podcast {
        Podcast(id: id, feedURL: feedURL, title: title, author: author, artworkURL: artworkURL)
    }
}
#endif
