import XCTest

final class AnchoredTimingUITest: XCTestCase {
    func testRecurringReminderWithoutTimeOffersDateOnly() {
        let app = XCUIApplication()
        app.launchArguments = ["--new-task", "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let schedule = app.switches["Schedule a time"].firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 20))
        if schedule.value as? String == "1" {
            schedule.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let recurrence = app.descendants(matching: .any)["task.recurrence"].firstMatch
        if !recurrence.isHittable { app.swipeUp() }
        recurrence.tap()
        app.buttons["Every day"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Date only"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["At a time"].exists)
        XCTAssertTrue(app.buttons["Relative"].exists)
        XCTAssertFalse(app.staticTexts["Due around"].exists)
    }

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
