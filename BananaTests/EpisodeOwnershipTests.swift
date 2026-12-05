import XCTest

/// Security audit run-1 (26 Oct 2026): a feed's episode ids are the keys of the shared per-episode
/// stores, so a second show cannot bring an id another show already holds.
final class EpisodeOwnershipTests: XCTestCase {
    private func show(_ feed: String, ids: [String]) -> Podcast {
        var podcast = Podcast(feedURL: URL(string: feed)!, title: feed)
        podcast.episodes = ids.map { Episode(id: $0, title: $0, audioURL: URL(string: "https://cdn.example/\($0).mp3")!) }
        return podcast
    }

    func testAnotherShowsIdsAreLeftOut() throws {
        let others = [show("https://a.example/feed", ids: ["shared-guid", "a-2"]), show("https://b.example/feed", ids: ["b-1"])]
        let incoming = show("https://c.example/feed", ids: ["shared-guid", "c-2", "b-1", "c-4"]).episodes
        let owned = try EpisodeOwnership.unclaimed(incoming, feedURL: URL(string: "https://c.example/feed")!, among: others)
        XCTAssertEqual(owned.kept.map(\.id), ["c-2", "c-4"])
        XCTAssertEqual(owned.dropped, 2)
    }

    func testAShowKeepsItsOwnIdsOnRefresh() throws {
        let mine = show("https://a.example/feed", ids: ["a-1", "a-2"])
        let others = [mine, show("https://b.example/feed", ids: ["b-1"])]
        let refreshed = show("https://a.example/feed", ids: ["a-1", "a-2", "a-3"]).episodes
        let owned = try EpisodeOwnership.unclaimed(refreshed, feedURL: mine.feedURL, among: others)
        XCTAssertEqual(owned.kept.map(\.id), ["a-1", "a-2", "a-3"])
        XCTAssertEqual(owned.dropped, 0)
    }

    func testAnIdHeldOnlyInAnotherShowsProgressIsStillTheirs() throws {
        var a = show("https://a.example/feed", ids: ["a-1"])
        a.positions["aged-out"] = 120
        a.completed.insert("finished-long-ago")
        let incoming = show("https://c.example/feed", ids: ["aged-out", "finished-long-ago", "c-1"]).episodes
        let owned = try EpisodeOwnership.unclaimed(incoming, feedURL: URL(string: "https://c.example/feed")!, among: [a])
        XCTAssertEqual(owned.kept.map(\.id), ["c-1"])
        XCTAssertEqual(owned.dropped, 2)
    }

    func testNoOtherShowsMeansNothingIsDropped() throws {
        let incoming = show("https://a.example/feed", ids: ["a-1"]).episodes
        let owned = try EpisodeOwnership.unclaimed(incoming, feedURL: URL(string: "https://a.example/feed")!, among: [])
        XCTAssertEqual(owned.kept.count, 1)
        XCTAssertEqual(owned.dropped, 0)
    }
    func testStagedFeedsHoldClaimsUntilPublicationOrCancellation() {
        let a = show("https://a.example/feed", ids: ["shared", "one"])
        let b = show("https://b.example/feed", ids: ["shared", "two"])
        var reservations = EpisodeReservations()
        let first = reservations.reserve(a.episodes, for: a.feedURL)
        let second = reservations.reserve(b.episodes, for: b.feedURL)
        XCTAssertEqual(second.kept.map(\.id), ["two"])
        reservations.release(first.claim)
        XCTAssertEqual(reservations.reserve(b.episodes, for: b.feedURL).kept.map(\.id), ["shared", "two"])
    }

}
