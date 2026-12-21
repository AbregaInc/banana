import XCTest
import AppKit
import ApplicationServices

enum MacMail {
    static let betaBundleID = "com.boris.banana.mac.beta"
    static let betaName = "Banana Beta"

    static func launchArguments(open: String? = nil, state: String? = nil, extra: [String] = []) -> [String] {
        var arguments = ["--ui-audit", "--disable-icloud", "--mac-section", "mail",
                         "--mail", "--mail-fresh",
                         "-onboardingCompleted", "YES",
                         "-ApplePersistenceIgnoreState", "YES"]
        if let open { arguments += ["--mail-open", open] }
        if let state { arguments += ["--mail-state", state] }
        return arguments + extra
    }

    static func runningBetas(excluding ours: Set<pid_t> = []) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            guard !ours.contains(app.processIdentifier), !app.isTerminated else { return false }
            return app.bundleIdentifier == betaBundleID || app.localizedName == betaName
        }
    }
}

struct MacMailRefusal: Error, CustomStringConvertible {
    let description: String

    static func betaIsRunning(_ running: [NSRunningApplication]) -> MacMailRefusal {
        let pids = running.map { String($0.processIdentifier) }.joined(separator: ", ")
        let text = """

        REFUSING TO START: "Banana Beta" is already running (pid \(pids)).
        These tests launch the same app, with the same bundle identifier and the same data folder, and
        would attach to it or fight it. Quit Banana Beta (Cmd-Q) and run the suite again.
        The suite does not quit it for you and has touched nothing.

        """
        try? FileHandle.standardError.write(contentsOf: Data(text.utf8))
        return MacMailRefusal(description: text)
    }
}

enum MacMailFixture {
    static let inbox: [String] = [
        "q3", "invite", "plain-chain", "receipt", "me-newest", "vip-1", "newsletter", "standup",
        "no-name", "github-8", "github-7", "github-6", "vip-2", "github-5", "github-4", "github-3",
        "github-2", "github-1", "linear", "flight",
        "emoji", "forty", "lunch", "rtl", "attachments", "attachments-many",
        "long", "big-image", "reply-to", "vip-3", "three-newsletters", "lookalike", "no-subject",
        "dentist", "digest", "taxes", "parking", "photos", "hiring", "intro",
    ]

    static let titles: [String: String] = [
        "q3": "Q3 numbers before Thursday",
        "invite": "Invitation: Design review",
        "plain-chain": "Northwind kickoff",
        "receipt": "Your receipt from Stripe",
        "me-newest": "Contract draft",
        "vip-1": "Kickoff agenda",
        "newsletter": "Dispatch no. 212: the week in review",
        "standup": "Standup notes: Monday",
        "no-name": "Your sign-in code is 481 220",
        "vip-2": "Pilot numbers",
        "linear": "Noor, 3 issues are waiting on you",
        "flight": "Your trip to Lisbon: check-in opens tomorrow",
        "lunch": "Lunch Thursday?",
        "attachments": "Signed documents and the logo pack",
        "three-newsletters": "Your weekly reading",
        "hiring": "Senior engineer shortlist",
        "intro": "Intro: Noor and Dewey",
    ]

    static func title(_ key: String) -> String { titles[key] ?? key }

    static let sam = "sam@lee.example"
    static let jane = "jane@parkdesign.example"

    static var inboxCount: Int { inbox.count }
    static let starredCount = 2
}

enum MacAX {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    private static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func text(_ element: AXUIElement, _ name: String) -> String? {
        value(element, name) as? String
    }

    static func focusedDescription() -> String {
        guard isTrusted else { return "(not an accessibility client, so focus cannot be read)" }
        let system = AXUIElementCreateSystemWide()
        guard let ref = value(system, kAXFocusedUIElementAttribute as String) else { return "(nothing has focus)" }
        let element = ref as! AXUIElement
        let role = text(element, kAXRoleAttribute as String) ?? "?"
        let identifier = identifierWalkingUp(from: element) ?? "-"
        let title = text(element, kAXTitleAttribute as String) ?? ""
        return "\(role) id=\(identifier) title='\(title)'"
    }

    static func focusedIdentifier() -> String? {
        guard isTrusted else { return nil }
        let system = AXUIElementCreateSystemWide()
        guard let ref = value(system, kAXFocusedUIElementAttribute as String) else { return nil }
        return identifierWalkingUp(from: ref as! AXUIElement)
    }

    static func focusedNames() -> [String] {
        guard isTrusted else { return [] }
        let system = AXUIElementCreateSystemWide()
        guard let ref = value(system, kAXFocusedUIElementAttribute as String) else { return [] }
        var element = ref as! AXUIElement
        var names: [String] = []
        for _ in 0..<3 {
            for attribute in [kAXTitleAttribute, kAXDescriptionAttribute] {
                if let name = text(element, attribute as String), !name.isEmpty { names.append(name) }
            }
            guard let parent = value(element, kAXParentAttribute as String) else { break }
            element = parent as! AXUIElement
        }
        return names
    }

    private static func identifierWalkingUp(from start: AXUIElement) -> String? {
        var element = start
        for _ in 0..<5 {
            if let identifier = text(element, kAXIdentifierAttribute as String), !identifier.isEmpty {
                return identifier
            }
            guard let parent = value(element, kAXParentAttribute as String) else { return nil }
            element = parent as! AXUIElement
        }
        return nil
    }

    private static func windows(of pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        return (value(app, kAXWindowsAttribute as String) as? [AXUIElement]) ?? []
    }

    private static func mainWindow(of pid: pid_t) -> AXUIElement? {
        windows(of: pid).max { area($0) < area($1) }
    }

    private static func size(_ window: AXUIElement) -> CGSize? {
        guard let ref = value(window, kAXSizeAttribute as String) else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(ref as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    private static func position(_ window: AXUIElement) -> CGPoint? {
        guard let ref = value(window, kAXPositionAttribute as String) else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(ref as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func area(_ window: AXUIElement) -> CGFloat {
        let size = size(window) ?? .zero
        return size.width * size.height
    }

    static func frame(ofMainWindowOf pid: pid_t) -> CGRect? {
        guard isTrusted, let window = mainWindow(of: pid), let size = size(window),
              let position = position(window) else { return nil }
        return CGRect(origin: position, size: size)
    }

    @discardableResult
    static func setFrame(_ frame: CGRect, ofMainWindowOf pid: pid_t) -> Bool {
        guard isTrusted, let window = mainWindow(of: pid) else { return false }
        var origin = frame.origin
        var size = frame.size
        if let position = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        }
        if let wanted = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, wanted)
        }
        guard let now = Self.size(window) else { return false }
        return abs(now.width - frame.width) < 4 && abs(now.height - frame.height) < 4
    }
}

final class MacPasteboardLoan {
    private let saved: [[NSPasteboard.PasteboardType: Data]]

    init() {
        var items: [[NSPasteboard.PasteboardType: Data]] = []
        for item in NSPasteboard.general.pasteboardItems ?? [] {
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            items.append(entry)
        }
        saved = items
    }

    func giveBack() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let items = saved.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}

class MacMailTestCase: XCTestCase {

    private(set) var app: XCUIApplication!
    private var ours: Set<pid_t> = []
    private var step = 0
    private var originalFrame: CGRect?
    private var pasteboardLoan: MacPasteboardLoan?

    static let startingSize = CGSize(width: 1120, height: 780)

    override func setUpWithError() throws {
        continueAfterFailure = false
        let running = MacMail.runningBetas(excluding: ours)
        guard running.isEmpty else { throw MacMailRefusal.betaIsRunning(running) }
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.totalFailureCount > 0 { keepEvidenceOfFailure() }
        pasteboardLoan?.giveBack()
        pasteboardLoan = nil
        guard let app else { return }
        if let originalFrame, let pid = ours.first {
            MacAX.setFrame(originalFrame, ofMainWindowOf: pid)
        }
        app.terminate()
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !MacMail.runningBetas().isEmpty { Thread.sleep(forTimeInterval: 0.2) }
        for stray in MacMail.runningBetas(excluding: []) where ours.contains(stray.processIdentifier) {
            stray.forceTerminate()
        }
    }

    func launchMail(open: String? = nil, state: String? = nil, extra: [String] = [],
                    size: CGSize? = MacMailTestCase.startingSize, expectList: Bool = true) {
        continueAfterFailure = false
        let before = Set(MacMail.runningBetas().map(\.processIdentifier))
        app = XCUIApplication()
        app.launchArguments = MacMail.launchArguments(open: open, state: state, extra: extra)
        app.launch()
        for application in MacMail.runningBetas() where !before.contains(application.processIdentifier) {
            ours.insert(application.processIdentifier)
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 40),
                      "The Beta opened no window.\n\(app.debugDescription)")
        if let pid = ours.first {
            originalFrame = MacAX.frame(ofMainWindowOf: pid)
        }
        if let size { resizeWindow(to: size, quietly: true) }
        guard expectList else { return }
        XCTAssertTrue(el(MailID.list).waitForExistence(timeout: 40),
                      "Mail's list never appeared. Launch arguments: \(app.launchArguments)\n\(app.debugDescription)")
        XCTAssertTrue(el(MailID.sampleNote).waitForExistence(timeout: 10),
                      "The sample-mail note is not there: this is not the sample mailbox, and nothing should be pressed.")
        verifyTheFixtureIsTheOneThisSuiteWasWrittenFor()
        settle(0.4)
        shot("launched")
    }

    private func verifyTheFixtureIsTheOneThisSuiteWasWrittenFor() {
        guard eventually("rows in the list", timeout: 15, report: false, { visibleRowKeys().count >= 5 }) else {
            XCTFail("No rows in Mail's list.\n\(app.debugDescription)")
            return
        }
        let seen = visibleRowKeys()
        let expected = Array(MacMailFixture.inbox.prefix(seen.count))
        XCTAssertEqual(seen, expected,
                       "The sample mailbox is not in the order this suite was written for: update MacMailFixture (MacMailSupport.swift) from MailFixtureConversations before trusting any case.")
    }

    func el(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func elements(withPrefix prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    func has(_ identifier: String) -> Bool { el(identifier).exists }

    func row(_ key: String) -> XCUIElement { el(MailID.row(key)) }

    func visibleRowKeys() -> [String] {
        let prefix = MailID.list + ".row."
        let found = elements(withPrefix: prefix).allElementsBoundByIndex
        var seen = Set<String>()
        return found
            .filter { $0.exists }
            .map { (key: String($0.identifier.dropFirst(prefix.count)), top: $0.frame.minY) }
            .sorted { $0.top < $1.top }
            .map(\.key)
            .filter { seen.insert($0).inserted }
    }

    func shownTitle() -> String? {
        let title = el(MailID.conversationTitle)
        guard title.exists else { return nil }
        let text = title.label.isEmpty ? ((title.value as? String) ?? "") : title.label
        return text.isEmpty ? nil : text
    }

    var isOpen: Bool { has(MailID.conversation) }
    var paneIsShowing: Bool { has(MailID.pane) }
    var hasComposer: Bool { has(MailID.composer) }

    var mainWindow: XCUIElement {
        let windows = app.windows
        if windows.count <= 1 { return windows.firstMatch }
        return windows.allElementsBoundByIndex.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            ?? windows.firstMatch
    }

    var composerBody: XCUIElement {
        let direct = app.textViews[MailID.composerBody]
        if direct.exists { return direct }
        let inside = el(MailID.composer).textViews.firstMatch
        return inside.exists ? inside : el(MailID.composerBody)
    }

    func bodyText() -> String { (composerBody.value as? String) ?? "" }

    func fieldText(_ identifier: String) -> String {
        let field = app.textFields[identifier]
        if field.exists { return (field.value as? String) ?? "" }
        return (el(identifier).value as? String) ?? ""
    }

    func isOn(_ identifier: String) -> Bool {
        let button = el(identifier)
        if button.isSelected { return true }
        if let number = button.value as? NSNumber { return number.boolValue }
        return (button.value as? String) == "1"
    }

    func focusedIdentifier() -> String? { MacAX.focusedIdentifier() }

    func button(labelStarting prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    func place(_ title: String) -> XCUIElement { button(labelStarting: title + ",") }

    func placeCount(_ title: String) -> Int? {
        let button = place(title)
        guard button.exists else { return nil }
        for text in [button.label, button.title, (button.value as? String) ?? ""].reversed() {
            if let number = Self.lastNumber(in: text) { return number }
        }
        return nil
    }

    private static func lastNumber(in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "[0-9][0-9,]*") else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.matches(in: text, range: range).last,
              let found = Range(match.range, in: text) else { return nil }
        return Int(text[found].replacingOccurrences(of: ",", with: ""))
    }

    func toast(containing fragments: String...) -> XCUIElement? {
        let found = app.staticTexts.matching(Self.containing(fragments)).firstMatch
        return found.exists ? found : nil
    }

    private static func containing(_ fragments: [String]) -> NSPredicate {
        NSCompoundPredicate(andPredicateWithSubpredicates: fragments.map {
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", $0, $0)
        })
    }

    var anyToastIsUp: Bool { app.buttons["Dismiss"].exists }

    @discardableResult
    func waitForToast(containing fragments: String..., timeout: TimeInterval = 5) -> Bool {
        let wanted = fragments
        let appeared = app.staticTexts.matching(Self.containing(wanted)).firstMatch.waitForExistence(timeout: timeout)
        if !appeared {
            let said = app.staticTexts.allElementsBoundByIndex.prefix(80).map { $0.label.isEmpty ? (($0.value as? String) ?? "") : $0.label }.filter { !$0.isEmpty }
            XCTFail("No toast with \(wanted) within \(timeout)s. Static texts on screen: \(said)")
        }
        return appeared
    }

    @nonobjc func press(_ key: String, _ flags: XCUIElement.KeyModifierFlags = []) {
        front()
        app.typeKey(key, modifierFlags: flags)
    }

    @nonobjc func press(_ key: XCUIKeyboardKey, _ flags: XCUIElement.KeyModifierFlags = []) {
        front()
        app.typeKey(key, modifierFlags: flags)
    }

    func type(_ text: String) {
        front()
        app.typeText(text)
    }

    func press(_ key: String, times count: Int) {
        for _ in 0..<count { press(key) }
    }

    func front() {
        if app.state != .runningForeground { app.activate() }
    }

    func settle(_ seconds: TimeInterval = 0.25) { Thread.sleep(forTimeInterval: seconds) }

    @discardableResult
    func eventually(_ what: @autoclosure () -> String, timeout: TimeInterval = 5, report: Bool = true,
                    file: StaticString = #filePath, line: UInt = #line,
                    _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        if report { XCTFail("Timed out after \(timeout)s waiting for: \(what())", file: file, line: line) }
        return false
    }

    func expectShown(_ key: String, _ context: String = "", timeout: TimeInterval = 6,
                     file: StaticString = #filePath, line: UInt = #line) {
        let wanted = MacMailFixture.title(key)
        var last: String?
        let ok = eventually("the conversation shown to be '\(wanted)' \(context)", timeout: timeout, report: false) {
            last = shownTitle()
            return last == wanted
        }
        if !ok {
            XCTFail("Expected the conversation shown to be '\(wanted)' (\(key)) \(context), but it shows \(String(describing: last)). Rows on screen: \(visibleRowKeys())",
                    file: file, line: line)
        }
    }

    func expectNothingHappenedToTheList(_ context: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(anyToastIsUp, "A toast came up \(context): something was done.", file: file, line: line)
        XCTAssertEqual(placeCount("Inbox"), MacMailFixture.inboxCount,
                       "The Inbox count moved \(context)", file: file, line: line)
    }

    func shot(_ name: String) {
        guard let app, app.state == .runningForeground || app.state == .runningBackground else { return }
        step += 1
        let window = mainWindow
        guard window.exists else { return }
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = String(format: "%02d %@", step, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func keepEvidenceOfFailure() {
        guard let app else { return }
        let focus = "Focused: \(MacAX.focusedDescription())\nFrontmost app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")\nApp state: \(app.state.rawValue)\nAccessibility client: \(MacAX.isTrusted)\n"
        let notes = XCTAttachment(string: focus)
        notes.name = "focus at failure"
        notes.lifetime = .keepAlways
        add(notes)
        guard app.state == .runningForeground || app.state == .runningBackground else { return }
        shot("at failure")
        let hierarchy = XCTAttachment(string: app.windows.allElementsBoundByIndex.map(\.debugDescription).joined(separator: "\n\n"))
        hierarchy.name = "window hierarchy at failure"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }

    var windowFrame: CGRect { mainWindow.frame }

    @discardableResult
    func resizeWindow(to size: CGSize, quietly: Bool = false) -> Bool {
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let wanted = CGSize(width: min(size.width, screen.width), height: min(size.height, screen.height))
        var done = false
        if let pid = ours.first {
            let primary = NSScreen.screens.first?.frame.height ?? screen.maxY
            let origin = CGPoint(x: screen.minX + 20, y: primary - screen.maxY + 20)
            done = MacAX.setFrame(CGRect(origin: origin, size: wanted), ofMainWindowOf: pid)
        }
        if !done { done = dragRightEdge(to: wanted.width) }
        settle(0.6)
        if !done && !quietly {
            XCTFail("The window could not be resized to \(wanted) (accessibility API: \(MacAX.isTrusted); window now \(windowFrame.size)). Test the window sizes by hand.")
        }
        return done
    }

    private func dragRightEdge(to width: CGFloat) -> Bool {
        let window = mainWindow
        guard window.exists else { return false }
        let delta = width - window.frame.width
        guard abs(delta) > 4 else { return true }
        for inset in [CGFloat(-1), 2] {
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: inset, dy: 0))
            let end = start.withOffset(CGVector(dx: delta, dy: 0))
            start.press(forDuration: 0.2, thenDragTo: end)
            settle(0.4)
            if abs(mainWindow.frame.width - width) < 6 { return true }
        }
        return false
    }

    func mailWidth() -> Double? {
        let left = [MailID.control, MailID.list]
            .map { el($0) }
            .filter { $0.exists }
            .map { $0.frame.minX }
            .min()
        guard let left else { return nil }
        return Double(windowFrame.maxX - left)
    }

    func borrowPasteboard() {
        if pasteboardLoan == nil { pasteboardLoan = MacPasteboardLoan() }
    }

    func expectOnlyTheMainWindow(_ context: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.windows.count, 1, "An extra window came up \(context): \(app.windows.allElementsBoundByIndex.map(\.title))",
                       file: file, line: line)
        XCTAssertEqual(app.sheets.count, 0, "A sheet came up \(context)", file: file, line: line)
        XCTAssertTrue(has(MailID.control) || has(MailID.list), "Mail is no longer in front \(context)", file: file, line: line)
    }

    var commandMenuIsUp: Bool { app.staticTexts["Go to today"].exists }

    @discardableResult
    func openReplyComposer(_ key: String = "q3") -> Bool {
        press("r")
        let up = el(MailID.composer).waitForExistence(timeout: 8)
        XCTAssertTrue(up, "R did not open a composer.\n\(app.debugDescription)")
        return up
    }

    private static let fieldLabels: [String: String] = [
        MailID.composerTo: "To", MailID.composerCc: "Cc", MailID.composerBcc: "Bcc",
        MailID.composerSubject: "Subject", MailID.composerBody: "Message",
        MailID.timePickerField: "Send later\u{2026}",
    ]

    func hasFocus(_ identifier: String) -> Bool {
        if MacAX.focusedIdentifier() == identifier { return true }
        guard let label = Self.fieldLabels[identifier] else { return false }
        return MacAX.focusedNames().contains(label)
    }

    func focus(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = identifier == MailID.composerBody ? composerBody : el(identifier)
        XCTAssertTrue(target.waitForExistence(timeout: 8), "\(identifier) is not on screen", file: file, line: line)
        target.click()
        eventually("\(identifier) to have the keyboard (the system says: \(MacAX.focusedDescription()))", timeout: 4,
                   file: file, line: line) { hasFocus(identifier) }
    }
}
