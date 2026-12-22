import XCTest

final class MailSwipeUITest: MailUITestCase {

    private var title: XCUIElement { element(MailID.conversationTitle) }
    private var pager: XCUIElement { element(MailID.pager) }

    private func subject(timeout: TimeInterval = 5) -> String {
        XCTAssertTrue(title.waitForExistence(timeout: timeout), app.debugDescription)
        return title.label
    }

    private func swipe(left: Bool) {
        let from = pager.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.85 : 0.15, dy: 0.55))
        let to = pager.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.1 : 0.9, dy: 0.55))
        from.press(forDuration: 0.02, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func subject(after old: String) -> String {
        _ = waitUntil(timeout: 5) { self.title.exists && self.title.label != old }
        return subject()
    }

    private func assertTitleOnScreen(file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.exists, file: file, line: line)
        let tf = title.frame
        let wf = window.frame
        XCTAssertGreaterThan(tf.width, 0, file: file, line: line)
        XCTAssertGreaterThanOrEqual(tf.minX, wf.minX - 1, file: file, line: line)
        XCTAssertLessThanOrEqual(tf.maxX, wf.maxX + 1, file: file, line: line)
    }

    func testSwipingReadsThroughTheListAndBackReturnsToTheRow() {
        launch()
        let keys = visibleRowKeys()
        XCTAssertGreaterThanOrEqual(keys.count, 4, "the sample inbox shows rows")
        guard keys.count >= 4 else { return }
        openConversation(keys[0])
        let first = subject()
        assertTitleOnScreen()
        swipe(left: true)
        let second = subject(after: first)
        assertTitleOnScreen()
        snap("swipe-1")
        XCTAssertNotEqual(second, first, "a swipe left shows the next older conversation")
        swipe(left: true)
        let third = subject(after: second)
        assertTitleOnScreen()
        snap("swipe-2")
        XCTAssertNotEqual(third, second)
        XCTAssertNotEqual(third, first)
        swipe(left: false)
        XCTAssertEqual(subject(after: third), second, "a swipe right goes back to the newer one")
        assertTitleOnScreen()
        snap("swiped")
        element(MailID.back).tap()
        XCTAssertTrue(waitGone(element(MailID.conversation)))
        XCTAssertTrue(row(keys[1]).waitForExistence(timeout: 5))
        XCTAssertTrue(row(keys[1]).isHittable, "the list is at the row where the swiping stopped")
    }

    func testConsecutiveLeftSwipesKeepVisiblePageAnchoredOnScreen() {
        launch()
        let keys = visibleRowKeys()
        XCTAssertGreaterThanOrEqual(keys.count, 5, "the sample inbox shows enough rows for consecutive swipes")
        guard keys.count >= 5 else { return }
        openConversation(keys[0])
        var seen: [String] = [subject()]
        assertTitleOnScreen()
        for step in 1...4 {
            let previous = seen[seen.count - 1]
            swipe(left: true)
            let next = subject(after: previous)
            assertTitleOnScreen()
            XCTAssertFalse(seen.contains(next), "swipe \(step) should advance to a distinct conversation")
            seen.append(next)
        }
        element(MailID.back).tap()
        XCTAssertTrue(waitGone(element(MailID.conversation)))
        XCTAssertTrue(row(keys[4]).waitForExistence(timeout: 5))
        XCTAssertTrue(row(keys[4]).isHittable)
    }

    func testTwelveSwipesInARowEachSettleWithinTheBudget() {
        launch()
        guard let first = visibleRowKeys().first else { return XCTFail("no rows") }
        openConversation(first)
        var seen = [subject()]
        var waits: [String] = []
        var slowest: TimeInterval = 0
        for step in 1...12 {
            let started = Date()
            swipe(left: true)
            let next = subject(after: seen[seen.count - 1])
            let took = Date().timeIntervalSince(started)
            slowest = max(slowest, took)
            waits.append(String(format: "swipe %d: %.2fs", step, took))
            guard !seen.contains(next) else { break }
            seen.append(next)
        }
        let timeline = XCTAttachment(string: waits.joined(separator: "\n"))
        timeline.name = "Swipe settle timeline"
        timeline.lifetime = .keepAlways
        add(timeline)
        XCTAssertGreaterThanOrEqual(seen.count, 13, "twelve swipes reach twelve more conversations\n" + waits.joined(separator: "\n"))
        XCTAssertLessThan(slowest, 4, "no swipe waits on a busy app\n" + waits.joined(separator: "\n"))
    }

    func testFastFlingsTurnOnePageEach() {
        launch()
        guard let first = visibleRowKeys().first else { return XCTFail("no rows") }
        openConversation(first)
        let start = subject()
        pager.swipeLeft(velocity: .fast)
        let second = subject(after: start)
        pager.swipeLeft(velocity: .fast)
        let third = subject(after: second)
        XCTAssertNotEqual(third, start)
        swipe(left: false)
        XCTAssertEqual(subject(after: third), second, "one page back from the second fling is the first fling's page")
        swipe(left: false)
        XCTAssertEqual(subject(after: second), start, "two pages back is where the flings began")
    }

    func testTheLeftEdgeGoesBackOnItsSide() throws {
        launch()
        let keys = visibleRowKeys()
        guard keys.count >= 2 else { return XCTFail("no rows") }
        openConversation(keys[1])
        _ = subject()
        defer { XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        try XCTSkipUnless(waitUntil(timeout: 5) { window.frame.width > window.frame.height }, "this device stays upright")
        XCTAssertTrue(element(MailID.conversation).waitForExistence(timeout: 5), "turned on its side, the open email stays on screen\n\(app.debugDescription)")
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(element(MailID.conversation)), "the edge closed the conversation\n\(app.debugDescription)")
    }

    func testTheNewestConversationRubberBandsAtTheTop() {
        launch()
        let keys = visibleRowKeys()
        guard let top = keys.first else { return XCTFail("no rows") }
        openConversation(top)
        let first = subject()
        swipe(left: false)
        XCTAssertFalse(waitUntil(timeout: 2) { self.title.label != first }, "nothing newer: no wrap")
        XCTAssertEqual(subject(), first)
    }

    private static let wideTable: String = {
        let header = (1...6).map { "<th>Column \($0) with a long heading</th>" }.joined()
        let rows = (1...4).map { row in
            "<tr>" + (1...6).map { "<td>Row \(row) cell \($0) holds a long value</td>" }.joined() + "</tr>"
        }.joined()
        return "<p>The weekly numbers:</p><table><thead><tr>\(header)</tr></thead><tbody>\(rows)</tbody></table><p>That is all.</p>"
    }()

    func testAWideTableScrollsItselfNotThePager() throws {
        let file = URL(filePath: NSTemporaryDirectory()).appending(path: "mail-swipe-wide-table.html")
        try Self.wideTable.write(to: file, atomically: true, encoding: .utf8)
        launch(extra: ["--mail-case", file.path(percentEncoded: false)])
        scrollToRow("receipt")
        openConversation("receipt")
        let receipt = subject()
        let table = app.scrollViews[MailID.bodyTable].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 5), "the table is drawn\n\(app.debugDescription)")
        let cell = table.staticTexts.firstMatch
        let before = cell.frame.minX
        let from = table.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        from.press(forDuration: 0.02, thenDragTo: table.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0.2)
        XCTAssertLessThan(cell.frame.minX, before - 20, "the table scrolled sideways")
        XCTAssertEqual(subject(), receipt, "the conversation did not change")
        snap("wide-table")
    }

    func testTheLeftEdgeGoesBack() {
        launch()
        let keys = visibleRowKeys()
        guard keys.count >= 3 else { return XCTFail("no rows") }
        openConversation(keys[1])
        _ = subject()
        let window = app.windows.firstMatch
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 2, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(element(MailID.conversation)), "the edge closed the conversation\n\(app.debugDescription)")
        XCTAssertTrue(row(keys[1]).isHittable)
    }

    func testSwipingHitches() {
        launch()
        let keys = visibleRowKeys()
        guard let top = keys.first else { return XCTFail("no rows") }
        openConversation(top)
        _ = subject()
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            for _ in 0..<3 {
                let old = title.label
                swipe(left: true)
                _ = waitUntil(timeout: 3) { self.title.label != old }
            }
        }
    }
}
