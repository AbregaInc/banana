import XCTest

final class MailReaderUITest: MailUITestCase {
    func testThreadArrowsStayPutWhenTheMessageNumberGainsADigit() {
        launch(open: "forty")
        let position = element("mail.thread.position")
        let previous = button("mail.thread.newer")
        let next = button("mail.thread.older")
        XCTAssertTrue(position.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { position.label == "Message 1 of 40" })
        let frames = [previous.frame, next.frame]

        for message in 2...10 {
            next.tap()
            XCTAssertTrue(waitUntil { position.label == "Message \(message) of 40" })
            XCTAssertEqual([previous.frame, next.frame], frames, "Message \(message)")
        }

        previous.tap()
        XCTAssertTrue(waitUntil { position.label == "Message 9 of 40" })
        XCTAssertEqual([previous.frame, next.frame], frames)
    }

    func testMessageAddressMenuAndLocalTimeAnnotation() {
        launch(open: "newsletter", extra: ["--mail-reader-actions"])
        let time = app.textViews.containing(NSPredicate(format: "label CONTAINS %@", "Banana, your local time")).firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 10))
        let address = "Noor+Work@plan.example"
        let link = app.links[address]
        let text = app.staticTexts[address]
        let target = link.exists ? link : text
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        snap("reader-local-time")
        target.tap()
        let copy = app.buttons["Copy address"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Compose"].exists)
        copy.tap()
        XCTAssertTrue(waitForToast(containing: "Address copied"))
    }

    func testVerificationCodeStaysReachableWithLargeTextAndDarkAppearance() {
        launch(open: "newsletter", extra: ["--mail-verification-code", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", "-AppleInterfaceStyle", "Dark"])
        let copy = app.buttons["mail.verification.copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(copy.isHittable)
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
        let value = element("mail.verification.value")
        XCTAssertTrue(value.exists)
        XCTAssertLessThanOrEqual(value.frame.maxX, app.frame.maxX)
        copy.tap()
        XCTAssertTrue(waitUntil { copy.label.contains("Copied") })
        snap("verification-large-dark")
    }

    func testVerificationCodeIsAboveTheMessageAndCopiesInOneTap() {
        launch(open: "newsletter", extra: ["--mail-verification-code"])
        let copy = app.buttons["mail.verification.copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(copy.isHittable)
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
        let sender = element("mail.sender.newsletter~1")
        XCTAssertTrue(sender.waitForExistence(timeout: 5))
        XCTAssertLessThan(copy.frame.minY, sender.frame.minY)
        copy.tap()
        XCTAssertTrue(waitUntil { copy.label.contains("Copied") })
        snap("verification-copied")
    }

    func testMissingAndFailedInvitationsKeepRetryVisible() {
        for flag in ["--mail-invite-missing", "--mail-invite-failed"] {
            launch(open: "invite", extra: [flag])
            let retry = element("mail.invite.retry")
            XCTAssertTrue(retry.waitForExistence(timeout: 10), app.debugDescription)
            retry.tap()
            XCTAssertTrue(retry.waitForExistence(timeout: 10))
            XCTAssertFalse(element("mail.invite.accepted").exists)
            snap("invitation-retry")
        }
    }

    func testAvailableInvitationRetainsItsReplyControls() {
        launch(open: "invite")
        XCTAssertTrue(element("mail.invite.accepted").waitForExistence(timeout: 10))
        XCTAssertTrue(element("mail.invite.declined").exists)
        XCTAssertTrue(element("mail.invite.tentative").exists)
    }

    func testUnreadableSenderHasAVisibleFallbackInListAndReader() {
        launch(extra: ["--mail-unknown-sender"])
        let message = row("newsletter")
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(message.label.contains("Unknown sender"))
        message.tap()
        let sender = element("mail.sender.newsletter~1")
        XCTAssertTrue(sender.waitForExistence(timeout: 5))
        XCTAssertEqual(sender.label, "Unknown sender")
        snap("unknown-sender-fallback")
    }

    func testAMessagesDateIsNeverCutShortAtAnyTextSize() {
        for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityL", "UICTContentSizeCategoryAccessibilityXXXL"] {
            launch(open: "q3", extra: ["-UIPreferredContentSizeCategoryName", size])
            let any = app.descendants(matching: .any)
            let date = any.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mail.message.date.")).firstMatch
            let sender = any.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mail.sender.")).firstMatch
            XCTAssertTrue(date.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(sender.exists, app.debugDescription)
            snap("reader-date-\(size)")
            XCTAssertTrue(date.label.contains("Oct") && date.label.contains(":"), "the spoken date stays the full one: \(date.label)")
            XCTAssertFalse(date.frame.intersects(sender.frame), "\(size): the date keeps clear of the sender")
            XCTAssertGreaterThanOrEqual(date.frame.minX, app.frame.minX, size)
            XCTAssertLessThanOrEqual(date.frame.maxX, app.frame.maxX, size)
            let shown = date.value as? String ?? date.label
            XCTAssertFalse(shown.hasSuffix("\u{2026}"), "\(size): \(shown)")
            if abs(date.frame.midY - sender.frame.midY) > sender.frame.height / 2 {
                XCTAssertGreaterThanOrEqual(date.frame.minY, sender.frame.minY, "\(size): a date that leaves the sender's line moves below it")
            }
            app.terminate()
        }
    }

    func testOriginalLayoutOpensAndReturnsToReader() {
        verifyOriginalLayout(readOnly: false)
    }

    func testOriginalRemainsAvailableWithoutReply() {
        verifyOriginalLayout(readOnly: true)
    }

    private func verifyOriginalLayout(readOnly: Bool) {
        launch(open: "newsletter", extra: readOnly ? ["--mail-read-only"] : [])
        let original = app.buttons["mail.body.original.newsletter~1"]
        XCTAssertTrue(original.waitForExistence(timeout: 10))
        XCTAssertEqual(original.label, "View original")
        XCTAssertTrue(original.isHittable)
        if readOnly { XCTAssertFalse(element("mail.message.reply.newsletter~1").exists) }
        original.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["Dispatch"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.links["View event"].exists)
        snap("original-layout")
        app.buttons["sheet.close"].firstMatch.tap()
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        snap("reader-return")
    }

    private func openDisposalMenu() {
        let expand = element("mail.pane.expand")
        if expand.exists { expand.tap() }
        let more = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ OR identifier == %@", "mail.pane.more", "mail.reader.more")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
    }

    func testSpamAndConfirmedSenderBlockBothAdvanceToTheNextConversation() {
        for blocking in [false, true] {
            launch(open: "q3")
            XCTAssertEqual(element(MailID.conversationTitle).label, "Q3 numbers before Thursday")
            openDisposalMenu()
            let identifier = blocking ? "mail.sender.block" : "mail.action.spam"
            let title = blocking ? "Block sender" : "Mark as spam"
            let action = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", identifier, title)).firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.tap()
            if blocking {
                let confirm = app.buttons["Block sender"].firstMatch
                XCTAssertTrue(confirm.waitForExistence(timeout: 5))
                confirm.tap()
            }
            XCTAssertTrue(waitUntil(timeout: 5) {
                self.element(MailID.conversationTitle).label == "Invitation: Design review"
            }, "Both disposal actions must continue to the next conversation")
            snap(blocking ? "block-advances-reader" : "spam-advances-reader")
        }
    }

    func testReaderExposesSpamAndSenderBlocking() {
        launch(open: "newsletter")
        openDisposalMenu()
        let spam = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "mail.action.spam", "Mark as spam")).firstMatch
        XCTAssertTrue(spam.waitForExistence(timeout: 5))
        let block = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "mail.sender.block", "Block sender")).firstMatch
        XCTAssertTrue(block.waitForExistence(timeout: 5))
        let domain = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                     "mail.domain.block", "Block dispatch.example")).firstMatch
        XCTAssertTrue(domain.waitForExistence(timeout: 5))
        XCTAssertLessThan(domain.frame.minY, block.frame.minY)
        domain.tap()
        XCTAssertTrue(app.buttons["Block domain"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "addresses at dispatch.example")).firstMatch.exists)
        let domainDismiss = app.otherElements["PopoverDismissRegion"]
        if domainDismiss.exists { domainDismiss.tap() } else { app.buttons["Cancel"].firstMatch.tap() }
        openDisposalMenu()
        block.tap()
        let confirm = app.buttons["Block sender"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "will go to Spam")).firstMatch.exists)
        let dismiss = app.otherElements["PopoverDismissRegion"]
        if dismiss.exists { dismiss.tap() } else { app.buttons["Cancel"].firstMatch.tap() }
        openDisposalMenu()
        app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "mail.action.spam", "Mark as spam")).firstMatch.tap()
        XCTAssertTrue(waitForToast(containing: "spam"))
    }

    func testSenderCanBeUnblockedAndSpamCanReturnToInbox() {
        launch(open: "newsletter")
        openDisposalMenu()
        app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "mail.sender.block", "Block sender")).firstMatch.tap()
        let confirm = app.buttons["Block sender"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        show(place: "Spam")
        XCTAssertTrue(row("newsletter").waitForExistence(timeout: 5))
        guard row("newsletter").exists else { return }
        row("newsletter").tap()
        openDisposalMenu()
        let unblock = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "mail.sender.unblock", "Unblock sender")).firstMatch
        XCTAssertTrue(unblock.waitForExistence(timeout: 5))
        unblock.tap()
        openDisposalMenu()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "mail.sender.block", "Block sender")).firstMatch.waitForExistence(timeout: 5))
        let restore = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "mail.action.notSpam", "Not spam")).firstMatch
        XCTAssertTrue(restore.exists)
        restore.tap()
        XCTAssertTrue(waitForToast(containing: "back in the inbox"))
    }

    func testSummaryPanelsReadAsNativeTextPairs() {
        launch(open: "receipt", extra: ["--mail-summary-panels"])
        let expected = app.textViews.containing(NSPredicate(format: "value CONTAINS %@", "Expected 2 packages")).firstMatch
        let delivered = app.textViews.containing(NSPredicate(format: "value CONTAINS %@", "Delivered 1 today")).firstMatch
        XCTAssertTrue(expected.waitForExistence(timeout: 10))
        XCTAssertTrue(delivered.exists)
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }

    func testComplexTableUsesFormattedBodyAndRetainsActionLink() {
        launch(open: "receipt", extra: ["--mail-complex-html"])
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.links["Request refund"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.staticTexts["Notebook"].exists)
        XCTAssertTrue(app.webViews.staticTexts["$12"].exists)
        snap("formatted-complex-table")
        app.buttons["mail.body.simplify.receipt~1"].tap()
        XCTAssertTrue(waitUntil { self.app.webViews.count == 0 })
        let formatted = app.buttons["mail.body.format.receipt~1"]
        XCTAssertTrue(formatted.exists)
        formatted.tap()
        XCTAssertTrue(app.webViews.links["Request refund"].waitForExistence(timeout: 10))
    }

    func testFormattedBodyShrinksAndGrowsWhenRotated() {
        launch(open: "receipt", extra: ["--mail-wrap-html"])
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.links["Request refund"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { web.frame.height > 320 })
        let portrait = web.frame
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 10) { web.frame.width > portrait.width + 100 && web.frame.height < portrait.height - 30 })
        let landscape = web.frame
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil(timeout: 10) { web.frame.width < landscape.width - 100 && web.frame.height > landscape.height + 30 })
        snap("formatted-body-rotation")
    }

    func testAConversationReadsNewestFirst() {
        launch(open: "q3")
        let newest = app.buttons["mail.sender.q3~3"], oldest = app.buttons["mail.sender.q3~1"]
        XCTAssertTrue(newest.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(oldest.waitForExistence(timeout: 5))
        XCTAssertLessThan(newest.frame.minY, app.buttons["mail.sender.q3~2"].frame.minY)
        XCTAssertLessThan(app.buttons["mail.sender.q3~2"].frame.minY, oldest.frame.minY)
        let title = app.descendants(matching: .any)["mail.conversation.title"].firstMatch
        XCTAssertTrue(title.exists && title.frame.maxY < newest.frame.minY, "it opens at the top")
        XCTAssertTrue(newest.isHittable, "the newest is in view on opening")
        snap("newest-first")
    }

    func testTappingAReceivedAttachmentFetchesItAndOpensTheSystemViewer() {
        launch(open: "q3")
        let chip = app.buttons["mail.conversation.attachment.Q3-revenue.xlsx"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription)
        chip.tap()
        let viewer = app.otherElements["QLPreviewControllerView"]
        XCTAssertTrue(viewer.waitForExistence(timeout: 15), "Quick Look came up for the file: " + app.debugDescription)
        XCTAssertTrue(viewer.navigationBars.firstMatch.waitForExistence(timeout: 5), "with its own bar")
        XCTAssertFalse(app.staticTexts[MailID.attachmentFailure].exists)
        snap("attachment-opened")
    }
}
