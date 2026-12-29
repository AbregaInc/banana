import XCTest

final class EventRepeatUITest: XCTestCase {

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    private func keep(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        if identifier.contains(".repeatDay.") || identifier.hasSuffix(".recurrence") { return app.buttons.matching(identifier: identifier).firstMatch }
        return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    private func choose(_ wanted: Set<String>, prefix: String, in app: XCUIApplication) {
        let all = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]
        for code in all where wanted.contains(code) {
            let day = element(app, "\(prefix).repeatDay.\(code)")
            if !day.isSelected { day.tap() }
        }
        for code in all where !wanted.contains(code) {
            let day = element(app, "\(prefix).repeatDay.\(code)")
            if day.isSelected { day.tap() }
        }
    }

    private func waitForLabel(_ element: XCUIElement, containing parts: [String], excluding: [String] = []) {
        let predicate = NSPredicate { object, _ in
            guard let element = object as? XCUIElement else { return false }
            let label = element.label + " " + ((element.value as? String) ?? "")
            return parts.allSatisfy(label.contains) && !excluding.contains(where: label.contains)
        }
        expectation(for: predicate, evaluatedWith: element)
        waitForExpectations(timeout: 4)
    }

    func testDurationButtonsAtAccessibilitySize() {
        let app = launch(["--new-calendar-event", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 8))
        let buttons = [30, 45, 60, 120].map { app.buttons["event.duration.\($0)"].firstMatch }
        reveal(buttons[0], in: app)
        let heading = app.staticTexts["Quick duration"].firstMatch
        XCTAssertTrue(heading.exists)
        for button in buttons {
            XCTAssertTrue(button.exists)
            XCTAssertGreaterThanOrEqual(button.frame.minY, heading.frame.maxY)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.5)
        }
        for (first, second) in zip(buttons, buttons.dropFirst()) {
            XCTAssertFalse(first.frame.intersects(second.frame))
        }
        keep(app, "duration-accessibility")
    }

    func testANewEventCanRepeatOnMondayWednesdayAndFriday() {
        let app = launch(["--new-calendar-event"])
        XCTAssertTrue(app.navigationBars["New event"].waitForExistence(timeout: 8))

        let keyboardTutorial = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Speed up your typing")).firstMatch
        if keyboardTutorial.exists { app.buttons["Continue"].tap() }

        let repeatPicker = element(app, "event.recurrence")
        reveal(repeatPicker, in: app)
        repeatPicker.tap()
        let weekly = app.buttons.matching(NSPredicate(format: "label == %@", "Weekly")).firstMatch
        XCTAssertTrue(weekly.waitForExistence(timeout: 3), app.debugDescription)
        weekly.tap()

        let monday = element(app, "event.repeatDay.MO")
        reveal(monday, in: app)
        XCTAssertTrue(monday.waitForExistence(timeout: 3), "a weekly repeat shows a toggle per day")
        choose(["MO", "WE", "FR"], prefix: "event", in: app)

        reveal(repeatPicker, in: app)
        waitForLabel(repeatPicker, containing: ["Weekly"])
        XCTAssertFalse(element(app, "event.repeatSummary").exists)
        keep(app, "New event - weekly on Mon Wed Fri")
        XCTAssertTrue(element(app, "event.repeatDay.WE").isSelected)
        XCTAssertFalse(element(app, "event.repeatDay.TU").isSelected)
    }

    func testQuickTimeEditExpandsWithoutLosingTheDraftOrSaving() {
        let app = launch(["--event-editor", "--event-editor-single"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))
        let more = app.buttons["eventEditor.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "eventEditor.save").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "sheet.cancel").count, 1)
        XCTAssertFalse(element(app, "eventEditor.calendar").exists)
        keep(app, "Time adjustment")
        reveal(more, in: app)
        more.tap()
        XCTAssertTrue(element(app, "eventEditor.calendar").waitForExistence(timeout: 3))
        let title = app.textFields["eventEditor.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.tap()
        title.typeText(" local")
        XCTAssertTrue((title.value as? String)?.contains("local") == true)
        app.buttons["sheet.cancel"].firstMatch.tap()
        let discard = app.buttons["sheet.discardEdits"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 4))
        discard.tap()
        XCTAssertTrue(app.staticTexts["eventEditorPreview.behind"].waitForExistence(timeout: 4))
    }

    func testUnavailableCalendarKeepsOptionsOpenAndSaveDisabled() {
        let app = launch(["--event-editor", "--event-editor-single", "--event-editor-unavailable"])
        XCTAssertTrue(element(app, "eventEditor.unavailable").waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["eventEditor.more"].exists)
        XCTAssertFalse(app.buttons["eventEditor.save"].isEnabled)
        keep(app, "Calendar unavailable")
        app.buttons["sheet.cancel"].firstMatch.tap()
    }

    func testAccessibilityTextOpensTheEntireTimeEditor() {
        let app = launch(["--event-editor", "--event-editor-single",
                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(element(app, "eventEditor.title").waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["eventEditor.more"].exists)
        let repeatRow = element(app, "eventEditor.recurrence")
        reveal(repeatRow, in: app)
        XCTAssertTrue(repeatRow.exists)
        keep(app, "Expanded time edit at large text")
    }

    func testEditorSchedulingMenusExposeSelectionAndKeepBothAlerts() {
        let app = launch(["--event-editor"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))
        func select(_ value: String, in id: String, title: String) {
            let field = app.buttons["eventEditor." + id].firstMatch
            reveal(field, in: app)
            XCTAssertTrue(TouchTarget.reaches(field.frame.height), "\(field.frame)")
            field.tap()
            let choice = app.buttons[value].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 4))
            choice.tap()
            waitForLabel(field, containing: [title, value])
        }
        select("Free", in: "availability", title: "Show as")
        select("15 minutes before", in: "alert", title: "Alert")
        select("15 minutes before", in: "secondAlert", title: "Second alert")
        let warning = element(app, "eventEditor.matchingAlerts")
        reveal(warning, in: app)
        XCTAssertTrue(warning.exists)
        select("1 day before", in: "secondAlert", title: "Second alert")
        XCTAssertTrue(waitUntil { !warning.exists })
        waitForLabel(app.buttons["eventEditor.alert"].firstMatch, containing: ["Alert", "15 minutes before"])
        keep(app, "Editor - distinct alerts")
    }

    func testAnEventsRepeatShowsAndChangesInTheEditor() {
        let app = launch(["--event-editor"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))

        keep(app, "Editor - top")
        let summary = element(app, "eventEditor.recurrence")
        reveal(summary, in: app)
        waitForLabel(summary, containing: ["Weekly"])
        XCTAssertTrue(element(app, "eventEditor.repeatDay.FR").isSelected)
        keep(app, "Editor - repeat")

        choose(["MO", "WE"], prefix: "eventEditor", in: app)
        waitForLabel(summary, containing: ["Weekly"])
        XCTAssertFalse(element(app, "eventEditor.repeatDay.FR").isSelected)
        XCTAssertTrue(app.buttons["eventEditor.save"].isEnabled)

        choose(["MO", "TU", "WE", "TH", "FR"], prefix: "eventEditor", in: app)
        waitForLabel(summary, containing: ["Weekdays"])
    }

    func testSomeoneElsesInvitationOffersOnlyYourOwnSettings() {
        let app = launch(["--event-editor", "--event-editor-invite"])
        XCTAssertTrue(app.navigationBars["Edit event"].waitForExistence(timeout: 8))
        let note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Sam Rivera"))
            .firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 3), app.debugDescription)
        keep(app, "Editor - invitation")
        XCTAssertFalse(element(app, "eventEditor.recurrence").exists, "the repeat is the organizer's")
        XCTAssertFalse(app.buttons["Delete event"].exists)
    }
}
