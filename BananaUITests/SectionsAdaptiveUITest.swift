import XCTest

final class SectionsAdaptiveUITest: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--disable-icloud", "-onboardingCompleted", "YES"]
        app.launch()
        return app
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testWorkoutsPeriodControls() {
        let app = launch(["--review", "--dummy-health"])
        let month = app.buttons["Month"].firstMatch
        XCTAssertTrue(month.waitForExistence(timeout: 5))
        month.tap()
        app.buttons["Previous month"].tap()
        XCTAssertTrue(app.buttons["Next month"].isEnabled)
        capture("workouts-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height })
        XCTAssertTrue(app.buttons["Next month"].isHittable)
        app.buttons["Next month"].tap()
        XCTAssertFalse(app.buttons["Next month"].isEnabled)
        capture("workouts-landscape")
    }

    func testReviewSharesPeriodAndDateAndKeepsControlsStableAtLargeText() {
        let app = launch(["--review", "--dummy-health", "-reviewSpan", "week",
                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let period = app.descendants(matching: .any)["review.period"].firstMatch
        let previous = app.buttons["Previous week"]
        let next = app.buttons["Next week"]
        XCTAssertTrue(period.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(period.label.contains("This week"))
        XCTAssertTrue(previous.isHittable)
        XCTAssertGreaterThan(period.frame.height, 44)
        let previousFrame = previous.frame
        let nextFrame = next.frame
        capture("review-period-large-text")
        previous.tap()
        XCTAssertTrue(waitUntil { next.isEnabled })
        XCTAssertEqual(previous.frame, previousFrame)
        XCTAssertEqual(next.frame, nextFrame)
    }

    func testSleepAndTrends() {
        let app = launch(["--sleep"])
        XCTAssertTrue(app.staticTexts["Last night"].waitForExistence(timeout: 20))
        capture("sleep-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        capture("sleep-landscape")
        app.terminate()
        app.launchArguments = ["--trends", "--dummy-health", "--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES"]
        app.launch()
        XCTAssertTrue(app.navigationBars["All measures"].waitForExistence(timeout: 20))
        let heart = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Resting HR")).firstMatch
        XCTAssertTrue(heart.waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(app.navigationBars["All measures"].exists)
        capture("trends-landscape")
    }

    func testLibrarySelectionAndSettingsCategories() {
        let app = launch(["--library"])
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.podcast.")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let episodes = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Episodes (")).firstMatch
        XCTAssertTrue(episodes.waitForExistence(timeout: 8))
        capture("library-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(episodes.waitForExistence(timeout: 8))
        capture("library-landscape")
        app.terminate()
        app.launchArguments = ["--settings", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.launch()
        let workouts = app.staticTexts["Workouts"].firstMatch
        if workouts.waitForExistence(timeout: 5) {
            workouts.tap()
            XCTAssertTrue(app.staticTexts["Pool length"].waitForExistence(timeout: 5))
        } else {
            XCTAssertTrue(waitUntil(timeout: 20) {
                app.descendants(matching: .any)["settings.accounts"].firstMatch.exists
                    || app.descendants(matching: .any)["settings.page.accounts"].firstMatch.exists
            }, app.debugDescription)
        }
        capture("settings-landscape")
    }

    func testRoutinesControls() {
        let app = launch(["--routines"])
        XCTAssertTrue(app.buttons["routines.add"].waitForExistence(timeout: 20))
        capture("routines-portrait")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil {
            app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height
                && app.buttons["routines.add"].isHittable
        }, app.debugDescription)
        capture("routines-landscape")
    }
}
