import XCTest

final class AccountDataQuestionUITest: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testMovingFromTheAppStoreAppOffersToKeepTheData() {
        let alert = ask("--ask-data-owner")
        XCTAssertTrue(alert.buttons["Clear it"].exists)
        XCTAssertTrue(alert.buttons["Don\u{2019}t sync"].exists)
        alert.buttons["Keep it"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }

    func testAnotherAccountSaysWhatClearingLoses() {
        let alert = ask("--ask-clear-data")
        XCTAssertFalse(alert.buttons["Keep it"].exists)
        XCTAssertTrue(alert.buttons["Clear"].exists)
        alert.buttons["Don\u{2019}t sync"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
    }

    private func ask(_ question: String) -> XCUIElement {
        let app = XCUIApplication()
        app.launchArguments = [question, "--disable-icloud", "-onboardingCompleted", "YES"]
        app.launch()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 20))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = question
        shot.lifetime = .keepAlways
        add(shot)
        return alert
    }
}
