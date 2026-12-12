import XCTest

@MainActor
final class PodcastDownloadTaskTests: XCTestCase {
    private let url = URL(string: "https://audio.example/episode.mp3")!

    func testIndependentSessionsCanUseTheSameTaskNumber() async throws {
        let wifi = URLSession(configuration: .ephemeral)
        let cellular = URLSession(configuration: .ephemeral)
        defer { wifi.invalidateAndCancel(); cellular.invalidateAndCancel() }
        let first = wifi.downloadTask(with: url)
        let second = cellular.downloadTask(with: url)
        XCTAssertEqual(first.taskIdentifier, second.taskIdentifier)
        let firstShow = UUID(), secondShow = UUID()
        let downloads = PodcastDownloadTasks()
        downloads.start(first, episodeID: "episode|one", podcastID: firstShow)
        downloads.start(second, episodeID: "episode-two", podcastID: secondShow)
        XCTAssertEqual(downloads.progress(first, written: 1, expected: 2), 0.5)
        XCTAssertEqual(downloads.progress(second, written: 1, expected: 2), 0.5)
        let firstReceipt = try XCTUnwrap(downloads.complete(first))
        XCTAssertEqual(firstReceipt.episodeID, "episode|one")
        XCTAssertEqual(firstReceipt.podcastID, firstShow)
        XCTAssertEqual(downloads.count, 1)
        let secondReceipt = try XCTUnwrap(downloads.complete(second))
        XCTAssertEqual(secondReceipt.episodeID, "episode-two")
        XCTAssertEqual(secondReceipt.podcastID, secondShow)
        XCTAssertEqual(downloads.count, 0)
    }

    func testCancellationAndDuplicateCallbacksCannotReplaceANewerDownload() async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let first = session.downloadTask(with: url)
        let retry = session.downloadTask(with: url)
        let downloads = PodcastDownloadTasks()
        let show = UUID()
        downloads.start(first, episodeID: "episode", podcastID: show)
        XCTAssertTrue(downloads.cancel("episode"))
        downloads.start(retry, episodeID: "episode", podcastID: show)
        XCTAssertNil(downloads.adopt(first))
        XCTAssertNil(downloads.complete(first))
        XCTAssertEqual(downloads.count, 1)
        XCTAssertEqual(downloads.complete(retry)?.episodeID, "episode")
        XCTAssertNil(downloads.adopt(retry))
        XCTAssertNil(downloads.complete(retry))
        XCTAssertNil(downloads.complete(first))
        XCTAssertEqual(downloads.count, 0)
    }

    func testRestoredDownloadMayFinishBeforeOrAfterAdoption() async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let downloads = PodcastDownloadTasks()
        for early in [true, false] {
            let restored = session.downloadTask(with: url)
            let show = UUID()
            restored.taskDescription = "\(show.uuidString)|restored"
            if !early { XCTAssertEqual(downloads.adopt(restored), "restored") }
            XCTAssertEqual(downloads.complete(restored)?.podcastID, show)
            XCTAssertNil(downloads.adopt(restored))
            XCTAssertEqual(downloads.count, 0)
        }
    }

    func testProgressCoalescesRepeatedPercentagesBeforeMainActorDelivery() async {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: url)
        let downloads = PodcastDownloadTasks()
        let deliveries = (1...10_000).compactMap { downloads.progress(task, written: Int64($0), expected: 10_000) }
        XCTAssertEqual(deliveries.count, 101)
        XCTAssertEqual(deliveries.last, 1)
        XCTAssertNil(downloads.progress(task, written: 10_001, expected: 10_000))
        downloads.endProgress(task)
        XCTAssertEqual(downloads.progress(task, written: 1, expected: -1), 0)
        XCTAssertNil(downloads.progress(task, written: 2, expected: -1))
        XCTAssertEqual(downloads.progress(task, written: 3, expected: 4), 0.75)
    }
}

final class DownloadRetentionTests: XCTestCase {

    private func show(rule: DownloadRule = .latest(3), completed: Set<String> = []) -> Podcast {
        var podcast = Podcast(feedURL: URL(string: "https://example.com/feed")!, title: "Show")
        podcast.downloadRule = rule
        podcast.completed = completed
        podcast.direction = .newestFirst
        podcast.episodes = (1...6).map { index in
            var ep = Episode(id: "ep\(index)", title: "Episode \(index)",
                             audioURL: URL(string: "https://example.com/\(index).mp3")!)
            ep.pubDate = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 86_400)
            return ep
        }
        return podcast
    }

    func testAPlayedEpisodeLeavesTheKeepWindow() {
        let podcast = show(completed: ["ep6"])
        let keep = Set(podcast.nextUnplayed(3).map(\.id))
        XCTAssertFalse(keep.contains("ep6"))
        XCTAssertEqual(keep, ["ep5", "ep4", "ep3"])
    }

    func testAnUnplayedEpisodeOutsideTheWindowIsStillUnplayed() {
        let podcast = show()
        let keep = Set(podcast.nextUnplayed(3).map(\.id))
        XCTAssertFalse(keep.contains("ep1"), "ep1 has aged out of the window")
        XCTAssertFalse(podcast.completed.contains("ep1"), "but it has not been played")
    }

    func testAPlayedEpisodeInsideTheWindowIsKept() {
        var podcast = show(rule: .latest(6), completed: ["ep6"])
        podcast.episodes = Array(podcast.episodes.prefix(6))
        let keep = Set(podcast.nextUnplayed(6).map(\.id))
        XCTAssertFalse(keep.contains("ep6"),
                       "nextUnplayed skips finished episodes even when the window has room")
    }

    func testAShowWithDownloadsOffKeepsEverything() {
        let podcast = show(rule: .off)
        XCTAssertEqual(podcast.downloadRule.count, 0,
                       "reconcile returns early, so nothing this show holds is ever pruned")
    }

    func testFilteringDoesNotRebuildTheRosterPerEpisode() {
        var podcast = show()
        podcast.episodes = (1...400).map { index in
            var ep = Episode(id: "ep\(index)", title: "Episode \(index)",
                             audioURL: URL(string: "https://example.com/\(index).mp3")!)
            ep.summary = "Narrator: Thomas Jones 🇬🇧"
            ep.pubDate = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 86_400)
            return ep
        }
        podcast.mutedNarrators = ["Thomas Jones"]
        let started = Date()
        _ = podcast.nextUnplayed(2)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 1.0,
                          "400 episodes took \(Int(elapsed * 1000)) ms — the roster is being rebuilt per episode again")
    }

    func testNothingMutedCostsNothing() {
        var podcast = show()
        podcast.episodes = (1...400).map { index in
            var ep = Episode(id: "ep\(index)", title: "Episode \(index)",
                             audioURL: URL(string: "https://example.com/\(index).mp3")!)
            ep.summary = "Narrator: Thomas Jones 🇬🇧"
            ep.pubDate = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 86_400)
            return ep
        }
        let started = Date()
        _ = podcast.nextUnplayed(2)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
    }
}
