import XCTest

final class AssistantAgendaUITest: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--assistant-test-navigation", "--assistant-reset",
                               "--disable-icloud", "--store-capture", "--design-capture", "--tab", "plan", "--plan",
                               "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.buttons["shell.ai"].waitForExistence(timeout: 25))
        return app
    }

    private func openChat(in app: XCUIApplication) {
        app.buttons["shell.ai"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.waitForExistence(timeout: 10))
    }

    private func ask(_ words: String, in app: XCUIApplication) {
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        input.tap()
        input.typeText(words)
        app.buttons["assistant.send"].tap()
    }

    func testDirectDayPlanReadsLikeAPlainReply() {
        let app = launch()
        openChat(in: app)
        ask("Show my day plan", in: app)
        let reply = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Project review", "8:00")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(reply.label.contains("Eastern Time"))
        XCTAssertTrue(app.buttons["Open Plan"].exists)
        capture(app, "Day plan as a plain reply")
    }

    func testReopeningALongChatStartsAtTheLatestReply() {
        let app = launch()
        openChat(in: app)
        func reply(_ turn: Int) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Local reply: Chat entry \(turn) ")).firstMatch
        }

        for turn in 1...8 {
            ask("Chat entry \(turn) about the project review and the next steps for our calendar.", in: app)
            XCTAssertTrue(reply(turn).waitForExistence(timeout: 10), app.debugDescription)
        }

        let messages = app.scrollViews["assistant.messages"]
        let first = reply(1)
        let latest = reply(8)
        func isInView(_ text: XCUIElement) -> Bool {
            text.exists && text.isHittable && messages.frame.contains(CGPoint(x: text.frame.midX, y: text.frame.midY))
        }

        XCTAssertTrue(isInView(latest))
        for _ in 0..<8 where !isInView(first) { messages.swipeDown() }
        XCTAssertTrue(isInView(first), "Earlier replies can be reached by scrolling up.")
        XCTAssertFalse(isInView(latest), "The test must leave the chat away from its latest reply.")

        app.buttons["sheet.close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["shell.ai"].waitForExistence(timeout: 10))
        openChat(in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { isInView(latest) }, "Reopening should show the last reply.")
        XCTAssertFalse(isInView(first))
        capture(app, "Reopened at the latest reply")
        for _ in 0..<8 where !isInView(first) { messages.swipeDown() }
        XCTAssertTrue(isInView(first), "Older replies can still be read after reopening.")
    }

    func testCalendarReadWithinAnotherRequestLeavesOnlyALocalizedReply() {
        let app = launch()
        openChat(in: app)
        ask("Compare my email with the calendar", in: app)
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
