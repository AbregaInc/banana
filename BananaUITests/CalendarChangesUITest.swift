import XCTest

final class CalendarChangesUITest: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "the phone's editor and day")
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--store-capture", "--plan", "--tab", "plan", "-planMode", "day",
                               "--disable-icloud", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    private func text(_ app: XCUIApplication, startingWith prefix: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testARefusedDeleteIsKeptUntilRetriedOrDiscarded() throws {
        var app = XCUIApplication()
        app.launchArguments = ["--event-editor", "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let editor = app.navigationBars["Edit event"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
        let delete = app.buttons["Delete event"]
        for _ in 0..<6 where !(delete.exists && delete.isHittable) { app.swipeUp() }
        shot(app, "0-before-delete")
        delete.tap()
        let onlyThis = app.buttons["Delete this event only"]
        if onlyThis.waitForExistence(timeout: 3) { onlyThis.tap() }

        XCTAssertTrue(waitUntil(timeout: 2) { !editor.exists }, "the editor should close without waiting for Google")
        XCTAssertTrue(text(app, startingWith: "Deleted").waitForExistence(timeout: 2), app.debugDescription)
        shot(app, "1-pending-delete")

        let refused = text(app, startingWith: "Couldn\u{2019}t delete")
        XCTAssertTrue(refused.waitForExistence(timeout: 25), "Google's refusal should be said\n\(app.debugDescription)")
        shot(app, "2-refused-delete")

        app.terminate()
        app = launch()
        let barAfterRelaunch = app.buttons["calendar.moveRecovery"]
        XCTAssertTrue(barAfterRelaunch.waitForExistence(timeout: 25), "the refusal is kept across a relaunch")
        XCTAssertTrue(barAfterRelaunch.label.contains("not saved"), barAfterRelaunch.label)
        sleep(1)
        shot(app, "3-refused-after-relaunch")

        barAfterRelaunch.tap()
        XCTAssertTrue(app.navigationBars["Calendar Changes"].waitForExistence(timeout: 5), app.debugDescription)
        let discard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar.changeDiscard.'")).firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar.changeRetry.'")).firstMatch.exists)
        shot(app, "4-calendar-changes-sheet")

        discard.tap()
        let confirm = app.buttons["Discard change"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), app.debugDescription)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["No pending calendar changes."].waitForExistence(timeout: 3), app.debugDescription)
        shot(app, "5-discarded")
    }
}
