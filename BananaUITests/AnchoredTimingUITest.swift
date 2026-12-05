import XCTest

final class AnchoredTimingUITest: XCTestCase {
    func testTheEditorSaysWhenInWords() {
        let app = XCUIApplication()
        app.launchArguments = ["--wellness", "--wellness-taken", "--supplement-anchored-preview",
                               "--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()

        let summary = app.descendants(matching: .any)["timing.minutes"]
        var swipes = 0
        while !(summary.exists && summary.isHittable), swipes < 6 { app.swipeUp(); swipes += 1 }
        XCTAssertTrue(summary.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.staticTexts["timing.summary"].exists)

        let atATime = app.buttons["At a time"]
        var back = 0
        let bar = app.navigationBars["Edit"]
        while atATime.frame.minY < bar.frame.maxY + 8, back < 6 {
            app.swipeDown(velocity: .slow); back += 1
        }
        atATime.tap()
        XCTAssertFalse(summary.waitForExistence(timeout: 1), "back to a plain time")
    }
}
