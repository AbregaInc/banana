import XCTest

final class ContentUnderBarUITest: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String]) throws -> XCUIApplication {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad has the rail")
        let app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--no-hardware-keyboard"] + extra
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(waitUntil(timeout: 30) { self.control(app).exists }, app.debugDescription)
        return app
    }

    private func control(_ app: XCUIApplication) -> XCUIElement {
        let reply = app.buttons["shell.reply"].firstMatch
        return reply.exists ? reply : app.textFields["shell.field"].firstMatch
    }

    private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func displayBottom(_ app: XCUIApplication) -> CGFloat {
        app.windows.firstMatch.frame.maxY
    }

    func testTheMailListRunsToTheDisplaysBottomAndItsLastRowClearsTheBar() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let list = app.collectionViews[MailID.list].firstMatch
        XCTAssertTrue(list.cells.firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        let field = control(app)
        keep("mail-start")
        XCTAssertEqual(list.frame.maxY, displayBottom(app), accuracy: 1, "the list runs under the bar to the display's bottom edge")
        for _ in 0..<8 {
            list.swipeUp(velocity: .fast)
            if let last = list.cells.allElementsBoundByIndex.last, last.isHittable, last.frame.maxY <= field.frame.minY { break }
        }
        let last = try XCTUnwrap(list.cells.allElementsBoundByIndex.last)
        keep("mail-end")
        XCTAssertTrue(last.isHittable, app.debugDescription)
        XCTAssertLessThanOrEqual(last.frame.maxY, field.frame.minY, "the last row rests above the bar")
        XCTAssertGreaterThanOrEqual(last.frame.maxY, field.frame.minY - 2 * last.frame.height,
                                    "the last row rests beside the bar, with no empty screen below it")
    }

    func testThePlanGridRunsToTheDisplaysBottomAndItsLastHourClearsTheBar() throws {
        let app = try launch(["--tab", "plan", "-planMode", "day", "-mobileWeekLayout", "calendar",
                              "--calendar-viewport-audit", "-mobileDayScrollOffset", "0"])
        let grid = app.collectionViews["calendar.nativeDay.viewport"].firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 15), app.debugDescription)
        let field = control(app)
        let bar = app.descendants(matching: .any).matching(identifier: "shell.bar").firstMatch
        keep("plan-start")
        XCTAssertEqual(grid.frame.maxY, displayBottom(app), accuracy: 1, "the grid runs under the bar to the display's bottom edge")
        func endOfDayY() throws -> CGFloat {
            struct Position: Decodable {
                let contentHeight: CGFloat
                let y: CGFloat
            }
            let state = try XCTUnwrap(grid.value as? String)
            let position = try JSONDecoder().decode(Position.self, from: Data(state.utf8))
            return grid.frame.minY + position.contentHeight - position.y
        }
        var rest = try endOfDayY()
        for _ in 0..<6 {
            grid.swipeUp(velocity: .fast)
            let now = try endOfDayY()
            if now == rest { break }
            rest = now
        }
        keep("plan-end")
        XCTAssertLessThanOrEqual(rest, field.frame.minY + 1, "the last hour rests above the bar")
        XCTAssertGreaterThanOrEqual(rest, bar.frame.minY - 24, "the day ends beside the bar, with no empty screen below it")
    }

    private func colours(in picture: XCUIScreenshot, x: CGFloat, from top: CGFloat, to bottom: CGFloat) throws -> Set<UInt32> {
        let image = try XCTUnwrap(picture.image.cgImage)
        let scale = CGFloat(image.width) / picture.image.size.width
        let column = CGRect(x: (x * scale).rounded(), y: (top * scale).rounded(), width: 1,
                            height: ((bottom - top) * scale).rounded())
        let strip = try XCTUnwrap(image.cropping(to: column))
        var bytes = [UInt8](repeating: 0, count: strip.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: strip.height, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: strip.height))
        return Set(stride(from: 0, to: bytes.count, by: 4).map {
            UInt32(bytes[$0]) << 16 | UInt32(bytes[$0 + 1]) << 8 | UInt32(bytes[$0 + 2])
        })
    }

    func testAnOpenEmailShowsUnderTheBarDownToTheDisplaysBottomAndItsLastMessageClearsTheBar() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-open", "q3"])
        let email = app.descendants(matching: .any).matching(identifier: MailID.conversation).firstMatch
        XCTAssertTrue(email.waitForExistence(timeout: 15), app.debugDescription)
        let field = control(app)
        let bar = app.descendants(matching: .any).matching(identifier: "shell.bar").firstMatch
        keep("reader-start")
        let below = bar.frame.maxY + 8
        let end = displayBottom(app) - 2
        try XCTSkipIf(end - below < 4, "the bar reaches the display's bottom edge")
        let picture = app.windows.firstMatch.screenshot()
        let page = try colours(in: picture, x: bar.frame.minX / 4, from: below, to: end)
        let message = try colours(in: picture, x: bar.frame.minX + 24, from: below, to: end)
        func distance(_ one: UInt32, _ other: UInt32) -> Int {
            [16, 8, 0].map { abs(Int(one >> $0 & 0xFF) - Int(other >> $0 & 0xFF)) }.max() ?? 0
        }
        let apart = message.map { colour in page.map { distance(colour, $0) }.min() ?? 0 }.max() ?? 0
        XCTAssertGreaterThan(apart, 6, "a message shows under the bar down to the display's bottom edge")
        let closing = NSPredicate(format: "label CONTAINS %@", "chart that moved the most")
        func earliest() -> XCUIElement {
            let view = app.textViews.matching(closing).firstMatch
            return view.exists ? view : app.staticTexts.matching(closing).firstMatch
        }
        var bottom = CGFloat.greatestFiniteMagnitude
        for _ in 0..<8 {
            email.swipeUp(velocity: .fast)
            let text = earliest()
            guard text.exists else { continue }
            if text.frame.maxY == bottom { break }
            bottom = text.frame.maxY
        }
        keep("reader-end")
        XCTAssertLessThanOrEqual(bottom, field.frame.minY, "the last message's text rests above the bar")
    }
}
