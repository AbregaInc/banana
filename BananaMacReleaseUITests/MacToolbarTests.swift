import XCTest
import AppKit
import Darwin

final class MacToolbarTests: XCTestCase {
    private var app: XCUIApplication!
    private var candidate: URL!
    private var candidateInfo: Data!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let home = getpwuid(getuid())?.pointee.pw_dir,
              FileManager.default.fileExists(atPath: String(cString: home) + "/.config/banana/mac-release-test-account"),
              let path = ProcessInfo.processInfo.environment["BANANA_TOOLBAR_APP"],
              let identifier = Bundle(path: path)?.bundleIdentifier,
              !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == identifier }) else {
            throw NSError(domain: "MacToolbarTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Use an idle dedicated test account and an explicit fixture app; never the owner's desktop."])
        }
        candidate = URL(filePath: path).resolvingSymlinksInPath()
        candidateInfo = try Data(contentsOf: candidate.appending(path: "Contents/Info.plist"))
        app = XCUIApplication(url: candidate)
        app.launchArguments = ["--ui-audit", "--disable-icloud", "--mac-section", "plan"]
        if name.contains("Scheduling") {
            app.launchArguments = ["--ui-audit", "--disable-icloud", "--mac-section", "plan", "--mail", "--mail-fresh",
                                   "--booking-fixture", "--booking-linked", "--modules", "everything",
                                   "-onboardingCompleted", "YES"]
        }
        if name.contains("FieldPrompt") { app.launchArguments += ["--mac-new-event"] }
        if name.contains("BodySidebar") { app.launchArguments += ["--modules", "everything", "-onboardingCompleted", "YES"] }
        app.launch()
        if name.contains("FieldPrompt") {
            for bundle in ["com.apple.UserNotificationCenter", "com.apple.coreservices.uiagent"] {
                let system = XCUIApplication(bundleIdentifier: bundle)
                let deny = system.buttons.matching(NSPredicate(format: "title == %@ OR title == %@", "Don’t Allow", "Don't Allow")).firstMatch
                if deny.waitForExistence(timeout: 5) && deny.isHittable { deny.click() }
            }
            app.activate()
        }
    }

    override func tearDownWithError() throws {
        if let app, app.state != .notRunning {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "mac-toolbar-final"
            image.lifetime = .keepAlways
            add(image)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "mac-toolbar-accessibility"
            tree.lifetime = .keepAlways
            add(tree)
            app.terminate()
        }
        if let candidate, let candidateInfo {
            XCTAssertEqual(try Data(contentsOf: candidate.appending(path: "Contents/Info.plist")), candidateInfo,
                           "The fixture candidate must not be replaced by an automatic update")
        }
    }

    private func wait(_ description: String, _ predicate: @escaping () -> Bool) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, description)
    }

    private var period: XCUIElement { app.descendants(matching: .any)["mac.planner.view"].firstMatch }
    private var toggle: XCUIElement { app.buttons["shell.railToggle"] }

    func testSettingsSidebarOpensDesktopLinkAndAbout() throws {
        guard Bundle(url: candidate)?.bundleIdentifier?.hasSuffix(".beta") == true else {
            throw XCTSkip("Desktop Link is available in Beta.")
        }
        app.typeKey(",", modifierFlags: .command)
        let sidebar = app.descendants(matching: .any)["settings.sidebar"].firstMatch
        let desktopLink = app.descendants(matching: .any)["settings.page.desktopLink"].firstMatch
        let about = app.descendants(matching: .any)["settings.page.about"].firstMatch
        wait("Desktop Link is selectable in the Settings sidebar") {
            sidebar.exists && desktopLink.isEnabled && desktopLink.isHittable
        }
        desktopLink.click()
        let share = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR title == %@ OR value == %@", "Share this Mac", "Share this Mac", "Share this Mac")).firstMatch
        let qrCode = app.buttons["Show QR Code…"]
        wait("Desktop Link opens its pairing settings") { share.exists || qrCode.exists }

        wait("About is selectable in the Settings sidebar") { about.isEnabled && about.isHittable }
        about.click()
        let version = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Version ", "Version ")).firstMatch
        wait("About opens its version settings") { version.exists }
        XCTAssertGreaterThan(version.frame.minX, sidebar.frame.midX)
        let settings = app.windows.containing(.any, identifier: "settings.sidebar").firstMatch
        XCTAssertGreaterThan(settings.frame.width - sidebar.frame.width, sidebar.frame.width)
    }

    func testBodySidebarOpensWorkoutsFoodAndTaken() {
        wait("Sidebar control is available") { self.toggle.isHittable }
        if toggle.label == "Show sidebar" { toggle.click() }
        let body = app.buttons["shell.page.body"]
        wait("Body is a destination") { body.isHittable }
        body.click()

        let toolbar = app.toolbars.firstMatch
        let previousWeek = toolbar.buttons["Previous week"]
        let previousDay = toolbar.buttons["Previous day"]
        let food = app.textFields["nutrition.phrase"].firstMatch
        for page in ["workouts", "food", "taken"] {
            let row = app.buttons["shell.body." + page]
            wait("Body has a \(page) destination") { row.isHittable }
            row.click()
            wait("The selected Body destination has its date controls in the toolbar") {
                row.isSelected && (page == "workouts" ? previousWeek : previousDay).isHittable
            }
            XCTAssertEqual(food.exists, page == "food")
        }
    }

    func testDetailsAndChatKeepTheLeftSidebarAndSearch() {
        let details = app.buttons["shell.details"]
        let chat = app.buttons["shell.ai"]
        let search = app.textFields["shell.field"]
        wait("Sidebar, Details, Chat, and search are available") {
            self.toggle.isHittable && details.isHittable && chat.isHittable && search.isHittable
        }
        let baseline = search.frame
        let sidebarLabel = toggle.label
        XCTAssertGreaterThanOrEqual(details.frame.minX, search.frame.maxX)
        details.click()
        wait("Details has a dedicated panel") { details.label == "Hide details" }
        chat.click()
        wait("Chat takes the side panel") { chat.label == "Hide chat" && details.label == "Show details" }
        details.click()
        wait("Details can be reopened directly") { details.label == "Hide details" && chat.label == "Show chat" }
        XCTAssertEqual(toggle.label, sidebarLabel)
        XCTAssertEqual(search.frame.minX, baseline.minX, accuracy: 1)
    }

    private func checkRailWidth() {
        let icon = app.buttons["shell.page.plan"]
        let sidebar = app.descendants(matching: .any)["app.sidebar"].firstMatch
        wait("The native sidebar is 202 points wide") {
            icon.isHittable && sidebar.exists && abs(sidebar.frame.width - 202) <= 1
        }
    }

    private func checkPlacement(_ name: String) {
        let previous = app.buttons["plan.previous"], next = app.buttons["plan.next"]
        let today = app.buttons["plan.today"]
        let date = app.descendants(matching: .any)["plan.dateRange"].firstMatch
        wait("All navigation controls remain reachable") {
            self.toggle.isHittable && previous.isHittable && today.isHittable && next.isHittable && date.exists && self.period.exists
        }
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(toggle.frame.maxX, window.midX, "Sidebar control belongs on the left")
        XCTAssertGreaterThanOrEqual(date.frame.minX, toggle.frame.maxX - 2, "Date anchor follows the sidebar toggle")
        XCTAssertGreaterThanOrEqual(previous.frame.minX, date.frame.maxX - 2, "Paging capsule follows the date anchor")
        XCTAssertGreaterThanOrEqual(today.frame.minX, previous.frame.maxX - 2, "Today sits inside the paging capsule")
        XCTAssertGreaterThanOrEqual(next.frame.minX, today.frame.maxX - 2, "Next follows Today inside the paging capsule")
        XCTAssertEqual(date.frame.midY, today.frame.midY, accuracy: 4, "Date anchor and paging capsule align on one single row")
        XCTAssertGreaterThanOrEqual(previous.frame.width, 26)
        XCTAssertGreaterThanOrEqual(next.frame.width, 26)
        XCTAssertLessThanOrEqual(next.frame.maxX, window.midX, "Paging capsule stays on the leading side")
        XCTAssertGreaterThanOrEqual(period.frame.minX, window.midX, "Mode switch lives on the trailing side")
        XCTAssertLessThanOrEqual(period.frame.maxX, window.maxX, "Mode switch is not clipped into overflow")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "mac-toolbar-" + name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testEventFieldPromptsStayInsideEmptyFields() {
        let title = app.textFields["event.title"]
        wait("The real event editor is ready") { title.isHittable }
        XCTAssertEqual(title.label, "Event title")
        XCTAssertEqual(title.placeholderValue, "Lunch with Sam Fri 1pm")
        XCTAssertFalse(app.staticTexts["Lunch with Sam Fri 1pm"].exists,
                       "An example must not become a permanent form label")
        let editor = app.sheets.firstMatch
        XCTAssertTrue(editor.exists)
        if editor.exists {
            XCTAssertGreaterThan(title.frame.width, editor.frame.width * 0.75,
                                 "The title needs the row, not a narrow trailing value column")
        }
        let empty = XCTAttachment(screenshot: app.screenshot())
        empty.name = "event-title-empty-prompt"; empty.lifetime = .keepAlways; add(empty)
        title.click(); title.typeText("Interview Blocker")
        XCTAssertEqual(title.value as? String, "Interview Blocker")
        XCTAssertFalse(app.staticTexts["Lunch with Sam Fri 1pm"].exists)
        let filled = XCTAttachment(screenshot: app.screenshot())
        filled.name = "event-title-filled"; filled.lifetime = .keepAlways; add(filled)
        let location = app.textFields["event.location"], guest = app.textFields["event.guestField"]
        for field in [location, guest] {
            for _ in 0..<6 {
                if field.exists && field.isHittable { break }
                editor.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -350)
            }
            XCTAssertTrue(field.exists && field.isHittable, "The form field remains reachable")
        }
        XCTAssertEqual(location.label, "Location")
        XCTAssertEqual(location.placeholderValue, "Location or room")
        XCTAssertEqual(guest.label, "Guest")
        XCTAssertEqual(guest.placeholderValue, "Add a guest — name or email")
    }

    func testSchedulingLinkInTheMacComposer() {
        wait("The shell window is ready") { self.app.windows.firstMatch.exists }
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Email"].firstMatch.click()
        let compose = app.buttons["mail.list.compose"].firstMatch
        wait("Mail actions are ready") { compose.isHittable || self.app.descendants(matching: .any)["mail.more"].firstMatch.isHittable }
        if compose.isHittable {
            compose.click()
        } else {
            app.descendants(matching: .any)["mail.more"].firstMatch.click()
            let new = app.menuItems["New message"].firstMatch
            wait("New message menu action is ready") { new.isHittable }
            new.click()
        }
        let body = app.textViews["mail.composer.body"].firstMatch
        wait("The new message editor is ready") { body.isHittable }
        let insert = app.buttons["mail.composer.schedulingLink"].firstMatch
        XCTAssertTrue(insert.isHittable)
        insert.click()
        wait("The confirmed link is inserted") { (body.value as? String)?.contains("https://book.bananatheapp.com/noor") == true }
        body.typeText("Thanks")
        XCTAssertTrue((body.value as? String)?.contains("Thanks") == true)
    }

    func testSearchAndSidebarStayAnchoredAcrossSections() {
        app.terminate()
        app.launchArguments += ["--modules", "everything", "-onboardingCompleted", "YES",
                                "-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        for width in [1120, 800] {
            app.launchArguments += ["--mac-window-size", "\(width)x780"]
            app.launch()
            wait("Sidebar is available at width \(width)") { self.toggle.isHittable }
            if toggle.label == "Show sidebar" { toggle.click() }
            let search = app.textFields["shell.field"]
            let plan = app.buttons["shell.page.plan"]
            wait("Plan controls and search are visible") { self.period.isHittable && search.isHittable && plan.isHittable }
            let searchFrame = search.frame
            let toggleFrame = toggle.frame

            let destinations: [(String, XCUIElement?)] = [
                ("notes", app.buttons["notes.toolbar.write"]),
                ("body", app.toolbars.firstMatch.buttons["Previous week"]),
                ("library", nil),
                ("review", app.descendants(matching: .any)["review.span"].firstMatch),
                ("plan", period)
            ]
            for (page, control) in destinations {
                let row = app.buttons["shell.page." + page]
                wait("Sidebar contains \(page)") { row.isHittable }
                row.click()
                wait("\(page) toolbar is ready") {
                    row.isSelected && (control?.isHittable ?? true) && search.isHittable
                }
                XCTAssertEqual(search.frame.minX, searchFrame.minX, accuracy: 1, page)
                XCTAssertEqual(search.frame.minY, searchFrame.minY, accuracy: 1, page)
                XCTAssertEqual(search.frame.width, searchFrame.width, accuracy: 1, page)
                XCTAssertEqual(toggle.frame.minX, toggleFrame.minX, accuracy: 1, page)
                XCTAssertEqual(toggle.frame.minY, toggleFrame.minY, accuracy: 1, page)
            }
            app.terminate()
            app.launchArguments.removeLast(2)
        }
    }

    func testSidebarAndWeekNavigationAtWideAndNarrowWidths() {
        let weekButton = app.descendants(matching: .any)["plan.mode.week"].firstMatch
        wait("Mode switch is reachable") { weekButton.isHittable || self.period.isHittable }
        if weekButton.isHittable {
            weekButton.click()
        } else {
            period.click()
            let week = app.menuItems.matching(identifier: "Week").allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
            week?.click()
        }
        checkPlacement("wide")
        if toggle.label == "Show sidebar" { toggle.click() }
        checkRailWidth()
        let previous = app.buttons["plan.previous"], next = app.buttons["plan.next"]
        let today = app.buttons["plan.today"], weather = app.buttons["plan.weather"]
        let date = app.descendants(matching: .any)["plan.dateRange"].firstMatch
        let before = date.value as? String
        XCTAssertNotNil(before)
        wait("Today and Weather are both visible in the current week") { today.isHittable && weather.isHittable }
        let trailingAnchor = period.frame
        for _ in 0..<5 {
            let displayed = date.value as? String
            next.click()
            wait("Next changes the displayed week") { (date.value as? String) != displayed && today.isHittable }
            XCTAssertEqual(period.frame.minX, trailingAnchor.minX, accuracy: 2)
        }
        checkPlacement("paged")
        today.click()
        wait("Today restores the original week and Weather") { (date.value as? String) == before && weather.isHittable }
        XCTAssertEqual(period.frame.minX, trailingAnchor.minX, accuracy: 2)

        toggle.click()
        wait("Sidebar button remains reachable while collapsed") { self.toggle.isHittable && self.toggle.label == "Show sidebar" }
        wait("The rail is hidden") { !self.app.buttons["shell.page.plan"].isHittable }
        app.typeKey("s", modifierFlags: [.control, .command])
        wait("Native sidebar shortcut restores the same column") { self.toggle.label == "Hide sidebar" }
        checkRailWidth()
        XCTAssertEqual(date.value as? String, before, "Sidebar changes must not page the calendar")

        let window = app.windows.firstMatch, frame = window.frame
        app.terminate()
        app.launchArguments += ["--mac-window-size", "800x780"]
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES", "-NSQuitAlwaysKeepsWindows", "NO"]
        app.launch()
        wait("Window launches at the requested narrow width") { window.frame.width < frame.width - 100 }
        checkPlacement("narrow")
        checkRailWidth()
        previous.click()
        wait("Narrow paging keeps Today enabled") { today.isHittable && today.isEnabled }
        checkPlacement("narrow-paged")
    }
}
