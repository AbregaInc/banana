import XCTest

final class LibraryListeningUITest: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--tab", "library", "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES"]
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    func testListeningOpensFromTheLibrarysReview() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("the rail lists Review itself") }
        let app = launch()
        XCTAssertTrue(app.waitForShell(), app.debugDescription)
        XCTAssertFalse(app.buttons["library.listening"].exists, "the Library still has its own listening menu")
        app.openPage("review")
        let listening = app.descendants(matching: .any)["review.listening"].firstMatch
        let fitness = app.descendants(matching: .any)["review.fitness"].firstMatch
        XCTAssertTrue(listening.waitForExistence(timeout: 6), "Review didn't open")
        XCTAssertLessThan(listening.frame.minY, fitness.frame.minY, "Listening isn't first when opened from the Library")
        listening.tap()
        XCTAssertTrue(app.navigationBars["Listening"].waitForExistence(timeout: 5))
    }
}
