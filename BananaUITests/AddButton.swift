import XCTest

extension XCUIApplication {
    func plus(_ page: String) -> XCUIElement {
        let own = buttons[page].firstMatch
        let field = textFields["shell.field"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in own.exists || field.exists }, object: nil)
        _ = XCTWaiter().wait(for: [ready], timeout: 20)
        return own.exists || !field.exists ? own : field
    }
    func tapAddChoices(_ page: String) {
        plus(page).tap()
        tapShellAddIfShown()
    }

    func tapShellAddIfShown() {
        let add = buttons["shell.add"].firstMatch
        if add.exists { add.tap() }
    }

}
