#if BANANA_MODULE_PODCASTS
import Foundation
import GRDB
import os

extension CodingUserInfoKey {
    static let podcastMetadataOnly = CodingUserInfoKey(rawValue: "podcastMetadataOnly")!
}

/// SQLite owns episode bodies; Podcast values carry only a small immutable snapshot handle.
/// Reads are page-sized. Old handles remain valid across a feed refresh.
final class PodcastCatalog: @unchecked Sendable {
    let url: URL
    private let database: DatabaseQueue
    private let lock = NSLock()
    private struct WeakSnapshot { weak var value: EpisodeSnapshot? }
    private var handles: [String: WeakSnapshot] = [:]
    private enum CacheKey: Hashable {
        case episode(snapshot: String, id: String)
        case first(snapshot: String, newest: Bool)
    }
    private var episodeCache: [CacheKey: (Episode, Int)] = [:]
    private var cacheOrder: [CacheKey] = []
    private var cacheBytes = 0
    private static let registryLock = NSLock()
    private struct WeakCatalog { weak var value: PodcastCatalog? }
    private nonisolated(unsafe) static var registry: [String: WeakCatalog] = [:]

    static func open(at url: URL) throws -> PodcastCatalog {
        registryLock.lock(); defer { registryLock.unlock() }
        if let existing = registry[url.path]?.value { return existing }
        let result = try PodcastCatalog(url: url)
        registry[url.path] = WeakCatalog(value: result)
        return result
    }

    private init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA cache_size = -4096")
            try db.execute(sql: "PRAGMA synchronous = FULL")
        }
        database = try DatabaseQueue(path: url.path, configuration: configuration)
        var migrations = DatabaseMigrator()
        migrations.registerMigration("paged-podcasts-v1") { db in
            try db.execute(sql: """
                CREATE TABLE catalogState (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE episodeSnapshots (id TEXT PRIMARY KEY, count INTEGER NOT NULL, latest DOUBLE);
                CREATE TABLE episodes (
                    snapshot TEXT NOT NULL REFERENCES episodeSnapshots(id) ON DELETE CASCADE,
                    ordinal INTEGER NOT NULL, id TEXT NOT NULL, date DOUBLE NOT NULL, payload BLOB NOT NULL,
                    PRIMARY KEY (snapshot, ordinal));
                CREATE INDEX episodeIdentity ON episodes(snapshot, id);
                CREATE INDEX episodeDate ON episodes(snapshot, date, ordinal);
                CREATE TABLE podcasts (id TEXT PRIMARY KEY, ordinal INTEGER NOT NULL,
                    snapshot TEXT NOT NULL REFERENCES episodeSnapshots(id), payload BLOB NOT NULL);
                """)
        }
        migrations.registerMigration("episode-ownership-by-id") { db in
            try db.execute(sql: "CREATE INDEX episodeOwners ON episodes(id,snapshot)")
        }
        try migrations.migrate(database)
    }

    private static func stamp(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "absent" }
        let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return "\(values.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values.fileSize ?? 0)"
    }

    /// Original JSON stays untouched. A replaced JSON
    /// is imported transactionally. A failed decode/import never replaces a working catalog.
    func load(legacyURL: URL, forceImport: Bool = false) throws -> [Podcast] {
        let stamp = try Self.stamp(legacyURL)
        let previous = try database.read { try String.fetchOne($0, sql: "SELECT value FROM catalogState WHERE key = 'legacyStamp'") }
        if previous == nil || (stamp != "absent" && (forceImport || previous != stamp)) {
            try database.write { db in
                try db.execute(sql: "DELETE FROM podcasts")
                var ordinal = 0
                let encoder = JSONEncoder()
                encoder.userInfo[.podcastMetadataOnly] = true
                if stamp != "absent" {
                    try JSONRecordStream.forEach(at: legacyURL) { data in
                        let value = try JSONDecoder().decode(Podcast.self, from: data)
                        let podcast = try stage(value, in: db)
                        try db.execute(sql: "INSERT INTO podcasts VALUES (?, ?, ?, ?)",
                                       arguments: [podcast.id.uuidString, ordinal, podcast.episodeSnapshot!.id, try encoder.encode(podcast)])
                        ordinal += 1
                    }
                }
                try db.execute(sql: "INSERT OR REPLACE INTO catalogState VALUES ('legacyStamp', ?)", arguments: [stamp])
            }
        }
        return try database.read { db in
            try Row.fetchAll(db, sql: "SELECT p.payload, s.id, s.count, s.latest FROM podcasts p JOIN episodeSnapshots s ON p.snapshot = s.id ORDER BY p.ordinal").map { row in
                var podcast = try JSONDecoder().decode(Podcast.self, from: row["payload"])
                podcast.episodeSnapshot = snapshot(id: row["id"], count: row["count"], latest: row["latest"])
                return podcast
            }
        }
    }

    /// One transaction commits metadata and newly arrived episodes. Unchanged feeds keep their
    /// snapshots: changing playback settings never rewrites the rest of the episode catalog.
    func save(_ podcasts: [Podcast], legacyStamp: String? = nil) throws -> [Podcast] {
        let encoder = JSONEncoder()
        encoder.userInfo[.podcastMetadataOnly] = true
        let result = try database.write { db in
            try db.execute(sql: "DELETE FROM podcasts")
            var result: [Podcast] = []
            for (ordinal, value) in podcasts.enumerated() {
                let podcast = try stage(value, in: db)
                let handle = podcast.episodeSnapshot!
                try db.execute(sql: "INSERT INTO podcasts VALUES (?, ?, ?, ?)",
                               arguments: [podcast.id.uuidString, ordinal, handle.id, try encoder.encode(podcast)])
                result.append(podcast)
            }
            if let legacyStamp {
                try db.execute(sql: "INSERT OR REPLACE INTO catalogState VALUES ('legacyStamp', ?)", arguments: [legacyStamp])
            } else {
                try db.execute(sql: "INSERT OR IGNORE INTO catalogState VALUES ('legacyStamp', 'absent')")
            }
            return result
        }
        return result
    }

    /// Stage one arriving feed before the next is fetched, bounding refresh/fixture memory.
    func stage(_ value: Podcast) throws -> Podcast {
        try database.write { try stage(value, in: $0) }
    }

    private func stage(_ value: Podcast, in db: Database) throws -> Podcast {
        var podcast = value
        let handle: EpisodeSnapshot
        if let existing = value.episodeSnapshot, existing.store === self {
            handle = existing
        } else {
            let rows = try value.episodeSnapshot?.all() ?? value.episodes
            let id = UUID().uuidString
            let latest = rows.lazy.compactMap(\.pubDate).max()?.timeIntervalSinceReferenceDate
            try db.execute(sql: "INSERT INTO episodeSnapshots VALUES (?, ?, ?)", arguments: [id, rows.count, latest])
            let insert = try db.makeStatement(sql: "INSERT INTO episodes VALUES (?, ?, ?, ?, ?)")
            let episodeEncoder = JSONEncoder()
            let newest = value.direction == .newestFirst
            var first: (episode: Episode, date: Date, cost: Int)?
            for (index, episode) in rows.enumerated() {
                let date = episode.pubDate ?? .distantPast
                let payload = try episodeEncoder.encode(episode)
                // Newest-first reverses feed order on a tie, oldest-first keeps it.
                if first.map({ newest ? date >= $0.date : date < $0.date }) ?? true {
                    first = (episode, date, payload.count)
                }
                try insert.execute(arguments: [id, index, episode.id,
                    (episode.pubDate ?? .distantPast).timeIntervalSinceReferenceDate,
                    payload])
            }
            if let first {
                remember(first.episode, key: .first(snapshot: id, newest: newest), bytes: first.cost)
            }
            handle = snapshot(id: id, count: rows.count, latest: latest)
        }
        podcast.episodes = []
        podcast.episodeSnapshot = handle
        return podcast
    }

    private func snapshot(id: String, count: Int, latest: Double?) -> EpisodeSnapshot {
        lock.lock(); defer { lock.unlock() }
        if let existing = handles[id]?.value { return existing }
        let result = EpisodeSnapshot(store: self, id: id, count: count,
                                     latest: latest.map(Date.init(timeIntervalSinceReferenceDate:)))
        handles[id] = WeakSnapshot(value: result)
        return result
    }

    /// Collect only superseded snapshots without a live model handle. Current rows are pinned
    /// by the catalog table. Run after a commit; failure only leaves reclaimable disk space.
    func reclaimRetiredSnapshots() throws {
        try database.write { db in
            // Capture leases on the same serialized queue as stage/load. Otherwise a stage
            // between capturing this set and entering the transaction could be reclaimed.
            lock.lock()
            handles = handles.filter { $0.value.value != nil }
            let retained = Set(handles.keys)
            lock.unlock()
            let retired = try String.fetchAll(db, sql: "SELECT id FROM episodeSnapshots WHERE id NOT IN (SELECT snapshot FROM podcasts)")
            for id in retired where !retained.contains(id) {
                try db.execute(sql: "DELETE FROM episodeSnapshots WHERE id = ?", arguments: [id])
            }
        }
    }

    fileprivate func page(_ id: String, newest: Bool?, reverseTies: Bool, offset: Int, limit: Int) throws -> [Episode] {
        guard limit > 0 else { return [] }
        let head = newest.flatMap { direction -> CacheKey? in
            guard limit == 1, offset == 0, reverseTies == direction else { return nil }
            return .first(snapshot: id, newest: direction)
        }
        if let head, let episode = cached(head) { return [episode] }
        let order = newest.map { "date \($0 ? "DESC" : "ASC"), ordinal \(reverseTies ? "DESC" : "ASC")" } ?? "ordinal ASC"
        // A single SELECT captures one SQLite snapshot. Decode the copied blobs off the serialized connection.
        let payloads = try database.inDatabase { db in
            let request = SQLRequest<Data>(sql: "SELECT payload FROM episodes WHERE snapshot = ? ORDER BY \(order) LIMIT ? OFFSET ?",
                                           arguments: [id, limit, max(0, offset)], cached: true)
            return try Data.fetchAll(db, request)
        }
        let decoder = JSONDecoder()
        let episodes = try payloads.map { try decoder.decode(Episode.self, from: $0) }
        if let head, let episode = episodes.first, let payload = payloads.first {
            remember(episode, key: head, bytes: payload.count, evicting: false)
        }
        return episodes
    }

    fileprivate func episode(_ id: String, in snapshot: String) throws -> Episode? {
        let key = CacheKey.episode(snapshot: snapshot, id: id)
        if let episode = cached(key) { return episode }
        let data = try database.read { db in
            try Data.fetchOne(db, sql: "SELECT payload FROM episodes WHERE snapshot = ? AND id = ? ORDER BY ordinal LIMIT 1", arguments: [snapshot, id])
        }
        guard let data else { return nil }
        let episode = try JSONDecoder().decode(Episode.self, from: data)
        remember(episode, key: key, bytes: data.count)
        return episode
    }

    private func cached(_ key: CacheKey) -> Episode? {
        lock.lock(); defer { lock.unlock() }
        return episodeCache[key]?.0
    }

    private func remember(_ episode: Episode, key: CacheKey, bytes: Int, evicting: Bool = true) {
        let cost = max(512, bytes * 2)
        lock.lock(); defer { lock.unlock() }
        if episodeCache[key] == nil, cost <= 4 * 1024 * 1024 {
            while !cacheOrder.isEmpty && (cacheOrder.count >= 128 || cacheBytes + cost > 4 * 1024 * 1024) {
                // A traversal larger than the cache should retain the heads it will
                // reach later in this same pass. Feed refreshes can still replace them.
                guard evicting else { return }
                let oldest = cacheOrder.removeFirst()
                cacheBytes -= episodeCache.removeValue(forKey: oldest)?.1 ?? 0
            }
            episodeCache[key] = (episode, cost)
            cacheBytes += cost
            cacheOrder.append(key)
        }
    }

    func owners(of ids: Set<String>, in snapshots: [String]) throws -> Set<String> {
        let wanted = String(decoding: try JSONEncoder().encode(Array(ids)), as: UTF8.self)
        let active = Set(snapshots)
        return try database.read { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT e.id,e.snapshot FROM json_each(?) w
                CROSS JOIN episodes e INDEXED BY episodeOwners ON e.id=w.value
                """, arguments: [wanted])
            var result = Set<String>()
            while let row = try rows.next() {
                let snapshot: String = row["snapshot"]
                if active.contains(snapshot) { result.insert(row["id"]) }
            }
            return result
        }
    }

    fileprivate func ids(_ snapshot: String) throws -> Set<String> {
        try database.read { try Set(String.fetchAll($0, sql: "SELECT id FROM episodes WHERE snapshot = ?", arguments: [snapshot])) }
    }

    /// Exclude listened episodes before applying LIMIT, so a long listened prefix never
    /// consumes a browsing page. One JSON argument avoids SQLite's bind-variable limit.
    fileprivate func browseCount(_ snapshot: String, excludingJSON: String) throws -> Int {
        try database.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM episodes WHERE snapshot = ? AND id NOT IN (SELECT value FROM json_each(?))",
                             arguments: [snapshot, excludingJSON]) ?? 0
        }
    }

    fileprivate func browsePage(_ snapshot: String, newest: Bool, excludingJSON: String,
                                offset: Int, limit: Int) throws -> [Episode] {
        let order = newest ? "DESC" : "ASC"
        return try database.read { db in
            let request = SQLRequest<Data>(sql: "SELECT payload FROM episodes WHERE snapshot = ? AND id NOT IN (SELECT value FROM json_each(?)) ORDER BY date \(order), ordinal \(order) LIMIT ? OFFSET ?",
                                           arguments: [snapshot, excludingJSON, max(0, limit), max(0, offset)], cached: true)
            return try Data.fetchAll(db, request).map { try JSONDecoder().decode(Episode.self, from: $0) }
        }
    }

    fileprivate func orderedIDs(_ snapshot: String, newest: Bool) throws -> [String] {
        let direction = newest ? "DESC" : "ASC"
        return try database.read {
            try String.fetchAll($0, sql: "SELECT id FROM episodes WHERE snapshot = ? ORDER BY date \(direction), ordinal \(direction)", arguments: [snapshot])
        }
    }


}

final class EpisodeSnapshot: @unchecked Sendable, Hashable {
    let store: PodcastCatalog
    let id: String
    let count: Int
    let latest: Date?
    fileprivate init(store: PodcastCatalog, id: String, count: Int, latest: Date?) {
        self.store = store; self.id = id; self.count = count; self.latest = latest
    }
    static func == (lhs: EpisodeSnapshot, rhs: EpisodeSnapshot) -> Bool { lhs.id == rhs.id && lhs.store.url == rhs.store.url }
    func hash(into hasher: inout Hasher) { hasher.combine(store.url); hasher.combine(id) }
    func page(newest: Bool? = nil, reverseTies: Bool = false, offset: Int = 0, limit: Int = 100) throws -> [Episode] {
        try store.page(id, newest: newest, reverseTies: reverseTies, offset: offset, limit: limit)
    }
    func episode(_ episodeID: String) throws -> Episode? { try store.episode(episodeID, in: id) }
    func ids() throws -> Set<String> { try store.ids(id) }
    func orderedIDs(newest: Bool) throws -> [String] { try store.orderedIDs(id, newest: newest) }
    func browseCount(excludingJSON: String) throws -> Int { try store.browseCount(id, excludingJSON: excludingJSON) }
    func browsePage(newest: Bool, excludingJSON: String, offset: Int, limit: Int) throws -> [Episode] {
        try store.browsePage(id, newest: newest, excludingJSON: excludingJSON, offset: offset, limit: limit)
    }
    func all() throws -> [Episode] { try page(limit: count) }
}
#endif
