import XCTest

final class UnifiedShellUITests: XCTestCase {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ options: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--assistant-test-navigation", "--assistant-reset",
                               "--disable-icloud", "--store-capture", "--design-capture", "--tab", "plan", "--plan",
                               "--dummy-health", "--modules", "everything", "--mail-fresh", "-shellRailShown", "YES",
                               "-planMode", pad ? "week" : "day", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"] + options
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 30))
        return app
    }

    private func capture(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    func testCompactCalendarScrollsTheEntireLastHourAboveTheControls() throws {
        let app = launch(["--calendar-viewport-audit", "-mobileWeekLayout", "calendar", "-mobileDayScrollOffset", "0"])
        let grid = app.collectionViews["calendar.nativeDay.viewport"].firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 10))
        let field = app.textFields["shell.field"]
        grid.swipeDown(velocity: .slow)
        capture("planEarlier")
        func endOfDayY() throws -> CGFloat {
            struct Position: Decodable {
                let contentHeight: CGFloat
                let y: CGFloat
            }
            let state = try XCTUnwrap(grid.value as? String)
            let position = try JSONDecoder().decode(Position.self, from: Data(state.utf8))
            return grid.frame.minY + position.contentHeight - position.y
        }
        for _ in 0..<3 {
            grid.swipeUp(velocity: .fast)
            if try endOfDayY() <= field.frame.minY + 1 { break }
        }
        capture("planEnd")
        XCTAssertLessThanOrEqual(try endOfDayY(), field.frame.minY + 1)
    }

    func testCompactControlsStayAboveScrollingContentAndClearTheLastMessage() throws {
        let app = launch(["-mobileWeekLayout", "calendar"])
        let more = app.buttons["shell.switcher"]
        let mail = app.buttons["shell.page.mail"]
        let plan = app.buttons["shell.page.plan"]
        let field = app.textFields["shell.field"]
        let controls = [more, field, app.buttons["shell.ai"], mail, plan]
        let grid = app.collectionViews["calendar.nativeDay.viewport"].firstMatch
        XCTAssertTrue(grid.waitForExistence(timeout: 10))
        let positions = controls.map(\.frame)
        func checkBar(over viewport: XCUIElement) {
            XCTAssertGreaterThan(viewport.frame.maxY, field.frame.midY)
            for (control, position) in zip(controls, positions) {
                XCTAssertTrue(control.isHittable)
                XCTAssertEqual(control.frame, position)
            }
        }
        capture("planStart")
        grid.swipeUp(velocity: .slow)
        checkBar(over: grid)
        capture("planScroll")
        mail.tap()
        let list = app.collectionViews[MailID.list].firstMatch
        XCTAssertTrue(list.cells.firstMatch.waitForExistence(timeout: 12))
        capture("mailStart")
        list.swipeUp(velocity: .slow)
        checkBar(over: list)
        capture("mailScroll")
        for _ in 0..<4 {
            list.swipeUp(velocity: .fast)
            if let last = list.cells.allElementsBoundByIndex.last, last.isHittable, last.frame.maxY <= field.frame.minY { break }
        }
        let last = try XCTUnwrap(list.cells.allElementsBoundByIndex.last)
        XCTAssertTrue(last.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, field.frame.minY)
        capture("mailEnd")
        plan.tap()
        XCTAssertTrue(waitUntil { plan.isSelected && grid.isHittable })
        checkBar(over: grid)
    }

    func testBrowseAndSearch() {
        let app = launch()
        let field = app.textFields["shell.field"]
        let more = app.buttons["shell.switcher"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(more.label.hasPrefix("More"))
        XCTAssertEqual(app.buttons["shell.ai"].label, "Ask Banana")
        let mail = app.buttons["shell.page.mail"]
        let plan = app.buttons["shell.page.plan"]
        XCTAssertTrue(["Mail", "Messages"].contains(mail.label))
        XCTAssertEqual(plan.label, "Plan")
        for shortcut in [more, mail, plan] {
            XCTAssertFalse(shortcut.staticTexts.firstMatch.exists)
        }
        capture("home")
        more.tap()
        XCTAssertTrue(app.buttons["shell.page.notes"].waitForExistence(timeout: 5))
        XCTAssertEqual(more.label, "Close pages")
        XCTAssertEqual(app.buttons["shell.page.notes"].label, "Notes")
        capture("more")
        if pad {
            app.buttons["shell.page.plan"].tap()
        } else {
            more.tap()
        }
        XCTAssertTrue(app.buttons["shell.page.notes"].waitForNonExistence(timeout: 5))
        app.openPage("mail")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        capture("mail")
        app.openPage("plan")
        if pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.buttons["shell.page.mail"].waitForExistence(timeout: 10))
            XCTAssertTrue(more.waitForNonExistence(timeout: 6))
            capture("wide")
        }
        field.tap()
        XCTAssertTrue(app.buttons["shell.add"].waitForExistence(timeout: 5))
        capture("focus")
        field.typeText("Lunch")
        XCTAssertTrue(app.buttons["shell.hit.plan"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["shell.ask"].label, "Ask Banana")
        XCTAssertFalse(app.buttons["shell.ai"].exists)
        capture("query")
        app.buttons["shell.field.clear"].tap()
        XCTAssertTrue(app.buttons["shell.ai"].waitForExistence(timeout: 5))
        app.buttons["shell.ai"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.waitForExistence(timeout: 12))
        capture("assistant")
    }

    func testDirectNavigationAndAssistantRoundTrip() {
        let app = launch()
        let more = app.buttons["shell.switcher"]
        let mail = app.buttons["shell.page.mail"]
        let plan = app.buttons["shell.page.plan"]
        let field = app.textFields["shell.field"]
        let ai = app.buttons["shell.ai"]
        for button in [more, mail, plan, ai] {
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        XCTAssertLessThan(more.frame.midX, field.frame.midX)
        XCTAssertLessThan(field.frame.midX, ai.frame.midX)
        XCTAssertLessThan(ai.frame.midX, mail.frame.midX)
        XCTAssertLessThan(mail.frame.midX, plan.frame.midX)
        XCTAssertFalse(ai.frame.intersects(mail.frame))
        XCTAssertTrue(plan.isSelected)
        mail.tap()
        XCTAssertTrue(waitUntil { mail.isSelected })
        XCTAssertFalse(app.buttons["shell.page.notes"].exists)
        plan.tap()
        XCTAssertTrue(waitUntil { plan.isSelected })
        if pad {
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(more.waitForNonExistence(timeout: 8))
        }
        field.tap()
        XCTAssertTrue(app.buttons["shell.add"].waitForExistence(timeout: 5))
        field.typeText("Lunch")
        let hit = app.buttons["shell.hit.plan"].firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout: 8))
        let ask = app.buttons["shell.ask"]
        XCTAssertTrue(ask.isHittable)
        ask.tap()
        let back = app.buttons["assistant.results"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Local reply: Lunch"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.descendants(matching: .any)["assistant.opening"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Try again"].exists)
        capture("reply")
        if pad {
            XCTAssertTrue(plan.isSelected || app.buttons["shell.calendar.all"].isSelected)
            mail.tap()
            XCTAssertTrue(waitUntil { mail.isSelected && back.isHittable })
            capture("following")
            plan.tap()
        }
        back.tap()
        XCTAssertTrue(hit.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "Lunch")
        XCTAssertFalse(back.exists)
        capture("restored")
        app.buttons["shell.field.clear"].tap()
        XCTAssertTrue(ai.waitForExistence(timeout: 5))
    }

    func testFieldStaysAboveTheKeyboardWhileEnteringEachLetter() throws {
        let app = launch()
        let field = app.textFields["shell.field"]
        field.tap()
        let keyboard = app.keyboards.firstMatch
        try XCTSkipUnless(keyboard.waitForExistence(timeout: 4), "Needs the software keyboard")
        let start = field.frame.midY
        for letter in "lunch" {
            let key = keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", String(letter))).firstMatch
            XCTAssertTrue(key.waitForExistence(timeout: 2))
            key.tap()
            XCTAssertTrue(keyboard.isHittable)
            XCTAssertEqual(start, field.frame.midY, accuracy: 2)
        }
        XCTAssertTrue(app.buttons["shell.hit.plan"].firstMatch.waitForExistence(timeout: 6))
        app.buttons["shell.ask"].tap()
        XCTAssertTrue(app.buttons["assistant.results"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["assistant.message.assistant"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["assistant.results"].tap()
        XCTAssertTrue(app.buttons["shell.hit.plan"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertEqual((field.value as? String)?.lowercased(), "lunch")
        app.buttons["shell.field.clear"].tap()
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 4))
    }

    func testTypingClearingAndSubmittingDoesNotSendToChat() {
        let app = launch()
        let field = app.textFields["shell.field"]
        let clear = app.buttons["shell.field.clear"]
        field.tap()
        field.typeText("   ")
        XCTAssertFalse(app.buttons["shell.ask"].exists)
        field.typeText("L")
        XCTAssertTrue(app.buttons["shell.ask"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["shell.hit.plan"].firstMatch.exists)
        field.typeText("unch")
        let match = app.buttons["shell.hit.plan"].firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        field.typeText("xxxxxxxxx")
        XCTAssertTrue(match.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["shell.results.none"].waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Lunch\n")
        XCTAssertTrue(match.waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["assistant.input"].firstMatch.exists)
        clear.tap()
        field.tap()
        let recent = app.buttons["shell.recent"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        recent.tap()
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Lunch")
        clear.tap()
        field.tap()
        field.typeText("When is the next meeting?\n")
        XCTAssertTrue(app.staticTexts["shell.results.none"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.descendants(matching: .any)["assistant.input"].firstMatch.exists)
        XCTAssertTrue(app.buttons["shell.ask"].isHittable)
    }

    func testShortcutsStayReachableWithLargeTextAndFoldedPlayer() {
        let app = launch(["--sample-episode", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let player = app.descendants(matching: .any)["shell.player.chip"].firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 10))
        let targets = [app.buttons["shell.switcher"], player, app.buttons["shell.player.chip.play"], app.buttons["shell.ai"],
                       app.buttons["shell.page.mail"], app.buttons["shell.page.plan"]]
        for target in targets {
            XCTAssertTrue(target.isHittable)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(target.frame))
        }
        for (a, b) in zip(targets, targets.dropFirst()) {
            XCTAssertFalse(a.frame.intersects(b.frame), "\(a.identifier) \(a.frame) and \(b.identifier) \(b.frame)")
        }
        capture("large")
        app.textFields["shell.field"].tap()
        XCTAssertTrue(app.buttons["shell.add"].waitForExistence(timeout: 5))
        app.buttons["shell.field.clear"].tap()
        XCTAssertTrue(player.waitForExistence(timeout: 5))
    }
}
