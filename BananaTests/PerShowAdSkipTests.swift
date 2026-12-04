import XCTest

final class PerShowAdSkipTests: XCTestCase {

    private func show(_ choice: Bool?) -> Podcast {
        var podcast = Podcast(feedURL: URL(string: "https://example.com/feed")!, title: "Test")
        podcast.skipsAdsAutomatically = choice
        return podcast
    }

    func testAShowWithNoChoiceFollowsTheGlobalSetting() {
        XCTAssertTrue(show(nil).skipsAds(defaultingTo: true))
        XCTAssertFalse(show(nil).skipsAds(defaultingTo: false))
    }

    func testAShowTurnedOffStaysOffWithTheMasterSwitchOn() {
        XCTAssertFalse(show(false).skipsAds(defaultingTo: true))
    }

    func testAShowTurnedOnStaysOnWithTheMasterSwitchOff() {
        XCTAssertTrue(show(true).skipsAds(defaultingTo: false))
    }

    func testACatalogueSavedBeforeThisFeatureDecodesAsFollowingTheDefault() throws {
        let json = """
        {"id":"\(UUID().uuidString)","feedURL":"https://example.com/feed","title":"Old","episodes":[]}
        """
        let decoded = try JSONDecoder().decode(Podcast.self, from: Data(json.utf8))
        XCTAssertNil(decoded.skipsAdsAutomatically)
        XCTAssertTrue(decoded.skipsAds(defaultingTo: true))
        XCTAssertFalse(decoded.skipsAds(defaultingTo: false))
    }

    func testTheChoiceSurvivesARoundTrip() throws {
        for choice in [nil, true, false] as [Bool?] {
            let data = try JSONEncoder().encode(show(choice))
            let back = try JSONDecoder().decode(Podcast.self, from: data)
            XCTAssertEqual(back.skipsAdsAutomatically, choice)
        }
    }
}
