import XCTest

final class DraftGuardAndCuratedRowsUITest: XCTestCase {
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    private func phraseField(in app: XCUIApplication) -> XCUIElement {
        let textView = app.textViews["foodText.phrase"].firstMatch
        if textView.exists { return textView }
        return app.textFields["foodText.phrase"].firstMatch
    }

    func testReestimatingPreservesCuratedRowsKeepsSaveVisibleAndOffersUndo() {
        let app = launch(["--wellness", "--describe-preview"])
        let usual = app.buttons["foodText.usual"].firstMatch
        XCTAssertTrue(usual.waitForExistence(timeout: 10), app.debugDescription)
        let usualName = usual.label.replacingOccurrences(of: "+ ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        usual.tap()

        let save = app.buttons["Save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)

        let field = phraseField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
        field.tap()
        field.typeText("2 eggs")

        XCTAssertTrue(save.exists, "Save must stay visible after editing the phrase")
        let estimateAgain = app.buttons["foodText.parse"].firstMatch
        XCTAssertTrue(estimateAgain.waitForExistence(timeout: 5), app.debugDescription)
        estimateAgain.tap()

        let undo = app.buttons["toast.undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 8), app.debugDescription)
        if !usualName.isEmpty {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", usualName)).firstMatch.exists,
                          app.debugDescription)
        }

        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(save.exists, app.debugDescription)
    }

    func testFoodTextCaptureCancelGuardsDirtySheetAndDismissesCleanSheet() {
        let cleanApp = launch(["--wellness", "--describe-preview"])
        let cleanCancel = cleanApp.buttons["sheet.cancel"].firstMatch
        XCTAssertTrue(cleanCancel.waitForExistence(timeout: 10), cleanApp.debugDescription)
        cleanCancel.tap()
        XCTAssertTrue(cleanCancel.waitForNonExistence(timeout: 5), "Clean sheet dismisses immediately")
        cleanApp.terminate()

        let dirtyApp = launch(["--wellness", "--describe-preview"])
        let field = phraseField(in: dirtyApp)
        XCTAssertTrue(field.waitForExistence(timeout: 10), dirtyApp.debugDescription)
        field.tap()
        field.typeText("oatmeal")

        let cancel = dirtyApp.buttons["sheet.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), dirtyApp.debugDescription)
        cancel.tap()

        let discard = dirtyApp.buttons["Discard edits"].firstMatch
        let keep = dirtyApp.buttons["Keep editing"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), dirtyApp.debugDescription)
        XCTAssertTrue(keep.exists, dirtyApp.debugDescription)
        keep.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 3), "Keep editing keeps sheet open")

        cancel.tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 5), dirtyApp.debugDescription)
        discard.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "Discard edits dismisses sheet")
    }

    func testMealDumpCancelPromptsWhenDirtyAndDismissesAfterDiscard() {
        let app = launch(["--wellness", "--meal-dump"])
        let cancel = app.buttons["sheet.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), app.debugDescription)
        let words = app.textViews["mealDump.words"].exists ? app.textViews["mealDump.words"] : app.textFields["mealDump.words"]
        XCTAssertTrue(words.waitForExistence(timeout: 5), app.debugDescription)
        words.tap()
        words.typeText("espresso")

        cancel.tap()
        let discard = app.buttons["Discard edits"].firstMatch
        let keep = app.buttons["Keep editing"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(keep.exists, app.debugDescription)
        keep.tap()
        XCTAssertTrue(words.waitForExistence(timeout: 3), app.debugDescription)

        cancel.tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 5), app.debugDescription)
        discard.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), app.debugDescription)
    }

    func testRoutineEditorCancelGuardsDirtyEditsAndDismissesUnmodified() {
        let app = launch(["--routines"])
        let wake = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Wake,")).firstMatch
        XCTAssertTrue(wake.waitForExistence(timeout: 10), app.debugDescription)
        wake.tap()

        let cancel = app.buttons["sheet.cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "Unmodified routine dismisses immediately")

        wake.tap()
        let nameField = app.textFields["Name"].firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), app.debugDescription)
        nameField.tap()
        nameField.typeText(" 2")

        cancel.tap()
        let discard = app.buttons["Discard edits"].firstMatch
        let keep = app.buttons["Keep editing"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(keep.exists, app.debugDescription)
        keep.tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 3), app.debugDescription)

        cancel.tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 5), app.debugDescription)
        discard.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), app.debugDescription)
    }
}
