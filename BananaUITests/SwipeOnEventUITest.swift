import XCTest

final class SwipeOnEventUITest: XCTestCase {

    private func launch(_ mode: String) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += [mode == "Day" ? "--day" : "--week", "-planMode", mode.lowercased(), "--ui-audit", "--disable-icloud", "--reset-day-scroll-offset"]
        app.withoutSpaceSync()
        app.launch()
        let button = app.buttons[mode]
        if button.waitForExistence(timeout: 25) { button.tap() }
        return app
    }

    private func block(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Wind down'")).firstMatch
    }

    private func editorOpened(_ app: XCUIApplication, within timeout: TimeInterval) -> Bool {
        app.navigationBars["Wind down"].waitForExistence(timeout: timeout)
    }

    func testWindDownEditorCancellationAfterScrolling() throws {
        let app = launch("Day")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try revealCalendarButton("Wind down", in: app).tap()
        XCTAssertTrue(editorOpened(app, within: 5))
        let edit = app.buttons["Edit Wind down…"].firstMatch
        if !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let cancel = app.buttons["sheet.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        let delete = app.buttons["Delete"].firstMatch
        for _ in 0..<5 where !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.isHittable)
        for index in 1...2 {
            Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(cancel.isEnabled && cancel.isHittable)
            XCTAssertTrue(app.buttons["Save"].firstMatch.isHittable)
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "wind-down-toolbar-\(index)"
            capture.lifetime = .keepAlways
            add(capture)
        }
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    }

    func testSwipingFromABlockTurnsThePageWithoutOpeningIt() throws {
        let app = launch("Day")
        var windDown = try revealCalendarButton("Wind down", in: app)

        windDown.tap()
        XCTAssertTrue(editorOpened(app, within: 5), "tapping the block didn't open it")
        app.buttons["sheet.close"].tap()
        windDown = try revealCalendarButton("Wind down", in: app)

        let title = app.descendants(matching: .any)["mobile.day.title"].firstMatch
        let dayBefore = title.exists ? title.label : ""
        let start = windDown.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let end = start.withOffset(CGVector(dx: -220, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end)

        XCTAssertFalse(editorOpened(app, within: 2.5), "the swipe opened the block it started on")
        XCTAssertNotEqual(title.label, dayBefore, "the swipe didn't change the day")
    }

    func testScrollingTheWeekFromABlockDoesNotOpenIt() throws {
        let app = launch("Week")
        let windDown = try revealCalendarButton("Wind down", in: app)
        let start = windDown.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -200, dy: 0)))
        XCTAssertFalse(editorOpened(app, within: 2.5), "scrolling the week opened the block it started on")
    }
}
