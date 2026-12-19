import XCTest

final class MailReplyFlowUITest: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(largeText: Bool = false) {
        app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--disable-icloud", "--dummy-health", "--no-problem-reports",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--no-hardware-keyboard", "--tab", "mail", "--mail-fresh",
                                isPad ? "--mail-cursor" : "--mail-open", "q3"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        }
        app.withoutSpaceSync()
        app.launch()
        let title = any(MailID.conversationTitle)
        if !title.waitForExistence(timeout: 10) { any(MailID.list + ".row.q3").tap() }
        XCTAssertTrue(title.waitForExistence(timeout: 30), app.debugDescription)
    }

    private func any(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private var replyControls: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mail.message.reply."))
    }

    private func keep(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let folder = ProcessInfo.processInfo.environment["READING_SHOTS"] else { return }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? picture.pngRepresentation.write(to: url.appendingPathComponent((isPad ? "ipad-" : "") + name + ".png"))
    }

    private func openReplyToTheNewestMessage() {
        let control = replyControls.firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
        control.tap()
        let item = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Reply", "shell.reply")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
        XCTAssertTrue(any(MailID.composerBody).waitForExistence(timeout: 10), app.debugDescription)
    }

    func testAReplyWithNothingWrittenCannotBeSentAndSendSaysItArchives() {
        launch()
        openReplyToTheNewestMessage()
        let send = any(MailID.send)
        let archive = any(MailID.archiveOnSend)
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        keep("reply-compact-blank")
        XCTAssertFalse(send.isEnabled, "Send waits until something is written")
        XCTAssertEqual(archive.value as? String, "1", "the archive-on-send preference is kept as it was")
        let expand = any(MailID.composerExpand)
        if expand.exists && expand.isHittable {
            expand.tap()
            Thread.sleep(forTimeInterval: 1)
            keep("reply-expanded-blank")
            XCTAssertFalse(send.isEnabled, "a signature alone is not something to send")
        }
        let body = any(MailID.composerBody)
        body.tap()
        body.typeText("Thanks, I will look before eleven.")
        XCTAssertTrue(send.isEnabled, "Send is ready once there are words")
        XCTAssertEqual(send.label, "Send and archive", "Send names the archive it will do")
        keep("reply-typed-archiving")
        if archive.exists && archive.isHittable {
            archive.switches.firstMatch.exists ? archive.switches.firstMatch.tap() : archive.tap()
            XCTAssertEqual(archive.value as? String, "0")
            XCTAssertEqual(send.label, "Send", "with Archive off, Send only sends")
            keep("reply-typed-not-archiving")
            archive.switches.firstMatch.exists ? archive.switches.firstMatch.tap() : archive.tap()
            XCTAssertEqual(archive.value as? String, "1", "his preference is back as it was")
        }
    }

    func testTheReplyFieldSaysWhoItAnswersAndKeepsADraft() throws {
        try XCTSkipIf(isPad, "the iPad answers from the pane")
        launch()
        let field = app.buttons["shell.reply"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        keep("reply-field")
        XCTAssertEqual(field.label, "Reply all", "the field names the audience it opens")
        field.tap()
        XCTAssertTrue(any(MailID.composerBody).waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        keep("reply-field-open")
        let style = any(MailID.composerReplyStyle).label
        XCTAssertTrue(style.localizedCaseInsensitiveContains("all"), "the composer shows it answers everyone: \(style)")
        any(MailID.composerBody).typeText("Test draft")
        let answered = app.textViews.matching(NSPredicate(format: "label CONTAINS %@", "Good catch, Jane")).firstMatch
        let grip = answered.exists ? answered : any(MailID.conversationTitle)
        let from = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 420)))
        let marker = any(MailID.draftMarker)
        let folded = any(MailID.composerFolded)
        XCTAssertTrue(marker.waitForExistence(timeout: 5) || folded.exists, app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        keep("reply-field-draft-kept")
    }

    private func checkReplyTargets(largeText: Bool) {
        launch(largeText: largeText)
        let controls = replyControls
        XCTAssertTrue(controls.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        keep("reply-targets-" + (largeText ? "large" : "default"))
        let visible = controls.allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertFalse(visible.isEmpty)
        for control in visible {
            print("reply target \(control.identifier): \(control.frame.width.rounded()) x \(control.frame.height.rounded()) label \(control.label)")
            XCTAssertGreaterThanOrEqual((control.frame.width * 100).rounded() / 100, 44, control.identifier)
            XCTAssertGreaterThanOrEqual((control.frame.height * 100).rounded() / 100, 44, control.identifier)
            XCTAssertEqual(control.label, "Reply to this message")
        }
        guard let first = visible.first else { return }
        let message = String(first.identifier.dropFirst("mail.message.reply.".count))
        let ids = app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier)
        let sender = ids.firstIndex(of: "mail.sender." + message)
        let reply = ids.firstIndex(of: first.identifier)
        print("reply order: sender \(String(describing: sender)) reply \(String(describing: reply))")
        if let sender, let reply { XCTAssertLessThan(sender, reply, "VoiceOver meets the sender before the reply control") }
    }

    func testEachMessagesReplyControlIsAFullSizeLabelledTarget() {
        checkReplyTargets(largeText: false)
    }

    func testWithLargeTextEachMessagesReplyControlIsAFullSizeLabelledTarget() {
        checkReplyTargets(largeText: true)
    }
}
