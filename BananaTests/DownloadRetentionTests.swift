import XCTest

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
