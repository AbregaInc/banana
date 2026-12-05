import XCTest

final class TimeWheelTapUITest: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--new-calendar-event", "--redraw-churn", "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    func testTappingAnHourChoosesIt() throws {
        try tapAnHour(typingFirst: false)
    }

    func testTappingAnHourRightAfterTypingTheTitleChoosesIt() throws {
        try tapAnHour(typingFirst: true)
    }

    private func tapAnHour(typingFirst: Bool) throws {
        let app = launch()
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 8))
        if typingFirst {
            let title = app.textFields.firstMatch
            title.tap()
            title.typeText("Lunch")
            XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 3))
        }
        let starts = app.datePickers["Starts"]
        XCTAssertTrue(starts.waitForExistence(timeout: 4), app.debugDescription)
        let time = starts.buttons.matching(NSPredicate(format: "label CONTAINS ':'")).firstMatch
        let before = time.label
        time.tap()

        let hours = app.pickerWheels.element(boundBy: 0)
        XCTAssertTrue(hours.waitForExistence(timeout: 4), app.debugDescription)
        let hourBefore = hours.value as? String ?? ""
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "time picker open \(typingFirst ? "after typing" : "")"
        shot.lifetime = .keepAlways
        add(shot)
        if !typingFirst { sleep(1) }
        hours.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 64)).tap()
        let moved = NSPredicate(format: "value != %@", hourBefore)
        expectation(for: moved, evaluatedWith: hours)
        waitForExpectations(timeout: 3)
        sleep(1)
        XCTAssertNotEqual(hours.value as? String, hourBefore, "the tapped hour has to stay chosen")
        let hourAfter = hours.value as? String ?? ""

        app.navigationBars["New event"].tap()
        let after = starts.buttons.matching(NSPredicate(format: "label CONTAINS ':'")).firstMatch
        let changed = NSPredicate(format: "label != %@", before)
        expectation(for: changed, evaluatedWith: after)
        waitForExpectations(timeout: 3)
        print("TIMEDEBUG \(before) → \(after.label) (wheel \(hourBefore) → \(hourAfter))")
    }
}
