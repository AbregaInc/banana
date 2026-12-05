import XCTest

final class AllDayCrowdedUITest: XCTestCase {
    private func launch(_ mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [mode, "--all-day-preview", "--all-day-crowded", "--disable-icloud", "--no-space-sync", "--ui-audit",
                               "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    func testTheWeekShowsWhatBlocksTheDayAndMoreOpensTheRest() {
        let app = launch("--week")
        let more = app.buttons["allDay.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(more.label, "4 more with no time")
        XCTAssertTrue(app.buttons["Out of office, all day, busy"].exists, "both Busy events are in the row")
        XCTAssertFalse(app.buttons["Bins out, all day, free"].exists)

        more.tap()
        XCTAssertTrue(app.buttons["Bins out, all day, free"].waitForExistence(timeout: 3), "the rest, a tap away")
        XCTAssertTrue(app.buttons["Rosh Hashanah, all day, free"].exists)
        XCTAssertFalse(app.otherElements["allDay.list"].buttons["Workout, no set time"].exists,
                       "routines must not be duplicated in the all-day overflow")
    }

    func testTheDayShowsEveryOneWithoutScrollingSideways() {
        let app = launch("--day")
        let last = app.buttons["Bins out, all day, free"]
        XCTAssertTrue(last.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(last.isHittable, "wrapped onto its own line, not past the edge")
        XCTAssertTrue(app.buttons["Out of office, all day, busy"].isHittable)
    }
}
