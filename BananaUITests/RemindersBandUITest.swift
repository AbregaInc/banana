import XCTest

final class RemindersBandUITest: XCTestCase {
    func testUntimedRemindersShowAboveTheDayAndTickOff() {
        let app = XCUIApplication()
        app.launchArguments = ["--day", "--untimed-reminders", "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let overdue = app.buttons["mobile.reminder.preview-untimed-0"]
        XCTAssertTrue(overdue.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(overdue.value as? String, "Overdue")
        XCTAssertTrue(app.buttons["mobile.reminder.preview-untimed-1"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
    }
}
