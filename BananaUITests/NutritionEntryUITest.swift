import XCTest

final class NutritionEntryUITest: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "nutrition", "--store-capture", "--disable-icloud",
                               "--ui-audit", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    func testScanOpensTheSharedScanSheet() {
        let app = launch()
        XCTAssertTrue(app.plus("wellness.add").waitForExistence(timeout: 10), app.debugDescription)
        app.tapAddChoices("wellness.add")
        XCTAssertTrue(app.descendants(matching: .any)["page.add.list"].firstMatch.waitForExistence(timeout: 5))
        let scan = app.buttons["wellness.barcodeMeal"]
        XCTAssertTrue(scan.waitForExistence(timeout: 4), app.debugDescription)
        scan.tap()
        XCTAssertTrue(app.navigationBars["Scan package"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["scan.labelPhoto"].firstMatch.exists)
    }

    func testEnterByHandOpensABlankRowInTheSharedSheet() {
        let app = launch()
        XCTAssertTrue(app.plus("wellness.add").waitForExistence(timeout: 10), app.debugDescription)
        app.tapAddChoices("wellness.add")
        XCTAssertTrue(app.descendants(matching: .any)["page.add.list"].firstMatch.waitForExistence(timeout: 5))
        let byHand = app.buttons["wellness.manualMeal"]
        XCTAssertTrue(byHand.waitForExistence(timeout: 4), app.debugDescription)
        byHand.tap()
        let name = app.textFields["foodText.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5), "one blank row, open\n\(app.debugDescription)")
        XCTAssertTrue(app.descendants(matching: .any)["foodText.editor"].exists)
    }
}
