import XCTest
import GRDB

final class PodcastCatalogTests: XCTestCase {
    private func fixture(_ count: Int = 1_003) -> Podcast {
        Podcast(feedURL: URL(string: "https://example.invalid/feed")!, title: "Paged", episodes: (0..<count).map { i in
            Episode(id: "e\(i)", title: "Episode \(i)", audioURL: URL(string: "https://example.invalid/\(i)")!,
                    pubDate: i % 19 == 0 ? nil : Date(timeIntervalSince1970: Double((i * 7919) % 91)),
                    summary: String(repeating: "Metadata ", count: 50))
        })
    }
    private func paths() throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PodcastCatalogTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory.appendingPathComponent("catalog.sqlite"), directory.appendingPathComponent("podcasts.json"))
    }

    func testMigrationPagesAndPlaybackOrder() throws {
        let (url, legacy) = try paths()
        let original = fixture()
        let data = try JSONEncoder().encode([original])
        try data.write(to: legacy)
        let store = try PodcastCatalog.open(at: url)
        var loaded = try XCTUnwrap(store.load(legacyURL: legacy).first)
        XCTAssertNotNil(loaded.episodeSnapshot)
        XCTAssertEqual(loaded.episodeCount, original.episodes.count)
        XCTAssertEqual(try Data(contentsOf: legacy), data, "Migration preserves the original")
        for direction in PlayDirection.allCases {
            loaded.direction = direction
            var expected = original; expected.direction = direction
            for offset in [0, 100, 1_000, 1_003] {
                XCTAssertEqual(try loaded.episodePage(offset: offset).map(\.id),
                               Array(expected.ordered().dropFirst(offset).prefix(100)).map(\.id))
            }
            loaded.completed = ["e1", "e2", "e3"]
            expected.completed = loaded.completed
            XCTAssertEqual(loaded.nextUnplayed(3), expected.nextUnplayed(3))
            XCTAssertEqual(loaded.nextEpisode(), expected.nextEpisode())
        }
        XCTAssertEqual(loaded.episode("e501"), original.episodes[501])
        XCTAssertNil(loaded.episode("missing"))
    }

    func testOwnershipConsidersOnlyTheOtherShowsActiveSnapshotAndRetainedProgress() throws {
        let (url, _) = try paths()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let catalog = try PodcastCatalog.open(at: url)
        let previous = try catalog.stage(fixture(5))
        var current = try catalog.stage(fixture(2))
        current.completed = ["e3"]
        let wanted = fixture(5).episodes
        let incoming = URL(string: "https://new.plan.example/feed")!
        let first = try EpisodeOwnership.unclaimed(wanted, feedURL: incoming, among: [current])
        XCTAssertEqual(first.kept.map(\.id), ["e2", "e4"])
        XCTAssertEqual(try EpisodeOwnership.unclaimed(wanted, feedURL: incoming, among: [previous]).dropped, 5)

        let queue = try DatabaseQueue(path: url.path)
        try queue.read { db in
            let sql = """
                EXPLAIN QUERY PLAN SELECT e.id,e.snapshot FROM json_each(?) w
                CROSS JOIN episodes e INDEXED BY episodeOwners ON e.id=w.value
                """
            let details = try Row.fetchAll(db, sql: sql, arguments: [#"["e2","e4"]"#])
                .map { $0["detail"] as String }.joined(separator: "\n")
            XCTAssertTrue(details.contains("SEARCH e USING COVERING INDEX episodeOwners (id=?)"), details)
        }
    }

    func testPlaybackAndDownloadsMatchMemoryAcrossListenedPrefixesAndResumes() throws {
        let (url, _) = try paths()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let catalog = try PodcastCatalog.open(at: url)
        var memory = fixture(160)
        var disk = try catalog.stage(memory)
        for direction in PlayDirection.allCases {
            memory.direction = direction
            disk.direction = direction
            let ids = memory.ordered().map(\.id)
            for listened in [Set(ids.suffix(50)), Set(ids.prefix(130)), Set(ids), Set<String>()] {
                memory.completed = listened
                disk.completed = listened
                for current in [nil, ids.first, ids.last, "missing"] {
                    memory.currentEpisodeID = current
                    disk.currentEpisodeID = current
                    XCTAssertEqual(disk.nextEpisode(), memory.nextEpisode())
                }
                for limit in [0, 1, 3, 75, 200] {
                    XCTAssertEqual(disk.nextUnplayed(limit), memory.nextUnplayed(limit))
                }
            }
        }
    }

    func testRefreshKeepsOldSnapshotReadableAndSettingsDoNotRewriteEpisodes() throws {
        let (url, legacy) = try paths()
        let store = try PodcastCatalog.open(at: url)
        _ = try store.load(legacyURL: legacy)
        let original = fixture(20)
        var saved = try XCTUnwrap(store.save([original]).first)
        let revision = saved.episodeRevision
        saved.speed = 1.5
        saved = try XCTUnwrap(store.save([saved]).first)
        XCTAssertEqual(saved.episodeRevision, revision)
        var refreshed = saved
        refreshed.episodes = Array(original.episodes.prefix(3))
        let fresh = try XCTUnwrap(store.save([refreshed]).first)
        try store.reclaimRetiredSnapshots()
        XCTAssertEqual(try saved.episodeSnapshot?.all(), original.episodes)
        XCTAssertEqual(fresh.episodeCount, 3)
        XCTAssertEqual(try store.load(legacyURL: legacy).first?.episodeCount, 3)
    }

    func testFailedCommitAndCorruptRestorePreserveWorkingCatalog() throws {
        let (url, legacy) = try paths()
        let store = try PodcastCatalog.open(at: url)
        _ = try store.load(legacyURL: legacy)
        let saved = try XCTUnwrap(store.save([fixture(12)]).first)
        XCTAssertThrowsError(try store.save([saved, saved]))
        XCTAssertEqual(try store.load(legacyURL: legacy).first?.episodeCount, 12)
        let corrupt = Data("[{broken]".utf8)
        try corrupt.write(to: legacy)
        XCTAssertThrowsError(try store.load(legacyURL: legacy, forceImport: true))
        XCTAssertEqual(try Data(contentsOf: legacy), corrupt)
        XCTAssertEqual(try saved.episodeSnapshot?.all().count, 12)
    }
}
