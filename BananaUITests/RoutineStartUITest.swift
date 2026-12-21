import XCTest

final class RoutineStartUITest: XCTestCase {

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    private func keep(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testWakeSettingsExplainImmediateChangesOnlyInsideTheEditor() {
        let app = launch(["--routines"])
        let wake = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Wake,")).firstMatch
        XCTAssertTrue(wake.waitForExistence(timeout: 8))
        wake.tap()
        let link = app.descendants(matching: .any)["routine.scheduleSettings"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let notice = app.staticTexts["schedule.routineScope"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.contains("immediately"))
        XCTAssertTrue(notice.label.contains("Canceling"))
        keep(app, "wake-settings-from-editor")
        app.navigationBars["Wake & bedtime"].buttons.firstMatch.tap()
        let cancel = app.buttons["sheet.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        app.staticTexts["Wake & bedtime"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Wakes you before your first meeting."].waitForExistence(timeout: 5))
        XCTAssertFalse(notice.exists)
        keep(app, "wake-settings-direct")
        XCTAssertFalse(app.staticTexts["Needs your home set above."].exists)
    }

    func testTheRoutinesScreenSaysWhatEachKindDoes() {
        let app = launch(["--routines"])
        XCTAssertTrue(app.staticTexts["Wake & bedtime"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'start when you press Start'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["SCHEDULED"].exists)
        XCTAssertFalse(app.staticTexts["NUDGE"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'notification'")).firstMatch.exists)
    }

    func testARoutineWithNothingToPlayHasNoStartButton() {
        let app = launch(["--routines"])
        XCTAssertTrue(app.staticTexts["Wake & bedtime"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Start Wake"].exists)
        XCTAssertFalse(app.buttons["Start Commute"].exists)
    }

    func testAManualRoutineStartsFromItsRow() {
        let app = launch(["--routines", "--routine-start-sample"])
        XCTAssertTrue(app.staticTexts["Wake & bedtime"].waitForExistence(timeout: 8))
        let start = app.buttons["Start Wind down walk"]
        for _ in 0..<5 where !(start.exists && start.isHittable) { app.swipeUp() }
        XCTAssertTrue(start.waitForExistence(timeout: 6), "a Manual routine had no button anywhere")
        start.tap()
        XCTAssertTrue(app.staticTexts["Started Wind down walk"].waitForExistence(timeout: 5))
        keep(app, "routine started")
    }
}
