import XCTest

final class PiDesignTourUITest: XCTestCase {
    private let folder = ProcessInfo.processInfo.environment["DESIGN_SHOTS"].map { URL(fileURLWithPath: $0) }
    private var missed: [String] = []
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone" }

    override func setUpWithError() throws {
        continueAfterFailure = true
        try XCTSkipIf(folder == nil, "set TEST_RUNNER_DESIGN_SHOTS to a folder to photograph the Pi workspace")
    }

    override func tearDown() {
        XCTAssertTrue(missed.isEmpty, "not reached: \(missed.joined(separator: ", "))")
    }

    func testAdd() {
        let app = launch()
        keep("01-plan", app)
        guard openAdd(app) else { return }
        keep("02-add-sheet", app)
        let input = element(app, "agent.input")
        guard input.waitForExistence(timeout: 10) else { missed.append("agent input"); return }
        input.tap(); input.typeText("Lunch with Sam at noon tomorrow")
        keep("03-add-typing", app)
    }

    func testMeal() {
        let app = launch()
        guard openAdd(app) else { return }
        send("Make a meal with 2 eggs and 1 banana", in: app)
        guard wait(app, "foodText.mealName", step: "meal draft") else { return }
        keep("04-meal-draft", app)
        let save = app.buttons["assistant.workspace.saveMeal"]
        guard save.waitForExistence(timeout: 10) else { missed.append("approve button"); return }
        if !save.isHittable { app.swipeUp() }
        keep("05-meal-draft-lower", app)
        save.tap()
        if app.buttons["toast.undo"].waitForExistence(timeout: 10) { keep("06-meal-saved", app) }
        else { missed.append("meal saved on its page") }
    }

    func testEvent() {
        let app = launch()
        guard openAdd(app) else { return }
        send("Create Pi UI Lunch tomorrow at 13:00 for 30 minutes", in: app)
        guard wait(app, "event.title", step: "event draft") else { return }
        keep("07-event-draft", app)
    }

    func testAsk() {
        let app = launch()
        guard tap(app, "page.review", step: "review") else { return }
        guard wait(app, "agent.input", step: "ask row") else { return }
        keep("08-review", app)
        send("Show my protein this month", in: app)
        guard wait(app, "assistant.nutrition.chart", timeout: 20, step: "nutrition answer") else { return }
        keep("09-answer-nutrition", app)
    }

    func testSearch() {
        let app = launch()
        guard tap(app, "page.review", step: "review") else { return }
        send("Search Banana for yogurt", in: app)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.workspace.result.")).firstMatch
        if !result.waitForExistence(timeout: 15) { missed.append("search answer"); return }
        keep("10-answer-search", app)
        result.tap()
        guard wait(app, "assistant.workspace.searchDetail", step: "search detail") else { return }
        keep("11-answer-search-detail", app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        if wait(app, "agent.input", step: "back to review") { keep("14-review-recent", app) }
    }

    func testWorking() {
        let app = launch()
        guard tap(app, "page.review", step: "review") else { return }
        send("Wait", in: app)
        guard wait(app, "agent.stop", step: "working state") else { return }
        keep("12-working", app)
        app.buttons["agent.stop"].tap()
    }

    func testPages() {
        let app = launch()
        if tap(app, label: "Notes", step: "notes tab") { keep("13-notes", app) }
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--assistant-test-navigation", "--assistant-reset", "--design-capture",
                               "--disable-icloud", "-onboardingCompleted", "YES"]
        app.launch()
        if !app.buttons["Add"].firstMatch.waitForExistence(timeout: 25) { missed.append("fixed app") }
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func wait(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 15, step: String) -> Bool {
        if element(app, id).waitForExistence(timeout: timeout) { return true }
        missed.append(step); return false
    }

    @discardableResult
    private func tap(_ app: XCUIApplication, _ id: String? = nil, label: String? = nil, step: String) -> Bool {
        let target = id.map { element(app, $0) } ?? app.buttons[label ?? ""].firstMatch
        guard target.waitForExistence(timeout: 10) else { missed.append(step); return false }
        target.tap(); return true
    }

    private func openAdd(_ app: XCUIApplication) -> Bool {
        tap(app, label: "Add", step: "add button")
    }

    private func send(_ text: String, in app: XCUIApplication) {
        let input = element(app, "agent.input")
        guard input.waitForExistence(timeout: 10) else { missed.append("input for \(text)"); return }
        input.tap(); input.typeText(text)
        let button = app.buttons["agent.send"]
        guard waitUntil(timeout: 15, { button.isEnabled }) else { missed.append("send for \(text)"); return }
        button.tap()
    }

    private func keep(_ name: String, _ app: XCUIApplication) {
        _ = waitUntil(timeout: 3) { app.state == .runningForeground }
        usleep(700_000)
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: folder.appendingPathComponent("\(device)-\(name).png"))
    }
}

#if PI_DEVELOPMENT
final class DeviceDesignUITest: XCTestCase {
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private let large = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]

    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String], landscape: Bool? = nil) -> XCUIApplication {
        let original = XCUIDevice.shared.orientation
        if let landscape, original.isPortrait || original.isLandscape {
            if landscape != original.isLandscape {
                XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
                addTeardownBlock { XCUIDevice.shared.orientation = original }
            }
        }
        let app = XCUIApplication()
        app.launchArguments = ["--device-design-review", "--design-capture", "--ui-audit", "--disable-icloud",
                               "--no-space-sync", "--modules", "everything", "-onboardingCompleted", "YES",
                               "-finishSetupDismissed", "YES"] + arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func keep(_ app: XCUIApplication, _ name: String) {
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.state, .runningForeground)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func reveal(_ control: XCUIElement, in app: XCUIApplication, attempts: Int = 4) {
        for _ in 0..<attempts {
            if control.exists && control.isHittable { break }
            app.swipeUp()
        }
    }

    private func scrollToRow(_ control: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if control.exists && control.isHittable { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.63))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.43))
            start.press(forDuration: 0.06, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
    }

    func testWindDown() throws {
        let app = launch(["--day", "-planMode", "day", "--wake-following-sample", "--reset-day-scroll-offset"], landscape: true)
        XCTAssertTrue(app.calendarTimeGrid().waitForExistence(timeout: 15))
        keep(app, "day")
        let wind = try revealCalendarButton("Wind down", in: app)
        wind.tap()
        let edit = app.buttons["Edit Wind down…"].firstMatch
        XCTAssertTrue(app.navigationBars["Wind down"].waitForExistence(timeout: 6))
        keep(app, "wind-occurrence")
        reveal(edit, in: app, attempts: 2)
        XCTAssertTrue(edit.isHittable)
        edit.tap()
        let cancel = app.buttons["sheet.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        keep(app, "wind-editor")
        let delete = app.buttons["Delete"].firstMatch
        reveal(delete, in: app, attempts: 5)
        XCTAssertTrue(delete.isHittable)
        for index in 1...2 {
            keep(app, "wind-settled-\(index)")
            XCTAssertTrue(cancel.isEnabled && cancel.isHittable)
            XCTAssertTrue(app.buttons["Save"].firstMatch.isHittable)
        }
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    }

    func testBody() {
        let app = launch(["--ui-preview", "--tab", "nutrition", "--wellness", "--dummy-health"], landscape: pad)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 12))
        keep(app, "body-food")
        if pad {
            let toggle = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'sidebar'")).firstMatch
            if toggle.exists && toggle.isHittable {
                toggle.tap()
                keep(app, "body-sidebar-changed")
                toggle.tap()
            }
        } else {
            let title = element(app, "body.title")
            XCTAssertTrue(title.waitForExistence(timeout: 6))
            XCTAssertTrue(title.label.hasPrefix("Food"))
            title.tap()
            let workouts = app.buttons["Workouts"].firstMatch
            XCTAssertTrue(workouts.waitForExistence(timeout: 5))
            keep(app, "body-choices")
            workouts.tap()
            XCTAssertTrue(waitUntil { title.label.hasPrefix("Workouts") })
            keep(app, "body-workouts")
        }
    }

    func testDenseMeal() {
        denseMeal(largeText: false)
    }

    func testDenseMealLargeText() {
        denseMeal(largeText: true)
    }

    private func denseMeal(largeText: Bool) {
        let app = launch(["--wellness", "--meal-editor-preview", "--dense-meal"] + (largeText ? large + ["--design-dark"] : []),
                         landscape: pad && !largeText)
        let prefix = largeText ? "food-large" : "food"
        let editor = app.navigationBars["Edit meal"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 12))
        keep(app, prefix + "-list")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Roast chicken'")).firstMatch
        let field = app.foodNameFields.firstMatch
        if !field.exists {
            scrollToRow(row, in: app)
            XCTAssertTrue(row.isHittable)
            row.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Roast chicken with lemon and cracked pepper")
        keep(app, prefix + "-expanded")
        let unit = element(app, "foodAmount.unit")
        XCTAssertTrue(unit.exists)
        let amount = app.textFields["foodAmount.count"].firstMatch
        XCTAssertTrue(amount.exists)
        XCTAssertFalse(unit.frame.intersects(amount.frame))
        if largeText {
            field.tap()
            let keyboard = app.keyboards.firstMatch
            let done = app.buttons["foodText.keyboard.done"].firstMatch
            if !pad { XCTAssertTrue(app.softwareKeyboardSettled()) }
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            XCTAssertTrue(waitUntil {
                field.isHittable && field.frame.minY >= editor.frame.maxY && field.frame.maxY <= done.frame.minY
            })
            keep(app, prefix + "-keyboard")
            XCTAssertTrue(field.isHittable)
            if keyboard.exists {
                XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY)
            }
            XCTAssertEqual(field.value as? String, "Roast chicken with lemon and cracked pepper")
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 5))
            XCTAssertEqual(field.value as? String, "Roast chicken with lemon and cracked pepper")
        } else {
            let last = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Blueberries'")).firstMatch
            reveal(last, in: app, attempts: 7)
            keep(app, prefix + "-end")
            XCTAssertTrue(last.isHittable)
        }
    }

    func testBookingMeet() {
        booking(slug: "meeting", kind: "meet")
    }

    func testBookingLink() {
        booking(slug: "intro-call", kind: "zoom")
    }

    private func booking(slug: String, kind: String) {
        let app = launch(["--booking-preview", "--booking-linked"] + (slug == "meeting" ? [] : ["--design-dark"]),
                         landscape: false)
        let row = element(app, "booking.type." + slug)
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        keep(app, "booking-" + slug)
        row.tap()
        XCTAssertTrue(app.textFields["booking.editor.title"].waitForExistence(timeout: 6))
        let choice = element(app, "booking.editor.place." + kind)
        scrollToRow(choice, in: app)
        keep(app, "places-" + kind)
        XCTAssertTrue(choice.exists)
        if kind == "zoom" {
            let phone = element(app, "booking.editor.place.phone")
            scrollToRow(phone, in: app)
            XCTAssertTrue(phone.isHittable)
            XCTAssertEqual(phone.value as? String, "1")
            phone.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
            XCTAssertTrue(waitUntil { phone.value as? String == "0" })
            keep(app, "places-required-link")
            XCTAssertTrue(app.textFields["Zoom link"].exists)
        }
        XCTAssertFalse(choice.isEnabled)
        XCTAssertEqual(choice.value as? String, "1")
    }

    func testSendChoices() {
        let app = launch(["--ui-preview", "--tab", "mail", "--mail-fresh", pad ? "--mail-cursor" : "--mail-open", "q3"],
                         landscape: false)
        XCTAssertTrue(element(app, "mail.list").waitForExistence(timeout: 20))
        keep(app, "mail-thread")
        if pad {
            let more = app.buttons["mail.pane.more"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 6))
            more.tap()
            let reply = app.buttons["Reply to all"].firstMatch
            XCTAssertTrue(reply.waitForExistence(timeout: 4))
            reply.tap()
        } else {
            let reply = app.buttons["shell.reply"].firstMatch
            XCTAssertTrue(reply.waitForExistence(timeout: 6))
            reply.tap()
        }
        let field = element(app, "mail.composer.body")
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("See you at noon.")
        let send = element(app, "mail.composer.send")
        let options = element(app, "mail.composer.send.options")
        XCTAssertTrue(options.isHittable)
        XCTAssertFalse(send.frame.intersects(options.frame))
        XCTAssertFalse(element(app, "mail.composer.archiveOnSend").exists)
        let original = send.label
        let other = original == "Send" ? "Send and archive" : "Send"
        XCTAssertTrue(["Send", "Send and archive"].contains(original))
        for value in [other, original] {
            keep(app, send.label == "Send" ? "mail-send" : "mail-archive")
            options.tap()
            let menu = element(app, "mail.composer.sendLater")
            XCTAssertTrue(menu.waitForExistence(timeout: 5))
            if value == other { keep(app, "mail-options") }
            let change = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != 'mail.composer.send'", value)).firstMatch
            XCTAssertTrue(change.isHittable)
            change.tap()
            XCTAssertTrue(waitUntil { send.label == value })
            XCTAssertTrue(field.exists)
        }
        options.tap()
        let later = element(app, "mail.composer.sendLater")
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()
        XCTAssertTrue(element(app, "mail.timePicker").waitForExistence(timeout: 5))
        keep(app, "mail-schedule")
    }

    func testEventAlerts() {
        alerts(edit: true)
    }

    func testNewEventAlerts() {
        alerts(edit: false)
    }

    private func alerts(edit: Bool) {
        let app = launch([edit ? "--event-editor" : "--new-calendar-event"], landscape: false)
        let scope = edit ? "eventEditor" : "event"
        let first = app.buttons[scope + ".alert"].firstMatch
        let second = app.buttons[scope + ".secondAlert"].firstMatch
        let warning = element(app, scope + ".matchingAlerts")
        func choose(_ value: String, for field: XCUIElement) {
            reveal(field, in: app)
            XCTAssertTrue(field.isHittable)
            field.tap()
            let option = app.buttons[value].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 4))
            option.tap()
        }
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        keep(app, scope + "-initial")
        choose("15 minutes before", for: first)
        choose("15 minutes before", for: second)
        reveal(warning, in: app, attempts: 1)
        keep(app, scope + "-equal")
        XCTAssertTrue(warning.exists)
        choose("1 day before", for: second)
        XCTAssertTrue(waitUntil { !warning.exists })
        keep(app, scope + "-distinct")
        XCTAssertTrue(first.exists && second.exists)
    }

    func testReminderDate() {
        let app = launch(["--new-task"])
        let toggle = app.switches["Schedule a time"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 12))
        if toggle.value as? String == "1" {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        keep(app, "reminder-untimed")
        let repeatControl = element(app, "task.recurrence")
        reveal(repeatControl, in: app, attempts: 2)
        repeatControl.tap()
        let daily = app.buttons["Every day"].firstMatch
        XCTAssertTrue(daily.waitForExistence(timeout: 4))
        daily.tap()
        XCTAssertTrue(app.buttons["Date only"].waitForExistence(timeout: 4))
        keep(app, "reminder-date")
        XCTAssertFalse(app.staticTexts["Due around"].exists)
    }

    func testPlayerSpeed() {
        let app = launch(["--now-playing"], landscape: false)
        let speed = app.buttons["player.speed"].firstMatch
        XCTAssertTrue(speed.waitForExistence(timeout: 10))
        let original = speed.label
        speed.tap()
        let titles = ["0.8×", "1×", "1.25×", "1.5×", "1.75×", "2×", "2.5×", "3×"]
        let choices = titles.map { app.buttons[$0].firstMatch }
        XCTAssertTrue(choices[0].waitForExistence(timeout: 6))
        keep(app, "player-speed")
        for (first, second) in zip(choices, choices.dropFirst()) {
            XCTAssertLessThan(first.frame.midY, second.frame.midY)
        }
        guard let index = titles.firstIndex(where: { original == "Speed " + $0 }) else {
            return XCTFail("The selected speed has no matching menu item.")
        }
        choices[index].tap()
        XCTAssertEqual(speed.label, original)
        keep(app, "player")
    }

    func testNotesAndPlayer() {
        let app = launch(["--ui-preview", "--tab", "notes", "--notes", "--sample-episode",
                          "--player-expanded", "--design-dark"] + large, landscape: false)
        let open = app.buttons["shell.player.open"].firstMatch
        _ = open.waitForExistence(timeout: 8)
        keep(app, "notes-large")
        if !pad {
            XCTAssertTrue(open.exists)
            let play = app.buttons["shell.player.play"].firstMatch
            let hide = app.buttons["shell.player.hide"].firstMatch
            XCTAssertFalse(open.label.isEmpty)
            XCTAssertTrue(play.exists && hide.exists)
            XCTAssertFalse(open.frame.intersects(play.frame) || open.frame.intersects(hide.frame))
            let title = open.label
            hide.tap()
            let chip = app.buttons["shell.player.chip"].firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            XCTAssertEqual(chip.label, "Player, " + title)
            keep(app, "notes-folded")
            chip.tap()
            XCTAssertTrue(open.waitForExistence(timeout: 5))
            XCTAssertEqual(open.label, title)
        }
    }

    func testWakeSettings() {
        let app = launch(["--ui-preview", "--tab", "settings", "--settings-page", "wake"], landscape: pad)
        let wake = app.staticTexts["Wake & bedtime"].firstMatch
        _ = wake.waitForExistence(timeout: 5)
        keep(app, "settings")
        if wake.exists && wake.isHittable && !app.navigationBars["Wake & bedtime"].exists { wake.tap() }
        keep(app, "settings-wake")
        let connections = app.buttons.matching(NSPredicate(format: "label == 'Connect Google Calendar'"))
        XCTAssertLessThanOrEqual(connections.allElementsBoundByIndex.filter { $0.isHittable }.count, 1)
    }

    func testWorkouts() {
        let app = launch(["--ui-preview", "--tab", "workouts", "--dummy-health", "--design-dark"] + large, landscape: true)
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 12))
        keep(app, "workouts-large")
    }

    func testCalendarChoices() {
        let app = launch(["--settings", "--settings-page", "calendar", "--sample-task-calendars"] + large, landscape: false)
        let hidden = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Hide task titles everywhere'")).firstMatch
        XCTAssertTrue(hidden.waitForExistence(timeout: 10))
        keep(app, "calendar-choices")
        for name in ["noor@studio.example", "noor@research.example", "regional projects"] {
            let option = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            reveal(option, in: app, attempts: 2)
            XCTAssertTrue(option.exists)
        }
        app.swipeUp(velocity: .slow)
        keep(app, "calendar-last-option")
    }
}
#endif
