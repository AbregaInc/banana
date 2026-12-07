import XCTest

final class AssistantAgendaUITest: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func ask(_ words: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--assistant-test-navigation", "--assistant-reset",
                               "--disable-icloud", "--store-capture", "--design-capture", "--tab", "plan", "--plan",
                               "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let entry = app.buttons["shell.ai"]
        XCTAssertTrue(entry.waitForExistence(timeout: 25))
        entry.tap()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText(words)
        app.buttons["assistant.send"].tap()
        return app
    }

    func testDirectDayPlanOpensOnlyOnDemand() {
        let app = ask("Show my day plan")
        let toggle = app.descendants(matching: .any)["assistant.agenda.toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)
        let openPlan = app.buttons["Open Plan"]
        XCTAssertFalse(openPlan.exists)
        capture(app, "Collapsed day plan")

        toggle.tap()
        XCTAssertTrue(openPlan.waitForExistence(timeout: 5), app.debugDescription)
        let event = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Project review", "8:00")).firstMatch
        XCTAssertTrue(event.exists, app.debugDescription)
        capture(app, "Expanded day plan with Eastern times")
    }

    func testCalendarReadWithinAnotherRequestLeavesOnlyALocalizedReply() {
        let app = ask("Compare my email with the calendar")
        let reply = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Project review is at 8:00 AM EST")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["assistant.agenda"].exists)
        capture(app, "Contextual calendar answer in Eastern time")
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
