import XCTest

final class SnapshotPersistenceTests: XCTestCase {
    func testDecodedPathsPreserveRootAndNormalizeDirectoryAndRouteBoundaries() throws {
        let folder = URL(filePath: "/tmp/review folder/", directoryHint: .isDirectory)
        XCTAssertEqual(folder.decodedPathWithoutTrailingSlashes, "/tmp/review folder")
        let child = folder.appending(path: "a/b.json")
        XCTAssertTrue(child.decodedPathWithoutTrailingSlashes.hasPrefix(folder.decodedPathWithoutTrailingSlashes + "/"))
        let sibling = URL(filePath: "/tmp/review folder 2/a.json")
        XCTAssertFalse(sibling.decodedPathWithoutTrailingSlashes.hasPrefix(folder.decodedPathWithoutTrailingSlashes + "/"))
        for (route, expected) in [("", ""), ("/", "/"), ("//", "/"), ("/a//", "/a"),
                                  ("/a%20b/move/?q=1", "/a b/move"), ("/a%2F", "/a")] {
            let url = try XCTUnwrap(URL(string: "https://plan.example" + route))
            XCTAssertEqual(url.decodedPathWithoutTrailingSlashes, expected)
        }
    }

    private func makeTempDirectory(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testListenHistory_oneCorruptEventAmongSeveralLoadsTheGoodOnesAndReportsDroppedCount() throws {
        let dir = try makeTempDirectory("ListenHistory")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listen_history.json")
        let json = """
        [
            {"id":"11111111-1111-1111-1111-111111111111","podcastTitle":"Acquired"},
            {"id":"22222222-2222-2222-2222-222222222222","podcastTitle":"Corrupt","lat":"oops"},
            {"id":"33333333-3333-3333-3333-333333333333","podcastTitle":"Complex Systems"}
        ]
        """
        try Data(json.utf8).write(to: url)

        guard case let .loaded(lossy) = SnapshotLoader.load(from: url, as: LossyArray<ListenEvent>.self) else {
            return XCTFail("expected .loaded")
        }
        XCTAssertEqual(lossy.elements.map(\.podcastTitle).sorted(), ["Acquired", "Complex Systems"])
        XCTAssertEqual(lossy.droppedCount, 1)
    }

    func testListenHistory_completelyUnparseableFileIsQuarantinedAndLeftIntact() throws {
        let dir = try makeTempDirectory("ListenHistory")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("listen_history.json")
        let garbage = Data("definitely not { valid json [".utf8)
        try garbage.write(to: url)

        let result = SnapshotLoader.load(from: url, as: LossyArray<ListenEvent>.self)
        guard case let .corrupt(_, quarantinedTo) = result else {
            return XCTFail("expected .corrupt, got \(result)")
        }
        let quarantineURL = try XCTUnwrap(quarantinedTo, "a writable temp dir must produce a quarantine copy")
        XCTAssertNotEqual(quarantineURL, url)
        XCTAssertEqual(try Data(contentsOf: url), garbage, "the original file must be left untouched")
        XCTAssertEqual(try Data(contentsOf: quarantineURL), garbage, "the quarantine copy must match byte-for-byte")
    }

    func testListenHistory_eventMissingANewlyAddedKeyStillLoads() throws {
        let json = """
        [{"id":"11111111-1111-1111-1111-111111111111"}]
        """
        let lossy = try JSONDecoder().decode(LossyArray<ListenEvent>.self, from: Data(json.utf8))

        XCTAssertEqual(lossy.elements.count, 1)
        XCTAssertEqual(lossy.droppedCount, 0)
        XCTAssertEqual(lossy.elements.first?.routePointCount, 0)
        XCTAssertEqual(lossy.elements.first?.podcastTitle, "")
    }

    func testListenHistory_missingFileIsEmptyNotAnError() throws {
        let dir = try makeTempDirectory("ListenHistory")
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = SnapshotLoader.load(from: dir.appendingPathComponent("listen_history.json"),
                                          as: LossyArray<ListenEvent>.self)
        guard case .empty = result else {
            return XCTFail("expected .empty for a brand-new install, got \(result)")
        }
    }

    func testPodcastLibrary_oneCorruptPodcastAmongSeveralLoadsTheGoodOnesAndReportsDroppedCount() throws {
        let dir = try makeTempDirectory("PodcastLibrary")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("podcasts.json")
        let json = """
        [
            {"id":"11111111-1111-1111-1111-111111111111","feedURL":"https://example.com/a.xml","title":"Acquired"},
            {"id":"22222222-2222-2222-2222-222222222222","title":"Corrupt, no feed URL"},
            {"id":"33333333-3333-3333-3333-333333333333","feedURL":"https://example.com/c.xml","title":"Complex Systems"}
        ]
        """
        try Data(json.utf8).write(to: url)

        guard case let .loaded(lossy) = SnapshotLoader.load(from: url, as: LossyArray<Podcast>.self) else {
            return XCTFail("expected .loaded")
        }
        XCTAssertEqual(lossy.elements.map(\.title).sorted(), ["Acquired", "Complex Systems"])
        XCTAssertEqual(lossy.droppedCount, 1)
    }

    func testPodcastLibrary_completelyUnparseableFileIsQuarantinedAndLeftIntact() throws {
        let dir = try makeTempDirectory("PodcastLibrary")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("podcasts.json")
        let garbage = Data("{not valid json at all".utf8)
        try garbage.write(to: url)

        let result = SnapshotLoader.load(from: url, as: LossyArray<Podcast>.self)
        guard case let .corrupt(_, quarantinedTo) = result else {
            return XCTFail("expected .corrupt, got \(result)")
        }
        let quarantineURL = try XCTUnwrap(quarantinedTo, "a writable temp dir must produce a quarantine copy")
        XCTAssertNotEqual(quarantineURL, url)
        XCTAssertEqual(try Data(contentsOf: url), garbage, "the original file must be left untouched")
        XCTAssertEqual(try Data(contentsOf: quarantineURL), garbage, "the quarantine copy must match byte-for-byte")
    }

    func testPodcastLibrary_podcastMissingANewlyAddedKeyStillLoads() throws {
        let json = """
        [{"id":"11111111-1111-1111-1111-111111111111","feedURL":"https://example.com/a.xml","title":"Acquired"}]
        """
        let lossy = try JSONDecoder().decode(LossyArray<Podcast>.self, from: Data(json.utf8))

        XCTAssertEqual(lossy.elements.count, 1)
        XCTAssertEqual(lossy.droppedCount, 0)
        XCTAssertNil(lossy.elements.first?.watchAudioQuality)
        XCTAssertEqual(lossy.elements.first?.direction, .newestFirst)
        XCTAssertEqual(lossy.elements.first?.episodes, [])
    }

    func testPodcastLibrary_missingFileIsEmptyNotAnError() throws {
        let dir = try makeTempDirectory("PodcastLibrary")
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = SnapshotLoader.load(from: dir.appendingPathComponent("podcasts.json"),
                                          as: LossyArray<Podcast>.self)
        guard case .empty = result else {
            return XCTFail("expected .empty for a brand-new install, got \(result)")
        }
    }

    func testSnapshotPersistence_roundTripsDirectoryNamesWithSpacesAndMultiSegmentRelativePaths() throws {
        let root = try makeTempDirectory("Banana Pi Verification")
        defer { try? FileManager.default.removeItem(at: root) }
        let nestedDir = root.appending(path: "Banana Dev/Nested Store", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let url = root.appending(path: "Banana Dev/Nested Store/podcasts.json", directoryHint: .notDirectory)
        let json = """
        [{"id":"11111111-1111-1111-1111-111111111111","feedURL":"https://example.com/a.xml","title":"Acquired"}]
        """
        try HealthFileProtection.write(Data(json.utf8), to: url)

        XCTAssertTrue(url.path(percentEncoded: false).contains("Banana Pi Verification"))
        XCTAssertTrue(url.path(percentEncoded: false).contains("Banana Dev/Nested Store/podcasts.json"))
        XCTAssertFalse(url.path(percentEncoded: false).contains("%20"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        guard case let .loaded(lossy) = SnapshotLoader.load(from: url, as: LossyArray<Podcast>.self) else {
            return XCTFail("expected .loaded")
        }
        XCTAssertEqual(lossy.elements.map(\.title), ["Acquired"])
        XCTAssertEqual(lossy.droppedCount, 0)
    }
}
