import XCTest

final class MailSyncProgressUITest: MailUITestCase {
    private func launchProgress(_ mode: String, largeText: Bool = false, paging: String? = nil, landscape: Bool = false) {
        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health",
            "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
            "--mail-fixtures", "--mail-fresh", "--tab", "mail", "--mail-sync-progress-fixture", mode]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        if let paging { app.launchArguments += ["--mail-paging-fixture", paging] }
        app.withoutSpaceSync()
        app.launch()
        XCTAssertTrue(app.waitForShell(timeout: 30), app.debugDescription)
        if !app.collectionViews[MailID.list].firstMatch.waitForExistence(timeout: 3) {
            app.openPage("mail")
        }
    }

    private var status: XCUIElement {
        app.descendants(matching: .any)[MailID.syncProgress].firstMatch
    }

    func testCheckingAndOfflineShareOneHeaderWithoutMovingMail() {
        launchProgress("checking")
        assertStatus("Checking for new mail…")
        let action = app.buttons[isPad ? "mail.more" : MailID.compose].firstMatch
        let list = app.collectionViews[MailID.list].firstMatch
        XCTAssertTrue(action.exists && list.exists)
        let actionFrame = action.frame
        let listFrame = list.frame
        assertStatusSharesTitleBaseline()
        snap("mail-header-checking")

        app.terminate()
        launchProgress("offline")
        assertStatus("Offline")
        assertStatusSharesTitleBaseline()
        XCTAssertEqual(app.buttons[isPad ? "mail.more" : MailID.compose].firstMatch.frame, actionFrame)
        XCTAssertEqual(app.collectionViews[MailID.list].firstMatch.frame, listFrame)
        snap("mail-header-offline")

        app.terminate()
        launchProgress("done")
        XCTAssertFalse(status.exists)
        XCTAssertEqual(app.buttons[isPad ? "mail.more" : MailID.compose].firstMatch.frame, actionFrame)
        XCTAssertEqual(app.collectionViews[MailID.list].firstMatch.frame, listFrame)
    }

    func testWidePadShowsStatusBesideTheMailboxTitle() throws {
        try XCTSkipUnless(isPad)
        launchProgress("checking", landscape: true)
        assertStatus("Checking for new mail…")
        let title = app.buttons[MailID.placeMenu].firstMatch
        let search = app.textFields["shell.field"].firstMatch
        XCTAssertTrue(title.exists && search.exists)
        XCTAssertGreaterThanOrEqual(status.frame.minX, title.frame.maxX)
        XCTAssertLessThanOrEqual(status.frame.maxX, search.frame.minX)
        assertStatusSharesTitleBaseline()
        XCTAssertTrue(app.buttons[MailID.compose].firstMatch.isHittable)
        snap("mail-header-wide")
    }

    func testTheMailboxMenuLeavesAccountsToSettings() {
        launchProgress("older")
        XCTAssertFalse(status.exists)
        app.buttons[MailID.placeMenu].firstMatch.tap()
        XCTAssertTrue(app.buttons["Sent"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["mail.accounts"].exists, "Mail accounts live in Settings, not in the mailbox menu")
        snap("mail-menu-without-accounts")
    }

    func testOlderMailLastCheckAndHistoryAreInMailSettings() {
        app = XCUIApplication()
        app.launchArguments = ["--settings", "--settings-page", "mail", "--disable-icloud", "--no-space-sync",
            "-onboardingCompleted", "YES", "--modules", "everything",
            "--mail-fixtures", "--mail-fresh", "--mail-sync-progress-fixture", "older", "--messages-backfilling"]
        app.withoutSpaceSync()
        app.launch()
        let page = app.descendants(matching: .any)
        let account = page.matching(identifier: "settings.mail.account").firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(page.matching(NSPredicate(format: "label == %@", "Downloading older mail…")).firstMatch.exists, app.debugDescription)
        XCTAssertTrue(page.matching(NSPredicate(format: "label BEGINSWITH %@", "Last checked")).firstMatch.exists)
        let history = "Backfilling, about 4 min left"
        XCTAssertTrue(page.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", history, history)).firstMatch.exists, app.debugDescription)
        snap("settings-mail-accounts")
    }

    private func assertStatusSharesTitleBaseline(file: StaticString = #filePath, line: UInt = #line) {
        let title = app.buttons[MailID.placeMenu].firstMatch
        XCTAssertTrue(title.exists, file: file, line: line)
        let difference = status.frame.midY - title.frame.midY
        XCTAssertGreaterThan(difference, 1, "Caption sits below the larger title’s center", file: file, line: line)
        XCTAssertLessThanOrEqual(difference, 9, "Caption stays in the title’s line", file: file, line: line)
    }

    private func assertStatus(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription, file: file, line: line)
        XCTAssertEqual(status.label, label, file: file, line: line)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: MailID.syncProgress).count, 1, file: file, line: line)
        XCTAssertFalse(app.staticTexts[MailID.listCount].exists, file: file, line: line)
    }

    private func reachFooter() {
        let list = app.collectionViews[MailID.list].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        for _ in 0..<12 { list.swipeUp() }
    }

    func testIdleFooterDoesNotSpinWhileTheHeaderShowsSyncProgress() {
        launchProgress("checking", paging: "idle")
        reachFooter()
        assertStatus("Checking for new mail…")
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Loading more mail")).firstMatch.exists,
                       "More mail being available must not leave a permanent footer spinner")
        snap("mail-footer-idle-header-working")
    }

    func testFooterStillShowsAnActualPendingPageRequest() {
        launchProgress("checking", paging: "pending")
        reachFooter()
        let spinner = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Loading more mail")).firstMatch
        XCTAssertTrue(spinner.waitForExistence(timeout: 10), app.debugDescription)
        let bar = app.otherElements["shell.bar"].firstMatch
        XCTAssertLessThanOrEqual(spinner.frame.maxY, bar.frame.minY, "Loading feedback must be above the bar")
        snap("mail-footer-page-request-pending")
    }

    func testFailedFooterKeepsRetryAboveTheBottomBar() {
        launchProgress("checking", paging: "failed")
        reachFooter()
        let retry = app.buttons[MailID.listRetry].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(retry.isHittable, app.debugDescription)
        XCTAssertGreaterThanOrEqual(retry.frame.height + 0.001, 44)
        XCTAssertGreaterThanOrEqual(retry.frame.width + 0.001, 44)
        XCTAssertLessThanOrEqual(retry.frame.maxY, app.otherElements["shell.bar"].firstMatch.frame.minY)
        snap("mail-footer-retry-above-bar")
    }
    func testLargeTextKeepsProgressAndComposeReachable() {
        launchProgress("checking", largeText: true)
        assertStatus("Checking for new mail…")
        let action = app.buttons[isPad ? "mail.more" : MailID.compose].firstMatch
        XCTAssertTrue(action.exists, app.debugDescription)
        XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(action.frame.width + 0.001, 44)
        XCTAssertGreaterThanOrEqual(action.frame.height + 0.001, 44)
        XCTAssertGreaterThan(status.frame.width, 0)
        XCTAssertGreaterThanOrEqual(status.frame.minX, 0)
        XCTAssertLessThanOrEqual(status.frame.maxX, action.frame.minX)
        snap("mail-header-large-text-progress")
        if isPad {
            action.tap()
            let newMessage = app.buttons["New message"].firstMatch
            let menu = app.collectionViews.containing(.button, identifier: "Reply").firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
            let menuFrame = menu.frame
            let top = app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: menuFrame.midX - app.frame.minX, dy: menuFrame.minY - app.frame.minY))
            let start = top.withOffset(CGVector(dx: 0, dy: 420))
            let end = top.withOffset(CGVector(dx: 0, dy: 75))
            for _ in 0..<3 where !newMessage.exists || !newMessage.isHittable {
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            }
            XCTAssertTrue(newMessage.isHittable, app.debugDescription)
            newMessage.tap()
            XCTAssertTrue(app.descendants(matching: .any)[MailID.composerBody].firstMatch.waitForExistence(timeout: 10),
                          app.debugDescription)
        }
    }
    func testProviderFailureUsesDifferentWordingFromOffline() {
        launchProgress("unavailable")
        assertStatus("Couldn’t check mail")
    }
}
