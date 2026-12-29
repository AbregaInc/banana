import XCTest
import UIKit

final class OnboardingWalkUITest: XCTestCase {
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "phone"
    private var walk = ""
    private var step = 0

    func testLandscapeModuleChoicesStayAboveContinue() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "-onboardingCompleted", "NO", "--onboarding-step", "modules"]
        app.withoutSpaceSync()
        app.launch()
        let food = app.buttons["onboarding.module.food"]
        XCTAssertTrue(food.waitForExistence(timeout: 10))
        let plan = app.descendants(matching: .any)["onboarding.plan"].firstMatch
        XCTAssertTrue(plan.exists)
        XCTAssertEqual(plan.value as? String, "Always on")
        XCTAssertFalse(app.buttons["onboarding.plan"].exists)
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.isHittable)
        XCTAssertTrue(food.isHittable)
        XCTAssertLessThanOrEqual(food.frame.maxY, next.frame.minY)
        keep(app, "landscape-modules")
    }

    func testFirstLaunchGoesStraightToWelcome() {
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "-onboardingCompleted", "NO", "-onboardingStep", "welcome"]
        app.withoutSpaceSync()
        app.launch()

        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Checking iCloud…"].exists)
        XCTAssertFalse(app.alerts["Restore from iCloud?"].exists)
    }

    override func setUp() {
        continueAfterFailure = true
        while springboard.alerts.firstMatch.exists {
            let buttons = springboard.alerts.firstMatch.buttons
            buttons.element(boundBy: buttons.count - 1).tap()
            pause(1)
        }
    }

    private var folder: URL? {
        ProcessInfo.processInfo.environment["ONBOARDING_SHOTS"].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func keep(_ app: XCUIApplication, _ name: String) {
        step += 1
        let title = String(format: "%@-%@-%02d-%@", device, walk, step, name)
        let shot = XCUIScreen.main.screenshot()
        guard let folder else {
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = title
            attachment.lifetime = .keepAlways
            add(attachment)
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: folder.appending(path: title + ".png"))
        var lines = ["", "== \(title)"]
        if springboard.alerts.firstMatch.exists, let alert = try? springboard.alerts.firstMatch.snapshot() {
            lines.append("  SYSTEM PROMPT")
            collect(alert, into: &lines, indent: "    ")
        }
        if let tree = try? app.snapshot() { collect(tree, into: &lines, indent: "  ") }
        say(lines.joined(separator: "\n"))
    }

    func test3TheCalendarPages() {
        walk = "calendar"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "-onboardingCompleted", "NO",
                               "-calendarWriteBack.questionAnswered", "NO", "-calendarWriteBack.userConfigured", "NO",
                               "--onboarding-sample", "--onboarding-email-eligible", "--onboarding-step", "connect"]
        app.withoutSpaceSync()
        app.launch()
        let go = app.buttons["onboarding.continue"]
        XCTAssertTrue(text(containing: "Bring in your calendar and email", in: app).waitForExistence(timeout: 25), "the calendar page did not come")
        XCTAssertTrue(app.buttons["onboarding.other.add"].exists, "one account in, and no way to add the other")
        XCTAssertFalse(app.buttons["google.continue"].exists)
        pause(0.6)
        keep(app, "connected")
        assertFullSize(go, "Continue")

        go.tap()
        answerTheQuestions(app, email: true)
        XCTAssertTrue(text(containing: "What makes you busy?", in: app).waitForExistence(timeout: 6), "the calendars page did not come")
        let familyBusy = app.switches["onboarding.busy.Family"]
        XCTAssertTrue(familyBusy.waitForExistence(timeout: 6))
        XCTAssertEqual(app.switches["onboarding.show.Family"].value as? String, "1", "a shared calendar starts shown")
        XCTAssertEqual(familyBusy.value as? String, "0", "a shared calendar starts not busy")
        XCTAssertEqual(app.switches["onboarding.busy.Work"].value as? String, "1", "your own calendar starts busy")
        pause(0.6)
        keep(app, "calendars")
        let workShown = app.switches["onboarding.show.Work"]
        workShown.switches.firstMatch.exists ? workShown.switches.firstMatch.tap() : workShown.tap()
        XCTAssertTrue(waitUntil { (app.switches["onboarding.busy.Work"].value as? String) == "0" }, "a hidden calendar still makes you busy")
        workShown.switches.firstMatch.exists ? workShown.switches.firstMatch.tap() : workShown.tap()
        let workBusy = app.switches["onboarding.busy.Work"]
        XCTAssertTrue(waitUntil { (workBusy.value as? String) == "1" }, "shown again, your own calendar is busy again")

        go.tap()
        let create = app.buttons["onboarding.copies.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 6), "the copies page did not come")
        XCTAssertTrue(waitUntil(timeout: 10) { create.isEnabled }, "the plan never arrived")
        XCTAssertEqual(create.label, "Create 12 Busy events", "the button doesn't say what it will do")
        XCTAssertTrue(text(containing: "12 Busy events on Work", in: app).exists, "the planner's numbers are not shown")
        assertFullSize(app.buttons["onboarding.copies.keep"], "Keep viewing only")
        pause(0.6)
        keep(app, "copies")

        create.tap()
        let open = app.buttons["onboarding.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 6), "the yes did not lead to the receipt")
        XCTAssertTrue(text(containing: "12 on Work", in: app).exists, "the receipt doesn't list the copies")
        let email = app.descendants(matching: .any)["onboarding.receipt.email"]
        XCTAssertTrue(email.label.contains("Connected"), "an eligible account with Gmail granted doesn't get Email: \(email.label)")
        XCTAssertFalse(app.buttons["Back"].exists, "Back from a receipt of what was applied")
        pause(0.6)
        keep(app, "receipt")
        open.tap()
        XCTAssertTrue(app.buttons["plan.calendar.connect"].waitForExistence(timeout: 15)
                      || app.otherElements["plan"].waitForExistence(timeout: 1), "the receipt did not open the plan")
    }

    func test4KeepingViewingOnly() {
        walk = "viewing"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "-onboardingCompleted", "NO",
                               "-calendarWriteBack.questionAnswered", "NO", "-calendarWriteBack.userConfigured", "NO",
                               "--onboarding-sample", "--onboarding-step", "copies"]
        app.withoutSpaceSync()
        app.launch()
        let keepViewing = app.buttons["onboarding.copies.keep"]
        XCTAssertTrue(keepViewing.waitForExistence(timeout: 25), "the copies page did not come")
        keepViewing.tap()
        XCTAssertTrue(app.buttons["onboarding.open"].waitForExistence(timeout: 6), "no receipt after keeping viewing only")
        let copies = app.descendants(matching: .any)["onboarding.receipt.copies"]
        XCTAssertTrue(copies.label.contains("Off"), "the receipt doesn't say copies are off: \(copies.label)")
        keep(app, "receipt-off")
    }

    func test5AnAccountWithoutEmail() {
        walk = "no-email"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "-onboardingCompleted", "NO",
                               "-calendarWriteBack.questionAnswered", "NO", "-calendarWriteBack.userConfigured", "NO",
                               "--onboarding-sample", "--onboarding-step", "connect"]
        app.withoutSpaceSync()
        app.launch()
        let go = app.buttons["onboarding.continue"]
        XCTAssertTrue(go.waitForExistence(timeout: 25), "the calendar page did not come")
        go.tap()
        answerTheQuestions(app, email: false)
        XCTAssertTrue(text(containing: "What makes you busy?", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["onboarding.calendar.problem"].exists, "not being offered Email was shown as a problem")
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.copies.keep"].firstMatch.waitForExistence(timeout: 6) ? app.buttons["onboarding.copies.keep"].tap() : ()
        XCTAssertTrue(app.buttons["onboarding.open"].waitForExistence(timeout: 6))
        let email = app.descendants(matching: .any)["onboarding.receipt.email"]
        XCTAssertTrue(email.label.contains("Unavailable"), "Email came on for an account not offered it: \(email.label)")
        keep(app, "receipt-without-email")
    }

    func test6AStableBuildIsCalendarOnly() {
        walk = "stable"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "-onboardingCompleted", "NO",
                               "--onboarding-stable", "--onboarding-step", "connect"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(text(containing: "Bring in your calendars", in: app).waitForExistence(timeout: 25), "the calendar page did not come")
        XCTAssertFalse(text(containing: "only reads", in: app).exists, "Banana edits events too")
        XCTAssertFalse(app.switches["onboarding.email"].exists, "Stable mentions Email")
        XCTAssertFalse(text(containing: "mail", in: app).exists, "Stable mentions Email")
        keep(app, "stable-connect")
    }

    func test7SomeoneWithAnAccountSkipsTheQuestions() {
        walk = "returning"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "-onboardingCompleted", "NO", "-onboardingStep", "welcome",
                               "--onboarding-sample", "--onboarding-start-disconnected", "--onboarding-returning"]
        app.withoutSpaceSync()
        app.launch()
        let go = app.buttons["onboarding.continue"]
        XCTAssertTrue(go.waitForExistence(timeout: 25), "no welcome")
        go.tap()
        let google = app.buttons["google.continue"]
        XCTAssertTrue(google.waitForExistence(timeout: 6), "signing in is not the page after the welcome")
        keep(app, "sign-in")
        google.tap()
        XCTAssertTrue(app.buttons["plan.calendar.connect"].waitForExistence(timeout: 15)
                      || app.otherElements["plan"].waitForExistence(timeout: 1), "the plan did not open after signing in")
        XCTAssertFalse(text(containing: "What should Banana look after?", in: app).exists, "someone with an account was asked again")
        keep(app, "plan")
    }

    private func answerTheQuestions(_ app: XCUIApplication, email: Bool) {
        let go = app.buttons["onboarding.continue"]
        XCTAssertTrue(text(containing: "What should Banana look after?", in: app).waitForExistence(timeout: 6), "the modules page did not come")
        let row = app.descendants(matching: .any)["onboarding.email"].firstMatch
        XCTAssertEqual(row.exists, email, "Email is listed exactly when the account has it")
        if email { XCTAssertEqual(row.value as? String, "Always on") }
        pause(0.6)
        keep(app, "modules")
        go.tap()
        XCTAssertTrue(text(containing: "When do you wake up?", in: app).waitForExistence(timeout: 6), "the wake question did not come")
        go.tap()
        XCTAssertTrue(text(containing: "When do you wind down?", in: app).waitForExistence(timeout: 6), "the wind-down question did not come")
        go.tap()
    }

    private func say(_ text: String) {
        guard let folder else { return }
        let file = folder.appending(path: "\(device)-\(walk)-walk.txt")
        let data = Data((text + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            guard (try? handle.seekToEnd()) != nil else { return }
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
    }

    private func collect(_ element: XCUIElementSnapshot, into lines: inout [String], indent: String) {
        let frame = element.frame
        let label = element.label.replacingOccurrences(of: "\n", with: " / ")
        let size = "\(Int(frame.width))x\(Int(frame.height))"
        switch element.elementType {
        case .staticText where !label.isEmpty:
            lines.append("\(indent)text    \(label)")
        case .button where !label.isEmpty || !element.identifier.isEmpty:
            lines.append("\(indent)button  \(label.isEmpty ? "(\(element.identifier))" : label)  [\(size)]\(element.isEnabled ? "" : " off")")
        case .switch, .toggle:
            lines.append("\(indent)switch  \(label) = \(element.value as? String ?? "?")  [\(size)]")
        case .link where !label.isEmpty:
            lines.append("\(indent)link    \(label)  [\(size)]")
        case .textField, .secureTextField, .searchField:
            lines.append("\(indent)field   \(label.isEmpty ? (element.placeholderValue ?? "") : label)  [\(size)]")
        default:
            break
        }
        for child in element.children { collect(child, into: &lines, indent: indent) }
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    private func assertFullSize(_ element: XCUIElement, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        guard element.exists else { return XCTFail("\(name) isn't there", file: file, line: line) }
        XCTAssertGreaterThanOrEqual(element.frame.height, 43.5, "\(name) is \(Int(element.frame.height)) points tall", file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.width, 43.5, "\(name) is \(Int(element.frame.width)) points wide", file: file, line: line)
    }

    private func text(containing words: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    private func day(saying words: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Your day:' AND label CONTAINS %@", words)).firstMatch
    }

    @discardableResult
    private func answerPrompt(allow: Bool, _ app: XCUIApplication, at place: String) -> Bool {
        guard springboard.alerts.firstMatch.waitForExistence(timeout: 30) else { return false }
        keep(app, "\(place)-the-systems-question")
        let buttons = springboard.alerts.firstMatch.buttons
        let wanted = buttons.matching(NSPredicate(format: allow ? "label BEGINSWITH 'Allow While' OR label == 'Allow' OR label == 'OK' OR label == 'Continue'"
                                                                : "label BEGINSWITH 'Don' OR label == 'Cancel'")).firstMatch
        (wanted.exists ? wanted : buttons.element(boundBy: buttons.count - 1)).tap()
        pause(1.2)
        return true
    }

    private static let googleSheetClose = NSPredicate(format: "identifier == 'Close' OR label == 'Cancel'")

    private func cancelGoogleSheet(_ app: XCUIApplication) -> Bool {
        let safari = XCUIApplication(bundleIdentifier: "com.apple.SafariViewService")
        for host in [app, safari, springboard] {
            let cancel = host.buttons.matching(Self.googleSheetClose).firstMatch
            if cancel.waitForExistence(timeout: 3) { cancel.tap(); return true }
        }
        return false
    }

    private func openAndCancelGoogle(_ app: XCUIApplication, at place: String) {
        let tapped = Date()
        let sheet = app.buttons.matching(Self.googleSheetClose).firstMatch
        var systemAsked = false
        while Date().timeIntervalSince(tapped) < 45, !sheet.exists {
            if springboard.alerts.firstMatch.exists {
                systemAsked = true
                keep(app, "\(place)-the-systems-question")
                springboard.alerts.firstMatch.buttons["Continue"].tap()
            }
            pause(0.4)
        }
        say(String(format: "Google's page was there %.1f s after the tap; the system asked first: %@",
                   Date().timeIntervalSince(tapped), systemAsked ? "yes" : "no"))
        XCTAssertTrue(sheet.exists, "Google's page never came")
        pause(2.5)
        keep(app, "\(place)-googles-page")
        XCTAssertTrue(cancelGoogleSheet(app), "Google's sheet had no Cancel the test could find")
        pause(1.5)
    }

    func test1TheFirstRunTapByTap() throws {
        executionTimeAllowance = 300
        walk = "first"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "--modules", "plan",
                               "--onboarding-stable",
                               "-onboardingCompleted", "NO", "-onboardingStep", "welcome", "-finishSetupDismissed", "NO",
                               "-remindersAskedNotAllowed", "NO"]
        app.withoutSpaceSync()
        app.launch()

        XCTAssertTrue(text(containing: "A little lighter", in: app).waitForExistence(timeout: 25), "no welcome")
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "a system prompt before anything was explained")
        keep(app, "welcome")

        let go = app.buttons["onboarding.continue"]
        assertFullSize(go, "Build my day")
        XCTAssertFalse(app.buttons["demo.open"].exists, "Sample data is available only to dedicated tests")
        XCTAssertLessThanOrEqual(app.staticTexts.count, 10, "the welcome has grown more to read")
        XCTAssertLessThanOrEqual(go.frame.width, 561, "the page isn't kept to a column")

        go.tap()
        let google = app.buttons["google.continue"]
        XCTAssertTrue(google.waitForExistence(timeout: 6), "the calendar step did not come")
        XCTAssertTrue(text(containing: "Bring in your calendars", in: app).exists)
        XCTAssertFalse(app.switches["onboarding.email"].exists, "Mail has its own switch again")
        pause(0.6)
        keep(app, "calendar-step")
        assertFullSize(google, "Continue with Google")
        assertFullSize(app.buttons["onboarding.notNow"], "Not now")
        assertFullSize(app.buttons["Back"], "Back")

        app.buttons["Back"].tap()
        XCTAssertTrue(text(containing: "A little lighter", in: app).waitForExistence(timeout: 4), "Back did not return to the welcome")
        go.tap()
        XCTAssertTrue(google.waitForExistence(timeout: 6))

        if ProcessInfo.processInfo.environment["ONBOARDING_GOOGLE"] == "1" {
            google.tap()
            pause(1)
            keep(app, "a-second-after-continue-with-google")
            openAndCancelGoogle(app, at: "first-run")
            keep(app, "after-closing-googles-page")
            XCTAssertFalse(app.staticTexts["onboarding.calendar.problem"].exists, "closing the page was reported as a problem")
        }

        app.buttons["onboarding.notNow"].tap()
        XCTAssertTrue(text(containing: "What should Banana look after?", in: app).waitForExistence(timeout: 6), "the modules page did not come")
        XCTAssertTrue(text(containing: "Plan your day", in: app).exists, "the plan isn't listed")
        let modules = ["workouts", "food", "notes", "podcasts"].map { app.buttons["onboarding.module.\($0)"] }
        let everything = app.buttons["onboarding.module.everything"]
        for row in modules + [everything] {
            XCTAssertTrue(row.exists, "the page is missing \(row.identifier)")
            XCTAssertFalse(row.isSelected, "a new install starts with more than the plan")
            XCTAssertFalse(row.label.contains("Beta"))
            XCTAssertFalse(row.label.contains("Coming soon"))
        }
        XCTAssertFalse(app.descendants(matching: .any)["onboarding.email"].exists, "a build without Email offers it")
        modules[1].tap()
        XCTAssertTrue(modules[1].isSelected, "Food didn't tick")
        modules[1].tap()
        XCTAssertFalse(modules[1].isSelected, "Food didn't untick")
        everything.tap()
        XCTAssertTrue(everything.isSelected && modules.allSatisfy(\.isSelected), "Everything didn't tick them all")
        pause(0.6)
        keep(app, "modules-everything")
        assertFullSize(app.buttons["Back"], "Back")

        go.tap()
        XCTAssertTrue(text(containing: "When do you wake up?", in: app).waitForExistence(timeout: 6), "the wake question did not come")
        let wake = app.descendants(matching: .any)["onboarding.wake.time"]
        XCTAssertTrue(wake.label.contains("6:30"), "the question doesn't start where the Wake routine is: \(wake.label)")
        let quarterPast = app.buttons["onboarding.time.\(6 * 60 + 45)"]
        assertFullSize(quarterPast, "a time on the strip")
        quarterPast.tap()
        XCTAssertTrue(waitUntil { wake.label.contains("6:45") }, "choosing a time didn't change it")
        pause(0.6)
        keep(app, "wake-answered")
        assertFullSize(app.buttons["onboarding.skip"], "Skip")

        go.tap()
        XCTAssertTrue(text(containing: "When do you wind down?", in: app).waitForExistence(timeout: 6), "the wind-down question did not come")
        app.buttons["onboarding.time.\(21 * 60 + 30)"].tap()
        let ten = app.buttons["onboarding.time.\(22 * 60)"]
        XCTAssertTrue(ten.waitForExistence(timeout: 4), "the strip didn't follow the choice")
        ten.tap()
        XCTAssertTrue(waitUntil { app.descendants(matching: .any)["onboarding.windDown.time"].label.contains("10:00") })
        pause(0.6)
        keep(app, "wind-down-question")

        go.tap()
        XCTAssertTrue(app.buttons["plan.calendar.connect"].waitForExistence(timeout: 10), "the plan did not open")
        pause(1)
        keep(app, "first-sight-of-the-app")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 6),
                       "the system asked for something nobody had asked Banana for")
        keep(app, "the-plan-once-settled")
        if device == "phone" {
            let windDown = try revealCalendarButton("Wind down", in: app)
            let clock = windDown.label.lowercased().replacingOccurrences(of: ":00", with: "")
                .filter { $0.isLetter || $0.isNumber }
            XCTAssertTrue(clock.contains("10pm"), "The visible wind-down must use the chosen 10 PM time: \(windDown.label)")
        }

        let rest = app.buttons["plan.setup.rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 4), "no way to the rest of setup without a calendar")
        assertFullSize(rest, "Set up the rest")
        assertFullSize(app.buttons["plan.calendar.connect"], "Connect")
        rest.tap()
        XCTAssertTrue(app.navigationBars["Set up Banana"].waitForExistence(timeout: 5), "the setup list did not open")
        pause(0.8)
        keep(app, "setup-list")
        let items = device == "ipad" ? ["calendar", "reminders", "notifications", "location", "music"]
                                     : ["calendar", "reminders", "alarms", "notifications", "location", "health", "music"]
        for item in items {
            XCTAssertTrue(app.buttons["setup.row.\(item)"].exists, "the list has no \(item) row")
        }
        XCTAssertTrue(text(containing: "0 of \(items.count) set up", in: app).exists, "a fresh install isn't 0 of \(items.count)")

        app.buttons["setup.row.notifications"].tap()
        let allow = app.buttons["setup.primer.allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 4), "no explanation page for notifications")
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "the system asked before the page's button was pressed")
        pause(0.6)
        keep(app, "notifications-explained")
        assertFullSize(allow, "Turn on notifications")
        assertFullSize(app.buttons["setup.primer.notNow"], "Not now")
        app.buttons["setup.primer.notNow"].tap()

        XCTAssertTrue(app.buttons["setup.row.reminders"].waitForExistence(timeout: 4))
        app.buttons["setup.row.reminders"].tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 4), "no explanation page for Reminders")
        pause(0.6)
        keep(app, "reminders-explained")
        allow.tap()
        XCTAssertTrue(answerPrompt(allow: false, app, at: "reminders"), "no system prompt for Reminders")
        XCTAssertTrue(app.buttons["setup.primer.settings"].waitForExistence(timeout: 12), "a refusal has no way to Settings")
        keep(app, "reminders-refused")
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(app.buttons["setup.row.location"].waitForExistence(timeout: 4))
        app.buttons["setup.row.location"].tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 4), "no explanation page for location")
        pause(0.6)
        keep(app, "location-explained")
        allow.tap()
        XCTAssertTrue(answerPrompt(allow: true, app, at: "location"), "no system prompt for location")
        XCTAssertTrue(app.buttons["setup.row.location"].waitForExistence(timeout: 8), "allowing did not return to the list")
        pause(0.8)
        keep(app, "setup-list-after-two")
        XCTAssertTrue(text(containing: "1 of \(items.count) set up", in: app).exists, "an allowed item didn't count, or a refused one did")

        if device == "phone" {
            app.buttons["setup.row.health"].tap()
            XCTAssertTrue(allow.waitForExistence(timeout: 4), "no explanation page for Health")
            pause(0.6)
            keep(app, "health-explained")
            allow.tap()
            let hosts = [app, springboard, XCUIApplication(bundleIdentifier: "com.apple.Health")]
            let asked = Date()
            var sheet: XCUIElement?
            while sheet == nil, Date().timeIntervalSince(asked) < 75 {
                sheet = hosts.flatMap { [$0.buttons["Don\u{2019}t Allow"].firstMatch, $0.staticTexts["Don\u{2019}t Allow"].firstMatch] }
                    .first { $0.exists && $0.isHittable }
                if sheet == nil {
                    if let host = hosts.first(where: { $0.navigationBars["Health Access"].exists }),
                       host.tables.firstMatch.exists { host.tables.firstMatch.swipeUp() }
                    pause(0.5)
                }
            }
            say(String(format: "Health's sheet: %@ after %.1f s", sheet == nil ? "never came" : "there", Date().timeIntervalSince(asked)))
            keep(app, "healths-own-sheet")
            if let sheet {
                sheet.tap()
                pause(1.5)
                for host in hosts {
                    let ok = host.buttons["OK"].firstMatch
                    if ok.exists, ok.isHittable { ok.tap(); break }
                }
                XCTAssertTrue(app.buttons["setup.primer.health"].waitForExistence(timeout: 6), "a declined Health has no way to the Health app")
                keep(app, "health-declined")
                app.navigationBars.buttons.firstMatch.tap()
                XCTAssertTrue(app.buttons["setup.row.health"].waitForExistence(timeout: 4))
                pause(0.6)
                keep(app, "setup-list-after-health")
                XCTAssertTrue(text(containing: "1 of \(items.count) set up", in: app).exists, "declining Health counted as setting it up")
            } else {
                if app.navigationBars["Apple Health"].exists { app.navigationBars.buttons.firstMatch.tap() }
                let waited = Date()
                while !app.buttons["setup.row.health"].exists, Date().timeIntervalSince(waited) < 60 {
                    let late = hosts.flatMap { [$0.buttons["Don\u{2019}t Allow"].firstMatch, $0.staticTexts["Don\u{2019}t Allow"].firstMatch, $0.buttons["OK"].firstMatch] }
                        .first { $0.exists && $0.isHittable }
                    if let late { late.tap() } else if app.navigationBars["Apple Health"].exists {
                        app.navigationBars.buttons.firstMatch.tap()
                    } else if app.buttons["plan.setup.rest"].exists {
                        app.buttons["plan.setup.rest"].tap()
                    } else if app.buttons["plan.setup.open"].exists {
                        app.buttons["plan.setup.open"].tap()
                    }
                    pause(1)
                }
                XCTAssertTrue(app.buttons["setup.row.health"].waitForExistence(timeout: 4))
            }
        }

        app.buttons["setup.row.calendar"].tap()
        XCTAssertTrue(app.buttons["google.continue"].waitForExistence(timeout: 4), "the calendar row has no explanation page")
        pause(0.5)
        keep(app, "calendar-from-the-list")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["sheet.close"].firstMatch.tap()
        pause(1)

        for name in ["mail", "body", "notes", "library"] {
            let button = app.buttons["shell.page.\(name)"]
            let switcher = app.buttons["shell.switcher"].firstMatch
            if !(button.exists && button.isHittable), switcher.exists { switcher.tap(); pause(0.5) }
            guard button.exists, button.isHittable else { continue }
            button.tap()
            pause(2)
            keep(app, "tab-\(name)")
            XCTAssertFalse(springboard.alerts.firstMatch.exists, "\(name) asked the system for something by itself")
        }
        app.openPage("plan"); pause(1)

        let more = app.buttons["mobile.week.more"].firstMatch
        guard more.waitForExistence(timeout: 4), more.isHittable else { keep(app, "no-more-menu"); return }
        more.tap()
        pause(0.8)
        keep(app, "plan-menu")
        XCTAssertTrue(app.buttons["Finish setup"].firstMatch.waitForExistence(timeout: 3), "the plan's menu has no Finish setup")
    }

    func testEmailOnboardingScreenshots() {
        continueAfterFailure = false
        walk = "email-onboarding"
        let app = launchConnectionSample(at: "welcome")
        let go = app.buttons["onboarding.continue"]
        XCTAssertTrue(go.waitForExistence(timeout: 25))
        keep(app, "welcome")
        go.tap()

        let google = app.buttons["google.continue"]
        XCTAssertTrue(google.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["onboarding.connect.calendarAndEmail"].exists)
        XCTAssertFalse(app.buttons["onboarding.connect.calendarOnly"].exists)
        XCTAssertTrue(app.buttons["onboarding.notNow"].exists)
        pause(0.5)
        keep(app, "connect-google")
        google.tap()
        answerTheQuestions(app, email: true)

        XCTAssertTrue(app.switches["onboarding.busy.Work"].waitForExistence(timeout: 8))
        pause(0.5)
        keep(app, "which-calendars-make-you-busy")
        go.tap()

        let copies = app.buttons["onboarding.copies.create"]
        XCTAssertTrue(copies.waitForExistence(timeout: 8))
        XCTAssertTrue(waitUntil(timeout: 10) { copies.isEnabled })
        XCTAssertEqual(copies.label, "Create 12 Busy events")
        pause(0.5)
        keep(app, "review-busy-copies")
        copies.tap()

        let openEmail = app.buttons["onboarding.openEmail"]
        XCTAssertTrue(openEmail.waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["onboarding.receipt.email"].label.contains("Connected"))
        pause(0.5)
        keep(app, "setup-complete")
        openEmail.tap()

        XCTAssertTrue(app.collectionViews["mail.list"].firstMatch.waitForExistence(timeout: 20))
        pause(0.8)
        keep(app, "first-inbox")
    }

    func testDecliningEmailInGoogleStillSetsUpCalendar() {
        continueAfterFailure = false
        walk = "email-declined"
        let app = launchConnectionSample(at: "connect", gmailGranted: false)
        let google = app.buttons["google.continue"]
        XCTAssertTrue(google.waitForExistence(timeout: 25))
        XCTAssertTrue(app.buttons["onboarding.notNow"].exists)
        google.tap()
        answerTheQuestions(app, email: true)

        XCTAssertTrue(app.switches["onboarding.busy.Work"].waitForExistence(timeout: 8))
        app.buttons["onboarding.continue"].tap()
        let viewingOnly = app.buttons["onboarding.copies.keep"]
        XCTAssertTrue(viewingOnly.waitForExistence(timeout: 8))
        viewingOnly.tap()

        XCTAssertTrue(app.buttons["onboarding.open"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["onboarding.receipt.email"].label.contains("Not connected"))
        XCTAssertFalse(app.buttons["onboarding.openEmail"].exists)
        pause(0.5)
        keep(app, "calendar-connected")
    }

    func testFailedCalendarLoadCanDeferToReceipt() {
        continueAfterFailure = false
        walk = "calendar-defer"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "--modules", "plan", "-onboardingCompleted", "NO",
                               "-calendarWriteBack.questionAnswered", "NO", "-calendarWriteBack.userConfigured", "NO",
                               "--onboarding-sample", "--onboarding-email-eligible", "--onboarding-calendars-fail",
                               "--onboarding-step", "calendars"]
        app.withoutSpaceSync()
        app.launch()

        let problem = app.staticTexts["onboarding.calendars.problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 25), "failed calendar message did not appear")
        let retry = app.buttons["onboarding.calendars.retry"]
        XCTAssertTrue(retry.exists && retry.isHittable, "calendar Retry button is not focusable and hittable")
        assertFullSize(retry, "Retry")
        let go = app.buttons["onboarding.continue"]
        XCTAssertTrue(go.exists && !go.isEnabled, "Continue should stay disabled while calendars failed to load")
        let skip = app.buttons["onboarding.calendars.skip"]
        XCTAssertTrue(skip.exists && skip.isHittable, "Set up calendars later button did not appear")
        XCTAssertEqual(skip.label, "Set up calendars later")
        assertFullSize(skip, "Set up calendars later")
        pause(0.5)
        keep(app, "calendars-failed")

        skip.tap()
        let open = app.buttons["onboarding.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 8), "deferring calendars did not advance to Done receipt")
        let account = app.descendants(matching: .any)["onboarding.receipt.calendar"]
        XCTAssertTrue(account.label.contains("noor@plan.example"), "receipt lost connected account: \(account.label)")
        let email = app.descendants(matching: .any)["onboarding.receipt.email"]
        XCTAssertTrue(email.label.contains("Connected"), "receipt lost email status: \(email.label)")
        let shown = app.descendants(matching: .any)["onboarding.receipt.shown"]
        XCTAssertTrue(shown.label.contains("Set up later"), "deferred Shown row should say Set up later: \(shown.label)")
        let busy = app.descendants(matching: .any)["onboarding.receipt.busy"]
        XCTAssertTrue(busy.label.contains("Set up later"), "deferred Busy row should say Set up later: \(busy.label)")
        XCTAssertTrue(app.buttons["onboarding.openEmail"].exists, "Open Email should remain available for eligible account")
        pause(0.5)
        keep(app, "receipt-deferred")

        open.tap()
        XCTAssertTrue(app.buttons["plan.calendar.connect"].waitForExistence(timeout: 15)
                      || app.otherElements["plan"].waitForExistence(timeout: 1), "deferred receipt did not open the app")
    }

    func testFailedCalendarLoadRecoversOnRetry() {
        continueAfterFailure = false
        walk = "calendar-retry"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "--modules", "plan", "-onboardingCompleted", "NO",
                               "-calendarWriteBack.questionAnswered", "NO", "-calendarWriteBack.userConfigured", "NO",
                               "--onboarding-sample", "--onboarding-email-eligible",
                               "--onboarding-calendars-fail", "--onboarding-calendars-recover-on-retry",
                               "--onboarding-step", "calendars"]
        app.withoutSpaceSync()
        app.launch()

        let retry = app.buttons["onboarding.calendars.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 25), "calendar Retry button did not appear")
        XCTAssertTrue(app.buttons["onboarding.calendars.skip"].exists)
        XCTAssertFalse(app.buttons["onboarding.continue"].isEnabled)

        retry.tap()
        XCTAssertTrue(app.switches["onboarding.busy.Work"].waitForExistence(timeout: 8), "calendars did not load after Retry")
        XCTAssertFalse(app.buttons["onboarding.calendars.skip"].exists, "skip button should disappear once calendars load")
        XCTAssertFalse(app.staticTexts["onboarding.calendars.problem"].exists)
        XCTAssertTrue(app.buttons["onboarding.continue"].isEnabled, "Continue should enable once calendars load")
        pause(0.5)
        keep(app, "calendars-recovered")
    }

    func testFailedCopyPreviewExposesAccessibleRetryButton() {
        continueAfterFailure = false
        walk = "copies-retry"
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "--modules", "plan", "-onboardingCompleted", "NO",
                               "-calendarWriteBack.questionAnswered", "NO", "-calendarWriteBack.userConfigured", "NO",
                               "--onboarding-sample", "--onboarding-copies-fail", "--onboarding-copies-recover-on-retry",
                               "--onboarding-step", "copies"]
        app.withoutSpaceSync()
        app.launch()

        let problem = app.staticTexts["onboarding.copies.problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 25), "failed copy preview message did not appear")
        let retry = app.buttons["onboarding.copies.retry"]
        XCTAssertTrue(retry.exists && retry.isHittable, "Copy Busy Time Retry button must be exposed and hittable")
        assertFullSize(retry, "Retry")
        let create = app.buttons["onboarding.copies.create"]
        XCTAssertTrue(create.exists && !create.isEnabled)
        pause(0.5)
        keep(app, "copies-failed")

        retry.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { create.isEnabled }, "tapping Retry did not reload copy preview")
        XCTAssertEqual(create.label, "Create 12 Busy events")
        XCTAssertFalse(app.buttons["onboarding.copies.retry"].exists)
        pause(0.5)
        keep(app, "copies-recovered")
    }

    private func launchConnectionSample(at stage: String, gmailGranted: Bool = true) -> XCUIApplication {
        XCUIDevice.shared.orientation = device == "ipad" ? .landscapeLeft : .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "--modules", "plan", "-onboardingCompleted", "NO",
                               "-calendarWriteBack.questionAnswered", "NO", "-calendarWriteBack.userConfigured", "NO",
                               "--onboarding-sample", "--onboarding-email-eligible", "--onboarding-start-disconnected",
                               "--mail-fresh", "--onboarding-step", stage]
        if !gmailGranted { app.launchArguments.append("--onboarding-gmail-unticked") }
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    func test2WhatThePlanAsksAndTheSetupLine() {
        walk = "line"
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "plan", "--plan", "-planMode", "day", "--store-capture",
                               "--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES", "--busy-question-preview"]
        app.withoutSpaceSync()
        app.launch()

        let choose = app.buttons["plan.busy.allow"]
        XCTAssertTrue(choose.waitForExistence(timeout: 25), "the plan doesn't ask about busy calendars")
        XCTAssertFalse(app.buttons["calendars.continue"].exists, "the question opened by itself")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 4), "the system asked for something by itself")
        pause(1)
        keep(app, "plan-asks-about-calendars")
        assertFullSize(choose, "Choose")
        assertFullSize(app.buttons["plan.busy.later"], "Not now, on the busy card")
        choose.tap()
        let yes = app.buttons["calendars.continue"]
        XCTAssertTrue(yes.waitForExistence(timeout: 6), "Choose did not open the question")
        pause(1)
        keep(app, "busy-calendars-question")
        XCTAssertTrue(app.staticTexts["Copy busy time to Google Calendar?"].exists)
        XCTAssertFalse(text(containing: "write availability", in: app).exists, "the app's own jargon is back")
        assertFullSize(yes, "Enable busy copies")
        let decline = app.buttons["calendars.skipCopying"]
        let addAccount = app.buttons["calendars.addAccount"]
        assertFullSize(decline, "Don’t copy busy time")
        assertFullSize(addAccount, "Add another Google account")
        XCTAssertTrue(decline.isEnabled)
        XCTAssertFalse(yes.frame.intersects(decline.frame))
        XCTAssertFalse(decline.frame.intersects(addAccount.frame))
        yes.tap()
        XCTAssertTrue(choose.waitForNonExistence(timeout: 6), "answered, and the plan still asks")

        let turnOn = app.buttons["plan.notifications.allow"]
        if !turnOn.waitForExistence(timeout: 8), app.buttons["plan.setup.open"].exists {
            XCTAssertTrue(app.buttons["plan.setup.open"].waitForExistence(timeout: 10),
                          "with no meeting ahead the plan goes on to the setup line\n\(app.debugDescription)")
            say("no meeting left today: the alerts card is not asked for")
        } else {
            XCTAssertTrue(turnOn.exists, "the plan doesn't ask about alerts\n\(app.debugDescription)")
            let sample = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'A sample notification.'")).firstMatch
            XCTAssertTrue(sample.exists, "the ask has no sample")
            say("alert sample: \(sample.label)")
            XCTAssertFalse(springboard.alerts.firstMatch.exists, "the system asked before the card's button was pressed")
            pause(0.6)
            keep(app, "plan-asks-about-alerts")
            assertFullSize(app.buttons["plan.notifications.later"], "Not now, on the alerts card")
            turnOn.tap()
            XCTAssertTrue(answerPrompt(allow: true, app, at: "alerts"), "no system prompt for alerts")
            XCTAssertTrue(turnOn.waitForNonExistence(timeout: 8), "allowed, and the plan still asks")
        }

        let line = app.buttons["plan.setup.open"]
        XCTAssertTrue(line.waitForExistence(timeout: 25), "the plan has no setup line (a fresh install is needed: an earlier walk hides it)")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 4), "the system asked for something by itself")
        pause(1)
        keep(app, "plan-with-the-setup-line")
        assertFullSize(line, "the setup line")
        let hide = app.buttons["plan.setup.hide"]
        assertFullSize(hide, "Hide setup")

        line.tap()
        XCTAssertTrue(app.navigationBars["Set up Banana"].waitForExistence(timeout: 5), "the line did not open the list")
        pause(0.8)
        keep(app, "setup-list")
        XCTAssertTrue(app.buttons["setup.row.calendar"].exists, "a finished row lost its place")
        app.buttons["sheet.close"].firstMatch.tap()
        pause(0.8)

        hide.tap()
        pause(0.8)
        keep(app, "line-hidden")
        XCTAssertFalse(line.exists, "the line is still there")
        XCTAssertTrue(text(containing: "Setup is in the", in: app).exists, "hiding didn't say where setup went")

        app.buttons["mobile.week.more"].firstMatch.tap()
        let item = app.buttons["Finish setup"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), "hidden meant gone: the menu has no Finish setup")
        item.tap()
        XCTAssertTrue(app.navigationBars["Set up Banana"].waitForExistence(timeout: 5), "the menu did not open the list")
        pause(0.6)
        keep(app, "setup-list-from-the-menu")
    }
}
