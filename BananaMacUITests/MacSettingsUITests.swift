import XCTest
import AppKit

final class MacSettingsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let running = MacMail.runningBetas()
        if !running.isEmpty {
            throw MacMailRefusal.betaIsRunning(running)
        }
        app = XCUIApplication()
        app.launchArguments = [
            "--ui-audit",
            "--disable-icloud",
            "--no-space-sync",
            "--mac-section", "plan",
            "--modules", "everything",
            "-onboardingCompleted", "YES",
            "-ApplePersistenceIgnoreState", "YES",
        ]
        app.launch()
        XCTAssertTrue(app.menuBars.firstMatch.waitForExistence(timeout: 25), app.debugDescription)
        app.activate()
    }

    override func tearDownWithError() throws {
        if let app, app.state != .notRunning {
            app.terminate()
        }
    }

    private func wait(_ description: String, timeout: TimeInterval = 15, _ predicate: @escaping () -> Bool) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in predicate() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, description)
    }

    private func openSettings() -> XCUIElement {
        let sidebar = app.descendants(matching: .any)["settings.sidebar"].firstMatch
        if !sidebar.exists {
            let appMenu = app.menuBars.menuBarItems["Banana Beta"].firstMatch
            if appMenu.exists {
                appMenu.click()
                let settingsItem = app.menuItems["Settings…"].firstMatch
                if settingsItem.waitForExistence(timeout: 5) {
                    settingsItem.click()
                }
            } else {
                app.typeKey(",", modifierFlags: .command)
            }
        }
        wait("Settings sidebar opens") { sidebar.exists }
        return app.windows.containing(.any, identifier: "settings.sidebar").firstMatch
    }

    private func selectPage(_ identifier: String, in settings: XCUIElement) {
        let row = settings.descendants(matching: .any)[identifier].firstMatch
        wait("Sidebar row \(identifier) exists") { row.exists }
        if !row.isHittable {
            settings.outlines.firstMatch.scroll(byDeltaX: 0, deltaY: -200)
        }
        wait("Sidebar row \(identifier) is hittable") { row.isHittable }
        row.click()
    }

    private func goBackIfPresent(in settings: XCUIElement) {
        let back = settings.buttons["Back"].firstMatch
        if back.exists && back.isHittable {
            back.click()
        }
    }

    func testSettingsSidebarWalksAllPagesWithoutCollapseButton() {
        let settings = openSettings()
        XCTAssertFalse(settings.buttons["Hide sidebar"].exists)
        XCTAssertFalse(settings.buttons["Show sidebar"].exists)

        let pages: [(id: String, title: String)] = [
            ("settings.accounts", "Accounts"),
            ("settings.page.ai", "AI"),
            ("settings.page.modules", "Features"),
            ("settings.page.calendar", "Calendar"),
            ("settings.page.mail", "Mail"),
            ("settings.page.desktopLink", "Desktop Link"),
            ("settings.page.appIcon", "Dock Icon"),
            ("settings.page.dictation", "Dictation"),
            ("settings.page.permissions", "Permissions"),
            ("settings.page.about", "About"),
        ]
        for page in pages {
            selectPage(page.id, in: settings)
            wait("Settings switches to \(page.title)") {
                settings.title == page.title || settings.staticTexts[page.title].exists
            }
        }
    }

    func testAISettingsShowsModelPickerEffortAndTestButton() {
        let settings = openSettings()
        selectPage("settings.page.ai", in: settings)

        let picker = settings.popUpButtons["localModel.settings.picker"].firstMatch
        wait("AI model picker is visible") { picker.exists && picker.isHittable }
        let details = settings.buttons["localModel.settings.diagnostics"].firstMatch
        wait("AI details button is visible") { details.exists }

        let effort = settings.popUpButtons["subscriptionModel.settings.effort"].firstMatch
        if effort.exists {
            let testButton = settings.buttons["subscriptionModel.settings.test"].firstMatch
            wait("Subscription Test button is visible") { testButton.exists && testButton.isHittable }
        }
    }

    func testCalendarSubviewsOpenAndCalendarsOmitsLegacyModePicker() {
        let settings = openSettings()
        selectPage("settings.page.calendar", in: settings)
        goBackIfPresent(in: settings)

        let calendarsRow = settings.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR title CONTAINS %@", "Calendars", "Calendars")).firstMatch
        wait("Calendars row exists in Calendar settings") { calendarsRow.exists && calendarsRow.isHittable }
        calendarsRow.click()
        wait("Calendars view opens") { settings.title == "Calendars" || settings.buttons["Back"].exists }
        let back = settings.buttons["Back"].firstMatch
        wait("Unified toolbar Back button exists") { back.exists }
        XCTAssertLessThan(back.frame.minY - settings.frame.minY, 20)
        XCTAssertLessThan(back.frame.minX, settings.frame.midX)
        XCTAssertFalse(settings.radioButtons["Blocks my time"].exists)
        XCTAssertFalse(settings.buttons["Blocks my time"].exists)
        goBackIfPresent(in: settings)

        for target in [("settings.page.booking", "Booking"), ("settings.page.travel", "Travel"), ("settings.page.wake", "Wake & Bedtime")] {
            let row = settings.descendants(matching: .any)[target.0].firstMatch
            wait("\(target.1) row exists") { row.exists }
            if !row.isHittable {
                settings.scrollViews.element(boundBy: 1).scroll(byDeltaX: 0, deltaY: -200)
            }
            row.click()
            wait("\(target.1) opens") { settings.title == target.1 || settings.buttons["Back"].exists }
            goBackIfPresent(in: settings)
        }
    }

    func testDesktopLinkAndAboutShowExpectedControls() {
        let settings = openSettings()
        selectPage("settings.page.desktopLink", in: settings)
        let share = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR title == %@ OR value == %@", "Share this Mac", "Share this Mac", "Share this Mac")).firstMatch
        wait("Desktop Link shows Share this Mac") { share.exists }

        selectPage("settings.page.about", in: settings)
        let version = settings.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Version ", "Version ")).firstMatch
        wait("About shows Version") { version.exists }
        let legal = settings.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR value == %@ OR title == %@", "Privacy Policy", "Privacy Policy", "Privacy Policy")).firstMatch
        wait("About shows Privacy Policy") { legal.exists }
    }
}
