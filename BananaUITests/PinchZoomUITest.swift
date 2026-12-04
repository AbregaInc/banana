import XCTest

final class PinchZoomUITest: XCTestCase {

    private struct HourLabel {
        var hour: String
        var y: CGFloat
    }

    private func hourLabels(_ app: XCUIApplication, in grid: XCUIElement) -> [HourLabel] {
        let predicate = NSPredicate(format: "label MATCHES %@", "^[0-9]{1,2}.(AM|PM)$")
        let visible = grid.frame
        return app.staticTexts.matching(predicate).allElementsBoundByIndex
            .map { HourLabel(hour: $0.label, y: $0.frame.midY) }
            .filter { $0.y > visible.minY + 8 && $0.y < visible.maxY - 8 }
            .sorted { $0.y < $1.y }
    }

    func testPinchingTheDayZoomsAroundTheFingers() throws {
        try pinchZoomsAroundTheFingers(mode: "Day")
    }

    func testPinchingTheWeekZoomsAroundTheFingers() throws {
        try pinchZoomsAroundTheFingers(mode: "Week")
    }

    private func pinchZoomsAroundTheFingers(mode: String) throws {
        let app = XCUIApplication()
        app.launchArguments += [mode == "Day" ? "--day" : "--week"]
        app.launchArguments += ["-mobileWeekHourHeight", "56", "-planMode", mode.lowercased()]
        app.withoutSpaceSync()
        app.launch()
        let grid = app.calendarTimeGrid()
        XCTAssertTrue(grid.waitForExistence(timeout: 25))
        XCTAssertTrue(waitUntil { self.hourLabels(app, in: grid).count >= 3 })
        grid.pinch(withScale: 0.3, velocity: -1.5)
        XCTAssertTrue(waitUntil { self.hourLabels(app, in: grid).count >= 3 })

        let before = hourLabels(app, in: grid)
        if before.count < 3 {
            let dump = XCTAttachment(string: app.debugDescription)
            dump.name = "tree"; dump.lifetime = .keepAlways; add(dump)
            print("TREE-START\n\(app.debugDescription)\nTREE-END")
        }
        guard before.count >= 3 else { return XCTFail("hour labels should be on screen") }
        let hourBefore = before[1].y - before[0].y

        grid.pinch(withScale: 1.8, velocity: 1.5)
        XCTAssertTrue(waitUntil {
            let labels = self.hourLabels(app, in: grid)
            return labels.count >= 2 && labels[1].y - labels[0].y > hourBefore * 1.2
        })

        let after = hourLabels(app, in: grid)
        guard after.count >= 2 else { return XCTFail("hour labels should still be on screen") }
        let hourAfter = after[1].y - after[0].y
        XCTAssertGreaterThan(hourAfter, hourBefore * 1.2, "the pinch should have made the hours taller")

        let scale = hourAfter / hourBefore
        let fixed: [CGFloat] = after.compactMap { later in
            guard let earlier = before.first(where: { $0.hour == later.hour }) else { return nil }
            return (later.y - scale * earlier.y) / (1 - scale)
        }
        guard !fixed.isEmpty else { return XCTFail("the hours that were on screen scrolled away") }
        let point = fixed.reduce(0, +) / CGFloat(fixed.count)
        for value in fixed {
            XCTAssertEqual(value, point, accuracy: 8, "the hours were still moving: \(fixed.map { Int($0) })")
        }
        let frame = grid.frame
        XCTAssertGreaterThan(point, frame.minY + frame.height / 3, "zoomed around a point near the top of the grid")
        XCTAssertLessThan(point, frame.minY + frame.height * 2 / 3, "zoomed around a point near the foot of the grid")
    }
}
