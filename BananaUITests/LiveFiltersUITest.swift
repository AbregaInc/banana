import XCTest

final class LiveFiltersUITest: XCTestCase {
    func testNotesUpdateFromTypingAndChipRemovalWithoutSubmission() {
        let app = XCUIApplication()
        app.launchArguments = ["--notes", "--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync(); app.launch()
        let query = app.textFields["filters.notes.query"]
        XCTAssertTrue(query.waitForExistence(timeout: 20))
        query.tap(); query.typeText("archived notes about standup")
        let archived = app.descendants(matching: .any)["notes.row.99A5F6E1-9D7D-4D98-A8EA-610EF6E13B03"].firstMatch
        XCTAssertTrue(archived.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Edit Archive: Archived"].exists)
        XCTAssertFalse(app.buttons["Apply filters"].exists)
        XCTAssertFalse(app.buttons["Interpret"].exists)
        app.buttons["Remove Archive: Archived"].tap()
        XCTAssertTrue(archived.exists)
        app.buttons["Clear filters"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notes.row.99A5F6E1-9D7D-4D98-A8EA-610EF6E13B01"].firstMatch.waitForExistence(timeout: 5))
    }

    func testWorkoutsUpdateWithoutReturnOrApply() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "workouts", "--dummy-health", "--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync(); app.launch()
        let own = app.textFields["filters.workouts.query"], shared = app.textFields["shell.field"]
        XCTAssertTrue(waitUntil(timeout: 20) { own.exists || shared.label == "Search workouts" }, app.debugDescription)
        let query = own.exists ? own : shared
        XCTAssertFalse(own.exists && shared.label == "Search workouts", "the page has one search field")
        query.tap(); query.typeText("workouts under 0 minutes")
        XCTAssertFalse(app.descendants(matching: .any)["shell.results"].exists, "the page itself shows what was found")
        XCTAssertTrue(app.buttons["Edit Minutes: Under 0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No matching workouts."].waitForExistence(timeout: 5) || app.staticTexts["No matching workouts"].exists)
        XCTAssertFalse(app.buttons["Apply filters"].exists)
        app.buttons["Remove Minutes: Under 0"].tap()
        XCTAssertFalse(app.buttons["Edit Minutes: Under 0"].exists)
    }

    func testNotesSearchFromTheShellFieldAndClearingShowsEveryNote() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--notes", "--tab", "notes", "--modules", "everything", "--disable-icloud",
                               "--no-space-sync", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync(); app.launch()
        let field = app.textFields["shell.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), app.debugDescription)
        try XCTSkipIf(app.textFields["filters.notes.query"].exists, "wide layouts keep the page's own field")
        XCTAssertEqual(field.label, "Search notes")
        field.tap(); field.typeText("archived notes about standup")
        let archived = app.descendants(matching: .any)["notes.row.99A5F6E1-9D7D-4D98-A8EA-610EF6E13B03"].firstMatch
        XCTAssertTrue(archived.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Edit Archive: Archived"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["shell.results"].exists, "the page itself shows what was found")
        XCTAssertTrue(app.buttons["shell.ask"].exists, "the words can still go to Banana")
        app.buttons["shell.field.clear"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notes.row.99A5F6E1-9D7D-4D98-A8EA-610EF6E13B01"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Edit Archive: Archived"].exists)
    }
}
