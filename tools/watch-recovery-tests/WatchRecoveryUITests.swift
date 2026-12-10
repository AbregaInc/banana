import XCTest

final class WatchRecoveryUITests: XCTestCase {
    func testWorkoutPlaybackTargetsStayPutAsSpeedChanges() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.boris.banana.watchkitapp")
        app.launchArguments = ["--activeworkout", "--media-page"]
        app.launch()
        let speed = app.buttons["watch.speed"]
        let switchEpisode = app.buttons["watch.workout.switchEpisode"]
        let note = app.buttons["watch.workout.note"]
        XCTAssertTrue(speed.waitForExistence(timeout: 10) && speed.isHittable)
        XCTAssertTrue(switchEpisode.isHittable && note.isHittable)
        let frames = [speed.frame, switchEpisode.frame, note.frame]
        let initialSpeed = speed.label

        for _ in 0..<2 {
            let label = speed.label
            speed.tap()
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in speed.label != label }, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [changed], timeout: 5), .completed)
            XCTAssertEqual([speed.frame, switchEpisode.frame, note.frame], frames)
        }
        XCTAssertNotEqual(speed.label, initialSpeed)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Watch workout with fractional speed"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testInstalledWorkoutPicker() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.boris.banana.watchkitapp")
        app.activate()
        let start = app.buttons["Start Strength workout"]
        XCTAssertTrue(start.waitForExistence(timeout: 20), app.debugDescription)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "watch-installed-picker"
        screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testRecoveredStrengthControls() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.boris.banana.watchkitapp")
        app.activate()
        XCTAssertTrue(app.buttons["Start 30 second rest"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons["Start 1 minute rest"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "watch-recovered-strength"
        screenshot.lifetime = .keepAlways; add(screenshot)
    }
}
