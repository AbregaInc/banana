import XCTest

final class EventBesideUITest: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's width")
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func open(_ orientation: UIDeviceOrientation) -> (XCUIApplication, XCUIElement) {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "plan", "--plan", "-planMode", "day", "--open-event",
                               "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let title = app.staticTexts["Design review with Sam"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20), "the event didn't open\n\(app.debugDescription)")
        return (app, title)
    }

    func testOnItsSideTheEventOpensBesideTheDay() {
        let (app, title) = open(.landscapeLeft)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(title.frame.minX, window.width * 0.6, "the event isn't in a panel on the right")
        XCTAssertTrue(app.buttons["Day"].firstMatch.isHittable, "the day isn't still there beside it")
        let time = app.descendants(matching: .any)["eventDetail.time"].firstMatch
        let location = app.descendants(matching: .any)["eventDetail.location"].firstMatch
        let join = app.descendants(matching: .any)["eventDetail.join"].firstMatch
        let edit = app.descendants(matching: .any)["eventDetail.edit"].firstMatch
        let close = app.descendants(matching: .any)["sheet.close"].firstMatch
        XCTAssertTrue([time, location, join, edit, close].allSatisfy(\.isHittable))
        XCTAssertLessThan(title.frame.midY, time.frame.midY)
        XCTAssertLessThan(location.frame.midY, join.frame.midY)
        XCTAssertLessThan(join.frame.width, window.width * 0.2, "Join should stay fitted to its label")
        XCTAssertLessThan(edit.frame.midX, close.frame.midX)
        XCTAssertGreaterThanOrEqual(close.frame.width, 44)
        let planOptions = app.descendants(matching: .any)["mobile.week.more"].firstMatch
        let panel = app.descendants(matching: .any)["shell.details.panel"].firstMatch
        XCTAssertTrue(planOptions.isHittable)
        XCTAssertEqual(planOptions.label, "Plan options")
        XCTAssertGreaterThanOrEqual(panel.frame.minX - planOptions.frame.maxX, 4)
        let replies = ["Yes", "No", "Maybe"].map { app.buttons[$0].firstMatch }
        XCTAssertTrue(replies.allSatisfy(\.isHittable))
        XCTAssertEqual(replies[0].frame.height, replies[2].frame.height, accuracy: 2)
        XCTAssertEqual(replies[1].frame.height, replies[2].frame.height, accuracy: 2)
        let alertPrompt = app.buttons["plan.notifications.later"]
        if alertPrompt.isHittable { alertPrompt.tap() }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "event beside the day"
        attachment.lifetime = .keepAlways
        add(attachment)

        app.descendants(matching: .any)["sheet.close"].firstMatch.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: title)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, "Close didn't close the panel")
    }

    func testUprightTheEventOpensAsASheet() {
        let (app, title) = open(.portrait)
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(title.frame.minX, window.width * 0.5, "upright, the event should be a sheet, not a side panel")
        let join = app.descendants(matching: .any)["eventDetail.join"].firstMatch
        let location = app.descendants(matching: .any)["eventDetail.location"].firstMatch
        XCTAssertTrue(join.isHittable && location.isHittable)
        XCTAssertLessThan(location.frame.midY, join.frame.midY)
        XCTAssertLessThan(join.frame.width, window.width * 0.2)
        let edit = app.descendants(matching: .any)["eventDetail.edit"].firstMatch
        let close = app.descendants(matching: .any)["sheet.close"].firstMatch
        XCTAssertTrue(edit.isHittable && close.isHittable)
        XCTAssertLessThan(edit.frame.midX, close.frame.midX)
        XCTAssertGreaterThanOrEqual(close.frame.width, 44)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "iPad compact Details"
        image.lifetime = .keepAlways
        add(image)
    }
}
