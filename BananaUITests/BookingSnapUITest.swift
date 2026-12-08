import XCTest

final class BookingSnapUITest: XCTestCase {

    private func shoot(_ name: String, drag: Bool, dy: CGFloat) {
        let app = XCUIApplication()
        app.launchArguments = ["--week", "--ui-audit", "--empty-create-grid-preview", "--modules", "everything",
                               "--reset-day-scroll-offset", "-mobileWeekHourHeight", "56", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        guard let viewport = app.calendarGridViewport() else { XCTFail("no visible time grid"); return }
        print("CREATE CANVAS: \(viewport)")

        if drag {
            let from = app.calendarPoint(in: viewport, y: 0.35)
            let to = app.calendarPoint(in: viewport, y: 0.52)
            from.press(forDuration: 0.8, thenDragTo: to)
        } else {
            app.calendarPoint(in: viewport, y: 0.35).tap()
        }
        XCTAssertTrue(app.textFields["event.title"].waitForExistence(timeout: 8),
                      "\(name): no composer opened, so there is no start time to check")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testATapOnTheGridOpensNothing() {
        let app = XCUIApplication()
        app.launchArguments = ["--week", "--ui-audit", "--empty-create-grid-preview", "--modules", "everything",
                               "--reset-day-scroll-offset", "-mobileWeekHourHeight", "56", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        guard let viewport = app.calendarGridViewport() else { XCTFail("no visible time grid"); return }
        print("CREATE CANVAS: \(viewport)")
        app.calendarPoint(in: viewport, y: 0.35).tap()
        XCTAssertFalse(app.textFields["event.title"].waitForExistence(timeout: 3))
    }

    func testDragSnap() { shoot("snap-drag", drag: true,  dy: 0.553) }
}
