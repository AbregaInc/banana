import XCTest

#if PI_DEVELOPMENT
final class PiLaunchUITest: XCTestCase {
    func testNormalColdLaunchReachesTheFixedAppWithoutCloudSetup() {
        let app = XCUIApplication()
        app.launch()
        let add = app.buttons["Ask Banana"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertFalse(app.descendants(matching: .any)["assistant.input"].firstMatch.exists, app.debugDescription)
        XCTAssertFalse(app.alerts["Restore from iCloud?"].exists)
        XCTAssertFalse(app.buttons["onboarding.continue"].exists)
        app.terminate()
        app.launch()
        XCTAssertFalse(app.alerts["Restore from iCloud?"].exists)
        XCTAssertTrue(add.waitForExistence(timeout: 25), app.debugDescription)
    }
}

#endif

final class UnifiedAssistantEntryUITest: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--assistant-test-navigation", "--assistant-reset",
                               "--disable-icloud", "--store-capture", "--design-capture", "--tab", "plan", "--plan",
                               "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.buttons["shell.ai"].waitForExistence(timeout: 25), app.debugDescription)
        return app
    }

    func testSearchKeepsTheAskButtonInPlaceWhenMatchesArrive() {
        let app = launch()
        let field = app.textFields["shell.field"]
        let ask = app.buttons["shell.ask"]
        let hit = app.buttons["shell.hit.plan"].firstMatch

        field.tap()
        field.typeText("D")
        XCTAssertTrue(ask.waitForExistence(timeout: 5) && ask.isHittable, app.debugDescription)
        XCTAssertFalse(hit.exists)
        let readyFrame = ask.frame
        let empty = XCTAttachment(screenshot: app.screenshot())
        empty.name = "Ask Banana before matches"
        empty.lifetime = .keepAlways
        add(empty)

        field.typeText("entist")
        XCTAssertTrue(hit.waitForExistence(timeout: 10))
        XCTAssertTrue(ask.isHittable)
        XCTAssertEqual(ask.frame, readyFrame)
        XCTAssertLessThan(hit.frame.maxY, ask.frame.minY)
        let results = XCTAttachment(screenshot: app.screenshot())
        results.name = "Ask Banana with matches"
        results.lifetime = .keepAlways
        add(results)
        ask.tap()
        let composer = app.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        let backToResults = app.buttons["assistant.results"]
        XCTAssertTrue(backToResults.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Local reply: Dentist"].firstMatch.waitForExistence(timeout: 15))
        backToResults.tap()
        XCTAssertTrue(hit.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "Dentist")
    }

    func testComposerGrowsWhileKeepingTheSendButtonReachable() throws {
        let app = launch()
        app.buttons["shell.ai"].tap()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        let send = app.buttons["assistant.send"]
        XCTAssertTrue(input.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(send.isEnabled)
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { input.tap() }
        let oneLine = input.frame
        let empty = XCTAttachment(screenshot: app.screenshot())
        empty.name = "Banana composer ready"
        empty.lifetime = .keepAlways
        add(empty)

        let question: String
        if UIDevice.current.userInterfaceIdiom == .pad {
            let keyboard = app.keyboards.firstMatch
            let key = keyboard.keys.matching(NSPredicate(format: "label ==[c] %@", "w")).firstMatch
            XCTAssertTrue(key.waitForExistence(timeout: 5), keyboard.debugDescription)
            for _ in 0..<48 { key.tap() }
            question = try XCTUnwrap(input.value as? String)
            XCTAssertEqual(question.lowercased(), String(repeating: "w", count: 48))
        } else {
            question = "Help me plan Friday. I need to finish the budget, find time for a walk, pick up groceries, and leave the evening free."
            input.typeText(question)
        }
        XCTAssertTrue(waitUntil(timeout: 10) { input.frame.height > oneLine.height && send.isEnabled }, app.debugDescription)
        XCTAssertTrue(TouchTarget.reaches(send.frame.width), "\(send.frame)")
        XCTAssertTrue(TouchTarget.reaches(send.frame.height), "\(send.frame)")
        XCTAssertTrue(send.isHittable)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(input.value as? String, question)
        let expanded = XCTAttachment(screenshot: app.screenshot())
        expanded.name = "Banana composer with a long draft"
        expanded.lifetime = .keepAlways
        add(expanded)

        send.tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label == %@", "Local reply: " + question)).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.staticTexts["You"].exists)
        XCTAssertFalse(app.staticTexts["Assistant"].exists)
        let reply = XCTAttachment(screenshot: app.screenshot())
        reply.name = "Banana conversation typography"
        reply.lifetime = .keepAlways
        add(reply)
    }

    func testCalendarSearchAskAddAndConversationHistory() {
        let app = launch()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        let field = app.textFields["shell.field"]
        let entry = app.buttons["shell.ai"]
        let close = app.buttons["sheet.close"].firstMatch

        XCTContext.runActivity(named: "Open Banana directly and send a question") { _ in
            entry.tap()
            XCTAssertTrue(input.waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["What do you need?"].exists)
            input.tap()
            input.typeText("What is on my calendar tomorrow?")
            let send = app.buttons["assistant.send"]
            XCTAssertTrue(waitUntil(timeout: 15) { send.isEnabled })
            send.tap()
            XCTAssertTrue(app.staticTexts["Tomorrow’s sample calendar has Design sync, Dentist, and Board prep."].waitForExistence(timeout: 15))
        }

        XCTContext.runActivity(named: "Start a new chat and reopen its predecessor") { _ in
            input.tap()
            input.typeText("Unfinished question")
            app.buttons["assistant.new"].tap()
            let reply = app.staticTexts["Tomorrow’s sample calendar has Design sync, Dentist, and Board prep."]
            XCTAssertTrue(waitUntil(timeout: 10) { !reply.exists })
            XCTAssertNotEqual(input.value as? String, "Unfinished question")
            app.buttons["assistant.conversations"].tap()
            let original = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "What is on my calendar")).firstMatch
            XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
            original.tap()
            XCTAssertTrue(reply.waitForExistence(timeout: 10))
            XCTAssertEqual(input.value as? String, "Unfinished question")
            close.tap()
        }

        XCTContext.runActivity(named: "Continue a successful search without selecting the event") { _ in
            field.tap()
            XCTAssertTrue(app.buttons["shell.add"].waitForExistence(timeout: 5))
            field.typeText("Dentist")
            let hit = app.buttons["shell.hit.plan"].firstMatch
            XCTAssertTrue(hit.waitForExistence(timeout: 10), app.debugDescription)
            let ask = app.buttons["shell.ask"]
            XCTAssertTrue(ask.exists)
            XCTAssertLessThan(hit.frame.minY, ask.frame.minY)
            if !ask.isHittable { app.swipeUp() }
            ask.tap()
            XCTAssertTrue(input.waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["assistant.results"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Local reply: Dentist"].firstMatch.waitForExistence(timeout: 15))
            XCTAssertEqual(input.value as? String, "Unfinished question")
            XCTAssertFalse(app.descendants(matching: .any)["assistant.eventContext"].exists)
            close.tap()
            XCTAssertTrue(entry.waitForExistence(timeout: 10))
        }

        XCTContext.runActivity(named: "Open the matching appointment and scope Banana to it") { _ in
            field.tap()
            field.typeText("Dentist")
            let match = app.buttons["shell.hit.plan"].firstMatch
            XCTAssertTrue(match.waitForExistence(timeout: 10))
            match.tap()
            let ask = app.buttons["eventDetail.ask"]
            XCTAssertTrue(ask.waitForExistence(timeout: 15), app.debugDescription)
            if !ask.isHittable { app.swipeUp() }
            ask.tap()
            let scope = app.descendants(matching: .any)["assistant.eventContext"].firstMatch
            XCTAssertTrue(scope.waitForExistence(timeout: 10))
            XCTAssertTrue(scope.label.contains("Dentist"))
            app.buttons.matching(identifier: "sheet.close").allElementsBoundByIndex.last?.tap()
            XCTAssertTrue(ask.waitForExistence(timeout: 5))
            close.tap()
        }

        XCTContext.runActivity(named: "Offer Banana after no matches") { _ in
            field.tap()
            field.typeText("Orthodontist")
            XCTAssertTrue(app.staticTexts["shell.results.none"].waitForExistence(timeout: 10))
            app.buttons["shell.ask"].tap()
            XCTAssertTrue(input.waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["assistant.results"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Local reply: Orthodontist"].firstMatch.waitForExistence(timeout: 15))
            close.tap()
        }

        XCTContext.runActivity(named: "Open a blank event form through Add") { _ in
            field.tap()
            app.buttons["shell.add"].tap()
            let event = app.buttons["mobile.week.add.event"].firstMatch
            XCTAssertTrue(event.waitForExistence(timeout: 8), app.debugDescription)
            event.tap()
            let title = app.textFields["event.title"]
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertNotEqual(title.value as? String, "Dentist")
            app.buttons["Cancel"].firstMatch.tap()
        }

        XCTContext.runActivity(named: "Draft an event from words in the same editor") { _ in
            field.tap()
            field.typeText("Add Dentist Friday at 4 pm")
            let draft = app.buttons["shell.draft.event"]
            XCTAssertTrue(draft.waitForExistence(timeout: 10), app.debugDescription)
            draft.tap()
            let title = app.textFields["event.title"]
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertEqual(title.value as? String, "Dentist")
            XCTAssertTrue(app.buttons["event.save"].exists)
            app.buttons["Cancel"].firstMatch.tap()
        }
    }

    func testResultCardPlacesSummaryBelowAWrappingTitle() {
        let app = XCUIApplication()
        app.launchArguments = ["--assistant-card-alignment", "--disable-icloud"]
        app.launch()
        let title = app.staticTexts["Tasks"]
        let summary = app.staticTexts["3 open"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(summary.exists)
        XCTAssertGreaterThan(summary.frame.midY, title.frame.midY)
        XCTAssertLessThan(summary.frame.midY, title.frame.maxY)

        let wrapped = app.staticTexts["Tasks to finish before the end of the week"]
        let wrappedSummary = app.staticTexts["6 · 2 overdue"]
        XCTAssertTrue(wrapped.exists && wrappedSummary.exists, app.debugDescription)
        XCTAssertGreaterThanOrEqual(wrappedSummary.frame.minY, wrapped.frame.maxY)
        XCTAssertEqual(wrappedSummary.frame.minX, wrapped.frame.minX, accuracy: 1)
        let actions = app.buttons.matching(NSPredicate(format: "label == %@", "Open Plan"))
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions.element(boundBy: 0).frame.midX, actions.element(boundBy: 1).frame.midX, accuracy: 1)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Assistant card heading alignment"
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testFreeTimeQuestionOpensAnEventDraft() {
        let app = launch()
        let field = app.textFields["shell.field"]
        field.tap()
        field.typeText("When am I free tomorrow?")
        app.buttons["shell.ask"].tap()
        let slot = app.buttons.matching(identifier: "assistant.card.free_slots")
            .matching(NSPredicate(format: "label CONTAINS %@", "10:30")).firstMatch
        XCTAssertTrue(slot.waitForExistence(timeout: 15), app.debugDescription)
        if !slot.isHittable { app.swipeUp() }
        XCTAssertNil(slot.label.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression), slot.label)
        let card = XCTAttachment(screenshot: app.screenshot())
        card.name = "Banana free-time card"
        card.lifetime = .keepAlways
        add(card)
        slot.tap()
        XCTAssertTrue(app.textFields["event.title"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["event.save"].exists)
    }

    func testSearchResultsStayStillWhileAConversationShows() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--assistant-reset", "--disable-icloud", "--store-capture",
                               "--tab", "plan", "--plan", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES",
                               "--search-text", "Dentist", "--assistant-canned", "--search-redraw-probe", "20"]
        app.withoutSpaceSync()
        app.launch()
        let redraws = app.descendants(matching: .any)["assistant.test.redraws"].firstMatch
        XCTAssertTrue(redraws.waitForExistence(timeout: 60), app.debugDescription)
        let summary = redraws.label
        print("SEARCH_REDRAW_PROBE \(summary)")
        XCTAssertTrue(summary.hasPrefix("searchMode=results updates=20 "), summary)
        XCTAssertTrue(summary.hasSuffix(" ShellSearchResults=0"), summary)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Conversation over search results"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["sheet.close"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["shell.results"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let back = XCTAttachment(screenshot: app.screenshot())
        back.name = "Search results after the conversation closes"; back.lifetime = .keepAlways; add(back)
    }
}

#if PI_DEVELOPMENT
final class AgentInputUITest: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--assistant-test-navigation", "--assistant-reset", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.launch()
        return app
    }
    private func type(_ text: String, in app: XCUIApplication) {
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15), app.debugDescription)
        input.tap(); input.typeText(text)
        let send = app.buttons["assistant.send"]
        XCTAssertTrue(waitUntil(timeout: 15) { send.isEnabled }, app.debugDescription)
        send.tap()
    }
    private func openAdd(in app: XCUIApplication) {
        let add = app.buttons["Ask Banana"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 25), app.debugDescription)
        add.tap()
    }

    func testWordsInTheAddSheetBecomeAMealOnItsPage() {
        let app = launch()
        openAdd(in: app)
        type("Make a meal with 2 eggs and 1 banana", in: app)
        let save = app.buttons["assistant.workspace.saveMeal"]
        XCTAssertTrue(save.waitForExistence(timeout: 20), app.debugDescription)
        if !save.isHittable { app.swipeUp() }
        save.tap()
        let show = app.buttons["assistant.workspace.showMeal"]
        XCTAssertTrue(show.waitForExistence(timeout: 15), app.debugDescription)
        show.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { !app.descendants(matching: .any)["assistant.input"].firstMatch.exists }, app.debugDescription)
        let meal = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                    "nutrition.meal", "Pi UI breakfast")).firstMatch
        XCTAssertTrue(meal.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testDiscardingAnAgentDraftKeepsTheAddSheet() {
        let app = launch()
        openAdd(in: app)
        type("Create Pi UI Lunch tomorrow at 13:00 for 30 minutes", in: app)
        let title = app.textFields["event.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Pi UI Lunch")
        app.buttons["assistant.workspace.dismiss"].tap()
        XCTAssertTrue(waitUntil(timeout: 10) { !title.exists }, app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.exists, app.debugDescription)
    }

    func testNutritionsLineHandsItsWordsToTheAddSheet() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .phone, "no Nutrition line on a phone")
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--assistant-test-navigation", "--assistant-reset", "--disable-icloud",
                               "-onboardingCompleted", "YES", "--tab", "nutrition"]
        app.launch()
        let line = app.textFields["nutrition.phrase"]
        XCTAssertTrue(line.waitForExistence(timeout: 25), app.debugDescription)
        line.tap(); line.typeText("Make a meal with 2 eggs and 1 banana\n")
        XCTAssertTrue(app.buttons["assistant.workspace.saveMeal"].waitForExistence(timeout: 20), app.debugDescription)
    }

    func testTypingAVideoLinkKeepsItsMeetingPathUntilSubmitted() {
        let app = launch()
        openAdd(in: app)
        type("Create Pi UI Lunch tomorrow at 13:00 for 30 minutes", in: app)
        let location = app.textFields["event.location"]
        XCTAssertTrue(location.waitForExistence(timeout: 20), app.debugDescription)
        location.tap()
        location.typeText("https://")
        XCTAssertEqual(location.value as? String, "https://")
        location.typeText("meet.google.com/abc-defg-hij")
        XCTAssertEqual(location.value as? String, "https://meet.google.com/abc-defg-hij")
        location.typeText("\n")
        XCTAssertTrue(app.descendants(matching: .any)["event.videoLink"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil(timeout: 5) { (location.value as? String) == "Location or room" || (location.value as? String) == "" })
    }

    func testAnEventDraftWithoutACalendarOffersToConnectOnItsCalendarRow() {
        let app = launch()
        openAdd(in: app)
        type("Create Pi UI Lunch tomorrow at 13:00 for 30 minutes", in: app)
        XCTAssertTrue(app.textFields["event.title"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["event.calendar.connect"].firstMatch.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["event.save"].isEnabled)
        XCTAssertFalse(app.buttons["plan.calendar.connect"].exists, "Plan doesn't lead with setup")
    }

    func testAQuestionInReviewOpensItsAnswer() {
        let app = launch()
        let review = app.buttons["page.review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 25), app.debugDescription)
        review.tap()
        type("Search Banana for yogurt", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["agent.answer"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.workspace.result.meal:")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), app.debugDescription)
    }
}
#endif

final class AssistantUITest: XCTestCase {
    private func launch(reset: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--assistant-test", "--ui-preview", "--disable-icloud", "-onboardingCompleted", "YES"] + extra
        if reset { app.launchArguments.append("--assistant-reset") }
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.waitForExistence(timeout: 25), app.debugDescription)
        return app
    }
    private func capture(_ name: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
    }
    private func send(_ text: String, in app: XCUIApplication) {
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        input.tap(); input.typeText(text)
        let button = app.buttons["assistant.send"]
        XCTAssertTrue(waitUntil(timeout: 15) { button.isEnabled }, app.debugDescription)
        button.tap()
    }
    private func openSampleData(in app: XCUIApplication) {
        app.buttons["assistant.options"].tap()
        let menu = app.buttons["Sample data"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
        menu.tap()
    }
    private func leads(_ first: XCUIElement, _ second: XCUIElement) -> Bool {
        first.frame.minY < second.frame.minY - 1 || (abs(first.frame.minY - second.frame.minY) <= 1 && first.frame.minX > second.frame.maxX)
    }
    func testAnAwayMacOffersBothWaysToSendAndRemembersTheChoice() {
        let away = ["--assistant-mac=unreachable"]
        let app = launch(extra: away)
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        let here = app.buttons["assistant.offline.answerHere"]
        let later = app.buttons["assistant.offline.sendLater"]
        let waiting = app.descendants(matching: .any)["assistant.offline.waiting"].firstMatch
        let answered = app.descendants(matching: .any)["assistant.offline.answered"].firstMatch
        let redo = app.buttons["assistant.offline.redo"]
        let unavailable = app.staticTexts["assistant.offline.unavailable"]
        XCTAssertFalse(here.exists || later.exists, "nothing is offered before there is something to send")

        input.tap(); input.typeText("Plan my week")
        XCTAssertTrue(here.waitForExistence(timeout: 10) && later.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["assistant.send"].exists, "the two ways replace the send control")
        XCTAssertFalse(app.alerts.firstMatch.exists || app.sheets.firstMatch.exists)
        XCTAssertTrue(here.isHittable && later.isHittable)
        XCTAssertTrue(TouchTarget.reaches(here.frame.height), "\(here.frame)")
        XCTAssertTrue(TouchTarget.reaches(later.frame.height), "\(later.frame)")
        XCTAssertTrue(leads(here, later), "an answer now leads until the person has chosen\n\(here.frame) \(later.frame)")
        XCTAssertEqual(here.frame.midY, later.frame.midY, accuracy: 1, "both ways share one row")
        XCTAssertGreaterThanOrEqual(later.frame.minX, input.frame.minX - 24, "neither label is cut off")
        capture("Away Mac offers two ways to send", in: app)

        later.tap()
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Waiting for Mac"].exists)
        XCTAssertTrue(waitUntil { (input.value as? String) != "Plan my week" }, "a queued request leaves the composer")
        XCTAssertFalse(app.staticTexts["Local reply: Plan my week"].exists, "a queued request is not answered on this device")
        capture("Request waiting for the Mac", in: app)

        input.tap(); input.typeText("Second question")
        XCTAssertTrue(here.waitForExistence(timeout: 10) && later.exists, app.debugDescription)
        XCTAssertTrue(leads(later, here), "the last choice leads next time\n\(here.frame) \(later.frame)")

        app.buttons["assistant.offline.waiting.cancel"].firstMatch.tap()
        XCTAssertTrue(waitUntil { !waiting.exists }, "Cancel removes the waiting request")

        here.tap()
        XCTAssertTrue(app.staticTexts["Local reply: Second question"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(answered.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(unavailable.exists, "an away Mac is named where the redo would be\n" + app.debugDescription)
        XCTAssertEqual(unavailable.label, "Mac unavailable")
        XCTAssertFalse(redo.exists, "a redo is not offered while the Mac is away")
        XCTAssertEqual(unavailable.frame.midY, answered.frame.midY, accuracy: 2, "the state shares the answered row")
        capture("Answered on this device while the Mac is away", in: app)

        input.tap(); input.typeText("Third question")
        XCTAssertTrue(later.waitForExistence(timeout: 10), app.debugDescription)
        later.tap()
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), app.debugDescription)

        app.terminate()
        _ = launch(reset: false, extra: away)
        XCTAssertTrue(waiting.waitForExistence(timeout: 15), "waiting requests survive a relaunch\n" + app.debugDescription)
        XCTAssertTrue(answered.exists && unavailable.exists)

        app.terminate()
        _ = launch(reset: false, extra: ["--assistant-mac=reachable"])
        XCTAssertTrue(waitUntil(timeout: 20) { !waiting.exists && app.staticTexts["Local reply: Third question"].exists },
                      "the waiting request runs by itself once a Mac answers\n" + app.debugDescription)
        XCTAssertFalse(here.exists || later.exists)
        XCTAssertTrue(redo.waitForExistence(timeout: 10), "a reachable Mac offers the redo\n" + app.debugDescription)
        XCTAssertFalse(unavailable.exists)
        capture("Answered on this device with the Mac back", in: app)
        let replies = app.staticTexts.matching(NSPredicate(format: "label == %@", "Local reply: Second question"))
        redo.tap()
        XCTAssertTrue(waitUntil(timeout: 20) { !redo.exists && replies.count == 2 }, "a redo runs on the Mac once\n" + app.debugDescription)
    }
    func testAWaitingRequestCanBeAnsweredOnThisDevice() {
        let app = launch(extra: ["--assistant-mac=unreachable"])
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        let later = app.buttons["assistant.offline.sendLater"]
        let waiting = app.descendants(matching: .any)["assistant.offline.waiting"].firstMatch
        input.tap(); input.typeText("Summarise my notes")
        XCTAssertTrue(later.waitForExistence(timeout: 10), app.debugDescription)
        later.tap()
        XCTAssertTrue(waiting.waitForExistence(timeout: 10), app.debugDescription)
        let answerHere = app.buttons["assistant.offline.waiting.answerHere"].firstMatch
        XCTAssertTrue(answerHere.isHittable)
        XCTAssertTrue(TouchTarget.reaches(answerHere.frame.height), "\(answerHere.frame)")
        answerHere.tap()
        XCTAssertTrue(app.staticTexts["Local reply: Summarise my notes"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(waitUntil { !waiting.exists }, "an answered request stops waiting")
        XCTAssertTrue(app.descendants(matching: .any)["assistant.offline.answered"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "Local reply: Summarise my notes")).count, 1)
    }
    func testAReachableMacKeepsThePlainSendControl() {
        let app = launch(extra: ["--assistant-mac=reachable"])
        send("Hello Mac", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: Hello Mac"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["assistant.offline.answerHere"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["assistant.offline.answered"].firstMatch.exists)
    }
    func testConversationSurvivesRelaunchAndSelection() {
        let app = launch()
        send("Hello Pi", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: Hello Pi"].waitForExistence(timeout: 15), app.debugDescription)
        app.terminate()
        _ = launch(reset: false)
        XCTAssertTrue(app.staticTexts["Local reply: Hello Pi"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts.matching(identifier: "Local reply: Hello Pi").count, 1)
        app.buttons["assistant.new"].tap()
        XCTAssertTrue(waitUntil { !app.staticTexts["Local reply: Hello Pi"].exists })
        send("Another conversation", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: Another conversation"].waitForExistence(timeout: 15))
        app.buttons["assistant.conversations"].tap()
        let original = app.buttons["assistant.conversation.1"]
        XCTAssertTrue(original.waitForExistence(timeout: 5)); original.tap()
        XCTAssertTrue(app.staticTexts["Local reply: Hello Pi"].waitForExistence(timeout: 10))
    }
    func testBranchFromAnEarlierReplyKeepsTheOriginalChat() {
        let app = launch()
        let first = app.staticTexts["Local reply: First question"]
        let later = app.staticTexts["Local reply: Later question"]
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        let new = app.buttons["assistant.new"]
        let history = app.buttons["assistant.conversations"]
        let branches = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.branch."))
        XCTAssertTrue(new.isHittable)
        XCTAssertTrue(history.isHittable)
        let newFrame = new.frame
        XCTAssertGreaterThan(newFrame.width, 54)
        XCTAssertGreaterThan(history.frame.width, 65)

        send("First question", in: app)
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        send("Later question", in: app)
        XCTAssertTrue(later.waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil { branches.count == 2 && branches.firstMatch.isEnabled })
        input.tap()
        input.typeText("Draft in original")
        branches.firstMatch.tap()
        XCTAssertTrue(waitUntil { first.exists && !later.exists && input.value as? String != "Draft in original" })
        XCTAssertEqual(new.frame, newFrame)
        capture("Chat controls after starting a branch", in: app)

        send("Branch follow-up", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: Branch follow-up"].waitForExistence(timeout: 15))
        history.tap()
        let original = app.buttons["assistant.conversation.1"]
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        original.tap()
        XCTAssertTrue(later.waitForExistence(timeout: 10))
        XCTAssertEqual(input.value as? String, "Draft in original")
        XCTAssertFalse(app.staticTexts["Local reply: Branch follow-up"].exists)
    }
    func testAssistantOpensThroughTheAppShell() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--assistant-test-navigation", "--assistant-reset", "--disable-icloud", "-onboardingCompleted", "YES", "-finishSetupDismissed", "YES"]
        app.launch()
        let entry = app.buttons["shell.ai"]
        XCTAssertTrue(entry.waitForExistence(timeout: 25), app.debugDescription)
        entry.tap()
        let input = app.descendants(matching: .any)["assistant.input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 25), app.debugDescription)
        send("Through the app shell", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: Through the app shell"].waitForExistence(timeout: 15), app.debugDescription)
    }
    func testAnswerRatingTargetsIncludeSpaceAroundTheIcons() {
        let app = launch()
        send("Check the answer controls", in: app)
        let up = app.buttons["Good answer"]
        let down = app.buttons["Bad answer"]
        guard waitUntil(timeout: 15, { up.exists && down.exists }) else {
            return XCTFail(app.debugDescription)
        }
        XCTAssertTrue(up.isHittable && down.isHittable)
        for button in [up, down] {
            XCTAssertTrue(TouchTarget.reaches(button.frame.width), "\(button.frame)")
            XCTAssertTrue(TouchTarget.reaches(button.frame.height), "\(button.frame)")
        }
        XCTAssertFalse(up.frame.intersects(down.frame))

        let edge = CGVector(dx: 0.85, dy: 0.85)
        up.coordinate(withNormalizedOffset: edge).tap()
        XCTAssertTrue(waitUntil { up.isSelected })
        down.coordinate(withNormalizedOffset: edge).tap()
        XCTAssertTrue(app.descendants(matching: .any)["report.note"].firstMatch.waitForExistence(timeout: 5))
    }

    func testNoteToolDoesNotRepeatAfterReopen() {
        let app = launch()
        send("Save note: Check Pi durability", in: app)
        XCTAssertTrue(app.staticTexts["Saved your note."].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(waitUntil { app.staticTexts["assistant.test.notes"].label == "1 saved note" })
        app.terminate()
        _ = launch(reset: false)
        XCTAssertTrue(app.staticTexts["Saved your note."].waitForExistence(timeout: 15))
        XCTAssertTrue(waitUntil { app.staticTexts["assistant.test.notes"].label == "1 saved note" })
    }
    func testStopAfterBackgroundAndForeground() {
        let app = launch()
        send("Wait", in: app)
        XCTAssertTrue(app.buttons["assistant.stop"].waitForExistence(timeout: 15))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(waitUntil(timeout: 8) { app.state != .runningForeground })
        app.activate()
        XCTAssertTrue(app.buttons["assistant.stop"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["assistant.stop"].tap()
        XCTAssertTrue(waitUntil(timeout: 15) { !app.buttons["assistant.stop"].exists }, app.debugDescription)
        send("Hello again", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: Hello again"].waitForExistence(timeout: 15), app.debugDescription)
    }
    func testClearingHistoryPreservesCreatedNotes() {
        let app = launch()
        send("Save note: Keep this note", in: app)
        XCTAssertTrue(app.staticTexts["Saved your note."].waitForExistence(timeout: 15))
        app.buttons["assistant.conversations"].tap()
        let deleteAll = app.buttons["Delete all conversations…"]
        XCTAssertTrue(deleteAll.waitForExistence(timeout: 5), app.debugDescription); deleteAll.tap()
        let confirmation = app.buttons["Delete conversations"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5)); confirmation.tap()
        let close = app.buttons["sheet.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5), app.debugDescription); close.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { !app.staticTexts["Saved your note."].exists })
        XCTAssertEqual(app.staticTexts["assistant.test.notes"].label, "1 saved note")
        send("A fresh start", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: A fresh start"].waitForExistence(timeout: 15))
    }
    func testInFlightConversationSurvivesProcessExit() {
        let app = launch()
        send("Wait", in: app)
        XCTAssertTrue(app.buttons["assistant.stop"].waitForExistence(timeout: 15))
        app.terminate()
        _ = launch(reset: false)
        XCTAssertTrue(app.buttons["assistant.stop"].waitForExistence(timeout: 15), app.debugDescription)
        app.buttons["assistant.stop"].tap()
        XCTAssertTrue(waitUntil(timeout: 15) { !app.buttons["assistant.stop"].exists })
        send("Recovered after relaunch", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: Recovered after relaunch"].waitForExistence(timeout: 15), app.debugDescription)
    }
    func testContextSummaryAllowsFurtherMessages() {
        let app = launch()
        for message in ["First message", "Second message", "Third message"] {
            send(message, in: app)
            XCTAssertTrue(app.staticTexts["Local reply: \(message)"].waitForExistence(timeout: 15), app.debugDescription)
        }
        app.buttons["assistant.options"].tap()
        app.buttons["Summarize context"].tap()
        let summaries = app.staticTexts["assistant.test.summaries"]
        XCTAssertTrue(waitUntil(timeout: 15) { summaries.label == "1 summarized" }, app.debugDescription)
        XCTAssertTrue(waitUntil(timeout: 15) { !app.buttons["assistant.stop"].exists })
        XCTAssertFalse(app.staticTexts["Summarized earlier context"].exists, "a summary leaves no row in the conversation")
        send("After summary", in: app)
        XCTAssertTrue(app.staticTexts["Local reply: After summary"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Local reply: First message"].exists, "the summarized messages stay on screen")
        capture("A long conversation after a summary", in: app)
    }

    func testNutritionWorkspaceUpdatesAndRestores() {
        let app = launch()
        send("Show my protein this month", in: app)
        let chart = app.descendants(matching: .any)["assistant.nutrition.chart"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(waitUntil { !app.buttons["assistant.stop"].exists })
        send("Only weekdays", in: app)
        XCTAssertTrue(waitUntil { !app.buttons["assistant.stop"].exists })
        let weekdays = app.switches["assistant.nutrition.weekdays"]
        XCTAssertTrue(weekdays.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(weekdays.value as? String, "1", app.debugDescription)
        app.switches["assistant.nutrition.compare"].tap()
        XCTAssertTrue(waitUntil { app.switches["assistant.nutrition.compare"].value as? String == "1" })
        app.terminate()
        _ = launch(reset: false)
        XCTAssertTrue(chart.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(app.switches["assistant.nutrition.weekdays"].value as? String, "1")
        XCTAssertEqual(app.switches["assistant.nutrition.compare"].value as? String, "1")
        app.buttons["assistant.new"].tap()
        XCTAssertTrue(waitUntil { !chart.exists })
    }

    #if PI_DEVELOPMENT
    func testSampleHistoryLoadsOnceAndCanBeRemoved() {
        let app = launch()
        send("Show my protein this month", in: app)
        let count = app.staticTexts["assistant.test.meals"]
        XCTAssertTrue(count.waitForExistence(timeout: 15), app.debugDescription)
        let before = count.label
        openSampleData(in: app)
        app.buttons["Load sample meal history"].tap()
        let badge = app.staticTexts["assistant.samples.badge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 10), app.debugDescription)
        let loaded = count.label
        XCTAssertNotEqual(loaded, before)
        openSampleData(in: app)
        app.buttons["Load sample meal history"].tap()
        XCTAssertEqual(count.label, loaded)
        app.buttons["assistant.new"].tap()
        let explore = app.buttons["assistant.samples.explore"]
        XCTAssertTrue(explore.waitForExistence(timeout: 10), app.debugDescription)
        explore.tap()
        XCTAssertTrue(badge.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(count.label, loaded)
        openSampleData(in: app)
        app.buttons["Remove sample meals…"].tap()
        app.buttons["Remove sample meals"].tap()
        XCTAssertTrue(waitUntil { !badge.exists && count.label == before }, app.debugDescription)
    }
    #endif

    func testNutritionMealCopyOpensExistingReviewEditor() {
        let app = launch()
        send("Show my protein this month", in: app)
        let copy = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.nutrition.copy.")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 20), app.debugDescription)
        let count = app.staticTexts["assistant.test.meals"]
        let initial = Int(count.label.split(separator: " ").first ?? "") ?? -1
        XCTAssertGreaterThan(initial, 0, app.debugDescription)
        copy.tap()
        let save = app.buttons["assistant.workspace.saveMeal"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["assistant.nutrition.review"].exists)
        XCTAssertFalse(app.buttons["Cancel"].exists)
        let dismiss = app.buttons["assistant.copy.dismiss"]
        if !dismiss.isHittable { app.swipeUp() }
        dismiss.tap()
        XCTAssertTrue(waitUntil { !save.exists })
        XCTAssertEqual(count.label, "\(initial) logged meals")
        if !copy.isHittable { app.swipeDown() }
        copy.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.switches["foodText.confirmed"].exists, app.debugDescription)
        XCTAssertTrue(waitUntil { save.isEnabled }, app.debugDescription)
        if !save.isHittable { app.swipeUp() }
        capture("Inline meal copy", in: app)
        save.tap()
        XCTAssertTrue(waitUntil { !save.exists }, app.debugDescription)
        XCTAssertTrue(waitUntil { count.label == "\(initial + 1) logged meals" }, app.debugDescription)
        app.terminate()
        _ = launch(reset: false)
        XCTAssertTrue(count.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(count.label, "\(initial + 1) logged meals")
    }
    func testNewMealDraftIsInlineAndRestores() {
        let app = launch()
        send("Make a meal with 2 eggs and 1 banana", in: app)
        let editor = app.textFields["foodText.mealName"]
        XCTAssertTrue(editor.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["foodText.total"].firstMatch.exists, app.debugDescription)
        XCTAssertEqual(app.buttons["assistant.workspace.saveMeal"].label, "Approve and save", app.debugDescription)
        XCTAssertFalse(app.switches["foodText.confirmed"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["assistant.workspace.reviewMeal"].exists)
        XCTAssertEqual(app.sheets.count, 0, app.debugDescription)
        app.terminate()
        _ = launch(reset: false)
        XCTAssertTrue(editor.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.textFields["foodText.mealName"].exists, app.debugDescription)
        app.buttons["assistant.workspace.dismiss"].tap()
        XCTAssertTrue(waitUntil { !editor.exists }, app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.exists)
    }

    func testNewMealDraftSaveAppearsInExistingNutritionStore() {
        let app = launch()
        send("Show my protein this month", in: app)
        let count = app.staticTexts["assistant.test.meals"]
        XCTAssertTrue(count.waitForExistence(timeout: 15), app.debugDescription)
        let initial = Int(count.label.split(separator: " ").first ?? "") ?? -1
        XCTAssertGreaterThanOrEqual(initial, 0)
        send("Make a meal with 2 eggs and 1 banana", in: app)
        let name = app.textFields["foodText.mealName"]
        XCTAssertTrue(name.waitForExistence(timeout: 15), app.debugDescription)
        name.tap()
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.995, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (name.value as? String ?? "").count))
        name.typeText("Inline breakfast")
        XCTAssertEqual(name.value as? String, "Inline breakfast")
        if app.buttons["Done"].firstMatch.exists { app.buttons["Done"].firstMatch.tap() }
        let save = app.buttons["assistant.workspace.saveMeal"]
        XCTAssertTrue(save.exists, app.debugDescription)
        XCTAssertEqual(save.label, "Approve and save", "The tap is the person's approval")
        XCTAssertTrue(waitUntil { save.isEnabled }, app.debugDescription)
        if !save.isHittable { app.swipeUp() }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Inline meal editor"; screenshot.lifetime = .keepAlways; add(screenshot)
        save.tap()
        XCTAssertTrue(app.descendants(matching: .any)["assistant.workspace.savedMeal"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(save.exists, app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.exists, "Saving must keep the assistant open")
        if !app.buttons["assistant.workspace.dismiss"].isHittable { app.swipeDown() }
        app.buttons["assistant.workspace.dismiss"].tap()
        send("Show my protein this month", in: app)
        XCTAssertTrue(count.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(count.label, "\(initial + 1) logged meals")
    }

    func testNewEventDraftIsInlineAndRestores() {
        let app = launch()
        send("Create Pi UI Lunch tomorrow at 13:00 for 30 minutes", in: app)
        let title = app.textFields["event.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Pi UI Lunch")
        XCTAssertFalse(app.buttons["assistant.workspace.reviewEvent"].exists)
        XCTAssertEqual(app.sheets.count, 0, app.debugDescription)
        app.terminate()
        _ = launch(reset: false)
        XCTAssertTrue(title.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Pi UI Lunch")
        title.tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Pi UI Lunch".count))
        title.typeText("Inline lunch")
        XCTAssertEqual(title.value as? String, "Inline lunch")
        title.typeText("\n")
        XCTAssertTrue(waitUntil { !app.keyboards.firstMatch.exists }, app.debugDescription)
        let save = app.buttons["event.save"]
        XCTAssertTrue(save.exists, app.debugDescription)
        XCTAssertFalse(save.isEnabled, "No writable calendar is connected in this isolated test")
        let details = app.staticTexts["assistant.workspace.eventDetails"]
        XCTAssertTrue(details.exists, app.debugDescription)
        if !details.isHittable { app.swipeUp() }
        details.tap()
        XCTAssertTrue(app.descendants(matching: .any)["event.notes"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        details.tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Inline event editor"; screenshot.lifetime = .keepAlways; add(screenshot)
        let dismiss = app.buttons["assistant.workspace.dismiss"]
        if !dismiss.isHittable { app.swipeDown() }
        dismiss.tap()
        XCTAssertTrue(waitUntil { !title.exists }, app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.exists)
    }

    #if !PI_DEVELOPMENT
    func testGlobalMealSearchLinksThroughNormalAppShell() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--assistant-test-navigation", "--assistant-reset", "--wellness", "--disable-icloud", "-onboardingCompleted", "YES"]
        app.launch()
        let assistant = app.buttons["shell.ai"].firstMatch
        XCTAssertTrue(assistant.waitForExistence(timeout: 25), app.debugDescription)
        assistant.tap()
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        send("Search Banana for yogurt", in: app)
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.workspace.result.meal:")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), app.debugDescription)
        result.tap()
        XCTAssertTrue(app.descendants(matching: .any)["assistant.workspace.searchDetail"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["assistant.input"].firstMatch.exists)
        capture("Inline search details", in: app)
        let open = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.workspace.openResult.meal:")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10), app.debugDescription)
        open.tap()
        XCTAssertTrue(waitUntil(timeout: 15) {
            app.descendants(matching: .any)["nutrition.phrase"].firstMatch.exists
                || app.buttons["wellness.textMeal"].exists
                || (app.descendants(matching: .any)["nutrition.dayTotal"].firstMatch.exists
                    && app.buttons["nutrition.meal"].firstMatch.exists)
        }, app.debugDescription)
    }
    #endif
}
