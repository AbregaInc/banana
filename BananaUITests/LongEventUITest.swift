import XCTest

final class LongEventUITest: XCTestCase {
    private func launch(_ mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [mode, "--day-long-preview", "--disable-icloud", "--no-space-sync", "--ui-audit",
                               "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    private func check(_ mode: String) {
        let app = launch(mode)
        let copies = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Busy, from '"))
        XCTAssertTrue(copies.firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        guard let long = copies.allElementsBoundByIndex.first(where: \.isHittable) else {
            return XCTFail("no visible day shows the long event")
        }
        XCTAssertLessThan(long.frame.height, 60, "one line above the hours, not a column down the day")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "long-event\(mode)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testAMonthsLongEventSitsAboveTheWeek() { check("--week") }

    func testAMonthsLongEventSitsAboveTheDay() { check("--day") }
}
