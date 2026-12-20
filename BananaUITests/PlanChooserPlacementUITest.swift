import XCTest

final class PlanChooserPlacementUITest: XCTestCase {
    override func setUp() { continueAfterFailure = true }
    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func launch(_ orientation: UIDeviceOrientation) -> XCUIApplication {
        XCUIDevice.shared.orientation = orientation
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "plan", "--modules", "everything", "--plan",
                               "--disable-icloud", "--no-space-sync", "--ui-audit", "-onboardingCompleted", "YES",
                               "-finishSetupDismissed", "YES"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(chooser(app).waitForExistence(timeout: 20), app.debugDescription)
        return app
    }

    private func keep(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func chooser(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["plan.mode"].firstMatch }
    private func surface(_ app: XCUIApplication, _ mode: String) -> XCUIElement {
        app.descendants(matching: .any)["plan.surface.\(mode.lowercased())"].firstMatch
    }
    private func other(_ mode: String) -> String { mode == "Day" ? "Week" : "Day" }

    private func rotate(_ app: XCUIApplication, to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        XCTAssertTrue(waitUntil(timeout: 5) {
            let frame = app.windows.firstMatch.frame
            return orientation.isLandscape ? frame.width > frame.height : frame.width < frame.height
        })
        XCTAssertTrue(chooser(app).waitForExistence(timeout: 5))
    }

    private func choose(_ app: XCUIApplication, _ mode: String, _ label: String) {
        let picker = chooser(app)
        XCTAssertTrue(waitUntil(timeout: 5) { picker.isHittable }, "\(label): the chooser can be tapped\n" + app.debugDescription)
        let trigger = picker.frame
        picker.tap()
        let row = app.buttons[mode].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\(label): the menu lists \(mode)\n" + app.debugDescription)
        print("CHOOSER \(label) trigger=\(trigger) row=\(row.frame) window=\(app.windows.firstMatch.frame)")
        keep("menu-\(label)")
        XCTAssertTrue(row.isHittable, "\(label): the \(mode) row can be tapped")
        XCTAssertLessThan(abs(row.frame.midX - trigger.midX), max(trigger.width, 240),
                          "\(label): the menu opens beside its chooser, not at the screen's edge")
        XCTAssertLessThan(row.frame.minY - trigger.maxY, 160, "\(label): the menu opens just below its chooser")
        row.tap()
        XCTAssertTrue(waitUntil(timeout: 8) { self.surface(app, mode).exists }, "\(label): choosing \(mode) shows it\n" + app.debugDescription)
        XCTAssertTrue(waitUntil(timeout: 5) { !self.surface(app, self.other(mode)).exists }, "\(label): \(other(mode)) is gone")
        XCTAssertTrue(waitUntil(timeout: 5) { !app.buttons[self.other(mode)].firstMatch.exists }, "\(label): the menu closes")
        XCTAssertEqual(chooser(app).label, mode, "\(label): the chooser names \(mode)")
    }

    func testTheChooserSharesItsStepsCentreLineThroughRotation() {
        let app = launch(.landscapeLeft)
        for (orientation, label) in [(UIDeviceOrientation.landscapeLeft, "landscape"), (.portrait, "portrait"), (.landscapeRight, "landscape-again")] {
            rotate(app, to: orientation)
            let picker = chooser(app), previous = app.buttons["plan.previous"].firstMatch, next = app.buttons["plan.next"].firstMatch
            XCTAssertTrue(previous.exists && next.exists, "\(label): the paging steps exist")
            print("CHOOSER \(label) previous=\(previous.frame) chooser=\(picker.frame) next=\(next.frame)")
            keep("chooser-\(label)")
            XCTAssertEqual(picker.frame.midY, previous.frame.midY, accuracy: 2, "\(label): the chooser shares the steps' centre line")
            XCTAssertFalse(picker.frame.intersects(previous.frame) || picker.frame.intersects(next.frame), "\(label): nothing overlaps")
            if picker.frame.minX < next.frame.minX {
                XCTAssertEqual(picker.frame.midX, (previous.frame.maxX + next.frame.minX) / 2, accuracy: 2,
                               "\(label): between the steps, the chooser is centred")
            }
        }
    }

    func testChoosingDayOrWeekAppliesInPortraitAndLandscape() {
        let app = launch(.portrait)
        let start = chooser(app).label
        choose(app, other(start), "portrait")
        choose(app, start, "portrait-back")
        rotate(app, to: .landscapeLeft)
        choose(app, other(start), "landscape")
        choose(app, start, "landscape-back")
        rotate(app, to: .portrait)
        choose(app, other(start), "portrait-after-rotation")
        choose(app, start, "portrait-after-rotation-back")
    }

    func testChoosingTheCurrentChoiceAgainKeepsIt() {
        let app = launch(.portrait)
        let current = chooser(app).label
        chooser(app).tap()
        let row = app.buttons[current].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !app.buttons[self.other(current)].firstMatch.exists }, "the menu closes")
        XCTAssertEqual(chooser(app).label, current)
        XCTAssertTrue(surface(app, current).exists)
        XCTAssertFalse(surface(app, other(current)).exists)
    }

    func testTheChoiceSurvivesRotation() {
        let app = launch(.portrait)
        let start = chooser(app).label
        choose(app, other(start), "before-rotation")
        rotate(app, to: .landscapeLeft)
        XCTAssertEqual(chooser(app).label, other(start), "rotation keeps the choice")
        XCTAssertTrue(surface(app, other(start)).exists)
        rotate(app, to: .portrait)
        XCTAssertEqual(chooser(app).label, other(start))
        choose(app, start, "after-rotation")
    }
}
