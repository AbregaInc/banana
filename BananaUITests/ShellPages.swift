import XCTest

extension XCUIApplication {
    func openPage(_ page: String, file: StaticString = #filePath, line: UInt = #line) {
        let button = buttons["shell.page.\(page)"]
        if !(button.exists && button.isHittable) {
            let switcher = buttons["shell.switcher"]
            if !switcher.waitForExistence(timeout: 15) {
                let title = ["plan": "Plan", "mail": "Email", "body": "Body", "notes": "Notes", "library": "Library",
                             "review": "Review", "settings": "Settings"][page] ?? page
                let tab = tabBars.buttons[title].exists ? tabBars.buttons[title] : buttons[title].firstMatch
                XCTAssertTrue(tab.waitForExistence(timeout: 5), "no \(page) page", file: file, line: line)
                tab.tap()
                return
            }
            switcher.tap()
        }
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no \(page) page", file: file, line: line)
        button.tap()
    }

    func openMessageDetails(from sender: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(sender.wait(for: \.isHittable, toEqual: true, timeout: 3), "Sender is covered", file: file, line: line)
        XCTAssertTrue(sender.isEnabled, "Sender is disabled", file: file, line: line)
        sender.tap()
        let details = buttons["contact.card.messageDetails"].firstMatch
        if navigationBars["Contact"].waitForExistence(timeout: 2) {
            XCTAssertTrue(details.waitForExistence(timeout: 5), "Contact has no message details action", file: file, line: line)
            details.tap()
        }
    }

    func waitForShell(timeout: TimeInterval = 20) -> Bool {
        let switcher = buttons["shell.switcher"], rail = descendants(matching: .any)["shell.rail"]
        let tabs = tabBars.firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in switcher.exists || rail.exists || tabs.exists }, object: nil)
        return XCTWaiter().wait(for: [ready], timeout: timeout) == .completed
    }
}
