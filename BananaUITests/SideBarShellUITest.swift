import XCTest

final class SideBarShellUITest: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String], modules: String = "everything") throws -> XCUIApplication {
        let named = ProcessInfo.processInfo.environment["SIDE_BAR_APP"] ?? ""
        let app = named.isEmpty ? XCUIApplication() : XCUIApplication(bundleIdentifier: named)
        app.launchArguments += ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", modules,
                                "--no-hardware-keyboard"] + extra
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(waitUntil(timeout: 30) { app.textFields["shell.field"].exists || app.buttons["shell.reply"].exists }, app.debugDescription)
        try XCTSkipIf(app.buttons["shell.switcher"].exists, "this display has no system side bar")
        return app
    }

    private func switcherButton(_ app: XCUIApplication, _ page: String) -> XCUIElement? {
        let field = app.textFields["shell.field"]
        guard field.exists else { return nil }
        let sideBar = field.frame.maxX
        return app.buttons.matching(NSPredicate(format: "label == %@", page)).allElementsBoundByIndex
            .first { $0.frame.minX >= sideBar && $0.isHittable }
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
        let title = app.buttons[MailID.placeMenu]
        XCTAssertTrue(title.exists, "the mailbox title keeps the row the composer leaves free\n" + app.debugDescription)
        XCTAssertFalse(compose.exists, "Compose steps aside while a message is being written")
        let body = app.descendants(matching: .any)[MailID.composerBody].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThanOrEqual(body.frame.minY, title.frame.maxY, "the composer opens below the title row")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", MailID.row("")))
        XCTAssertTrue(rows.allElementsBoundByIndex.allSatisfy { !$0.isHittable || $0.frame.minY >= title.frame.maxY - 1 },
                      "no part of a message row shows above the composer in the title's place")
    }

    func testTheComposersControlsStayAboveTheKeyboard() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh"])
        let compose = app.buttons[MailID.compose]
        XCTAssertTrue(compose.waitForExistence(timeout: 15), app.debugDescription)
        compose.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Compose must open the composer")
        let required = [MailID.attach, MailID.formatToggle, MailID.composerSchedulingLink, MailID.send]
        let controls = (required + [MailID.composerAssistant, MailID.composerPhoto]).map { app.descendants(matching: .any)[$0].firstMatch }
        for (identifier, control) in zip(required, controls) {
            XCTAssertTrue(control.waitForExistence(timeout: 5), "\(identifier) is missing\n" + app.debugDescription)
        }
        var top = keyboard.frame.minY
        waitUntil(timeout: 5) {
            let now = keyboard.frame.minY
            defer { top = now }
            return now > 0 && now == top && controls.allSatisfy { !$0.exists || $0.frame.maxY <= now }
        }
        keep("mail-compose-controls")
        top = keyboard.frame.minY
        XCTAssertGreaterThan(top, 0, app.debugDescription)
        for control in controls where control.exists {
            XCTAssertGreaterThanOrEqual(control.frame.height, 43.5, control.identifier)
            if control.identifier != MailID.send {
                XCTAssertEqual(control.frame.midY, controls[0].frame.midY, accuracy: 1, control.identifier)
            }
            XCTAssertLessThanOrEqual(control.frame.maxY, top,
                                     "\(control.identifier) must sit fully above the keyboard: \(control.frame) against keyboard top \(top)")
            XCTAssertGreaterThanOrEqual(control.frame.minY, 0, control.identifier)
        }
        let body = app.descendants(matching: .any)[MailID.composerBody].firstMatch
        XCTAssertTrue(body.exists && body.frame.height > 0, "the message body keeps some room\n" + app.debugDescription)
        XCTAssertLessThanOrEqual(body.frame.maxY, controls[0].frame.minY, "the body gives way to the controls")
        let directPhoto = controls.last?.isHittable == true
        controls[0].tap()
        XCTAssertTrue(app.descendants(matching: .any)[MailID.attachFiles].waitForExistence(timeout: 5))
        let photos = app.descendants(matching: .any).matching(identifier: MailID.composerPhoto)
        XCTAssertEqual(photos.count, 1, directPhoto ? "No second Photos command" : "Photos remains in Attach")
    }

    func testFocusSharesTheMailboxRowAndSecondaryIsAFolder() throws {
        let app = try launch(["--tab", "mail", "--mail-fixtures", "--messages-lanes"])
        let focus = app.buttons["messages.inbox.filter.toggle"]
        let settings = app.buttons["messages.inbox.filter.config"]
        try XCTSkipUnless(focus.waitForExistence(timeout: 15), "Requires the unified inbox")
        let menu = app.buttons[MailID.placeMenu]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        keep("messages-list")
        XCTAssertEqual(menu.frame.midY, focus.frame.midY, accuracy: 1, "Focus and the mailbox title sit on one line of equal bar platters")
        XCTAssertGreaterThan(focus.frame.minX, menu.frame.maxX)
        XCTAssertLessThan(settings.frame.maxX, app.buttons[MailID.compose].frame.minX)
        settings.tap()
        XCTAssertTrue(app.buttons["All inbox emails"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["All chats"].exists)
        let rule = app.segmentedControls.firstMatch
        XCTAssertTrue(rule.exists, app.debugDescription)
        XCTAssertEqual(rule.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 4,
                       "Focus settings centre in the sheet that covers the side bar")
        keep("messages-focus-settings")
        app.buttons["Unread only"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Save as default"].isEnabled)
        keep("messages-focus-modified")
        app.buttons["Restore defaults"].tap()
        app.buttons["Done"].tap()
        menu.tap()
        XCTAssertTrue(app.buttons["Sent"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["All messages"].exists)
        XCTAssertTrue(app.buttons["All mail"].exists)
        XCTAssertFalse(app.buttons["mail.accounts"].exists, "Mail accounts live in Settings, not in the mailbox menu")
        keep("messages-menu-open")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.buttons["Secondary"].firstMatch.tap()
        XCTAssertTrue(focus.waitForNonExistence(timeout: 5))
        XCTAssertTrue(menu.label.contains("Secondary"))
        keep("messages-secondary")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        menu.tap()
        app.buttons["Inbox"].firstMatch.tap()
        XCTAssertTrue(focus.waitForExistence(timeout: 5))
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

    func testAnOpenEmailKeepsBackArchiveAndReplyInOneSideBarGroup() throws {
        for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXXL"] {
            let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-open", "q3",
                                  "-UIPreferredContentSizeCategoryName", size])
            let back = app.buttons[MailID.back], archive = app.buttons["mail.reader.archive"]
            let reply = app.buttons["mail.reader.reply"]
            XCTAssertTrue(back.waitForExistence(timeout: 15), app.debugDescription)
            keep("reader-side-bar-\(size)")
            for control in [back, archive, reply] {
                XCTAssertTrue(control.exists && control.isHittable,
                              "\(control.identifier) belongs in the side bar, not its overflow\n" + app.debugDescription)
                XCTAssertEqual(control.frame.midX, back.frame.midX, accuracy: 2, "one column")
            }
            XCTAssertLessThan(back.frame.midY, archive.frame.midY)
            XCTAssertLessThan(archive.frame.midY, reply.frame.midY)
            let title = app.descendants(matching: .any)[MailID.conversationTitle].firstMatch
            XCTAssertTrue(title.exists, app.debugDescription)
            let messageReply = app.buttons["mail.message.reply.q3~3"]
            for (identifier, label) in [("mail.quick.spam", "Mark as spam"), ("mail.quick.block", "Block sender")] {
                let control = app.buttons[identifier]
                XCTAssertTrue(control.exists && control.isHittable,
                              "\(identifier) sits on the message's sender row, not in an overflow\n" + app.debugDescription)
                XCTAssertEqual(control.label, label)
                XCTAssertLessThan(control.frame.maxX, back.frame.minX, "in the page, beside the side bar")
                XCTAssertGreaterThanOrEqual(min(control.frame.width, control.frame.height), 43.5)
                XCTAssertGreaterThan(control.frame.midY, title.frame.maxY, "under the subject, not beside it")
                XCTAssertEqual(control.frame.midY, messageReply.frame.midY, accuracy: 2, "beside the message's Reply")
            }
            reply.tap()
            XCTAssertTrue(app.descendants(matching: .any)[MailID.composerBody].firstMatch.waitForExistence(timeout: 5),
                          "Reply opens the composer\n" + app.debugDescription)
            app.terminate()
        }
    }

    func testCloseAndCancelSitInTheSideBarAndTheMainActionOnTheTopRow() throws {
        for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXXL"] {
            let text = ["-UIPreferredContentSizeCategoryName", size]
            let event = try launch(["--tab", "plan", "--open-event"] + text)
            let edit = event.buttons["eventDetail.edit"], close = event.buttons["sheet.close"]
            XCTAssertTrue(edit.waitForExistence(timeout: 15), event.debugDescription)
            keep("event-\(size)")
            XCTAssertTrue(close.isHittable, event.debugDescription)
            XCTAssertGreaterThan(close.frame.minX, edit.frame.maxX, "Close sits in the side bar, Edit on the top row")
            let title = event.staticTexts["Design review with Sam"].firstMatch
            XCTAssertTrue(title.exists, event.debugDescription)
            if size.contains("Accessibility") {
                XCTAssertGreaterThan(title.frame.minY, edit.frame.maxY, "at accessibility sizes the title stays in the page")
            } else {
                XCTAssertEqual(title.frame.midY, edit.frame.midY, accuracy: 8, "the title joins Edit on the top row")
            }
            event.terminate()
            let meal = try launch(["--wellness", "--tab", "nutrition", "--meal-editor-preview"] + text)
            let cancel = meal.buttons["sheet.cancel"], save = meal.buttons["Save"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 15), meal.debugDescription)
            keep("meal-\(size)")
            XCTAssertEqual(cancel.label, "Cancel")
            XCTAssertTrue(save.exists, meal.debugDescription)
            XCTAssertGreaterThan(cancel.frame.minX, save.frame.maxX, "Cancel sits in the side bar, Save on the top row")
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "Cancel closes the editor")
            meal.terminate()
        }
    }

    func testTheAssistantsHistorySitsInTheSideBarAndNewOnTheTopRow() throws {
        let app = try launch(["--store-capture", "--assistant-canned", "--tab", "plan"])
        let new = app.buttons["assistant.new"], history = app.buttons["assistant.conversations"]
        XCTAssertTrue(new.waitForExistence(timeout: 20), app.debugDescription)
        keep("assistant")
        XCTAssertTrue(history.isHittable, app.debugDescription)
        XCTAssertGreaterThan(history.frame.minX, new.frame.maxX, "History sits in the side bar, New on the top row")
        XCTAssertGreaterThan(history.frame.minY, new.frame.maxY)
        XCTAssertGreaterThan(app.buttons["sheet.close"].frame.minX, new.frame.maxX)
    }

    func testThePlayerStartsFoldedIntoTheFieldAndOpensFromIt() throws {
        for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXXL"] {
            let app = try launch(["--tab", "plan", "--sample-episode", "--sample-playing",
                                  "-UIPreferredContentSizeCategoryName", size])
            let chip = app.buttons["shell.player.chip"], play = app.buttons["shell.player.chip.play"]
            let capsule = app.descendants(matching: .any)["shell.player"].firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 15), app.debugDescription)
            keep("player-folded-\(size)")
            XCTAssertFalse(capsule.exists, "the player starts folded into the field")
            let field = app.textFields["shell.field"], ai = app.buttons["shell.ai"]
            XCTAssertGreaterThan(chip.frame.minX, field.frame.minX)
            XCTAssertLessThanOrEqual(play.frame.maxX, ai.frame.minX + 1)
            for target in [chip, play, ai] {
                XCTAssertTrue(target.isHittable, "\(target.identifier) \(target.frame)")
                XCTAssertGreaterThanOrEqual(target.frame.height, 44)
            }
            chip.tap()
            XCTAssertTrue(capsule.waitForExistence(timeout: 5), "a tap opens the mini player\n" + app.debugDescription)
            keep("player-open-\(size)")
            app.buttons["shell.player.hide"].tap()
            XCTAssertTrue(chip.waitForExistence(timeout: 5), "the mini player folds back into the field")
            app.terminate()
        }
    }

    func testTheTitleRowStaysOnScreenAtAccessibilityTextSizes() throws {
        let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        let plan = try launch(["--tab", "plan"] + large)
        let period = plan.buttons["plan.mode"]
        XCTAssertTrue(period.waitForExistence(timeout: 15), "Plan keeps its period picker on screen\n" + plan.debugDescription)
        keep("plan-accessibility")
        XCTAssertTrue(period.isHittable, "the period picker must be reachable without opening a menu")
        let more = plan.buttons["mobile.week.more"]
        XCTAssertTrue(more.exists, plan.debugDescription)
        XCTAssertLessThanOrEqual(period.frame.maxX, more.frame.minX, "the title row stays beside the side bar")
        plan.terminate()
        let mail = try launch(["--tab", "mail", "--mail-fresh"] + large)
        let menu = mail.buttons[MailID.placeMenu]
        XCTAssertTrue(menu.waitForExistence(timeout: 15), "Mail keeps its mailbox title on screen\n" + mail.debugDescription)
        keep("mail-accessibility")
        XCTAssertTrue(menu.isHittable, "the mailbox menu must be reachable without opening a menu")
        let compose = mail.buttons[MailID.compose]
        XCTAssertTrue(compose.exists, mail.debugDescription)
        XCTAssertLessThanOrEqual(menu.frame.maxX, compose.frame.minX, "the mailbox title stays beside the side bar")
    }

    func testSearchResultsStartBelowThePlanTitleRow() throws {
        let app = try launch(["--tab", "plan", "--shell-query", "lunch"])
        let period = app.buttons["plan.mode"]
        XCTAssertTrue(period.waitForExistence(timeout: 15), app.debugDescription)
        let results = app.descendants(matching: .any)["shell.results"].firstMatch
        XCTAssertTrue(results.waitForExistence(timeout: 10), app.debugDescription)
        keep("plan-search")
        XCTAssertGreaterThanOrEqual(results.frame.minY, period.frame.maxY, "results open below the title row, never across it")
    }

    func testThreadStepsShareTheReplyRow() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-open", "q3"])
        let older = app.buttons["mail.thread.older"].firstMatch
        let newer = app.buttons["mail.thread.newer"].firstMatch
        XCTAssertTrue(older.waitForExistence(timeout: 15), app.debugDescription)
        let anchor = app.buttons["shell.reply"].firstMatch
        XCTAssertTrue(anchor.exists, app.debugDescription)
        XCTAssertEqual(older.frame.midY, anchor.frame.midY, accuracy: 6, "the steps share the reply row")
        XCTAssertGreaterThanOrEqual(newer.frame.minX, anchor.frame.maxX, "the reply field gives way to the steps")
        keep("reader-steps")
        for step in [older, newer] {
            XCTAssertGreaterThanOrEqual(min(step.frame.width, step.frame.height), 43.5)
        }
        let strip = older.frame.union(newer.frame)
        let senders = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "mail.sender."))
        XCTAssertTrue(senders.allElementsBoundByIndex.allSatisfy { !$0.isHittable || !$0.frame.intersects(strip) },
                      "the steps never sit on a message")
        older.tap()
        XCTAssertTrue(waitUntil { newer.isEnabled }, "stepping on leaves a message to step back to")
    }

    func testSettingsStaysInMainNavigationWithOnlyPlanEnabled() throws {
        let app = try launch(["--tab", "plan"], modules: "none")
        XCTAssertTrue(waitUntil(timeout: 15) { self.switcherButton(app, "Settings") != nil }, app.debugDescription)
        keep("lone-page")
        try XCTUnwrap(switcherButton(app, "Settings")).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    func testNotesSearchFromTheFieldAndKeepTheirWordsAcrossPages() throws {
        let app = try launch(["--notes", "--tab", "notes"])
        let field = app.textFields["shell.field"]
        XCTAssertTrue(waitUntil(timeout: 15) { field.label == "Search notes" }, app.debugDescription)
        XCTAssertFalse(app.textFields["filters.notes.query"].exists, "the page has one search field")
        field.tap(); field.typeText("standup")
        let match = app.descendants(matching: .any)["notes.row.99A5F6E1-9D7D-4D98-A8EA-610EF6E13B03"].firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["shell.results"].exists, "the page itself shows what was found")
        keep("notes-search")
        field.typeText("\n")
        XCTAssertTrue(app.keyboards.element.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(match.exists, "Search keeps the page filtered")
        XCTAssertFalse(app.descendants(matching: .any)["shell.results"].exists)
        try XCTUnwrap(switcherButton(app, "Plan"), app.debugDescription).tap()
        XCTAssertTrue(waitUntil(timeout: 5) { field.label == "Search or ask" && (field.value as? String ?? "").isEmpty }, app.debugDescription)
        try XCTUnwrap(switcherButton(app, "Notes"), app.debugDescription).tap()
        XCTAssertTrue(waitUntil(timeout: 5) { field.value as? String == "standup" }, "Notes keeps its words\n" + app.debugDescription)
    }

    func testMailOptionsLeaveSettingsInMainNavigation() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-open", "q3"])
        let options = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@",
                                                                           ["mail.pane.more", "mail.reader.more", "mail.more",
                                                                            "BottomOverflowBarButtonItem"])).firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 15), app.debugDescription)
        options.tap()
        keep("mail-options")
        XCTAssertFalse(app.buttons["page.more.settings"].exists)
    }

    func testSettingsOpensFromMainNavigationOnPlan() throws {
        let app = try launch(["--tab", "plan"])
        XCTAssertTrue(waitUntil(timeout: 15) { self.switcherButton(app, "Settings") != nil }, app.debugDescription)
        try XCTUnwrap(switcherButton(app, "Settings")).tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        keep("settings-from-navigation")
    }

    func testSettingsOfficeSearchOpensWorkWithoutEnteringWake() throws {
        let app = try launch(["--tab", "plan"])
        XCTAssertTrue(waitUntil(timeout: 15) { self.switcherButton(app, "Settings") != nil })
        try XCTUnwrap(switcherButton(app, "Settings")).tap()
        let field = app.searchFields["Search settings"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("office")
        let result = app.buttons["settings.result.travel"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.contains("Work"))
        field.typeText("\n")
        let work = app.buttons["schedule.work"].firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["schedule.home"].firstMatch.exists)
        XCTAssertFalse(app.switches["Plan my wake and bedtime"].exists)
        keep("settings-travel")
        work.tap()
        XCTAssertTrue(app.navigationBars["Work location"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["schedule.work.current"].exists)
        keep("settings-travel-work")
    }

    func testSettingsSearchGroupsMatchesByDestination() throws {
        let app = try launch(["--tab", "plan"])
        XCTAssertTrue(waitUntil(timeout: 15) { self.switcherButton(app, "Settings") != nil })
        try XCTUnwrap(switcherButton(app, "Settings")).tap()
        let field = app.searchFields["Search settings"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Walk")
        let results = app.buttons.matching(identifier: "settings.result.travel")
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results.firstMatch.label.contains("Usually by"))
        XCTAssertTrue(results.firstMatch.label.contains("Walk short trips"))
        keep("settings-walk")
        results.firstMatch.tap()
        XCTAssertTrue(app.switches["Walk short trips"].firstMatch.waitForExistence(timeout: 5))
    }

    private func optionsMenus(_ app: XCUIApplication) -> [XCUIElement] {
        let menus = app.buttons.matching(NSPredicate(format: "identifier IN %@ OR label IN %@",
                                                     ["mobile.week.more", "page.more", "mail.more", "BottomOverflowBarButtonItem"],
                                                     ["More", "Plan options"])).allElementsBoundByIndex
        var frames: [CGRect] = []
        return menus.filter { menu in
            guard menu.exists, menu.isHittable, !frames.contains(where: { $0.intersects(menu.frame) }) else { return false }
            frames.append(menu.frame)
            return true
        }
    }

    private func width(_ app: XCUIApplication) -> Int { Int(app.windows.firstMatch.frame.width) }

    func testPlanKeepsItsWeekPickerOnTheTopRowIntoTheNextYear() throws {
        let visited = try walkPlan("week", limit: 60) { $0.contains(",") }
        XCTAssertTrue(visited.last?.contains(",") == true, "the walk reached a week that spans two years: \(visited)")
    }

    func testPlanKeepsItsDayPickerOnTheTopRowAwayFromToday() throws {
        let visited = try walkPlan("day", limit: 8) { _ in false }
        XCTAssertEqual(visited.count, 8, "\(visited)")
    }

    private func walkPlan(_ mode: String, limit: Int, until done: (String) -> Bool) throws -> [String] {
        let app = try launch(["--tab", "plan", "-planMode", mode])
        let period = app.buttons["plan.mode"], next = app.buttons["plan.next"]
        XCTAssertTrue(period.waitForExistence(timeout: 15), app.debugDescription)
        var visited: [String] = []
        for step in 0..<limit {
            let dates = period.value as? String ?? ""
            visited.append(dates)
            let last = done(dates) || step == limit - 1
            if step == 0 || last { keep("plan-\(mode)-\(width(app))-\(step == 0 ? "now" : "last")") }
            XCTAssertTrue(period.isHittable, "\(dates): the picker sits on the top row, not in a menu\n" + app.debugDescription)
            XCTAssertTrue(next.isHittable, "\(dates): the steps stay beside it")
            let menus = optionsMenus(app)
            XCTAssertEqual(menus.count, 1, "\(dates): one options menu\n" + app.debugDescription)
            if let menu = menus.first { XCTAssertLessThan(period.frame.maxX, menu.frame.minX, "\(dates): the title row stays beside the side bar") }
            if last { break }
            next.tap()
            XCTAssertTrue(waitUntil(timeout: 5) { (period.value as? String ?? "") != dates }, "the \(mode) moves on")
        }
        return visited
    }

    func testEveryPageKeepsItsTitleOnTheTopRowAndOneOptionsMenu() throws {
        let titles = ["plan.mode", "page.title", "body.title", MailID.placeMenu]
        for tab in ["plan", "mail", "workouts", "nutrition", "notes", "library"] {
            let app = try launch(["--tab", tab, "--mail-fresh"])
            let title = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", titles)).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 15), "\(tab) shows its title\n" + app.debugDescription)
            keep("page-\(tab)-\(width(app))")
            XCTAssertTrue(title.isHittable, "\(tab): the title sits on the top row, not in a menu\n" + app.debugDescription)
            XCTAssertLessThanOrEqual(optionsMenus(app).count, 1, "\(tab): at most one options menu\n" + app.debugDescription)
            app.terminate()
        }
    }

    func testAnOpenEmailsActionsShareItsSenderRow() throws {
        let app = try launch(["--tab", "mail", "--mail-fresh", "--mail-open", "q3"])
        let reply = app.buttons["mail.message.reply.q3~3"], block = app.buttons["mail.quick.block"]
        let spam = app.buttons["mail.quick.spam"]
        XCTAssertTrue(spam.waitForExistence(timeout: 15), app.debugDescription)
        keep("mail-reader-\(width(app))")
        for control in [reply, block, spam] {
            XCTAssertTrue(control.isHittable, "\(control.identifier) is one tap away\n" + app.debugDescription)
            XCTAssertEqual(control.frame.midY, reply.frame.midY, accuracy: 2, "one row")
        }
        XCTAssertLessThan(reply.frame.midX, block.frame.midX)
        XCTAssertLessThan(block.frame.midX, spam.frame.midX)
    }

    func testPlanOptionsOpenFromTheSideBar() throws {
        let app = try launch(["--tab", "plan"])
        let more = app.buttons["mobile.week.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 15), app.debugDescription)
        keep("plan")
        more.tap()
        XCTAssertFalse(app.buttons["page.more.settings"].exists)
        keep("plan-options-open")
    }
}
