import XCTest

/// Notes, Library, Routines and Settings on a screen with room: the list beside what it opens,
/// a grid, a readable column. (Each was the phone's list stretched across an iPad.) iPad only.
final class WideLayoutsUITest: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "the wide arrangements need an iPad's width")
        continueAfterFailure = false
    }

    private func launch(tab: String, _ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--dummy-health", "--disable-icloud", "--no-space-sync", "--tab", tab,
                               "-onboardingCompleted", "YES"] + extra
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

    func testSettingsShowsItsPagesBesideItsList() {
        let app = launch(tab: "settings")
        // The list and a page at once: on the phone a page is pushed over the list.
        XCTAssertTrue(app.staticTexts["Wake & bedtime"].waitForExistence(timeout: 10))
        // The accounts page, open beside the list (its Connect button; the list's first row is
        // now named after the page, "Accounts & calendars").
        let connect = NSPredicate(format: "label BEGINSWITH 'Connect Google'")
        XCTAssertTrue(app.buttons.matching(connect).firstMatch.exists
                      || app.staticTexts.matching(connect).firstMatch.exists)
        app.staticTexts["Podcasts"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Podcast transcripts"].waitForExistence(timeout: 5)
                      || app.staticTexts["PODCAST TRANSCRIPTS"].exists, "the page opens on the right")
        XCTAssertTrue(app.staticTexts["Wake & bedtime"].exists, "and the list is still there")
        keep(app, "settings two panes")
    }

    func testNotesShowsTheListBesideTheNote() {
        let app = launch(tab: "notes")
        // Adding is the toolbar's field (BOTTOM-BAR-SHELL.md); the list sits in its own column,
        // beside the note and not over it. (A capture card and a "write instead" row were here:
        // four ways in to two things.)
        XCTAssertTrue(app.plus("notes.add").waitForExistence(timeout: 10), "Notes has no way to add")
        XCTAssertFalse(app.staticTexts["Capture a thought"].exists)
        // No empty pane with a second "New note" button: the newest note is open beside the list.
        XCTAssertFalse(app.staticTexts["No note open"].exists)
        XCTAssertFalse(app.buttons["New note"].exists)
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'notes.row.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let screen = app.windows.firstMatch.frame.width
        XCTAssertLessThan(row.frame.maxX, screen * 0.5, "the list is beside the note, not over it")
    }

    func testTheLibraryIsAGridOfShows() {
        let app = launch(tab: "library", ["--routine-start-sample"])   // brings the sample shows in
        let card = app.descendants(matching: .any).matching(identifier: "library.card").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        let cards = app.descendants(matching: .any).matching(identifier: "library.card")
        XCTAssertGreaterThan(cards.count, 2)
        // Side by side, not one under the other.
        XCTAssertEqual(cards.element(boundBy: 0).frame.minY, cards.element(boundBy: 1).frame.minY, accuracy: 2)
        XCTAssertLessThan(cards.element(boundBy: 0).frame.maxX, cards.element(boundBy: 1).frame.minX)
    }

    func testRoutinesIsAColumnInTheMiddle() {
        let app = launch(tab: "routines")
        let row = app.staticTexts["Wake & bedtime"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let screen = app.windows.firstMatch.frame.width
        XCTAssertGreaterThan(row.frame.minX, screen * 0.1, "not hard against the left edge of an iPad")
    }
}
