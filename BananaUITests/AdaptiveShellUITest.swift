import XCTest

final class AdaptiveShellUITest: XCTestCase {

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--dummy-health"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.buttons["shell.page.plan"].waitForExistence(timeout: 30)
                      || app.buttons["shell.switcher"].waitForExistence(timeout: 5), app.debugDescription)
        return app
    }

    func testTheRailOrSwitcherShowsTheRightPages() throws {
        let app = launch()
        if app.buttons["shell.switcher"].exists { app.buttons["shell.switcher"].tap() }
        for page in ["plan", "body", "notes", "library", "review", "settings"] {
            XCTAssertTrue(app.buttons["shell.page.\(page)"].waitForExistence(timeout: 5), "\(page) missing")
        }
        for gone in ["Sleep", "Trends"] {
            XCTAssertFalse(app.buttons[gone].firstMatch.exists, "\(gone) is back as a page")
        }
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the tab bar is gone")
        app.buttons["shell.page.review"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["review.fitness"].firstMatch.waitForExistence(timeout: 10),
                      "Review didn't open")
    }
}
