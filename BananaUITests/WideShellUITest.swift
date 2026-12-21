import XCTest

final class WideShellUITest: XCTestCase {
    private let folder = ProcessInfo.processInfo.environment["SHELL_SHOTS"].map { URL(fileURLWithPath: $0) }

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ extra: [String], keepsRailState: Bool = false) throws -> XCUIApplication {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "the rail is the iPad's (and the Mac's)")
        let app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health", "--store-capture",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything"]
            + (keepsRailState ? [] : ["-shellRailShown", "YES"]) + extra
        app.withoutSpaceSync()
        app.launch()
        let rail = app.descendants(matching: .any)["shell.rail"], switcher = app.buttons["shell.switcher"]
        let toggle = app.buttons["shell.railToggle"]
        XCTAssertTrue(waitUntil(timeout: 30) { rail.exists || switcher.exists || toggle.exists }, app.debugDescription)
        return app
    }

    private func shot(_ name: String) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testWorkspaceSidebarKeepsDestinationsFixedAndChatKeepsItsDraft() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["--tab", "plan", "--plan", "--mail", "--mail-fresh", "--assistant-reset",
                              "--assistant-test-navigation", "--open-event"])
        let plan = app.buttons["shell.page.plan"]
        let mail = app.buttons["shell.page.mail"]
        let body = app.buttons["shell.page.body"]
        let notes = app.buttons["shell.page.notes"]
        let details = app.buttons["shell.details"]
        let chat = app.buttons["shell.ai"]
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        let event = app.staticTexts["Design review with Sam"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 15) { event.isHittable && details.isHittable && plan.isHittable })
        XCTAssertTrue(plan.isSelected)
        capture("iPad-wide-plan-details")

        let frames = [plan, mail, body, notes].map(\.frame)
        let calendars = app.buttons["shell.expand.plan"]
        XCTAssertTrue(calendars.isHittable)
        let expansion = calendars.value as? String
        calendars.tap()
        XCTAssertTrue(waitUntil { (calendars.value as? String) != expansion })
        XCTAssertEqual([plan, mail, body, notes].map(\.frame), frames)
        calendars.tap()

        details.tap()
        XCTAssertTrue(waitUntil { !event.exists && chat.isHittable })
        chat.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("When is my appointment?")
        mail.tap()
        let starred = app.buttons["shell.mail.starred"]
        XCTAssertTrue(waitUntil(timeout: 15) { starred.isHittable && chat.isHittable })
        starred.tap()
        XCTAssertTrue(waitUntil { starred.isSelected && (input.value as? String) == "When is my appointment?" })
        XCTAssertTrue(app.buttons["shell.railToggle"].isHittable)
        XCTAssertTrue(app.staticTexts["Chat"].isHittable)
        XCTAssertEqual([plan, mail, body, notes].map(\.frame), frames)
        app.buttons["assistant.panel.close"].tap()
        XCTAssertTrue(waitUntil { !input.exists && chat.isHittable })
        chat.tap()
        XCTAssertTrue(waitUntil { (input.value as? String) == "When is my appointment?" })
        capture("iPad-wide-mail-chat")
        plan.tap()
        XCTAssertTrue(waitUntil { details.isHittable })
        details.tap()
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        details.tap()
        XCTAssertTrue(waitUntil { !event.exists })
        body.tap()
        let workouts = app.buttons["shell.body.workouts"]
        XCTAssertTrue(workouts.waitForExistence(timeout: 5))
        XCTAssertEqual([plan, mail, body, notes].map(\.frame), frames)
        XCTAssertFalse(app.buttons["body.title"].exists)
        let food = app.buttons["shell.body.food"]
        workouts.tap()
        XCTAssertTrue(waitUntil { body.isSelected && workouts.isSelected && !food.isSelected })
        capture("iPad-wide-body")
        food.tap()
        XCTAssertTrue(waitUntil { body.isSelected && food.isSelected && !workouts.isSelected })
        XCTAssertTrue(app.textFields["nutrition.phrase"].waitForExistence(timeout: 5))
        let recent = app.buttons["nutrition.recentMeals"].firstMatch
        let foods = app.buttons["nutrition.myFoods"].firstMatch
        XCTAssertTrue(recent.exists && foods.exists)
        XCTAssertFalse(recent.frame.intersects(foods.frame))
        capture("iPad-wide-food")
        app.buttons["shell.railToggle"].tap()
        let selector = app.buttons["body.title"].firstMatch
        XCTAssertTrue(selector.waitForExistence(timeout: 5))
        selector.tap()
        app.buttons["Workouts"].firstMatch.tap()
        XCTAssertEqual(selector.label, "Workouts")
        app.buttons["shell.railToggle"].tap()
    }

    func testWorkspaceChatRendersAnEventDraftInOneColumn() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["--tab", "plan", "--plan", "--assistant-test-navigation", "--assistant-reset",
                              "--design-capture"])
        app.buttons["shell.ai"].tap()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Create Pi UI Lunch tomorrow at 13:00 for 30 minutes")
        app.buttons["assistant.send"].tap()
        let title = app.textFields["event.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Pi UI Lunch")
        XCTAssertFalse(app.descendants(matching: .any)["assistant.conversation.column"].exists)
        let pane = app.descendants(matching: .any)["assistant.panel"].firstMatch.frame
        XCTAssertGreaterThanOrEqual(title.frame.minX, pane.minX)
        XCTAssertLessThanOrEqual(title.frame.maxX, pane.maxX)
        XCTAssertTrue(app.buttons["assistant.panel.close"].isHittable)
        capture("iPad inspector Chat event draft")
    }

    func testWorkspaceChatShowsSampleConversationBesideMail() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["--tab", "mail", "--mail", "--mail-fresh", "--assistant-canned", "--design-capture"])
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        if !input.waitForExistence(timeout: 5) { app.buttons["shell.ai"].tap() }
        let reply = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Tomorrow you're free")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["shell.page.mail"].isSelected)
        XCTAssertTrue(input.isHittable)
        let mailOptions = app.descendants(matching: .any)["mail.more"].firstMatch
        let chatOptions = app.descendants(matching: .any)["assistant.options"].firstMatch
        let panel = app.descendants(matching: .any)["assistant.panel"].firstMatch
        XCTAssertTrue(mailOptions.isHittable && chatOptions.isHittable)
        XCTAssertGreaterThanOrEqual(panel.frame.minX - mailOptions.frame.maxX, 4)
        XCTAssertGreaterThanOrEqual(chatOptions.frame.minX, panel.frame.minX)
        capture("iPad inspector Chat conversation")
    }

    func testCompactWorkspaceShowsEventDetailsAndSidebarSeparately() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["--tab", "plan", "--plan", "--open-event", "--mail", "--mail-fresh"])
        let event = app.staticTexts["Design review with Sam"].firstMatch
        XCTAssertTrue(event.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["shell.rail"].exists)
        capture("iPad-compact-plan-details")

        app.descendants(matching: .any)["sheet.close"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !event.exists })
        app.buttons["shell.switcher"].tap()
        let plan = app.buttons["shell.page.plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5) && plan.isSelected)
        capture("iPad-compact-sidebar")
        let mail = app.buttons["shell.page.mail"]
        mail.tap()
        let sidebar = app.descendants(matching: .any)["shell.rail"].firstMatch
        XCTAssertTrue(waitUntil { !sidebar.exists && mail.isSelected && plan.isHittable && !plan.isSelected })
    }

    func testSkipNoticeAndUndoClearTheWidePlayer() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["--tab", "plan", "--plan", "--sample-episode", "--skip-notice-preview", "--toast-preview"])
        let notice = app.descendants(matching: .any)["adSkip.notice"].firstMatch
        let footer = app.descendants(matching: .any)["shell.playbackFooter"].firstMatch
        let toast = app.descendants(matching: .any)["toast"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(footer.exists)
        shot("wide-skip-notice")
        XCTAssertTrue(waitUntil { notice.frame.maxY < footer.frame.minY }, "skip covers player")
        XCTAssertTrue(waitUntil { toast.frame.maxY < notice.frame.minY }, "Undo covers skip notice")
        XCTAssertTrue(app.buttons["adSkip.undo"].isHittable)
    }

    func testTheBarUprightAndTheRailOnItsSide() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["--tab", "plan", "--plan", "-planMode", "week"])
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 10), "the bar at the bottom upright")
        XCTAssertFalse(app.descendants(matching: .any)["shell.rail"].exists, "no rail upright")
        let title = app.descendants(matching: .any)["plan.mode"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(app.textFields["shell.field"].frame.midY, app.windows.firstMatch.frame.height * 0.8)
        shot("pad-portrait-plan")

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 5) { app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height })
        XCTAssertTrue(app.descendants(matching: .any)["shell.rail"].waitForExistence(timeout: 5),
                      "on its side the rail")
        XCTAssertTrue(waitUntil(timeout: 5) { !app.buttons["shell.switcher"].exists })
        XCTAssertTrue(waitUntil(timeout: 5) {
            app.buttons["shell.page.plan"].isSelected || app.buttons["shell.calendar.all"].isSelected
        }, "Plan or its All calendars row should show the current selection")
        XCTAssertTrue(waitUntil(timeout: 3) { !app.staticTexts["Routines"].firstMatch.exists },
                      "the sidebar came back on turning")
        shot("pad-land-plan")

        app.textFields["shell.field"].tap()
        app.textFields["shell.field"].typeText("lunch")
        XCTAssertTrue(app.descendants(matching: .any)["shell.results"].waitForExistence(timeout: 5))
        shot("pad-land-search")
        app.buttons["shell.field.clear"].tap()

        app.buttons["shell.page.notes"].tap()
        XCTAssertTrue(waitUntil(timeout: 5) { app.buttons["shell.page.notes"].isSelected })
    }

    func testNarrowIPadSidebarOpensOverThePageAndDismissesAfterSelection() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["--tab", "plan", "--plan"])
        let sidebar = app.descendants(matching: .any)["shell.rail"].firstMatch
        let field = app.textFields["shell.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let before = field.frame.width
        app.buttons["shell.switcher"].tap()
        XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
        let plan = app.buttons["shell.page.plan"]
        XCTAssertTrue(plan.isHittable)
        XCTAssertGreaterThanOrEqual(plan.frame.height, 44)
        plan.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !sidebar.exists })
        XCTAssertEqual(field.frame.width, before, accuracy: 1)
        app.buttons["shell.switcher"].tap()
        app.buttons["shell.page.notes"].tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !sidebar.exists })
        app.buttons["shell.switcher"].tap()
        XCTAssertTrue(waitUntil(timeout: 5) { app.buttons["shell.page.notes"].isSelected })
    }

    func testNotesFieldIsOnTheNotesBarAndOffersItsKinds() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["--tab", "notes", "--notes"])
        let field = app.textFields["shell.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), app.debugDescription)
        shot("pad-portrait-notes")
        field.tap()
        app.tapShellAddIfShown()
        let found = app.buttons["notes.write"].waitForExistence(timeout: 5)
        shot("pad-portrait-notes-add")
        XCTAssertTrue(found, app.debugDescription)
    }

    func testBadgesOnTheSwitcherUprightAndTheRailOnItsSide() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["--tab", "plan", "--plan", "--outstanding-reminders", "--mail-fresh"])
        let switcher = app.buttons["shell.switcher"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil(timeout: 10) { (app.buttons["shell.page.mail"].value as? String)?.contains("need") == true })
        XCTAssertTrue((app.buttons["shell.page.plan"].value as? String)?.contains("need") == true)
        XCUIDevice.shared.orientation = .landscapeLeft
        let plan = app.buttons["shell.page.plan"]
        XCTAssertTrue(app.descendants(matching: .any)["shell.rail"].waitForExistence(timeout: 8))
        XCTAssertTrue(waitUntil(timeout: 5) { (plan.value as? String)?.contains("need") == true }, "\(plan.value ?? "")")
        XCTAssertEqual(app.buttons["shell.page.settings"].value as? String ?? "", "")
        let mail = app.buttons["shell.page.mail"]
        XCTAssertTrue(waitUntil(timeout: 5) { (mail.value as? String)?.contains("need") == true },
                      "Mail's rail circle carries the Inbox's unread")
        let unread = Int((mail.value as? String ?? "").split(separator: " ").first ?? "") ?? 0
        XCTAssertLessThan(unread, 40, "unread, not the title's every conversation")
        shot("pad-land-rail-badge")
    }

    func testDayPagingKeepsItsTargetsUpright() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["--tab", "plan", "--plan", "-planMode", "day"])
        let period = app.descendants(matching: .any)["plan.mode"].firstMatch
        let previous = app.buttons["plan.previous"]
        let next = app.buttons["plan.next"]
        let weather = app.buttons["plan.weather"]
        let today = app.buttons["plan.today"]
        let more = app.buttons["mobile.week.more"]
        XCTAssertTrue(weather.waitForExistence(timeout: 10) && weather.isHittable)
        let frames = [previous.frame, next.frame, weather.frame, more.frame]
        let nextPoint = app.pointAtCenter(of: next)
        let start = period.value as? String
        for _ in 0..<2 {
            let previousDate = period.value as? String
            nextPoint.tap()
            XCTAssertTrue(waitUntil { today.exists && period.value as? String != previousDate })
            XCTAssertEqual([previous.frame, next.frame, today.frame, more.frame], frames)
        }
        today.tap()
        XCTAssertTrue(waitUntil { !today.exists && period.value as? String == start })
    }

    func testPagingUprightAndOnItsSide() throws {
        XCUIDevice.shared.orientation = .portrait
        let app = try launch(["--tab", "plan", "--plan", "-planMode", "week"])
        let title = app.descendants(matching: .any)["plan.mode"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 10))
        let start = title.value as? String
        let previous = app.buttons["plan.previous"], next = app.buttons["plan.next"], today = app.buttons["plan.today"]
        XCTAssertTrue(previous.exists && next.exists)
        XCTAssertFalse(today.exists, "no Today on this week")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "plan.mode").count, 1, "one period picker")
        XCTAssertFalse(app.descendants(matching: .any)["plan.title"].exists, "no title menu beside it")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Previous week'")).count, 1)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Next week'")).count, 1)
        XCTAssertLessThanOrEqual(previous.frame.maxX, title.frame.minX + 1)
        XCTAssertLessThanOrEqual(title.frame.maxX, next.frame.minX + 1)
        XCTAssertEqual(title.value as? String ?? "", start ?? "")
        XCTAssertTrue((title.value as? String)?.contains("\u{2013}") == true, "the week's dates: \(title.value ?? "")")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show all'")).firstMatch.exists,
                       "no list icon beside the day numbers")
        let portraitWeather = app.buttons["plan.weather"]
        XCTAssertTrue(portraitWeather.exists)
        let portraitFrames = [previous.frame, next.frame, portraitWeather.frame]
        shot("pad-portrait-plan-week")
        next.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { today.exists && (title.value as? String) != start })
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Today' OR label BEGINSWITH 'Return to'")).count, 1)
        XCTAssertLessThanOrEqual(next.frame.maxX, today.frame.minX + 1)
        XCTAssertEqual([previous.frame, next.frame, today.frame], portraitFrames)
        shot("pad-portrait-plan-next")
        today.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { (title.value as? String) == start && !today.exists && title.label.hasPrefix("Week") })

        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.descendants(matching: .any)["shell.rail"].waitForExistence(timeout: 8))

        XCTAssertTrue(next.waitForExistence(timeout: 5) && app.buttons["plan.previous"].exists, "back and forward on its side")
        XCTAssertEqual(next.label, "Next week")
        XCTAssertFalse(today.exists, "no Today on this week")
        let landscapeWeather = app.buttons["plan.weather"]
        XCTAssertTrue(landscapeWeather.exists)
        let landscapeFrames = [previous.frame, next.frame, landscapeWeather.frame]
        next.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { today.exists })
        XCTAssertEqual([previous.frame, next.frame, today.frame], landscapeFrames)
        today.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !today.exists })
    }

    func testTheRailHidesLikeASidebarAndStaysHidden() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        var app = try launch(["--tab", "plan", "--plan"], keepsRailState: true)
        let rail = app.descendants(matching: .any)["shell.rail"]
        let toggle = app.buttons["shell.railToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "no sidebar button")
        if !rail.waitForExistence(timeout: 3) { toggle.tap() }
        XCTAssertTrue(rail.waitForExistence(timeout: 5))
        XCTAssertLessThan(toggle.frame.minX, app.buttons["plan.previous"].frame.minX, "the sidebar button leads the toolbar")
        toggle.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !rail.exists }, "the rail didn't hide")
        shot("pad-land-rail-hidden")
        app.terminate()
        app = try launch(["--tab", "plan", "--plan"], keepsRailState: true)
        XCTAssertTrue(app.buttons["shell.railToggle"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["shell.rail"].exists, "hidden is kept")
        app.buttons["shell.railToggle"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["shell.rail"].waitForExistence(timeout: 5), "the rail didn't come back")
    }

    func testOnItsSidePlanPagesFromOneToolbarGroup() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["--tab", "plan", "--plan"])
        XCTAssertTrue(app.descendants(matching: .any)["shell.rail"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["plan.surface.day"].waitForExistence(timeout: 10))
        shot("pad-land-plan-day")
        try checkOneGroup(app, week: false)

        app.descendants(matching: .any)["plan.mode"].firstMatch.tap()
        let week = app.buttons["Week"].firstMatch
        XCTAssertTrue(week.waitForExistence(timeout: 5), app.debugDescription)
        week.tap()
        XCTAssertTrue(app.descendants(matching: .any)["plan.surface.week"].waitForExistence(timeout: 8))
        shot("pad-land-plan-week")
        try checkOneGroup(app, week: true)
    }

    private func checkOneGroup(_ app: XCUIApplication, week: Bool) throws {
        let unit = week ? "week" : "day"
        func count(_ predicate: String) -> Int {
            app.descendants(matching: .any).matching(NSPredicate(format: predicate)).count
        }
        let previous = app.buttons["plan.previous"], next = app.buttons["plan.next"], today = app.buttons["plan.today"]
        let period = app.descendants(matching: .any)["plan.mode"].firstMatch
        XCTAssertTrue(period.waitForExistence(timeout: 5), "the period picker")
        XCTAssertEqual(count("identifier == 'plan.mode'"), 1, "one period picker")
        XCTAssertEqual(app.segmentedControls.count, 0, "no Day · Week switch")
        XCTAssertFalse(app.descendants(matching: .any)["plan.title"].exists, "no title menu beside the picker")
        XCTAssertFalse(app.descendants(matching: .any)["mobile.day.title"].exists, "no date line under the toolbar")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Previous \(unit)")).count, 1, "one \u{2039}")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Next \(unit)")).count, 1, "one \u{203A}")
        XCTAssertTrue(previous.exists && next.exists)
        XCTAssertFalse(today.exists, "no Today on the current \(unit)")
        XCTAssertLessThanOrEqual(previous.frame.maxX, next.frame.minX + 1)
        XCTAssertLessThanOrEqual(next.frame.maxX, period.frame.minX + 1)
        for control in [period, next] {
            XCTAssertEqual(control.frame.midY, previous.frame.midY, accuracy: 12, "on the toolbar's line")
        }

        let key = { (days: Int) -> String in
            let date = Calendar.current.date(byAdding: .day, value: days, to: Date())!
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            return f.string(from: date)
        }
        func shows(_ offset: Int) -> Bool {
            if week {
                return app.descendants(matching: .any).matching(NSPredicate(
                    format: "identifier BEGINSWITH 'calendar.day.' AND identifier ENDSWITH %@", key(offset))).count > 0
            }
            let date = Calendar.current.date(byAdding: .day, value: offset, to: Date())!
            return period.value as? String == date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        let step = week ? 7 : 1
        XCTAssertTrue(waitUntil(timeout: 5) { shows(0) }, "today on screen to start")
        let start = period.value as? String
        let weather = app.buttons["plan.weather"]
        XCTAssertTrue(weather.waitForExistence(timeout: 5))
        let frames = [previous.frame, next.frame, weather.frame, period.frame]
        let nextPoint = app.pointAtCenter(of: next)
        nextPoint.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { shows(step) && !shows(0) }, "\u{203A} steps one \(unit)")
        XCTAssertTrue(waitUntil(timeout: 5) { today.exists })
        XCTAssertNotEqual(period.value as? String, start, "the picker names the dates on screen")
        XCTAssertEqual(count("label == 'Today' OR label BEGINSWITH 'Return to'"), 1, "one Today away from now")
        XCTAssertLessThanOrEqual(next.frame.maxX, today.frame.minX + 1)
        XCTAssertEqual([previous.frame, next.frame, today.frame, period.frame], frames)
        nextPoint.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { shows(2 * step) && !shows(step) })
        XCTAssertEqual([previous.frame, next.frame, today.frame, period.frame], frames)
        previous.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { shows(step) })
        previous.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { shows(0) && !today.exists }, "\u{2039} steps back")
        previous.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { shows(-step) && !shows(0) })
        today.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { shows(0) && !today.exists }, "Today returns")
        XCTAssertEqual(period.value as? String, start)
    }

    func testDetailsAreAColumnOnItsSideAndASheetUpright() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["--tab", "mail", "--mail-fresh", "-mailShowsDetails", "NO"])
        let column = app.descendants(matching: .any)["mail.details"]
        let sender = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mail.sender.'")).firstMatch
        XCTAssertTrue(sender.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(column.exists, "closed to start")
        app.buttons["mail.more"].tap()
        tapDetailsItem(app)
        XCTAssertTrue(column.waitForExistence(timeout: 5), "\u{2026} \u{203A} Details opens the column")
        shot("pad-land-details")
        app.buttons["mail.more"].tap()
        tapDetailsItem(app)
        XCTAssertTrue(column.waitForNonExistence(timeout: 5), "and closes it")
        app.openMessageDetails(from: sender)
        XCTAssertTrue(column.waitForExistence(timeout: 5), "the sender’s Message details opens it")

        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 8))
        XCTAssertFalse(column.exists, "upright, no column")
        app.buttons["mail.pane.more"].firstMatch.tap()
        tapDetailsItem(app)
        let sheet = app.buttons["mail.details.close"].firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "upright, a sheet")
        shot("pad-portrait-details")
        sheet.tap()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        app.openMessageDetails(from: sender)
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "the sender opens the sheet upright")
    }

    private func tapDetailsItem(_ app: XCUIApplication) {
        let item = app.buttons.matching(NSPredicate(format: "identifier == 'mail.more.details' OR label == 'Details'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\u{2026} \u{203A} Details: \(app.debugDescription)")
        item.tap()
    }

    func testMailHasItsPlaceMenuTheFieldAndMoreInOneRow() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = try launch(["--tab", "mail", "--mail-fresh", "-mailShowsDetails", "NO"])
        XCTAssertTrue(app.buttons["shell.page.mail"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["mail.list.placeMenu"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.textFields["shell.field"].exists)
        XCTAssertTrue(app.buttons["mail.more"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["mail.control"].exists, "no column of places")
        XCTAssertFalse(app.descendants(matching: .any)["mail.details"].exists, "no details column until asked")
        shot("pad-land-mail")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["shell.switcher"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["shell.rail"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["mail.list.placeMenu"].firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any)["mail.pane"].firstMatch.exists, "list and reader side by side")
        XCTAssertFalse(app.buttons["mail.done"].exists && app.buttons["mail.done"].isHittable,
                       "the reader's row of icons is under its \u{2026}")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Sample mail'")).firstMatch.exists)
        shot("pad-portrait-mail")
    }
}
