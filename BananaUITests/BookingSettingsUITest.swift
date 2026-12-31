import XCTest

final class BookingSettingsUITest: XCTestCase {
    private let folder = ProcessInfo.processInfo.environment["BOOKING_SHOTS"].map { URL(filePath: $0) }
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "phone" }

    override func setUp() { continueAfterFailure = false }

    private func keep(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        guard let folder else {
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? shot.pngRepresentation.write(to: folder.appending(path: "\(device)-\(name).png"))
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--booking-preview", "--disable-icloud", "-onboardingCompleted", "YES"] + extra
        app.withoutSpaceSync()
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func toggleSwitch(_ control: XCUIElement) {
        let inner = control.switches.firstMatch
        if inner.exists, inner.frame.width < control.frame.width {
            inner.tap()
        } else {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        }
    }

    func testTheSuggestedLinkIsOneTap() throws {
        let app = launch()
        let field = app.textFields["booking.handle"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        XCTAssertEqual(field.value as? String, "noor", "the service's first suggestion")
        XCTAssertTrue(element(app, "booking.type.meeting").exists)
        XCTAssertTrue(element(app, "booking.type.intro-call").exists)
        keep("booking-suggested")
        let use = element(app, "booking.use")
        XCTAssertGreaterThan(use.frame.width, use.frame.height, "the button's word stays on one line")

        use.tap()
        XCTAssertTrue(element(app, "booking.copy").waitForExistence(timeout: 5), "taken at once, Copy and Share show")
        XCTAssertTrue(element(app, "booking.shareLink").exists)
        XCTAssertFalse(element(app, "booking.use").exists)
        keep("booking-linked")
    }

    func testATakenHandleIsSaidUnderTheField() throws {
        let app = launch()
        let field = app.textFields["booking.handle"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        let current = (field.value as? String) ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2) + "sam")
        element(app, "booking.use").tap()
        let problem = app.staticTexts["Taken"]
        let said = problem.waitForExistence(timeout: 5)
        keep("booking-taken")
        XCTAssertTrue(said)
    }

    func testATypeTurnsOffInItsRowAndOpensOnTap() throws {
        let app = launch(["--booking-linked"])
        let coffee = app.switches["booking.type.coffee.active"]
        XCTAssertTrue(coffee.waitForExistence(timeout: 20))
        XCTAssertEqual(coffee.value as? String, "0", "the sample's coffee is off")
        coffee.tap()
        XCTAssertTrue(waitUntil { coffee.value as? String == "1" })

        element(app, "booking.type.intro-call").tap()
        let title = app.textFields["booking.editor.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Intro call")
        keep("editor")

        app.staticTexts["Hours"].firstMatch.tap()
        let monday = app.switches[Calendar.current.weekdaySymbols[1]]
        let opened = monday.waitForExistence(timeout: 5)
        keep("editor-hours")
        XCTAssertTrue(opened, "Monday's hours")

        app.swipeUp()
        XCTAssertTrue(element(app, "booking.editor.place.zoom").waitForExistence(timeout: 5))
        keep("editor-places")
        let phone = element(app, "booking.editor.place.phone")
        let zoom = element(app, "booking.editor.place.zoom")
        for _ in 0..<2 where !phone.isHittable { app.swipeUp() }
        toggleSwitch(phone)
        XCTAssertTrue(waitUntil { !zoom.isEnabled })
        XCTAssertEqual(zoom.value as? String, "1")
        XCTAssertTrue(app.textFields["Zoom link"].exists)
        keep("editor-required-zoom")
        toggleSwitch(phone)
        XCTAssertTrue(waitUntil { zoom.isEnabled })

        let more = element(app, "booking.editor.more")
        for _ in 0..<3 where !more.isHittable { app.swipeUp() }
        XCTAssertTrue(more.label.contains("Booking limits & time zone"))
        more.tap()
        app.swipeUp()
        keep("editor-more")
        let zone = element(app, "booking.editor.zone")
        XCTAssertTrue(zone.waitForExistence(timeout: 5))
        zone.tap()
        let search = app.searchFields["Search by city or region"].firstMatch
        if !search.waitForExistence(timeout: 2) { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("zzznomatch")
        XCTAssertTrue(element(app, "booking.zone.noMatches").waitForExistence(timeout: 5))
        keep("zone-no-matches")
    }

    func testThePlansShareItemOpensTheShareSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--booking-preview", "--booking-linked", "--tab", "plan", "--disable-icloud",
                               "-onboardingCompleted", "YES", "-planMode", "day"]
        app.withoutSpaceSync()
        app.launch()
        let more = element(app, "mobile.week.more")
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        let share = element(app, "booking.share")
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        keep("plan-share-button")
        share.tap()
        let sheet = app.otherElements["ActivityListView"]
        let shown = waitUntil(timeout: 10) {
            sheet.exists || app.navigationBars["UIActivityContentView"].exists || app.buttons["Copy"].exists
                || app.cells["Copy"].exists || app.staticTexts["Book a time"].exists || app.popovers.firstMatch.exists
        }
        waitUntil(timeout: 5) { app.cells["Copy"].exists || app.buttons["Copy"].exists || app.staticTexts["Copy"].exists }
        keep("plan-share-sheet")
        XCTAssertTrue(shown, "the system's share sheet")
    }

    func testTheLargestTextSizesStillFit() throws {
        let app = launch(["--booking-linked", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        XCTAssertTrue(app.textFields["booking.handle"].waitForExistence(timeout: 20))
        XCTAssertTrue(element(app, "booking.copy").exists)
        keep("ax-booking")
        element(app, "booking.type.intro-call").tap()
        XCTAssertTrue(app.textFields["booking.editor.title"].waitForExistence(timeout: 5))
        keep("ax-editor")
        app.staticTexts["Hours"].firstMatch.tap()
        XCTAssertTrue(app.switches[Calendar.current.weekdaySymbols[1]].waitForExistence(timeout: 5))
        app.swipeUp()
        keep("ax-editor-hours")
    }

    func testWithoutAnAccountThePlanHasNoShareButton() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--tab", "plan", "--disable-icloud", "-onboardingCompleted", "YES", "-planMode", "day"]
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(element(app, "mobile.week.more").waitForExistence(timeout: 30))
        XCTAssertFalse(element(app, "booking.share").exists)
        keep("plan-no-account")
    }

    func testFailedHandleClaimShowsErrorAndRetries() throws {
        let app = launch(["--booking-claim-fail-once"])
        let use = element(app, "booking.use")
        XCTAssertTrue(use.waitForExistence(timeout: 20))
        use.tap()

        let error = element(app, "booking.claimError")
        let retry = element(app, "booking.claimRetry")
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        keep("booking-claim-failed")

        retry.tap()
        XCTAssertTrue(element(app, "booking.copy").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "booking.shareLink").exists)
        XCTAssertFalse(error.exists)
        keep("booking-claim-retried")
    }

    func testAddingANewTypeUsesASheetWithValidationAndDiscardProtection() throws {
        let app = launch(["--booking-linked"])
        let add = element(app, "booking.addType")
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()

        let title = app.textFields["booking.editor.title"]
        let save = element(app, "booking.editor.save")
        let cancel = element(app, "booking.editor.cancel")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(save.exists)
        XCTAssertTrue(cancel.exists)
        XCTAssertFalse(save.isEnabled)

        title.tap()
        title.typeText("Design review")
        XCTAssertTrue(waitUntil { save.isEnabled })

        cancel.tap()
        let discard = app.buttons["Discard"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        keep("new-type-discard-dialog")
        let keepEditing = app.buttons["Keep Editing"]
        let dismissPopover = app.otherElements.matching(identifier: "PopoverDismissRegion").allElementsBoundByIndex.last
        if keepEditing.exists {
            keepEditing.tap()
        } else if let dismissPopover, dismissPopover.exists {
            dismissPopover.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).tap()
        } else {
            XCTFail("no way to keep editing from discard dialog")
        }
        XCTAssertTrue(title.exists)

        let zoom = element(app, "booking.editor.place.zoom")
        for _ in 0..<3 where !zoom.isHittable { app.swipeUp() }
        XCTAssertTrue(zoom.waitForExistence(timeout: 5))
        toggleSwitch(zoom)

        let zoomField = app.textFields["Zoom link"]
        XCTAssertTrue(zoomField.waitForExistence(timeout: 5))
        zoomField.tap()
        zoomField.typeText("http://zoom.us/j/123")

        let notice = element(app, "booking.editor.place.zoom.notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        keep("new-type-invalid-url")

        let typed = (zoomField.value as? String) ?? ""
        zoomField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count + 2) + "https://us02web.zoom.us/j/123")
        XCTAssertTrue(waitUntil { !notice.exists && save.isEnabled })

        save.tap()
        XCTAssertTrue(element(app, "booking.type.design-review").waitForExistence(timeout: 5))
        keep("new-type-saved")
    }
}
