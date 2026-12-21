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

    func testPlayerSpeedMenuReadsFromSlowestToFastest() {
        let app = launch(["--now-playing"])
        let speed = app.buttons["player.speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 10))
        let initial = speed.label
        speed.tap()
        let labels = ["0.8×", "1×", "1.25×", "1.5×", "1.75×", "2×", "2.5×", "3×"]
        let choices = labels.map { app.buttons[$0].firstMatch }
        XCTAssertTrue(choices[0].waitForExistence(timeout: 5))
        for (a, b) in zip(choices, choices.dropFirst()) {
            XCTAssertLessThan(a.frame.midY, b.frame.midY)
        }
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "player-speed-order"
        picture.lifetime = .keepAlways
        add(picture)
        guard let index = labels.firstIndex(where: { initial == "Speed \($0)" }) else {
            return XCTFail("Unexpected selected speed: \(initial)")
        }
        choices[index].tap()
        XCTAssertEqual(speed.label, initial)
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
