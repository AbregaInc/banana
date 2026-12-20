import XCTest

final class MailReadingClearanceUITest: XCTestCase {
    private let clearance: CGFloat = 16
    private let floating = ["shell.reply", "shell.field", "shell.archive", "shell.switcher", "mail.thread.stepper"]

    override func setUp() {
        continueAfterFailure = true
    }

    private func launch(_ extra: [String], largeText: Bool, landscape: Bool = false) throws -> XCUIApplication {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "the iPad reads mail beside the list")
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--disable-icloud", "--dummy-health", "--no-problem-reports",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--no-hardware-keyboard", "--tab", "mail", "--mail-fresh"] + extra
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        }
        app.withoutSpaceSync()
        app.launch()
        if landscape { try XCTSkipUnless(turned(app), "this device stays upright") }
        return app
    }

    private func turned(_ app: XCUIApplication) -> Bool {
        let end = Date().addingTimeInterval(10)
        repeat {
            let frame = app.windows.firstMatch.frame
            if frame.width > frame.height { return true }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < end
        return false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func keep(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let folder = ProcessInfo.processInfo.environment["READING_SHOTS"] else { return }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? picture.pngRepresentation.write(to: url.appendingPathComponent(name + ".png"))
    }

    private func floatingTop(above element: XCUIElement, in app: XCUIApplication) -> CGFloat {
        let window = app.windows.firstMatch.frame
        let span = element.frame
        let tops = floating.flatMap { app.descendants(matching: .any).matching(identifier: $0).allElementsBoundByIndex }
            .filter(\.exists)
            .map(\.frame)
            .filter { !$0.isEmpty && $0.minY > window.midY && $0.minX < span.maxX && $0.maxX > span.minX }
            .map(\.minY)
        return tops.min() ?? window.maxY
    }

    private func settle(_ scroller: XCUIElement, on lowest: () -> XCUIElement?) -> XCUIElement? {
        var bottom = CGFloat.greatestFiniteMagnitude
        for _ in 0..<12 {
            scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                .press(forDuration: 0.05, thenDragTo: scroller.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)),
                       withVelocity: .fast, thenHoldForDuration: 0)
            guard let element = lowest() else { continue }
            if element.frame.maxY == bottom { return element }
            bottom = element.frame.maxY
        }
        return lowest()
    }

    private func lowest(_ elements: [XCUIElement]) -> XCUIElement? {
        elements.filter { $0.exists && !$0.frame.isEmpty }.max { $0.frame.maxY < $1.frame.maxY }
    }

    private func expectClear(_ element: XCUIElement, _ what: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let top = floatingTop(above: element, in: app)
        let gap = top - element.frame.maxY
        print("clearance \(what): \(gap.rounded()) pt (element bottom \(element.frame.maxY.rounded()), controls top \(top.rounded()))")
        XCTAssertTrue(element.isHittable, "\(what) can be tapped at the end of scrolling", file: file, line: line)
        XCTAssertGreaterThanOrEqual(gap, clearance, "\(what) rests clear of the floating controls", file: file, line: line)
        XCTAssertLessThanOrEqual(gap, clearance + 120, "\(what) rests beside the floating controls, with no empty screen below it",
                                 file: file, line: line)
    }

    private func checkThread(largeText: Bool, landscape: Bool = false) throws {
        let app = try launch(["--mail-open", "q3"], largeText: largeText, landscape: landscape)
        let thread = app.descendants(matching: .any).matching(identifier: MailID.conversation).firstMatch
        XCTAssertTrue(thread.waitForExistence(timeout: 30), app.debugDescription)
        let tag = (landscape ? "landscape-" : "") + (largeText ? "large" : "default")
        keep("thread-start-\(tag)")
        let closing = NSPredicate(format: "label CONTAINS %@", "chart that moved the most")
        let parts = {
            [app.textViews.matching(closing).firstMatch, app.staticTexts.matching(closing).firstMatch]
                + ["Q3-revenue.xlsx", "churn-chart.png"].map {
                    app.descendants(matching: .any).matching(identifier: MailID.receivedAttachment($0)).firstMatch
                }
        }
        let last = settle(thread) { self.lowest(parts()) }
        keep("thread-end-\(tag)")
        let end = try XCTUnwrap(last, app.debugDescription)
        expectClear(end, "the thread's last message", in: app)
        for part in parts() where part.exists && part.frame.maxY > app.windows.firstMatch.frame.midY {
            XCTAssertLessThanOrEqual(part.frame.maxY, floatingTop(above: part, in: app) - clearance,
                                     "\(part.identifier.isEmpty ? part.label : part.identifier) rests clear of the floating controls")
        }
    }

    private func checkInbox(largeText: Bool, landscape: Bool = false) throws {
        let app = try launch([], largeText: largeText, landscape: landscape)
        let list = app.collectionViews[MailID.list].firstMatch
        XCTAssertTrue(list.cells.firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        let tag = (landscape ? "landscape-" : "") + (largeText ? "large" : "default")
        keep("inbox-start-\(tag)")
        let rows = list.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", MailID.row("")))
        let last = settle(list) { self.lowest(rows.allElementsBoundByIndex) }
        keep("inbox-end-\(tag)")
        expectClear(try XCTUnwrap(last, app.debugDescription), "the inbox's last row", in: app)
    }

    func testTheThreadsLastMessageAndAttachmentRestClearOfTheFloatingControls() throws {
        try checkThread(largeText: false)
    }

    func testWithLargeTextTheThreadsLastMessageAndAttachmentRestClearOfTheFloatingControls() throws {
        try checkThread(largeText: true)
    }

    func testTheInboxsLastRowRestsClearOfTheFloatingControls() throws {
        try checkInbox(largeText: false)
    }

    func testWithLargeTextTheInboxsLastRowRestsClearOfTheFloatingControls() throws {
        try checkInbox(largeText: true)
    }

    func testOnItsSideTheThreadsLastMessageRestsClearOfTheFloatingControls() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone)
        try checkThread(largeText: false, landscape: true)
    }

    func testOnItsSideTheInboxsLastRowRestsClearOfTheFloatingControls() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone)
        try checkInbox(largeText: false, landscape: true)
    }
}
