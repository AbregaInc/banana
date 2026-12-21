import XCTest

final class EventGuestsUITest: XCTestCase {

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--guest-fixtures", "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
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

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    func testAGuestCanBeAddedToAnEventThatHasNone() {
        let app = launch(["--event-editor"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))
        XCTAssertEqual(element(app, "eventEditor.save").label, "Save")

        let field = element(app, "eventEditor.guestField")
        reveal(field, in: app)
        XCTAssertTrue(field.exists, "an event with no guests still has somewhere to add one")
        field.tap()
        field.typeText("alex@example.com")
        let pending = element(app, "event.guestPending")
        XCTAssertTrue(pending.waitForExistence(timeout: 4))
        XCTAssertEqual(element(app, "eventEditor.save").label, "Save")
        field.typeText("\n")
        XCTAssertTrue(pending.waitForNonExistence(timeout: 4))

        XCTAssertTrue(element(app, "eventEditor.guest.added").waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["alex@example.com"].exists)
        XCTAssertEqual(element(app, "eventEditor.save").label, "Save & Invite", "Save says an invitation goes out")
        keep(app, "guest added")
    }

    func testAGuestCanBePickedByName() {
        let app = launch(["--event-editor"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))
        let field = element(app, "eventEditor.guestField")
        reveal(field, in: app)
        field.tap()
        field.typeText("Sam")
        let suggestion = element(app, "eventEditor.guest.suggestion")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 4), "the people you meet are offered by name")
        suggestion.tap()
        XCTAssertTrue(element(app, "eventEditor.guest.added").waitForExistence(timeout: 4))
        XCTAssertEqual(element(app, "eventEditor.save").label, "Save & Invite")
    }

    func testANameThatIsNotAnAddressInvitesNobody() {
        let app = launch(["--event-editor"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))
        let field = element(app, "eventEditor.guestField")
        reveal(field, in: app)
        field.tap()
        field.typeText("zzyzx\n")
        XCTAssertFalse(element(app, "eventEditor.guest.added").waitForExistence(timeout: 2))
        XCTAssertEqual(element(app, "eventEditor.save").label, "Save")
    }

    func testAGuestCanBeTakenOffAndPutBack() {
        let app = launch(["--event-editor", "--event-editor-guests"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))

        let field = element(app, "eventEditor.guestField")
        reveal(field, in: app)
        let removes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove '"))
        XCTAssertEqual(removes.count, 2)
        XCTAssertTrue(app.staticTexts["Organizer"].exists)

        app.buttons["Remove Sam Rivera"].tap()
        XCTAssertTrue(app.staticTexts["Taken off when you save"].waitForExistence(timeout: 3))
        keep(app, "guest taken off")

        app.buttons["Keep Sam Rivera"].tap()
        XCTAssertFalse(app.staticTexts["Taken off when you save"].exists)
    }

    func testSomeoneElsesInvitationShowsItsGuestsWithoutControls() {
        let app = launch(["--event-editor", "--event-editor-invite"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))
        let guest = element(app, "eventEditor.guest")
        reveal(guest, in: app)
        XCTAssertTrue(guest.exists)
        XCTAssertFalse(element(app, "eventEditor.guestField").exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove '")).count, 0)
    }
}
