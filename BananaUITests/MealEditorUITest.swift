import XCTest

final class MealEditorUITest: XCTestCase {

    func testSavedMealTimeCanBeCorrectedAndSurvivesRelaunch() throws {
        let hour = Calendar.current.component(.hour, from: Date())
        let displayHour = hour % 12 == 0 ? 12 : hour % 12
        let expected = "\(displayHour):00"
        let app = launch(["--wellness", "--meal-editor-preview"])
        let picker = app.datePickers["foodText.eatenAt"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        let time = picker.buttons.allElementsBoundByIndex.last!
        time.tap()
        XCTAssertTrue(app.pickerWheels.firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        let wheels = app.pickerWheels
        if wheels.count > 2 { wheels.element(boundBy: 2).adjust(toPickerWheelValue: hour < 12 ? "AM" : "PM") }
        wheels.element(boundBy: 0).adjust(toPickerWheelValue: String(displayHour))
        wheels.element(boundBy: 1).adjust(toPickerWheelValue: "00")
        app.navigationBars["Edit meal"].tap()
        app.buttons["Save"].tap()
        let meal = app.buttons.matching(NSPredicate(format: "identifier == 'nutrition.meal' AND label CONTAINS %@", expected)).firstMatch
        XCTAssertTrue(scrolledTo(meal, in: app), app.debugDescription)
        app.terminate()
        let reopened = launch(["--ui-preview", "--tab", "nutrition", "--modules", "food"])
        let saved = reopened.buttons.matching(NSPredicate(format: "identifier == 'nutrition.meal' AND label CONTAINS %@", expected)).firstMatch
        XCTAssertTrue(scrolledTo(saved, in: reopened), reopened.debugDescription)
    }

    private func scrollToSupplement(_ app: XCUIApplication, dose: String, time: String) -> XCUIElement {
        let row = app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", dose, time)).firstMatch
        for _ in 0..<6 where !row.exists { app.swipeUp() }
        return row
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    private func openRowCount(_ app: XCUIApplication) -> Int {
        app.staticTexts.matching(NSPredicate(format: "label == %@", "Calories")).count
    }

    func testAMealRowOpensOnTapAndClosesAgain() {
        let app = launch(["--wellness", "--meal-editor-preview"])

        let yogurt = app.staticTexts["Greek yogurt"]
        XCTAssertTrue(scrolledTo(yogurt, in: app), app.debugDescription)
        XCTAssertEqual(openRowCount(app), 1, "only the estimated row starts open")

        yogurt.tap()
        XCTAssertTrue(app.buttons["foodText.itemMenu"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(openRowCount(app), 2, "tapping a row must open its editor")

        let editor = app.descendants(matching: .any).matching(identifier: "foodText.editor")
            .matching(NSPredicate(format: "label == %@", "Greek yogurt")).firstMatch
        XCTAssertEqual(editor.foodNameFields.count, 1)
        XCTAssertEqual(editor.foodNameFields.firstMatch.value as? String, "Greek yogurt")
        XCTAssertFalse(editor.staticTexts["Greek yogurt"].exists)
        let nutrients = editor.buttons["foodText.nutrients"]
        XCTAssertTrue(scrolledTo(nutrients, in: app))
        XCTAssertFalse(editor.textFields["Protein"].exists)
        nutrients.tap()
        XCTAssertTrue(editor.textFields["Protein"].waitForExistence(timeout: 3))
        XCTAssertTrue(editor.textFields["Carbs"].exists)
        XCTAssertTrue(editor.textFields["Fat"].exists)
        nutrients.tap()
        XCTAssertTrue(editor.textFields["Protein"].waitForNonExistence(timeout: 3))
        editor.buttons["foodText.collapse"].tap()
        let closed = NSPredicate(format: "count == 1")
        expectation(for: closed, evaluatedWith: app.staticTexts.matching(
            NSPredicate(format: "label == %@", "Calories")))
        waitForExpectations(timeout: 3, handler: nil)
    }

    func testTheUnconfirmedRowIsAlreadyOpen() {
        let app = launch(["--wellness", "--meal-editor-preview"])
        XCTAssertTrue(app.foodNameFields.matching(NSPredicate(format: "value == %@", "Chicken grain bowl")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Calories"].exists,
                      "the estimated row opens itself; the confident one does not")
    }

    func testAddingAnItemByHandOpensItAndFocusesItsName() {
        let app = launch(["--wellness", "--meal-editor-preview"])
        XCTAssertTrue(scrolledTo(app.staticTexts["Greek yogurt"], in: app), app.debugDescription)
        let add = app.buttons["foodText.addItem"]
        if !add.waitForExistence(timeout: 2) { app.swipeUp() }
        XCTAssertTrue(add.waitForExistence(timeout: 3))
        add.tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 3), "Add item opens the search")
        app.buttons["foodSearch.manual"].tap()
        XCTAssertTrue(app.foodNameFields.matching(NSPredicate(format: "placeholderValue == %@", "New item")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 3),
                      "a new row should be ready to type into")
    }

    func testTheKeyboardBarCanDismissADecimalPad() {
        let app = launch(["--wellness", "--meal-editor-preview"])
        XCTAssertTrue(app.staticTexts["Calories"].waitForExistence(timeout: 8))
        app.textFields["Calories"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.element.waitForExistence(timeout: 3))
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3), "a decimal pad needs a way out")
        done.tap()
        XCTAssertFalse(app.keyboards.element.waitForExistence(timeout: 2))
    }

    func testMedicationTimingIsInformationalAndDoesNotOfferAutomaticMoves() {
        let app = launch(["--wellness", "--wellness-taken"])
        XCTAssertTrue(app.staticTexts["Check timing with your doctor or pharmacist"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Move Calcium Citrate")).firstMatch.exists)
        XCTAssertTrue(scrollToSupplement(app, dose: "500 mg", time: "7:30").exists,
                      "the prescribed schedule must stay unchanged")
    }

    func testLastTakenRowCanScrollAboveTheBottomBar() throws {
        if UIDevice.current.userInterfaceIdiom == .pad { throw XCTSkip("Requires the compact iPhone shell") }
        let app = launch(["--ui-preview", "--tab", "nutrition", "--modules", "food", "--wellness", "--wellness-taken",
                          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let bar = app.otherElements["shell.bar"].firstMatch
        guard bar.waitForExistence(timeout: 8) else {
            XCTFail("Expected the real bottom bar on the compact iPhone shell")
            return
        }
        XCTAssertTrue(app.descendants(matching: .any)["taken.day"].firstMatch.waitForExistence(timeout: 8))
        let last = app.buttons.matching(identifier: "taken.edit")
            .matching(NSPredicate(format: "label CONTAINS %@", "Magnesium")).firstMatch
        for _ in 0..<6 {
            if last.exists, last.frame.maxY <= bar.frame.minY { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(last.exists && last.isHittable)
        XCTAssertLessThanOrEqual(last.frame.maxY, bar.frame.minY)
    }

    func testNoSuggestionEverProposesMovingThePrescription() {
        let app = launch(["--wellness", "--wellness-taken"])
        XCTAssertTrue(app.staticTexts["Levothyroxine"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Move Levothyroxine'"))
            .firstMatch.exists)
    }

    private func scrolledTo(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if element.waitForExistence(timeout: 8) { return true }
        app.swipeUp(velocity: .slow)
        return element.waitForExistence(timeout: 3)
    }
}
