import XCTest

final class WideWorkoutsUITest: XCTestCase {
    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func launch(showAllWorkouts: Bool = true) throws -> XCUIApplication {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the wide page is an iPad's")
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "workouts", "--dummy-health", "--disable-icloud", "--no-space-sync",
                               "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let showAll = app.buttons["workouts.showAll"]
        XCTAssertTrue(showAll.waitForExistence(timeout: 15))
        if showAllWorkouts { showAll.tap() }
        return app
    }

    private func yogaRow(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(identifier: "workouts.entry")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Yoga,")).firstMatch
    }

    func testShowAllKeepsItsPlaceWhilePagingAndToggling() throws {
        let app = try launch(showAllWorkouts: false)
        let all = app.buttons["workouts.showAll"]
        let previous = app.buttons["Previous week"]
        let next = app.buttons["Next week"]
        let today = app.buttons["dateLine.home"]
        let frames = [previous.frame, next.frame, all.frame]
        XCTAssertFalse(today.exists, today.debugDescription)

        previous.tap()
        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertEqual([previous.frame, next.frame, all.frame], frames)
        all.tap()
        XCTAssertTrue(waitUntil { all.label == "Show week" && !today.exists }, "\(all.label), \(today.debugDescription)")
        XCTAssertEqual([previous.frame, next.frame, all.frame], frames)
    }

    func testEmptyResultsReplaceTotalsAndClearingRestoresThem() throws {
        let app = try launch()
        let summary = app.descendants(matching: .any).matching(identifier: "workouts.summaryStrip").firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 15))
        let own = app.textFields["filters.workouts.query"]
        let query = own.exists ? own : app.textFields["shell.field"]
        query.tap()
        query.typeText("workouts under 0 minutes")
        XCTAssertTrue(app.staticTexts["No matching workouts"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { !summary.exists })
        app.buttons["Remove Minutes: Under 0"].tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
    }

    func testThePlaceIsKept() throws {
        let app = try launch()
        let row = yogaRow(app)
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        row.tap()
        let detail = app.descendants(matching: .any)["workout.healthOnly"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)

        XCUIDevice.shared.press(.home)
        waitUntil(timeout: 6) { app.state != .runningForeground }
        app.activate()
        XCTAssertTrue(detail.waitForExistence(timeout: 12), "the wide page forgot its place")
    }

    func testGuidedPlansAreOff() throws {
        let app = try launch()
        XCTAssertTrue(yogaRow(app).waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["workouts.guidedPlans"].exists)
    }

    func testAWorkoutThatIsOnlyInHealthOpens() throws {
        let app = try launch()
        let row = yogaRow(app)
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["workout.healthOnly"].waitForExistence(timeout: 5)
                      || app.staticTexts["Recorded outside Banana — no route, charts, or motion data to show."].waitForExistence(timeout: 2),
                      app.debugDescription)
    }

    func testDeletingAWorkoutCanBeUndone() throws {
        let app = try launch()
        let rows = app.buttons.matching(identifier: "workouts.entry")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let before = rows.count
        let delete = app.buttons["Delete workout"]
        for index in 0..<before where !delete.exists {
            let row = rows.element(boundBy: index)
            guard row.isHittable else { continue }
            row.press(forDuration: 1.2)
            if !delete.waitForExistence(timeout: 2) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.95)).tap()
                sleep(1)
            }
        }
        try XCTSkipUnless(delete.exists, "the sample has no workout Banana recorded")
        delete.tap()

        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "no question first: the toast is the way back")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertEqual(rows.count, before - 1, "gone from the list at once")
        undo.tap()
        expectation(for: NSPredicate(format: "count == %d", before), evaluatedWith: rows)
        waitForExpectations(timeout: 5)
    }
}
