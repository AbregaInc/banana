import XCTest

final class MailPagerFitUITest: XCTestCase {
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() {
        continueAfterFailure = true
    }

    override func tearDown() {
        turn(landscape: false)
        super.tearDown()
    }

    private func turn(landscape: Bool) {
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
    }

    private func launch(landscape: Bool, opening: String = "--mail-open") throws -> XCUIApplication {
        turn(landscape: landscape)
        let app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--disable-icloud", "--dummy-health", "--no-problem-reports",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--no-hardware-keyboard", "--tab", "mail", "--mail-fresh", opening, "q3"]
        app.withoutSpaceSync()
        app.launch()
        try XCTSkipUnless(settle(app, landscape: landscape), "this device stays upright")
        XCTAssertTrue(title(app).waitForExistence(timeout: 30), app.debugDescription)
        return app
    }

    private func launchPager(landscape: Bool) throws -> XCUIApplication {
        let app = try launch(landscape: landscape)
        try XCTSkipUnless(pager(app).waitForExistence(timeout: 5), "this layout steps between emails without a pager")
        return app
    }

    private func settle(_ app: XCUIApplication, landscape: Bool) -> Bool {
        let end = Date().addingTimeInterval(10)
        while Date() < end {
            let frame = app.windows.firstMatch.frame
            if frame.width > 0, (frame.width > frame.height) == landscape {
                Thread.sleep(forTimeInterval: 1.5)
                return true
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return false
    }

    private func title(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: MailID.conversationTitle).firstMatch
    }

    private func pager(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: MailID.pager).firstMatch
    }

    private func keep(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let folder = ProcessInfo.processInfo.environment["READING_SHOTS"] else { return }
        let url = URL(filePath: folder, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let tag = isPad ? "ipad-" : ""
        try? picture.pngRepresentation.write(to: url.appending(path: tag + name + ".png"))
    }

    private func spread(in app: XCUIApplication, x: CGFloat, from top: CGFloat, to bottom: CGFloat) throws -> Int {
        let shot = app.windows.firstMatch.screenshot().image
        let window = app.windows.firstMatch.frame
        let renderer = UIGraphicsImageRenderer(size: shot.size, format: {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return format
        }())
        let upright = try XCTUnwrap(renderer.image { _ in shot.draw(at: .zero) }.cgImage)
        let scale = CGFloat(upright.width) / window.width
        let column = CGRect(x: ((x - window.minX) * scale).rounded(), y: ((top - window.minY) * scale).rounded(),
                            width: 1, height: ((bottom - top) * scale).rounded())
        let strip = try XCTUnwrap(upright.cropping(to: column))
        var bytes = [UInt8](repeating: 0, count: strip.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: strip.height, bitsPerComponent: 8,
                                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: strip.height))
        let channels = (0..<3).map { channel in stride(from: channel, to: bytes.count, by: 4).map { Int(bytes[$0]) } }
        return channels.map { ($0.max() ?? 0) - ($0.min() ?? 0) }.max() ?? 0
    }

    private func expectOnlyTheOpenThread(_ app: XCUIApplication, _ moment: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let page = pager(app).frame
        let heading = title(app).frame
        XCTAssertGreaterThan(heading.width, 0, moment, file: file, line: line)
        let spread = try spread(in: app, x: page.maxX - 6, from: heading.minY, to: min(page.maxY, heading.maxY + 160))
        XCTAssertLessThanOrEqual(spread, 12, "\(moment): nothing of the next email shows at the right edge", file: file, line: line)
        XCTAssertGreaterThanOrEqual(heading.minX, page.minX, moment, file: file, line: line)
        XCTAssertLessThanOrEqual(heading.minX - page.minX, 140, "\(moment): the open email starts at the page's leading edge", file: file, line: line)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(heading.minX - window.minX, 14, "\(moment): the open email keeps its leading inset", file: file, line: line)
        if !isPad, window.width > window.height {
            XCTAssertGreaterThanOrEqual(heading.minX - window.minX, 40, "\(moment): the email clears the camera housing on its side", file: file, line: line)
        }
    }

    private func expectTheListBesideTheEmail(_ app: XCUIApplication, _ moment: String, file: StaticString = #filePath, line: UInt = #line) {
        let list = app.collectionViews[MailID.list].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10), "\(moment): the list stays", file: file, line: line)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(list.frame.width, 200, moment, file: file, line: line)
        XCTAssertGreaterThanOrEqual(list.frame.minX, window.minX, "\(moment): the list is on screen", file: file, line: line)
        XCTAssertLessThanOrEqual(list.frame.maxX, title(app).frame.minX, "\(moment): the email reads beside the list", file: file, line: line)
        XCTAssertLessThanOrEqual(title(app).frame.maxX, window.maxX, moment, file: file, line: line)
    }

    func testTurningAnOpenEmailOntoItsSideAndBackShowsOnlyThatEmail() throws {
        let app = try launchPager(landscape: false)
        keep("pager-portrait")
        try expectOnlyTheOpenThread(app, "upright")
        turn(landscape: true)
        try XCTSkipUnless(settle(app, landscape: true), "this device stays upright")
        keep("pager-turned-landscape")
        try expectOnlyTheOpenThread(app, "turned on its side")
        turn(landscape: false)
        XCTAssertTrue(settle(app, landscape: false))
        keep("pager-turned-back-portrait")
        try expectOnlyTheOpenThread(app, "turned back upright")
    }

    func testAnEmailOpenedOnItsSideFillsTheWidthAndASwipeStillTurnsThePage() throws {
        let app = try launchPager(landscape: true)
        keep("pager-opened-landscape")
        try expectOnlyTheOpenThread(app, "opened on its side")
        let start = title(app).frame.minX
        let page = pager(app)
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.55))
            .press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.55)))
        let next = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@",
                                                                       MailID.conversationTitle, "Invitation")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        keep("pager-landscape-next")
        XCTAssertEqual(title(app).frame.minX, start, accuracy: 1, "the next email lands where the first one stood")
        try expectOnlyTheOpenThread(app, "after a swipe")
    }

    func testTheIPadKeepsItsListBesideTheOpenEmailUprightAndOnItsSide() throws {
        try XCTSkipUnless(isPad, "the phone reads one email at a time")
        let app = try launch(landscape: false, opening: "--mail-cursor")
        keep("list-and-email-portrait")
        expectTheListBesideTheEmail(app, "upright")
        turn(landscape: true)
        try XCTSkipUnless(settle(app, landscape: true), "this device stays upright")
        keep("list-and-email-landscape")
        expectTheListBesideTheEmail(app, "turned on its side")
    }
}
