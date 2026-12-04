import XCTest

final class DayBlockHeightUITest: XCTestCase {

    private func block(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "\(title),")).firstMatch
    }

    func testAShortEventDoesNotCoverTheNextOneAtAnyZoom() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["--day", "--back-to-back-sample", "--reset-day-scroll-offset",
                                "-planMode", "day", "-mobileWeekHourHeight", "56",
                                "-planNotificationsLater", "YES", "-planRemindersLater", "YES"]
        app.withoutSpaceSync()
        app.launch()
        let grid = app.calendarTimeGrid()
        XCTAssertTrue(grid.waitForExistence(timeout: 25))

        for (scale, zoom) in [(0.2, "zoomed out"), (4.0, "zoomed in")] {
            grid.pinch(withScale: scale, velocity: scale < 1 ? -1.5 : 1.5)
            _ = try revealCalendarButton("Blocker,", in: app, referenceLabelPattern: "3\\s*PM")
            _ = try revealCalendarButton("Swim,", in: app, referenceLabelPattern: "3\\s*PM")
            let blocker = block(app, "Blocker"), swim = block(app, "Swim")
            var previous: (blocker: CGRect, swim: CGRect)?
            XCTAssertTrue(waitUntil {
                guard blocker.exists, swim.exists else { return false }
                let frames = (blocker: blocker.frame, swim: swim.frame)
                defer { previous = frames }
                return previous?.blocker == frames.blocker && previous?.swim == frames.swim
            }, "Both event frames must settle \(zoom)")
            let frames = try XCTUnwrap(previous, "Both events must be visible \(zoom)")
            let overlap = frames.blocker.intersection(frames.swim)
            XCTAssertTrue(overlap.isNull || overlap.isEmpty || overlap.height <= 1,
                          "Blocker \(frames.blocker) must not cover Swim \(frames.swim) \(zoom)")
        }
    }
}
