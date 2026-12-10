import XCTest

final class PlaybackTargetStabilityUITest: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-audit", "--disable-icloud", "-onboardingCompleted", "YES"] + arguments
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    func testPodcastSettingsKeepsItsPlaceWhenPlaybackPauses() {
        let app = launch(["--library-detail", "--sample-playing"])
        let playback = app.buttons["podcast.playback"]
        let settings = app.buttons["podcast.settings.button"]
        XCTAssertTrue(waitUntil(timeout: 10) { playback.exists && playback.label == "Pause episode" })
        XCTAssertTrue(settings.isHittable)
        let playingFrame = settings.frame

        playback.tap()
        XCTAssertTrue(waitUntil { playback.label == "Resume episode" })
        XCTAssertTrue(settings.isHittable)
        XCTAssertEqual(settings.frame, playingFrame)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Podcast settings"].waitForExistence(timeout: 5))
    }

    func testUndoKeepsThePlayerScrubberInPlace() {
        let app = launch(["--now-playing", "--skip-notice-preview"])
        let scrubber = app.sliders["player.scrubber"]
        let undo = app.buttons["adSkip.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10) && undo.isHittable)
        XCTAssertTrue(scrubber.isHittable)
        let before = scrubber.frame

        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        XCTAssertTrue(scrubber.isHittable)
        XCTAssertEqual(scrubber.frame, before)
    }
}
