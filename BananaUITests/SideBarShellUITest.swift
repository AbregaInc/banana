import XCTest

final class SideBarShellUITest: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String]) throws -> XCUIApplication {
        let named = ProcessInfo.processInfo.environment["SIDE_BAR_APP"] ?? ""
        let app = named.isEmpty ? XCUIApplication() : XCUIApplication(bundleIdentifier: named)
        app.launchArguments += ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--no-hardware-keyboard"] + extra
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(waitUntil(timeout: 30) { app.textFields["shell.field"].exists || app.buttons["shell.reply"].exists }, app.debugDescription)
        try XCTSkipIf(app.buttons["shell.switcher"].exists, "this display has no system side bar")
        return app
    }

    private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    func testTheMailboxMenuOpensFromTheTopBar() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let menu = app.buttons[MailID.placeMenu]
        XCTAssertTrue(menu.waitForExistence(timeout: 15), app.debugDescription)
        keep("mail-list")
        XCTAssertTrue(menu.isHittable, "the mailbox menu must be reachable in the top bar")
        menu.tap()
        let sent = app.buttons["Sent"]
        XCTAssertTrue(sent.waitForExistence(timeout: 5), "tapping the mailbox title must open its menu\n" + app.debugDescription)
        keep("mail-menu-open")
        sent.tap()
        XCTAssertTrue(app.buttons[MailID.placeMenu].label.contains("Sent"), app.buttons[MailID.placeMenu].label)
        keep("mail-sent")
    }

    func testComposeAndOptionsSitInTheSideBar() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let compose = app.buttons[MailID.compose]
        XCTAssertTrue(compose.waitForExistence(timeout: 15), app.debugDescription)
        let field = app.textFields["shell.field"]
        XCTAssertGreaterThan(compose.frame.minX, field.frame.maxX, "Compose belongs in the side bar beside the content")
        compose.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Compose must open the composer")
        keep("mail-compose")
        XCTAssertFalse(app.buttons[MailID.placeMenu].exists, "the mailbox title steps aside while a message is being written")
    }

    func testTheMailboxMenuOpensBesideThePrimaryAndSecondaryPicker() throws {
        let app = try launch(["--tab", "mail", "--mail-fixtures", "--messages-lanes"])
        let lanes = app.segmentedControls.firstMatch
        try XCTSkipUnless(lanes.waitForExistence(timeout: 15), "this build has no Messages lanes")
        let menu = app.buttons[MailID.placeMenu]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        keep("messages-list")
        XCTAssertEqual(menu.frame.midY, lanes.frame.midY, accuracy: 12, "the lane picker shares the mailbox title's row")
        XCTAssertGreaterThan(lanes.frame.minX, menu.frame.maxX, "the lane picker sits after the mailbox title")
        XCTAssertLessThan(lanes.frame.maxX, app.buttons[MailID.compose].frame.minX, "the lane picker stays clear of the side bar")
        menu.tap()
        XCTAssertTrue(app.buttons["Sent"].waitForExistence(timeout: 5), "tapping the mailbox title must open its menu\n" + app.debugDescription)
        keep("messages-menu-open")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "opening the mailbox menu must not bring up the keyboard")
        app.buttons["Inbox"].firstMatch.tap()
        XCTAssertTrue(lanes.waitForExistence(timeout: 5))
        lanes.buttons.element(boundBy: 1).tap()
        keep("messages-second-lane")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "changing lane must not bring up the keyboard")
    }

    func testAnOpenEmailsOptionsOpenWithOneTap() throws {
        for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryXXXL"] {
            let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-open", "q3",
                                  "-UIPreferredContentSizeCategoryName", size])
            XCTAssertTrue(app.buttons[MailID.back].waitForExistence(timeout: 15), app.debugDescription)
            keep("reader-\(size)")
            let options = app.buttons.matching(NSPredicate(format: "label == 'More' OR identifier == 'mail.reader.more'")).firstMatch
            XCTAssertTrue(options.waitForExistence(timeout: 5), "an open email offers its options in the side bar\n" + app.debugDescription)
            options.tap()
            sleep(2)
            keep("reader-options-\(size)")
            XCTAssertTrue(app.buttons["Mark unread"].exists || app.buttons[MailID.unread].exists,
                          "one tap on the options button must show the options themselves\n" + app.debugDescription)
            app.terminate()
        }
    }

    func testPlanOptionsOpenFromTheSideBar() throws {
        let app = try launch(["--tab", "plan"])
        let more = app.buttons["mobile.week.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 15), app.debugDescription)
        keep("plan")
        more.tap()
        XCTAssertTrue(app.buttons["page.more.settings"].waitForExistence(timeout: 5), "Settings must be reachable from Plan's options")
        keep("plan-options-open")
    }
}
