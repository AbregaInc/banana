import XCTest

final class ScreensOpenUITest: XCTestCase {

    private let sections = ["Plan", "Workouts", "Food", "Notes", "Library",
                            "Review", "Routines", "Settings"]
    private let settingsPages = ["Accounts", "Modules", "Calendar",
                                 "Workouts", "Food", "Podcasts", "Apple Watch", "Permissions", "About"]

    private func rightmost(_ app: XCUIApplication, _ label: String) -> XCUIElement? {
        let matches = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
            .filter { $0.exists && $0.isHittable }
        return matches.max { $0.frame.minX < $1.frame.minX }
    }

    private func assertAlive(_ app: XCUIApplication, _ moment: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(app.state, .runningForeground, "Banana stopped running \(moment)", file: file, line: line)
    }

    private func showSidebar(_ app: XCUIApplication) {
        guard UIDevice.current.userInterfaceIdiom == .pad, !app.staticTexts["Review"].exists else { return }
        let toggle = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'sidebar'")).firstMatch
        if toggle.waitForExistence(timeout: 5) { toggle.tap() }
    }

    private func toggleSwitch(_ element: XCUIElement) {
        let inner = element.switches.firstMatch
        if inner.exists {
            inner.tap()
        } else {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
    }

    func testCalendarInclusionAndNotificationsAreIndependentAndPersist() {
        let app = XCUIApplication()
        app.launchArguments = ["--calendar-settings-preview", "--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES"]
        app.launch()
        let include = app.switches["calendars.include.wife@example.com"]
        let options = app.buttons["calendars.options.wife@example.com"]
        XCTAssertTrue(include.waitForExistence(timeout: 20))
        XCTAssertTrue(app.navigationBars["Calendars"].exists)
        XCTAssertEqual(include.value as? String, "1", "Shared calendars are visible by default")
        options.tap()
        let blocks = app.switches["calendars.block.wife@example.com"]
        let notify = app.switches["calendars.notify.wife@example.com"]
        XCTAssertTrue(blocks.waitForExistence(timeout: 5))
        XCTAssertTrue(notify.waitForExistence(timeout: 5))
        XCTAssertEqual(blocks.value as? String, "0")
        toggleSwitch(blocks)
        XCTAssertTrue(waitUntil { blocks.value as? String == "1" })
        if notify.value as? String == "1" { toggleSwitch(notify) }
        XCTAssertTrue(waitUntil { notify.value as? String == "0" })
        XCTAssertEqual(include.value as? String, "1", "Muting must keep the calendar enabled")
        toggleSwitch(include)
        XCTAssertTrue(waitUntil { include.value as? String == "0" })
        XCTAssertFalse(notify.exists)
        toggleSwitch(include)
        XCTAssertTrue(waitUntil { include.value as? String == "1" })
        options.tap()
        XCTAssertTrue(notify.waitForExistence(timeout: 5))
        XCTAssertEqual(notify.value as? String, "0", "Re-enabling must retain the mute")
        app.terminate(); app.launch()
        XCTAssertTrue(include.waitForExistence(timeout: 20))
        XCTAssertEqual(include.value as? String, "1")
        options.tap()
        XCTAssertTrue(notify.waitForExistence(timeout: 5))
        XCTAssertEqual(notify.value as? String, "0", "The setting must survive relaunch")
        XCTAssertTrue(blocks.waitForExistence(timeout: 5))
        XCTAssertEqual(blocks.value as? String, "1", "Blocking choice must survive relaunch")
        toggleSwitch(blocks)
        XCTAssertTrue(waitUntil { blocks.value as? String == "0" })
    }

    func testCalendarVisibilityAndAboutCarryNoHelperSentences() {
        for page in [["--calendar-settings-preview"], ["--settings", "--settings-page", "about"]] {
            let app = XCUIApplication()
            app.launchArguments = page + ["--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES"]
            app.launch()
            XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 20), "\(page) did not open")
            let options = app.buttons["calendars.options.wife@example.com"]
            if options.exists { options.tap() }
            let sentences = app.staticTexts.allElementsBoundByIndex.map(\.label).filter { $0.hasSuffix(".") }
            XCTAssertEqual(sentences, [], "\(page) shows helper text")
            app.terminate()
        }
    }

    func testEverySectionAndSettingsPageOpens() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("for a real device, in the Release build")
        #else
        let app = XCUIApplication()
        app.launchArguments = ["--disable-icloud", "--no-space-sync", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        sleep(3)
        assertAlive(app, "at launch")
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("walks the iPad sidebar")
        }

        for section in sections {
            showSidebar(app)
            _ = app.staticTexts[section].firstMatch.waitForExistence(timeout: 5)
            guard let row = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", section))
                .allElementsBoundByIndex.first(where: { $0.isHittable }) else {
                XCTFail("no \(section) in the sidebar"); continue
            }
            row.tap()
            sleep(2)
            assertAlive(app, "opening \(section)")
        }

        for page in settingsPages {
            let byID = app.descendants(matching: .any)["settings.accounts"].firstMatch
            guard let row = page == "Accounts" && byID.exists ? byID : rightmost(app, page) else {
                XCTFail("no \(page) row in Settings"); continue
            }
            row.tap()
            sleep(2)
            assertAlive(app, "opening Settings › \(page)")
            if app.descendants(matching: .any)["settings.sidebar"].firstMatch.exists { continue }
            let back = ["Settings", "BackButton"]
                .flatMap { app.navigationBars.buttons.matching(identifier: $0).allElementsBoundByIndex }
                .last { $0.isHittable }
            if let back { back.tap() } else { app.navigationBars.buttons.element(boundBy: 0).tap() }
            sleep(1)
        }
        #endif
    }
}

final class BusyBlockNoticeUITest: XCTestCase {
    func testEachProblemSaysWhatHappenedWithOneWayOut() {
        let expected = [
            "signIn": "Sign In", "unreadable": "Try Again", "choose": "Choose Calendars",
            "confirm": "Remove Busy Blocks", "failed": "Try Again", "removing": nil,
        ]
        for (name, action) in expected.sorted(by: { $0.key < $1.key }) {
            let app = XCUIApplication()
            app.launchArguments = ["--settings", "--settings-page", "calendar", "--busy-notice=\(name)", "--disable-icloud",
                                   "--no-space-sync", "-onboardingCompleted", "YES", "-calendarWriteBack.enabled", "YES"]
            app.launch()
            let notice = app.descendants(matching: .any)["busyBlocks.notice"].firstMatch
            XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 20))
            XCTAssertTrue(notice.waitForExistence(timeout: 5) && notice.isHittable, "\(name) is not explained where the page opens")
            let button = app.buttons["busyBlocks.noticeAction"].firstMatch
            if action != nil { XCTAssertTrue(button.isHittable, "\(name) hides its way out") }
            XCTAssertEqual(button.exists ? button.label : nil, action, name)
            XCTAssertFalse(app.staticTexts["Needs attention"].exists, name)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "busy-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }
}
