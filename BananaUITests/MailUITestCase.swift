import XCTest

class MailUITestCase: XCTestCase {
    var app: XCUIApplication!

    static let shotsDirectory: URL = {
        let base = ProcessInfo.processInfo.environment["MAIL_SHOTS"]
            ?? "/private/tmp/claude-501/-Users-owner-orca-workspaces-gtfuwgth-stingray/a2258f59-13ec-4139-b1e4-fd8203198777/scratchpad/uitest/shots"
        return URL(fileURLWithPath: base, isDirectory: true)
    }()

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var deviceTag: String {
        guard isPad else { return "iphone" }
        return XCUIDevice.shared.orientation.isLandscape ? "ipad-landscape" : "ipad-portrait"
    }

    var hasPane: Bool { isPad }

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
        try? FileManager.default.createDirectory(at: Self.shotsDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if isPad { MailTurn.ask(landscape: MailTurn.startsOnItsSide) }
        super.tearDown()
    }

    @discardableResult
    func launch(open: String? = nil, cursor: String? = nil, state: String? = nil, place: String? = nil,
                landscape: Bool? = nil, extra: [String] = [], waitForList: Bool = true) -> XCUIApplication {
        let onItsSide = landscape ?? MailTurn.startsOnItsSide
        if isPad {
            MailTurn.ask(landscape: onItsSide)
        } else {
            XCUIDevice.shared.orientation = onItsSide ? .landscapeLeft : .portrait
        }
        app = XCUIApplication()
        var arguments = ["--mail", "--disable-icloud", "--mail-fresh", "-onboardingCompleted", "YES"]
        if let place { arguments += ["--mail-place", place] }
        if let cursor { arguments += ["--mail-cursor", cursor] }
        if let open { arguments += ["--mail-open", open] }
        if let state { arguments += ["--mail-state", state] }
        app.launchArguments = arguments + extra
        app.launch()
        if isPad {
            XCTAssertTrue(MailTurn.settle(app, landscape: onItsSide),
                          "the requested iPad orientation must be exercised")
        }
        if waitForList {
            XCTAssertTrue(element(MailID.list).waitForExistence(timeout: 30), "the list came up\n\(app.debugDescription)")
        }
        return app
    }

    func element(_ identifier: String) -> XCUIElement {
        if identifier != MailID.conversation {
            let screen = app.descendants(matching: .any)[MailID.conversation]
            if screen.exists {
                let inside = screen.descendants(matching: .any)[identifier]
                if inside.exists { return inside.firstMatch }
            }
        }
        let all = app.descendants(matching: .any).matching(identifier: identifier).allElementsBoundByIndex
        if all.count > 1, let hittable = all.first(where: { $0.isHittable }) { return hittable }
        return app.descendants(matching: .any)[identifier].firstMatch
    }

    func button(_ identifier: String) -> XCUIElement { app.buttons[identifier].firstMatch }

    func row(_ key: String) -> XCUIElement { element(MailID.row(key)) }

    @discardableResult
    func scrollToRow(_ key: String, steps: Int = 24) -> Bool {
        if row(key).exists && row(key).isHittable { return true }
        let list = element(MailID.list)
        func step(_ down: Bool) {
            let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.75 : 0.25))
            let to = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.25 : 0.75))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0.3)
        }
        for _ in 0..<steps {
            step(true)
            if row(key).exists && row(key).isHittable { return true }
        }
        for _ in 0..<steps {
            step(false)
            if row(key).exists && row(key).isHittable { return true }
        }
        return false
    }

    func visibleRowKeys() -> [String] {
        let prefix = MailID.list + ".row."
        guard let list = try? element(MailID.list).snapshot() else { return [] }
        var found: [String: CGFloat] = [:]
        func visit(_ seen: XCUIElementSnapshot) {
            let frame = seen.frame
            if seen.identifier.hasPrefix(prefix), frame.height > 0,
               frame.minY >= list.frame.minY - 1, frame.maxY <= list.frame.maxY + 1 {
                found[String(seen.identifier.dropFirst(prefix.count))] = frame.minY
            }
            for child in seen.children { visit(child) }
        }
        visit(list)
        return found.sorted { $0.value < $1.value }.map(\.key)
    }

    func headerCount() -> Int? {
        let collection = element(MailID.list)
        if let value = collection.value as? String,
           let count = Int(value.replacingOccurrences(of: ",", with: "")) { return count }
        let list = collection.frame
        for text in app.staticTexts.allElementsBoundByIndex {
            guard let seen = try? text.snapshot() else { continue }
            let frame = seen.frame
            guard frame.maxY <= list.minY + 1, frame.minY > list.minY - 60, frame.minX < list.midX else { continue }
            let digits = seen.label.replacingOccurrences(of: ",", with: "")
            if let number = Int(digits) { return number }
        }
        return nil
    }

    func prose(matching predicate: NSPredicate) -> XCUIElement {
        let view = app.textViews.matching(predicate).firstMatch
        if view.exists { return view }
        return app.staticTexts.matching(predicate).firstMatch
    }

    func proseExists(containing text: String, timeout: TimeInterval = 0) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        let textView = app.textViews.matching(predicate).firstMatch
        let staticText = app.staticTexts.matching(predicate).firstMatch
        if timeout <= 0 { return textView.exists || staticText.exists }
        return waitUntil(timeout: timeout) { textView.exists || staticText.exists }
    }

    func conversationShows(_ text: String, timeout: TimeInterval = 5) -> Bool {
        if proseExists(containing: text, timeout: timeout) { return true }
        for _ in 0..<3 {
            app.swipeUp()
            if proseExists(containing: text, timeout: 1) { return true }
        }
        return false
    }

    var composer: XCUIElement { element(MailID.composer) }
    var bodyText: String { (body.value as? String) ?? "" }
    var toField: XCUIElement { app.textFields[MailID.composerTo].firstMatch }
    var subjectField: XCUIElement { app.textFields[MailID.composerSubject].firstMatch }
    func chip(_ address: String) -> XCUIElement { element(MailID.chip(address)) }

    func reply(_ title: String) {
        let menu = element(MailID.replyMenu)
        XCTAssertTrue(menu.waitForExistence(timeout: 5), "the reply menu\n\(app.debugDescription)")
        menu.tap()
        let item = menuItem(title)
        XCTAssertTrue(item.waitForExistence(timeout: 3), "\(title) in the menu")
        item.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 10), "the composer came up\n\(app.debugDescription)")
    }

    func typeIntoBody(_ text: String) {
        XCTAssertTrue(body.waitForExistence(timeout: 10), "the body")
        body.tap()
        Thread.sleep(forTimeInterval: 0.4)
        body.typeText(text)
    }

    func leaveComposerKeepingDraft() {
        if hasPane {
            if element(MailID.back).exists {
                element(MailID.back).tap()
            } else {
                let keys = visibleRowKeys()
                if keys.count > 1 { row(keys[1]).tap() }
            }
        } else {
            let top = composer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            let bottom = top.withOffset(CGVector(dx: 0, dy: 900))
            top.press(forDuration: 0.1, thenDragTo: bottom)
        }
        _ = waitGone(body, timeout: 5)
    }

    func exists(_ identifier: String, within timeout: TimeInterval = 5) -> Bool {
        element(identifier).waitForExistence(timeout: timeout)
    }

    @discardableResult
    func waitGone(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        if !element.exists { return true }
        let gone = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: gone, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    func menuItem(_ title: String) -> XCUIElement {
        let items = app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'mail.')", title))
        let button = items.firstMatch
        if button.waitForExistence(timeout: 3) { return button }
        let item = app.menuItems[title].firstMatch
        if item.exists { return item }
        return app.staticTexts[title].firstMatch
    }

    var body: XCUIElement {
        let all = app.textViews.matching(identifier: MailID.composerBody).allElementsBoundByIndex
        if all.count > 1, let hittable = all.first(where: { $0.isHittable }) { return hittable }
        return app.textViews[MailID.composerBody].firstMatch
    }

    var toastText: String? {
        let undo = app.buttons["toast.undo"].firstMatch
        let dismiss = app.buttons["Dismiss"].firstMatch
        guard undo.exists || dismiss.exists else { return nil }
        let texts = app.staticTexts.allElementsBoundByIndex
        let anchor = (undo.exists ? undo : dismiss).frame
        return texts.first { abs($0.frame.midY - anchor.midY) < 4 && $0.frame.maxX <= anchor.minX + 1 }?.label
    }

    func waitForToast(containing text: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        return app.staticTexts.matching(predicate).firstMatch.waitForExistence(timeout: timeout)
    }

    var undoButton: XCUIElement {
        let all = app.buttons.matching(identifier: "toast.undo").allElementsBoundByIndex
        return all.first { $0.isHittable } ?? app.buttons["toast.undo"].firstMatch
    }

    func show(place title: String) {
        if element(MailID.back).exists {
            element(MailID.back).tap()
            _ = waitGone(element(MailID.back), timeout: 3)
        }
        if element(MailID.control).exists {
            element(MailID.place(title)).tap()
        } else {
            element(MailID.placeMenu).tap()
            menuItem(title).tap()
        }
    }

    func turn(toLandscape landscape: Bool) {
        MailTurn.ask(landscape: landscape)
        XCTAssertTrue(MailTurn.settle(app, landscape: landscape), "the iPad must complete the turn")
        Thread.sleep(forTimeInterval: 0.5)
    }

    @discardableResult
    func fullSwipeDone(_ row: XCUIElement, staysInPlace: Bool = false) -> Bool {
        let identifier = row.identifier
        for attempt in 0..<2 {
            guard row.exists else { return true }
            let frame = row.frame, appOrigin = app.frame.origin
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: frame.minX + frame.width * 0.92 - appOrigin.x,
                                                  dy: frame.midY - appOrigin.y))
            let end = origin.withOffset(CGVector(dx: frame.minX - frame.width * 0.7 - appOrigin.x,
                                                dy: frame.midY - appOrigin.y))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.05)
            let took = staysInPlace ? waitForToast(containing: "Archived", timeout: 3) : waitGone(row, timeout: 3)
            if took || !row.exists { return true }
            if app.buttons["Archive"].firstMatch.exists { return false }
            if attempt == 0 { note("a full swipe on \(identifier) was lost (nothing revealed); swiping again") }
        }
        return false
    }

    func shortSwipeTrailing(_ row: XCUIElement) {
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        let end = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.05)
    }

    func shortSwipeLeading(_ row: XCUIElement) {
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5))
        let end = row.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.05)
    }

    func openConversation(_ key: String) {
        row(key).tap()
        if hasPane {
            let expand = element(MailID.expand)
            XCTAssertTrue(expand.waitForExistence(timeout: 5), "the pane's expand button")
            expand.tap()
        }
        XCTAssertTrue(element(MailID.conversation).waitForExistence(timeout: 5), "the conversation opened\n\(app.debugDescription)")
    }

    func background(for seconds: TimeInterval) {
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: seconds)
        app.activate()
        _ = app.wait(for: .runningForeground, timeout: 10)
        Thread.sleep(forTimeInterval: 0.8)
    }

    @discardableResult
    func revealScheduledBanner() -> Bool {
        let banner = element(MailID.scheduledBanner)
        for _ in 0..<8 {
            if banner.exists && banner.isHittable && element(MailID.scheduledSendNow).exists { return true }
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.4)
        }
        return banner.exists && element(MailID.scheduledSendNow).exists
    }

    func hideKeyboard() {
        let hide = app.keyboards.buttons["Hide keyboard"].firstMatch
        if hide.exists { hide.tap(); return }
        let done = app.toolbars.buttons["Done"].firstMatch
        if done.exists { done.tap() }
    }

    @discardableResult
    func snap(_ step: String) -> URL? {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "\(step)-\(deviceTag)"
        attachment.lifetime = .keepAlways
        add(attachment)
        let testName = name.split(separator: " ").last.map { $0.replacingOccurrences(of: "]", with: "") } ?? "test"
        let file = Self.shotsDirectory.appendingPathComponent("\(testName)-\(step)-\(deviceTag).png")
        do {
            try shot.pngRepresentation.write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    func note(_ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = "note-\(deviceTag)"
        attachment.lifetime = .keepAlways
        add(attachment)
        NSLog("MAIL-UI-NOTE [%@] %@", deviceTag, text)
    }
}

enum MailTurn {
    static var startsOnItsSide: Bool { ProcessInfo.processInfo.environment["MAIL_LANDSCAPE"] == "1" }

    static func ask(landscape: Bool) {
        let device = XCUIDevice.shared
        let already = landscape ? device.orientation.isLandscape : device.orientation == .portrait
        if !already { device.orientation = landscape ? .landscapeLeft : .portrait }
    }

    private nonisolated(unsafe) static var misses = 0

    static func settle(_ app: XCUIApplication, landscape: Bool, timeout: TimeInterval = 10) -> Bool {
        func shapeIsRight() -> Bool {
            let frame = app.windows.firstMatch.frame
            return frame.width > 0 && (frame.width > frame.height) == landscape
        }
        if misses >= 3 { return shapeIsRight() }
        defer { if !shapeIsRight() { misses += 1 } }
        for attempt in 0..<2 {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if shapeIsRight() { return true }
                Thread.sleep(forTimeInterval: 0.5)
            }
            if attempt == 0 {
                XCUIDevice.shared.orientation = landscape ? .portrait : .landscapeLeft
                Thread.sleep(forTimeInterval: 2)
                XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
            }
        }
        return false
    }
}
