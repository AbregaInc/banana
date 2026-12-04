import XCTest

final class DayPinchTapUITest: XCTestCase {

    private func block(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "\(title),")).firstMatch
    }

    func testAPinchOnACueZoomsWithoutOpeningIt() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["--day", "-planMode", "day", "--ui-audit", "--disable-icloud", "--reset-day-scroll-offset"]
        app.withoutSpaceSync()
        app.launch()
        var focus = try revealCalendarButton("Wake", in: app)
        let editor = app.descendants(matching: .any).matching(identifier: "cueSheet.time").firstMatch

        focus.tap()
        if !editor.waitForExistence(timeout: 5) { print("TREE-START\n\(app.debugDescription)\nTREE-END") }
        XCTAssertTrue(editor.exists, "tapping the cue should open it")
        app.buttons["sheet.close"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))

        for scale in [1.6, 0.7, 1.4] {
            focus = try revealCalendarButton("Wake", in: app)
            focus.pinch(withScale: scale, velocity: scale > 1 ? 1.2 : -1.2)
            XCTAssertFalse(editor.exists, "a pinch on the cue opened it (scale \(scale))")
            if editor.exists { app.buttons["sheet.close"].tap() }
        }

        let focusAfter = try revealCalendarButton("Wake", in: app)
        focusAfter.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "a tap after zooming should open the cue")
    }
}
