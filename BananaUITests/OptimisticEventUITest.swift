import XCTest

final class OptimisticEventUITest: XCTestCase {
    func testCreatedEventAppearsImmediately() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--plan", "--tab", "plan", "-planMode", "week",
                               "--disable-icloud", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let plus = app.plus("mobile.week.newEvent")
        XCTAssertTrue(plus.waitForExistence(timeout: 20), "no + menu")
        plus.tap()
        app.tapShellAddIfShown()
        XCTAssertTrue(app.descendants(matching: .any)["page.add.list"].firstMatch.waitForExistence(timeout: 5))
        let item = app.buttons["mobile.week.add.event"]
        XCTAssertTrue(item.waitForExistence(timeout: 6), "menu did not open")
        item.tap()
        let title = app.textFields["event.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), "composer did not open")
        title.tap()
        title.typeText("Optimistic test")

        app.buttons["Save"].firstMatch.tap()

        let closedFast = !app.textFields["event.title"].waitForExistence(timeout: 2)
        let drawn = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS 'Optimistic test'"))
            .firstMatch.waitForExistence(timeout: 5)
        let notSaved = app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS 'Not saved'")).firstMatch.exists
        print("OPTIMISTIC: composerClosedFast=\(closedFast) eventDrawn=\(drawn) stillUnsaved=\(notSaved)")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "after-save"; shot.lifetime = .keepAlways; add(shot)
        XCTAssertTrue(closedFast, "the composer should close without waiting for the write")
        XCTAssertTrue(drawn, "the event was not drawn straight after saving")
    }
}
