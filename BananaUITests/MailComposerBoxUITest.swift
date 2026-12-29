import XCTest

final class MailComposerBoxUITest: MailUITestCase {

    private func launchShell(booking: Bool? = nil, largeText: Bool = false, providerDraftCopy: Bool = false,
                             accessibilityText: Bool = false) {
        if isPad { MailTurn.ask(landscape: false) }
        app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--ui-audit", "--disable-icloud", "--dummy-health",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--tab", "mail", "--mail-fresh", isPad ? "--mail-cursor" : "--mail-open", "q3"]
        if providerDraftCopy { app.launchArguments += ["--mail-provider-draft-copy"] }
        if let booking {
            app.launchArguments += ["--booking-fixture"]
            if booking { app.launchArguments += ["--booking-linked"] }
        }
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"] }
        if accessibilityText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        }
        app.withoutSpaceSync()
        app.launch()
        if isPad { XCTAssertTrue(MailTurn.settle(app, landscape: false), "the iPad must be upright") }
        XCTAssertTrue(element(MailID.list).waitForExistence(timeout: 30), "the list came up\n\(app.debugDescription)")
    }

    private func openReply() -> XCUIElement {
        if isPad {
            let more = app.buttons["mail.pane.more"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 10), "the pane's \u{2026}\n\(app.debugDescription)")
            more.tap()
            let item = app.buttons["Reply to all"].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            item.tap()
        } else {
            let field = app.buttons["shell.reply"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), "Reply or ask\n\(app.debugDescription)")
            field.tap()
        }
        let handle = element(MailID.composerHandle)
        XCTAssertTrue(element(MailID.composerBody).waitForExistence(timeout: 5), "the box opened\n\(app.debugDescription)")
        XCTAssertTrue(handle.exists)
        return handle
    }

    private var answered: XCUIElement {
        prose(matching: NSPredicate(format: "label CONTAINS %@", "Good catch, Jane"))
    }

    private func assertAnsweredReads(above handle: XCUIElement, _ moment: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        let text = answered
        XCTAssertTrue(text.waitForExistence(timeout: 5), "the answered message's text (\(moment))\n\(app.debugDescription)",
                      file: file, line: line)
        let window = app.windows.firstMatch.frame
        let reads = waitUntil(timeout: 5) {
            text.isHittable && text.frame.minY >= window.minY && text.frame.maxY <= handle.frame.minY + 1
        }
        XCTAssertTrue(reads, "\(moment): the answered text \(text.frame) must show above the box's top \(handle.frame.minY)",
                      file: file, line: line)
    }

    private func type(_ text: String) {
        let body = element(MailID.composerBody)
        if (body.value(forKey: "hasKeyboardFocus") as? Bool) != true { body.tap() }
        body.typeText(text)
        settleKeyboard()
    }

    private func settleKeyboard() {
        XCTAssertTrue(app.softwareKeyboardSettled(), "the software keyboard is up and still after typed keys\n\(app.debugDescription)")
    }

    func testTheTopRowLeavesTheOpenEmailsActionsToItsPane() throws {
        try XCTSkipUnless(isPad, "the top row shows only beside a reading pane")
        launchShell()
        let pane = app.buttons["mail.pane.more"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 10), app.debugDescription)
        element("mail.more").tap()
        XCTAssertTrue(app.buttons["New message"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Reply to all"].exists, "the pane\u{2019}s \u{2026} carries the email\u{2019}s actions")
        XCTAssertFalse(app.buttons["Forward"].exists)
        snap("top-row-mailbox-options")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.6)).tap()
        XCTAssertTrue(app.buttons["New message"].firstMatch.waitForNonExistence(timeout: 5))
        pane.tap()
        XCTAssertTrue(app.buttons["Reply to all"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        snap("pane-email-options")
    }

    func testContinuingADraftDoesNotDuplicateItAboveTheComposer() {
        launchShell(providerDraftCopy: true)
        let handle = openReply()
        let writing = "Reply still being written, not sent."
        type(writing)
        let body = element(MailID.composerBody)
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 700)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(body, timeout: 5))
        XCTAssertTrue(element(MailID.draftMarker).waitForExistence(timeout: 5))
        element(MailID.continueDraft).tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { (body.value as? String)?.contains(writing) == true })
        assertAnsweredReads(above: element(MailID.composerHandle), "continuing a saved draft")
        let textViewThread = app.scrollViews.containing(.textView, identifier: answered.label).firstMatch
        let thread = textViewThread.exists
            ? textViewThread
            : app.scrollViews.containing(NSPredicate(format: "label CONTAINS %@", "Good catch, Jane")).firstMatch
        XCTAssertTrue(thread.exists)
        let writingPredicate = NSPredicate(format: "label CONTAINS %@", writing)
        XCTAssertFalse(thread.staticTexts.matching(writingPredicate).firstMatch.exists
                       || thread.textViews.matching(writingPredicate).firstMatch.exists,
                       "The unsent reply belongs only in the editor, not a message card")
        snap("draft-only-in-composer")
    }

    private func chooseLink() {
        let link = element(MailID.insertSchedulingLink)
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
    }

    func testOfferTimesDoesNotRequireBookingOrChangeAReplyOnCancel() {
        launchShell(booking: false)
        _ = openReply()
        type("Keep this draft")
        element(MailID.composerSchedulingLink).tap()
        let offer = element(MailID.offerTimes)
        XCTAssertTrue(offer.waitForExistence(timeout: 5))
        offer.tap()
        XCTAssertTrue(app.navigationBars["Offer times"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Booking"].exists)
        element("mail.times.cancel").tap()
        let body = element(MailID.composerBody)
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertEqual(body.value as? String, "Keep this draft")
        XCTAssertTrue(element(MailID.send).isHittable)
    }

    func testSchedulingLinkInsertsWhileTypingAndSurvivesClosingTheDraft() {
        launchShell(booking: true)
        let handle = openReply()
        type("Choose a time:")
        let insert = element(MailID.composerSchedulingLink)
        XCTAssertTrue(insert.isHittable, "Scheduling is reachable with the keyboard open")
        insert.tap()
        chooseLink()
        let body = element(MailID.composerBody)
        XCTAssertTrue(waitUntil(timeout: 5) { (body.value as? String)?.contains("https://book.bananatheapp.com/noor") == true })
        XCTAssertTrue(element(MailID.send).isHittable, "Inserting a link keeps Send reachable")
        type("Thanks")
        XCTAssertTrue((body.value as? String)?.contains("Choose a time:") == true)
        snap("scheduling-link-keyboard")
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 700)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(body, timeout: 5))
        XCTAssertTrue(element(MailID.draftMarker).waitForExistence(timeout: 5))
        element(MailID.continueDraft).tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertTrue((body.value as? String)?.contains("https://book.bananatheapp.com/noor") == true)
        XCTAssertTrue((body.value as? String)?.contains("Thanks") == true)
        XCTAssertEqual((body.value as? String)?.components(separatedBy: "https://book.bananatheapp.com/noor").count, 2,
                       "Reopening must not replay the insertion")
    }

    func testSchedulingLinkInANewMessageWithoutAnExistingBodyCaret() {
        launchShell(booking: true)
        if isPad {
            element("mail.more").tap()
            let new = app.buttons["New message"].firstMatch
            XCTAssertTrue(new.waitForExistence(timeout: 5))
            new.tap()
        } else {
            app.buttons["mail.conversation.back"].tap()
            app.buttons["mail.list.compose"].tap()
        }
        let body = element(MailID.composerBody)
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        let insert = element(MailID.composerSchedulingLink)
        XCTAssertTrue(insert.isHittable)
        insert.tap()
        chooseLink()
        XCTAssertTrue(waitUntil(timeout: 5) { (body.value as? String)?.contains("https://book.bananatheapp.com/noor") == true })
        snap("scheduling-link-new-message")
    }

    func testSchedulingAndSendRemainReachableWithLargerText() {
        launchShell(booking: true, largeText: true)
        _ = openReply()
        type("Choose a time")
        let insert = element(MailID.composerSchedulingLink)
        let send = element(MailID.send)
        XCTAssertTrue(insert.isHittable)
        XCTAssertTrue(send.isHittable)
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(insert.frame))
        XCTAssertTrue(window.contains(send.frame))
        XCTAssertFalse(insert.frame.intersects(send.frame))
        insert.tap()
        chooseLink()
        XCTAssertTrue(waitUntil(timeout: 5) { (self.element(MailID.composerBody).value as? String)?.contains("https://book.bananatheapp.com/noor") == true })
        snap("scheduling-large-text")
    }

    func testUnconfiguredSchedulingOpensExistingSettingsAndPreservesDraft() {
        launchShell(booking: false)
        _ = openReply()
        type("Keep this draft")
        element(MailID.composerSchedulingLink).tap()
        chooseLink()
        XCTAssertTrue(app.navigationBars["Booking"].waitForExistence(timeout: 5))
        element("sheet.close").tap()
        let body = element(MailID.composerBody)
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertEqual(body.value as? String, "Keep this draft")
    }

    func testContinuedReplySendRestoresTheReaderAndBottomBar() {
        launchShell()
        let handle = openReply()
        type("Resumed reply test")
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 700)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(element(MailID.composerBody), timeout: 5))
        element(MailID.continueDraft).tap()
        let body = element(MailID.composerBody)
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertTrue((body.value as? String)?.contains("Resumed reply test") == true)
        element(MailID.send).tap()
        XCTAssertTrue(waitGone(body, timeout: 5))
        XCTAssertFalse(element(MailID.composerFolded).exists)
        XCTAssertTrue(waitUntil(timeout: 5) { self.app.buttons["shell.switcher"].firstMatch.isHittable })
        if !isPad { XCTAssertTrue(app.buttons["shell.reply"].firstMatch.isHittable) }
        XCTAssertFalse(element(MailID.continueDraft).exists)
        XCTAssertTrue(proseExists(containing: "Resumed reply test", timeout: 5))
        snap("continued-reply-after-send")
    }

    func testNewMessageContinuedFromDraftsSendsAndLeavesUsableNavigation() {
        launchShell()
        if !isPad { app.buttons["mail.conversation.back"].tap() }
        if isPad {
            element("mail.more").tap()
            app.buttons["New message"].firstMatch.tap()
        } else { element(MailID.compose).tap() }
        let to = app.textFields[MailID.composerTo].firstMatch
        XCTAssertTrue(to.waitForExistence(timeout: 5))
        let send = element(MailID.send)
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        to.tap(); to.typeText("sam@lee.example,")
        XCTAssertTrue(element(MailID.chip("sam@lee.example")).waitForExistence(timeout: 3))
        XCTAssertFalse(send.isEnabled)
        let subject = app.textFields[MailID.composerSubject].firstMatch
        XCTAssertGreaterThanOrEqual(subject.frame.height, 44)
        subject.tap()
        _ = waitUntil(timeout: 2) { (subject.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        if (subject.value(forKey: "hasKeyboardFocus") as? Bool) != true { subject.tap() }
        subject.typeText("Resumed new message")
        XCTAssertTrue(waitUntil(timeout: 3) { send.isEnabled })
        type("Keep and send this test draft")
        let handle = element(MailID.composerHandle)
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 700)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(element(MailID.composerBody), timeout: 5))
        show(place: "Drafts")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", MailID.list + ".row.")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let body = element(MailID.composerBody)
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        XCTAssertTrue((body.value as? String)?.contains("Keep and send this test draft") == true)
        element(MailID.send).tap()
        XCTAssertTrue(waitGone(body, timeout: 5))
        XCTAssertFalse(element(MailID.composerFolded).exists)
        XCTAssertTrue(waitUntil(timeout: 5) { self.app.buttons["shell.switcher"].firstMatch.isHittable })
        XCTAssertTrue(element(MailID.placeMenu).isHittable)
        XCTAssertFalse(element(MailID.continueDraft).exists)
        snap("continued-new-message-after-send")
        show(place: "Inbox")
        XCTAssertTrue(element(MailID.list).waitForExistence(timeout: 5))
    }

    func testFirstBulletIndentsWithTheButtonAndOutdentsWithASwipe() {
        launchShell()
        _ = openReply()
        type("Plan")
        let body = app.textViews[MailID.composerBody].firstMatch
        let bullets = element(MailID.formatBullets)
        if !bullets.exists {
            let toggle = element(MailID.formatToggle)
            if !toggle.exists { element(MailID.attach).tap() }
            XCTAssertTrue(toggle.waitForExistence(timeout: 3))
            toggle.tap()
        }
        XCTAssertTrue(waitUntil(timeout: 3) { bullets.isHittable })
        bullets.tap()
        let indent = element(MailID.formatIndent)
        XCTAssertTrue(waitUntil(timeout: 3) { indent.isHittable && indent.isEnabled })
        indent.tap()
        XCTAssertTrue(waitUntil(timeout: 3) { body.value as? String == "  • Plan" })
        let center = CGVector(dx: 0.5, dy: 0.5)
        indent.coordinate(withNormalizedOffset: center).press(forDuration: 0.08, thenDragTo: bullets.coordinate(withNormalizedOffset: center))
        XCTAssertTrue(waitUntil(timeout: 3) { body.value as? String == "• Plan" })
        XCTAssertFalse(element(MailID.formatOutdent).isEnabled)
    }

    func testCancelMissingAttachmentKeepsTheReplyEditable() {
        launchShell()
        _ = openReply()
        let draft = "Please find attached the signed lease."
        type(draft)
        element(MailID.send).tap()
        let warning = app.alerts["Missing attachment?"]
        XCTAssertTrue(warning.waitForExistence(timeout: 4))
        warning.buttons["Cancel"].tap()
        XCTAssertTrue(waitGone(warning, timeout: 3))
        type(" Thanks.")
        XCTAssertEqual(app.textViews[MailID.composerBody].firstMatch.value as? String, draft + " Thanks.")
    }

    func testReplyOpensTheBoxAsReplyAllAndItGrowsToFourLines() {
        launchShell()
        let top = openReply()
        let style = element(MailID.composerReplyStyle)
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        XCTAssertEqual(style.label, "Reply all", "Reply all is the default")
        let recipients = element(MailID.composerRecipients)
        XCTAssertTrue(recipients.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(style.frame.height, 44)
        XCTAssertLessThanOrEqual(style.frame.height, top.frame.height + 1)
        XCTAssertGreaterThanOrEqual(recipients.frame.height, 44)
        XCTAssertFalse(style.frame.intersects(recipients.frame))
        XCTAssertFalse(top.frame.intersects(style.frame))
        XCTAssertFalse(element(MailID.composerSubject).exists, "a reply has no Subject row")
        XCTAssertFalse(element(MailID.composerCc).exists, "only To until Cc is asked for")
        XCTAssertTrue(element(MailID.composerExpand).exists, "\u{2924} at the box's top right")
        XCTAssertTrue(element(MailID.composerHandle).exists, "the grab handle")
        if !isPad {
            XCTAssertFalse(app.buttons["shell.switcher"].exists, "on a phone the switcher steps away")
        } else {
            let switcher = app.buttons["shell.switcher"].firstMatch
            XCTAssertTrue(switcher.isHittable, "an upright iPad keeps the switcher")
            XCTAssertGreaterThan(top.frame.minX, switcher.frame.maxX - 1, "the box starts right after the switcher")
        }
        XCTAssertFalse(app.buttons["shell.ai"].exists, "the shell assistant steps away while writing")
        let height = { self.element(MailID.send).frame.maxY - top.frame.minY }
        let one = height()
        type("Thanks \u{2014} I'll look at it tonight.")
        let gap = element(MailID.composerBody).frame.minY - style.frame.maxY
        XCTAssertLessThan(gap, 36, "the text starts under the To line, \(gap) pt below Reply all")
        assertAnsweredReads(above: top, "one line, keyboard up")
        snap("box-one-line")
        type("\nSecond line\nThird line")
        XCTAssertTrue(waitUntil(timeout: 3) { height() - one > 20 },
                      "the box grows upward as he types (\(one) → \(height()))")
        let three = height()
        type("\nFourth\nFifth\nSixth\nSeventh")
        let capped = height()
        XCTAssertLessThan(capped - three, 60, "four lines at most, then the text scrolls (\(three) → \(capped))")
        assertAnsweredReads(above: top, "four lines, keyboard up")
        snap("box-four-lines")
    }

    func testExpandAndCollapse() {
        launchShell()
        let handle = openReply()
        let docked = handle.frame.minY
        element(MailID.composerExpand).tap()
        XCTAssertTrue(waitUntil(timeout: 5) { handle.frame.minY < docked - 120 }, "\u{2924} opens a full-height editor (\(docked) → \(handle.frame.minY))")
        snap("box-full")
        element(MailID.composerExpand).tap()
        XCTAssertTrue(waitUntil(timeout: 5) { abs(handle.frame.minY - docked) < 40 }, "\u{2921} brings it back")
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        XCTAssertTrue(waitUntil(timeout: 5) { handle.frame.minY < docked - 120 }, "dragging the handle up opens it too")
    }

    func testReadingInBothDirectionsKeepsWritingUntilTheHandleIsPulled() {
        checkFoldedReply(largeText: false)
    }

    func testLargerTextKeepsDraftAndSendOptionsSeparateWhenFolded() {
        checkFoldedReply(largeText: true)
    }

    private func checkFoldedReply(largeText: Bool) {
        launchShell(largeText: largeText)
        let handle = openReply()
        type("Thanks \u{2014} I'll look at it tonight.")
        assertAnsweredReads(above: handle, "before scrolling")
        let window = app.windows.firstMatch
        let origin = window.coordinate(withNormalizedOffset: .zero)
        let x = answered.frame.midX - window.frame.minX
        let top = min(answered.frame.midY, handle.frame.minY - 76) - window.frame.minY
        let bottom = min(top + 140, handle.frame.minY - window.frame.minY - 12)
        XCTAssertGreaterThan(bottom - top, 40)
        let upper = origin.withOffset(CGVector(dx: x, dy: top))
        let lower = origin.withOffset(CGVector(dx: x, dy: bottom))
        let folded = element(MailID.composerFolded)
        let editor = element(MailID.composerBody)
        for (start, end) in [(upper, lower), (lower, upper), (upper, lower)] {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            settleKeyboard()
            XCTAssertFalse(folded.exists)
            XCTAssertTrue(handle.isHittable)
            XCTAssertTrue(element(MailID.send).isHittable)
            XCTAssertEqual(editor.value(forKey: "hasKeyboardFocus") as? Bool, true)
            XCTAssertTrue((editor.value as? String)?.contains("I'll look at it tonight") == true)
        }
        snap(largeText ? "reading-while-writing-large-text" : "reading-while-writing")
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 100)))
        XCTAssertTrue(folded.waitForExistence(timeout: 5), "the box folded into the field\n\(app.debugDescription)")
        XCTAssertTrue(folded.label.contains("I'll look at it tonight"), "the field shows the draft: \(folded.label)")
        XCTAssertTrue(app.buttons["shell.switcher"].firstMatch.isHittable, "the switcher is back")
        let send = element(MailID.composerFoldedSend)
        let options = element(MailID.composerFoldedSend + ".options")
        XCTAssertTrue(send.exists, "Send is in the field")
        XCTAssertTrue(["Send", "Send and archive"].contains(send.label))
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertEqual(options.value as? String, send.label)
        for control in [folded, send, options] {
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(min(control.frame.height, control.frame.width), 43.5)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(control.frame))
        }
        XCTAssertFalse(folded.frame.intersects(send.frame))
        XCTAssertFalse(send.frame.intersects(options.frame))
        XCTAssertFalse(element(MailID.archiveOnSend).exists, "the folded pill omits the Archive toggle")
        snap(largeText ? "folded-large-text" : "folded")
        folded.tap()
        XCTAssertTrue(element(MailID.composerBody).waitForExistence(timeout: 5), "a tap resumes")
        XCTAssertTrue(waitGone(folded, timeout: 5))
        settleKeyboard()
        XCTAssertTrue((editor.value as? String)?.contains("I'll look at it tonight") == true)
    }

    func testCcBringsCcAndBccAndSendSends() {
        launchShell()
        _ = openReply()
        let cc = element(MailID.composerReveal("Cc"))
        XCTAssertTrue(cc.waitForExistence(timeout: 5))
        cc.tap()
        XCTAssertTrue(element(MailID.composerCc).waitForExistence(timeout: 5), "Cc")
        XCTAssertTrue(element(MailID.composerBcc).exists, "and Bcc")
        type("Thanks \u{2014} I'll look at it tonight.")
        let send = element(MailID.send)
        XCTAssertFalse(element(MailID.archiveOnSend).exists)
        XCTAssertEqual(send.label, "Send and archive")
        let options = element(MailID.send + ".options")
        XCTAssertTrue(options.isHittable)
        XCTAssertFalse(send.frame.intersects(options.frame))
        options.tap()
        app.buttons.matching(NSPredicate(format: "label == 'Send'")).firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { send.label == "Send" })
        XCTAssertTrue(element(MailID.composerBody).exists)
        options.tap()
        app.buttons["Send and archive"].firstMatch.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { send.label == "Send and archive" })
        XCTAssertTrue(send.isHittable)
        send.tap()
        XCTAssertTrue(waitForToast(containing: "Sending"), "sent, with Undo\n\(app.debugDescription)")
        XCTAssertTrue(waitGone(element(MailID.composerBody), timeout: 5))
    }

    func testSwitchingToForwardAcceptsAnAddressWithoutTappingTo() {
        launchShell()
        _ = openReply()
        let style = element(MailID.composerReplyStyle)
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let forward = replyStyleChoice("Forward")
        XCTAssertTrue(forward.waitForExistence(timeout: 5))
        forward.tap()
        let to = app.textFields[MailID.composerTo].firstMatch
        XCTAssertTrue(waitUntil(timeout: 5) { style.label == "Forward" && to.isHittable })
        to.typeText("sam@lee.example,")
        XCTAssertTrue(element(MailID.chip("sam@lee.example")).waitForExistence(timeout: 5))
    }

    func testSwitchingToOneRecipientKeepsTheAddressCompactAndEditable() {
        launchShell()
        _ = openReply()
        let style = element(MailID.composerReplyStyle)
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        let reply = replyStyleChoice("Reply")
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap()
        let summary = element(MailID.composerRecipients)
        XCTAssertTrue(waitUntil(timeout: 5) { style.label == "Reply" && summary.isHittable })
        let audience = summary.value as? String
        XCTAssertTrue(audience?.hasPrefix("To ") == true)
        XCTAssertFalse(audience?.contains(",") == true)
        let copies = element(MailID.composerReveal("Cc"))
        XCTAssertTrue(copies.isHittable)
        XCTAssertFalse(copies.frame.intersects(summary.frame))
        summary.tap()
        let to = app.textFields[MailID.composerTo].firstMatch
        XCTAssertTrue(to.waitForExistence(timeout: 5))
        type("See you then.")
        XCTAssertTrue(waitUntil(timeout: 5) { summary.isHittable && summary.value as? String == audience })
        XCTAssertFalse(to.exists)
        snap("docked-single-recipient")
    }

    func testCopyRecipientsLeaveRoomForTheReplyAndCanBeEditedAgain() {
        launchShell()
        _ = openReply()
        let recipients = element(MailID.composerRecipients)
        XCTAssertTrue(recipients.waitForExistence(timeout: 5))
        let copies = element(MailID.composerReveal("Cc"))
        XCTAssertEqual(copies.label, "Add Cc and Bcc")
        copies.tap()
        let cc = app.textFields[MailID.composerCc].firstMatch
        XCTAssertTrue(cc.waitForExistence(timeout: 5))
        cc.typeText("one@plan.example,two@plan.example,three@plan.example,")
        let body = element(MailID.composerBody)
        type("I can join.")
        XCTAssertTrue(waitUntil(timeout: 5) { (recipients.value as? String)?.contains("Cc 3") == true })
        XCTAssertFalse(copies.exists)
        XCTAssertFalse(cc.exists)
        let send = element(MailID.send)
        let attach = element(MailID.attach)
        XCTAssertTrue(send.isHittable)
        XCTAssertTrue(attach.isHittable)
        XCTAssertGreaterThanOrEqual(attach.frame.width, 44)
        XCTAssertGreaterThanOrEqual(attach.frame.height, 44)
        XCTAssertGreaterThanOrEqual(body.frame.height, 60)
        XCTAssertLessThanOrEqual(body.frame.maxY, send.frame.minY)
        XCTAssertLessThan(abs(send.frame.midY - attach.frame.midY), 2)
        XCTAssertLessThanOrEqual(send.frame.maxY, app.keyboards.firstMatch.frame.minY)
        snap("docked-copy-summary")
        recipients.tap()
        XCTAssertTrue(cc.waitForExistence(timeout: 5))
        for address in ["one@plan.example", "two@plan.example", "three@plan.example"] {
            XCTAssertTrue(element(MailID.chip(address)).exists)
        }
        XCTAssertTrue(element(MailID.composerBcc).exists)
        XCTAssertTrue(send.isHittable)
        type(" See you then.")
        XCTAssertTrue(waitUntil(timeout: 5) { (recipients.value as? String)?.contains("Cc 3") == true })
        XCTAssertEqual(body.value as? String, "I can join. See you then.")
        snap("docked-copy-return")
    }

    func testSignatureCanBeCheckedAndRemovedBeforeExpanding() {
        launchShell()
        _ = openReply()
        type("Keep these words")
        let menu = element(MailID.composerSignatureMenu)
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertTrue(menu.isHittable)
        let expand = element(MailID.composerExpand)
        XCTAssertFalse(menu.frame.intersects(expand.frame))
        XCTAssertFalse(menu.frame.intersects(element(MailID.composerHandle).frame))
        menu.tap()
        let remove = element(MailID.composerSignatureRemove)
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let restore = element(MailID.composerSignaturePutBack)
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        XCTAssertEqual(restore.label, "Add signature")
        XCTAssertFalse(menu.exists)
        expand.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { expand.label == "Make smaller" && abs(restore.frame.midY - expand.frame.midY) < 1 })
        XCTAssertEqual(restore.label, "Add signature")
        XCTAssertFalse(restore.frame.intersects(expand.frame))
        XCTAssertFalse(element(MailID.composerSignature).exists)
        restore.tap()
        XCTAssertTrue(element(MailID.composerSignature).waitForExistence(timeout: 5))
        expand.tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        XCTAssertEqual(element(MailID.composerBody).value as? String, "Keep these words")
        snap("docked-signature-restored")
    }

    func testTheSendChevronOpensSendLater() {
        launchShell()
        _ = openReply()
        type("Later")
        let options = element(MailID.send + ".options")
        if !options.isHittable { app.swipeUp() }
        options.tap()
        let later = element(MailID.composerSendLater)
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()
        XCTAssertTrue(element(MailID.timePicker).waitForExistence(timeout: 5), "the send-later times\n\(app.debugDescription)")
        snap("send-later")
    }

    func testSwipingTheBoxAwayKeepsTheDraft() {
        launchShell()
        let handle = openReply()
        type("Kept for later")
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 700)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(waitGone(element(MailID.composerBody), timeout: 5), "put away\n\(app.debugDescription)")
        XCTAssertTrue(element(MailID.draftMarker).waitForExistence(timeout: 5), "the draft is kept and marked in the conversation")
    }

    private func chooseFrom(_ address: String) {
        let from = element(MailID.composerFrom)
        XCTAssertTrue(from.waitForExistence(timeout: 5))
        from.tap()
        let identified = element(MailID.composerFromChoice(address))
        if identified.waitForExistence(timeout: 2) {
            identified.tap()
        } else {
            let item = app.buttons[address].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "\(address) in From menu\n\(app.debugDescription)")
            item.tap()
        }
    }

    private func replyStyleChoice(_ title: String) -> XCUIElement {
        let identified = element(MailID.composerReplyStyleChoice(title))
        if identified.waitForExistence(timeout: 1) { return identified }
        return menuItem(title)
    }

    func testDockedAndFullReplyFromSwitchingWithoutHeaderOverlap() {
        launchShell()
        let handle = openReply()
        let from = element(MailID.composerFrom)
        let expand = element(MailID.composerExpand)
        XCTAssertTrue(from.waitForExistence(timeout: 5), "From shows in docked header\n\(app.debugDescription)")
        XCTAssertEqual(from.label, "From noor@plan.example")
        XCTAssertTrue(from.isHittable)
        let signatureMenu = element(MailID.composerSignatureMenu)
        XCTAssertTrue(signatureMenu.waitForExistence(timeout: 5))
        for control in [from, signatureMenu, expand] {
            XCTAssertEqual(control.frame.midY, handle.frame.midY, accuracy: 1)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
        }
        XCTAssertFalse(from.frame.intersects(handle.frame), "docked From must not overlap drag handle")
        XCTAssertFalse(from.frame.intersects(expand.frame), "docked From must not overlap expand button")
        XCTAssertFalse(handle.frame.intersects(expand.frame), "drag handle must not overlap expand button")

        let replyStyle = element(MailID.composerReplyStyle)
        XCTAssertTrue(replyStyle.waitForExistence(timeout: 5))
        replyStyle.tap()
        let replyAllItem = replyStyleChoice("Reply all")
        XCTAssertTrue(replyAllItem.waitForExistence(timeout: 3))
        XCTAssertTrue(replyStyleChoice("Reply").exists)
        XCTAssertTrue(replyStyleChoice("Forward").exists)
        XCTAssertFalse(app.buttons["hello@plan.example"].exists, "reply style menu must not contain From items")
        XCTAssertFalse(app.buttons["noor@work.example"].exists, "reply style menu must not contain From items")
        replyAllItem.tap()

        chooseFrom("hello@plan.example")
        XCTAssertTrue(waitUntil(timeout: 5) { self.element(MailID.composerFrom).label == "From hello@plan.example" })
        snap("docked-from-switched")

        expand.tap()
        XCTAssertTrue(proseExists(containing: "I read this address every morning.", timeout: 5))
        XCTAssertTrue(waitUntil(timeout: 5) { abs(from.frame.midY - handle.frame.midY) < 1 })
        XCTAssertEqual(from.label, "From hello@plan.example")
        XCTAssertLessThanOrEqual(from.frame.maxY, replyStyle.frame.minY)
        XCTAssertFalse(from.frame.intersects(handle.frame))
        XCTAssertFalse(from.frame.intersects(expand.frame))
        XCTAssertEqual(signatureMenu.frame.midY, handle.frame.midY, accuracy: 1)
        XCTAssertFalse(signatureMenu.frame.intersects(expand.frame))
        snap("full-from-header")

        chooseFrom("noor@plan.example")
        XCTAssertTrue(waitUntil(timeout: 5) { self.element(MailID.composerFrom).label == "From noor@plan.example" })
        XCTAssertTrue(proseExists(containing: "Abrega Inc. \u{00B7} plan.example", timeout: 5))

        expand.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { abs(self.element(MailID.composerFrom).frame.midY - self.element(MailID.composerHandle).frame.midY) < 12 })
        XCTAssertEqual(element(MailID.composerFrom).label, "From noor@plan.example")
    }

    func testNewMessageShowsFromInDockedHeaderAndNotInToRow() {
        launchShell()
        if isPad {
            element("mail.more").tap()
            let new = app.buttons["New message"].firstMatch
            XCTAssertTrue(new.waitForExistence(timeout: 5))
            new.tap()
        } else {
            app.buttons["mail.conversation.back"].tap()
            app.buttons["mail.list.compose"].tap()
        }
        let handle = element(MailID.composerHandle)
        let from = element(MailID.composerFrom)
        let expand = element(MailID.composerExpand)
        let to = app.textFields[MailID.composerTo].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        XCTAssertTrue(from.waitForExistence(timeout: 5))
        XCTAssertTrue(to.waitForExistence(timeout: 5))
        XCTAssertEqual(from.label, "From noor@plan.example")
        XCTAssertLessThan(from.frame.maxY, to.frame.minY + 1, "docked From sits in the header above the To row")
        XCTAssertFalse(from.frame.intersects(handle.frame))
        XCTAssertFalse(from.frame.intersects(expand.frame))
        snap("new-message-docked-from")

        chooseFrom("hello@plan.example")
        XCTAssertTrue(waitUntil(timeout: 5) { self.element(MailID.composerFrom).label == "From hello@plan.example" })
        expand.tap()
        XCTAssertTrue(proseExists(containing: "I read this address every morning.", timeout: 5))
    }

    func testDockedHeaderFromDoesNotOverlapAtLargeText() {
        launchShell(largeText: true)
        let handle = openReply()
        let from = element(MailID.composerFrom)
        let signature = element(MailID.composerSignatureMenu)
        let expand = element(MailID.composerExpand)
        XCTAssertTrue(from.waitForExistence(timeout: 5))
        XCTAssertTrue(signature.waitForExistence(timeout: 5))
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(window.contains(from.frame))
        XCTAssertTrue(window.contains(handle.frame))
        XCTAssertTrue(window.contains(signature.frame))
        XCTAssertTrue(window.contains(expand.frame))
        XCTAssertFalse(from.frame.intersects(handle.frame))
        XCTAssertFalse(from.frame.intersects(expand.frame))
        XCTAssertFalse(handle.frame.intersects(expand.frame))
        XCTAssertFalse(signature.frame.intersects(from.frame))
        XCTAssertFalse(signature.frame.intersects(handle.frame))
        XCTAssertFalse(signature.frame.intersects(expand.frame))
        for target in [from, handle, signature, expand] {
            XCTAssertGreaterThanOrEqual(target.frame.width, 44)
            XCTAssertGreaterThanOrEqual(target.frame.height, 44)
        }
        XCTAssertLessThanOrEqual(from.frame.maxY, element(MailID.composerReplyStyle).frame.minY)
        snap("docked-from-large-text")
    }

    func testAccessibleSenderOpensAboveRecipientsWithoutRepeatingCurrentAddress() {
        launchShell(accessibilityText: true)
        let handle = openReply()
        let from = element(MailID.composerFrom)
        XCTAssertTrue(from.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(from.frame.minY, handle.frame.maxY)
        XCTAssertLessThanOrEqual(from.frame.maxY, element(MailID.composerReplyStyle).frame.minY)
        from.tap()
        let alternate = element(MailID.composerFromChoice("hello@plan.example"))
        XCTAssertTrue(alternate.waitForExistence(timeout: 5))
        XCTAssertFalse(element(MailID.composerFromChoice("noor@plan.example")).exists)
        XCTAssertTrue(from.isSelected)
        alternate.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { from.label == "From hello@plan.example" })
    }

    func testNewMessageFromListCanDiscardFromFooterAndMoreMenu() {
        launchShell()
        if !isPad { app.buttons["mail.conversation.back"].tap() }

        let openNewMessage = {
            if self.isPad {
                self.element("mail.more").tap()
                let new = self.app.buttons["New message"].firstMatch
                XCTAssertTrue(new.waitForExistence(timeout: 5))
                new.tap()
            } else {
                let compose = self.element(MailID.compose)
                XCTAssertTrue(compose.waitForExistence(timeout: 5))
                compose.tap()
            }
            XCTAssertTrue(self.element(MailID.composerBody).waitForExistence(timeout: 5))
        }

        openNewMessage()
        type("Draft to discard from footer")
        let discard = element(MailID.discard)
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        XCTAssertTrue(discard.isHittable)
        discard.tap()
        XCTAssertTrue(waitGone(element(MailID.composerBody), timeout: 5))
        XCTAssertTrue(waitForToast(containing: "Draft discarded"), "discarding a non-empty draft offers Undo\n\(app.debugDescription)")
        snap("new-message-discarded-footer")

        openNewMessage()
        type("Draft to discard from more menu")
        element("mail.more").tap()
        let menuDiscard = app.buttons[MailID.discardDraft].firstMatch
        XCTAssertTrue(menuDiscard.waitForExistence(timeout: 5) || app.buttons["Discard draft"].firstMatch.waitForExistence(timeout: 2),
                      "More menu exposes Discard draft on the mail list\n\(app.debugDescription)")
        (menuDiscard.exists ? menuDiscard : app.buttons["Discard draft"].firstMatch).tap()
        XCTAssertTrue(waitGone(element(MailID.composerBody), timeout: 5))
        XCTAssertTrue(waitForToast(containing: "Draft discarded"), "menu discard offers Undo\n\(app.debugDescription)")
        snap("new-message-discarded-more")
    }

    func testEmptyReplyKeepsSendDisabledWhileOptionsAndSendLaterWork() {
        launchShell()
        _ = openReply()
        let send = element(MailID.send)
        let options = element(MailID.send + ".options")
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled, "empty reply keeps primary Send disabled")
        XCTAssertTrue(options.isEnabled, "trailing send options chevron stays enabled when ready")
        XCTAssertTrue(options.isHittable)
        XCTAssertFalse(send.frame.intersects(options.frame))

        let initialLabel = send.label
        let targetLabel = initialLabel == "Send and archive" ? "Send" : "Send and archive"
        options.tap()
        let choice = app.buttons.matching(NSPredicate(format: "label == %@", targetLabel)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { send.label == targetLabel })
        XCTAssertFalse(send.isEnabled, "switching default reply action keeps empty Send disabled")

        options.tap()
        let later = element(MailID.composerSendLater)
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()
        XCTAssertTrue(element(MailID.timePicker).waitForExistence(timeout: 5), "Send later opens before typing a body\n\(app.debugDescription)")
        snap("empty-reply-send-options")
    }

    func testFooterControlsDoNotOverlapAtLargeText() {
        launchShell(booking: true, largeText: true)
        _ = openReply()
        let discard = element(MailID.discard)
        let insert = element(MailID.composerSchedulingLink)
        let send = element(MailID.send)
        let options = element(MailID.send + ".options")
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        XCTAssertTrue(insert.waitForExistence(timeout: 5))
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertTrue(discard.isHittable)
        XCTAssertTrue(insert.isHittable)
        XCTAssertTrue(options.isHittable)
        let window = app.windows.firstMatch.frame
        var controls = [discard, insert, send, options]
        let assistant = element(MailID.composerAssistant)
        if assistant.exists {
            XCTAssertEqual(assistant.label, "Write with Banana")
            XCTAssertTrue(assistant.isHittable)
            XCTAssertGreaterThanOrEqual(assistant.frame.width, 44)
            XCTAssertGreaterThanOrEqual(assistant.frame.height, 44)
            controls.append(assistant)
        }
        for control in controls {
            XCTAssertTrue(window.contains(control.frame), "control \(control.identifier) \(control.frame) must stay inside \(window)")
        }
        for i in controls.indices {
            for j in controls.indices where j > i {
                XCTAssertFalse(controls[i].frame.intersects(controls[j].frame),
                               "\(controls[i].identifier) \(controls[i].frame) must not overlap \(controls[j].identifier) \(controls[j].frame)")
            }
        }
        snap("composer-footer-large-text")
    }
}
