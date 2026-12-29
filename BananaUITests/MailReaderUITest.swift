import XCTest

final class MailReaderUITest: MailUITestCase {
    func testInboxRowNamesTheUnreadDotMessageCountAndStatusSymbols() {
        launch(cursor: "invite")
        let item = row("q3")
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        let labels = ["Unread", "3 messages", "Has attachments", "Starred"]
        for label in labels {
            XCTAssertTrue(item.label.contains(label), item.label)
        }
        XCTAssertFalse(item.label.contains("Invitation"))
    }

    func testFindVisitsRepeatedMatchesAndReturnsToTheInitialMessage() {
        launch(open: "forty")
        let find = element("mail.thread.find")
        XCTAssertTrue(find.waitForExistence(timeout: 10))
        find.tap()
        let field = element("mail.thread.query")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Wednesday")
        let status = element("mail.thread.matches")
        XCTAssertTrue(waitUntil { status.label.hasPrefix("1 of 4 matching messages") })
        element("mail.thread.nextMatch").tap()
        XCTAssertTrue(waitUntil { status.label.hasPrefix("2 of 4 matching messages") })
        element("mail.thread.previousMatch").tap()
        XCTAssertTrue(waitUntil { status.label.hasPrefix("1 of 4 matching messages") })
        element("mail.thread.closeFind").tap()
        XCTAssertTrue(waitUntil { !field.exists && find.isHittable })
        XCTAssertTrue(waitUntil { self.element("mail.thread.position").label == "Message 1 of 40" })
    }

    func testFoldedMessageKeepsItsDateAndCanBeExpandedAtLargeText() throws {
        launch(open: "forty", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let view = element(MailID.conversation)
        XCTAssertTrue(view.waitForExistence(timeout: 10))
        let prefix = "mail.message.expand."
        let folded = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        func visible() -> XCUIElement? {
            folded.allElementsBoundByIndex.first { $0.isHittable && view.frame.contains($0.frame) }
        }
        for _ in 0..<8 where visible() == nil { view.swipeUp() }
        let header = try XCTUnwrap(visible())
        let id = String(header.identifier.dropFirst(prefix.count))
        XCTAssertGreaterThanOrEqual(header.frame.height, 44)
        XCTAssertFalse(header.label.isEmpty)
        snap("folded-large")
        header.tap()
        let date = element("mail.message.date." + id)
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        XCTAssertFalse(date.label.isEmpty)
        XCTAssertFalse(element(prefix + id).exists)
        snap("expanded-large")
    }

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

    func testInvitationAtAccessibilitySizeKeepsTheDateAndAnswersReachableWithoutResponding() {
        launch(open: "invite", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        let date = element("mail.invite.time")
        XCTAssertTrue(date.waitForExistence(timeout: 10))
        let answers = ["mail.invite.accepted", "mail.invite.declined", "mail.invite.tentative"]
        let selected = answers.map { element($0).isSelected }
        date.tap()
        let close = element("mail.day.close")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { close.isHittable })
        for identifier in answers {
            let controls = app.buttons.matching(identifier: identifier)
            XCTAssertTrue(waitUntil { controls.allElementsBoundByIndex.contains { $0.isHittable } }, identifier)
        }
        close.tap()
        XCTAssertTrue(waitUntil { !close.exists && date.isHittable })
        XCTAssertEqual(answers.map { element($0).isSelected }, selected)
    }

    func testAvailableInvitationRetainsItsReplyControls() {
        launch(open: "invite")
        XCTAssertTrue(element("mail.invite.accepted").waitForExistence(timeout: 10))
        XCTAssertTrue(element("mail.invite.declined").exists)
        XCTAssertTrue(element("mail.invite.tentative").exists)
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 6, hour: 9)) ?? .distantPast
        let shown = day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        let when = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", shown)).firstMatch
        let date = element("mail.invite.time")
        XCTAssertTrue(date.waitForExistence(timeout: 5))
        date.tap()
        let close = element("mail.day.close")
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(element("mail.availability.unknown").waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(element("mail.invite.accepted").waitForExistence(timeout: 5))
        XCTAssertTrue(when.waitForExistence(timeout: 5), "the card shows the meeting the sample invitation describes, \(shown): \(app.debugDescription)")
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
            let visible = shownFrame(ofDate: date)
            XCTAssertFalse(visible.intersects(sender.frame), "\(size): the date keeps clear of the sender")
            XCTAssertGreaterThanOrEqual(visible.minX, app.frame.minX, size)
            XCTAssertLessThanOrEqual(visible.maxX, app.frame.maxX, size)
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
        let original = element("mail.body.original.newsletter~1")
        XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(original.label, "Show original")
        XCTAssertTrue(original.isHittable)
        XCTAssertEqual(original.value as? String, "0", "the control says the original is off")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        let title = element(MailID.conversationTitle)
        XCTAssertTrue(title.exists)
        if readOnly { XCTAssertFalse(element("mail.message.reply.newsletter~1").exists) }
        original.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 10))
        XCTAssertTrue(web.staticTexts["Dispatch"].waitForExistence(timeout: 10))
        XCTAssertTrue(web.links["View event"].exists)
        XCTAssertTrue(waitUntil { self.isOn(original) }, "the control shows that the original is on")
        XCTAssertFalse(app.buttons["sheet.close"].exists, "the original replaces the message in place, not in a sheet")
        XCTAssertTrue(title.isHittable, "the conversation stays where it was")
        XCTAssertGreaterThan(web.frame.minY, original.frame.maxY - 1, "the original sits where the message was")
        snap("original-in-place")
        original.tap()
        XCTAssertTrue(waitUntil { !self.app.webViews.firstMatch.exists }, "the same control returns to the message")
        XCTAssertFalse(isOn(original))
        snap("reader-return")
    }

    func testWideOriginalScalesToTheReadingWidth() {
        launch(open: "receipt", landscape: false, extra: ["--mail-wide-html"])
        let web = app.webViews.firstMatch
        let track = web.links["Track parcel"]
        XCTAssertTrue(track.waitForExistence(timeout: 10), app.debugDescription)
        let left = web.staticTexts["Order shipped"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { track.frame.maxX <= web.frame.maxX + 1 },
                      "the right edge of a 640-point email shows inside a \(web.frame.width)-point reader: \(track.frame)")
        XCTAssertGreaterThanOrEqual(left.frame.minX, web.frame.minX - 1)
        XCTAssertLessThanOrEqual(web.frame.maxX, app.frame.maxX)
        XCTAssertTrue(track.isHittable)
        snap("wide-original-fits")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 10) { track.frame.maxX <= web.frame.maxX + 1 && track.isHittable },
                      "the email fits again after the width changes")
        snap("wide-original-fits-landscape")
        XCUIDevice.shared.orientation = .portrait
    }

    func testAMissingOriginalSaysSoWithoutOfferingARetry() {
        launch(open: "receipt", extra: ["--mail-original-missing"])
        let original = element("mail.body.original.receipt~1")
        XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(isOn(original), "a designed message starts with its original on")
        XCTAssertTrue(app.staticTexts["Original unavailable"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["mail.body.original.retry.receipt~1"].exists, "there is nothing to retry")
        XCTAssertFalse(app.webViews.firstMatch.exists)
        snap("original-missing")
        original.tap()
        XCTAssertTrue(waitUntil { !self.app.staticTexts["Original unavailable"].exists })
        XCTAssertFalse(isOn(original))
        XCTAssertTrue(app.textViews.containing(NSPredicate(format: "value CONTAINS %@", "Your parcel left the warehouse")).firstMatch.exists,
                      "the simplified message takes its place")
    }

    func testTheMessageActionsSitTogetherOnTheSenderRowAndInTheMenu() {
        for blocking in [false, true] {
            openInShell("q3")
            let title = element(MailID.conversationTitle)
            XCTAssertTrue(title.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertEqual(title.label, "Q3 numbers before Thursday")
            let reply = button("mail.message.reply.q3~3")
            let spam = button("mail.quick.spam"), block = button("mail.quick.block")
            XCTAssertTrue(spam.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(block.exists && reply.exists, app.debugDescription)
            XCTAssertEqual(spam.label, "Mark as spam")
            XCTAssertEqual(block.label, "Block sender")
            for identifier in ["mail.quick.spam", "mail.quick.block", "mail.message.reply.q3~3"] {
                XCTAssertEqual(app.buttons.matching(identifier: identifier).count, 1, "\(identifier) appears once")
            }
            let row = [reply, block, spam]
            for control in row {
                XCTAssertTrue(control.isHittable, "\(control.label) is one tap away")
                XCTAssertGreaterThan(control.frame.minY, title.frame.maxY - 1, "\(control.label) sits under the subject")
                XCTAssertEqual(control.frame.midY, reply.frame.midY, accuracy: 2, "one row")
                XCTAssertGreaterThanOrEqual(min(control.frame.width, control.frame.height), 43.5)
            }
            XCTAssertLessThan(reply.frame.midX, block.frame.midX, "Reply, then Block sender")
            XCTAssertLessThan(block.frame.midX, spam.frame.midX, "Block sender, then spam")
            snap(blocking ? "message-actions-block" : "message-actions")
            if blocking {
                block.tap()
                let confirm = confirmation("Block sender")
                XCTAssertTrue(confirm.waitForExistence(timeout: 5), "blocking still asks first")
                confirm.tap()
            } else {
                spam.tap()
                XCTAssertTrue(waitForToast(containing: "spam"), "spam keeps its undo")
            }
            XCTAssertTrue(waitUntil(timeout: 5) {
                let next = self.element(MailID.conversationTitle)
                return next.exists && next.label != "Q3 numbers before Thursday"
            }, "both quick actions continue to the next conversation\n\(app.debugDescription)")
            app.terminate()
        }
    }

    func testTheOptionsMenuShowsTheOriginal() {
        openInShell("newsletter")
        let original = element("mail.body.original.newsletter~1")
        XCTAssertTrue(original.waitForExistence(timeout: 15), app.debugDescription)
        let shownAtFirst = isOn(original)
        let more = app.buttons.matching(NSPredicate(format: "identifier == %@ OR identifier == %@", "mail.pane.more", "mail.reader.more")).firstMatch
        XCTAssertTrue(waitUntil(timeout: 5) { more.exists && more.isHittable }, app.debugDescription)
        more.tap()
        let item = app.descendants(matching: .any).matching(
            NSPredicate(format: "(identifier == 'mail.action.original' OR label == 'Show original') AND identifier != 'mail.body.original.newsletter~1'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Show original is in the options menu\n\(app.debugDescription)")
        snap("options-menu-original")
        item.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { self.isOn(original) != shownAtFirst }, "the menu switches the same view")
        app.terminate()
    }

    func testANarrowHeaderPutsTheDateUnderTheSender() {
        launch(open: "no-name", landscape: false)
        let sender = element("mail.sender.no-name~1")
        let date = element("mail.message.date.no-name~1")
        let recipients = element("mail.message.recipients.no-name~1")
        XCTAssertTrue(sender.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(date.exists)
        snap("narrow-header")
        let shown = date.value as? String ?? date.label
        XCTAssertFalse(shown.hasSuffix("\u{2026}"), shown)
        guard abs(date.frame.midY - sender.frame.midY) > sender.frame.height / 2 else { return }
        let visible = shownFrame(ofDate: date)
        XCTAssertGreaterThanOrEqual(visible.minY, sender.frame.maxY - 2, "the date sits under the sender")
        XCTAssertLessThan(abs(visible.minX - sender.frame.minX), 2, "the date lines up with the sender")
        if recipients.exists {
            XCTAssertGreaterThanOrEqual(recipients.frame.minY, visible.maxY - 2, "the recipients follow the date")
        }
    }

    private func shownFrame(ofDate date: XCUIElement) -> CGRect {
        let message = String(date.identifier.dropFirst("mail.message.date.".count))
        let line = element("mail.message.recipients." + message)
        guard line.exists, line.frame.height > 0, date.frame.height > line.frame.height else { return date.frame }
        let inset = (date.frame.height - line.frame.height) / 2
        return date.frame.insetBy(dx: inset, dy: inset)
    }

    private func isOn(_ toggle: XCUIElement) -> Bool {
        if let value = toggle.value as? String, value == "0" || value == "1" { return value == "1" }
        return toggle.isSelected
    }

    private func openInShell(_ conversation: String) {
        app = XCUIApplication()
        app.launchArguments = ["--ui-preview", "--disable-icloud", "--dummy-health", "-finishSetupDismissed", "YES",
                               "-onboardingCompleted", "YES", "--modules", "everything", "--no-hardware-keyboard",
                               "--tab", "mail", "--mail-fresh", "--mail-open", conversation]
        app.withoutSpaceSync()
        app.launch()
    }

    private func menuAction(_ identifier: String, _ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "(identifier == %@ OR label == %@) AND NOT (identifier BEGINSWITH 'mail.quick.')",
                                         identifier, title)).firstMatch
    }

    private func confirmation(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'mail.quick.')", title)).firstMatch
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
            let action = menuAction(identifier, title)
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.tap()
            if blocking {
                let confirm = confirmation("Block sender")
                XCTAssertTrue(confirm.waitForExistence(timeout: 5))
                confirm.tap()
            }
            XCTAssertTrue(waitUntil(timeout: 5) {
                self.element(MailID.conversationTitle).label == "Invitation: Design review"
            }, "Both disposal actions must continue to the next conversation")
            snap(blocking ? "block-advances-reader" : "spam-advances-reader")
        }
    }

    private static let hardWrappedLetter = [
        "Hi Planner team,", "",
        "I'm Noor from Plan Example, which makes scheduling and booking tools",
        "for tutors and small teams. I liked your post \"How to Run Your",
        "Tutoring Week: A Complete Planning Guide\", especially the section",
        "\"Booking Links\".", "",
        "Would you be open to a simple blog-to-blog link swap? No money",
        "involved, just one link each way.", "",
        "- You: in \"How to Run Your Tutoring Week: A Complete Planning Guide\",",
        "under \"Booking Links\", link \"a 30-day booking plan for small studios\"",
        "to our guide \"Booking Strategy for Small Studios: Your First 30 Days\":",
        "https://plan.example/blog/booking-strategy-small-studios",
        "- Us: in \"Pricing Lessons: Psychology-Backed Strategies\", under \"Set",
        "your rate in five steps\", link \"tutoring rates that hold up\" to your",
        "post \"Pricing Your Tutoring Sessions\":",
        "https://tutor.example/blog/pricing-tutoring-sessions", "",
        "Happy to adjust anchors or placement if something else fits your",
        "readers better. If you're up for it, reply and I'll add the link this",
        "week.", "",
        "Noor / plan.example", "",
    ].joined(separator: "\r\n")

    func testHardWrappedPlainTextReadsAsParagraphs() throws {
        let file = URL(filePath: NSTemporaryDirectory()).appending(path: "mail-reader-hard-wrapped.txt")
        try Self.hardWrappedLetter.write(to: file, atomically: true, encoding: .utf8)
        launch(open: "receipt", extra: ["--mail-plain-case", file.path(percentEncoded: false)])
        let body = app.textViews.containing(NSPredicate(format: "value CONTAINS %@", "Hi Planner team")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 10), app.debugDescription)
        let shown = body.value as? String ?? ""
        XCTAssertTrue(shown.contains("booking tools for tutors and small teams"), "a line the sender wrapped continues its sentence")
        XCTAssertTrue(shown.contains("No money involved"))
        XCTAssertFalse(shown.contains("\r"))
        snap("plain-text-paragraphs")
        body.swipeUp()
        snap("plain-text-list-and-closing")
    }

    func testBlockingTheDomainIsReadyWhenTheMenuFirstOpens() {
        launch(open: "newsletter", extra: ["--mail-block-state-delay", "6"])
        Thread.sleep(forTimeInterval: 10)
        openDisposalMenu()
        let domain = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                     "mail.domain.block", "Block dispatch.example")).firstMatch
        XCTAssertTrue(domain.waitForExistence(timeout: 5))
        XCTAssertTrue(domain.isEnabled, "a message open longer than its block state takes to load offers Block domain at once")
        XCTAssertTrue(menuAction("mail.sender.block", "Block sender").isEnabled)
        snap("block-domain-ready")
    }

    func testReaderExposesSpamAndSenderBlocking() {
        launch(open: "newsletter")
        openDisposalMenu()
        let spam = menuAction("mail.action.spam", "Mark as spam")
        XCTAssertTrue(spam.waitForExistence(timeout: 5))
        let block = menuAction("mail.sender.block", "Block sender")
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
        let confirm = confirmation("Block sender")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "will go to Spam")).firstMatch.exists)
        let dismiss = app.otherElements["PopoverDismissRegion"]
        if dismiss.exists { dismiss.tap() } else { app.buttons["Cancel"].firstMatch.tap() }
        openDisposalMenu()
        menuAction("mail.action.spam", "Mark as spam").tap()
        XCTAssertTrue(waitForToast(containing: "spam"))
    }

    func testSenderCanBeUnblockedAndSpamCanReturnToInbox() {
        launch(open: "newsletter")
        openDisposalMenu()
        menuAction("mail.sender.block", "Block sender").tap()
        let confirm = confirmation("Block sender")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        show(place: "Spam")
        XCTAssertTrue(row("newsletter").waitForExistence(timeout: 5))
        guard row("newsletter").exists else { return }
        row("newsletter").tap()
        openDisposalMenu()
        let unblock = menuAction("mail.sender.unblock", "Unblock sender")
        XCTAssertTrue(unblock.waitForExistence(timeout: 5))
        unblock.tap()
        openDisposalMenu()
        XCTAssertTrue(menuAction("mail.sender.block", "Block sender").waitForExistence(timeout: 5))
        let restore = menuAction("mail.action.notSpam", "Not spam")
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
        let original = element("mail.body.original.receipt~1")
        XCTAssertTrue(isOn(original), "a formatted message starts with its original on")
        original.tap()
        XCTAssertTrue(waitUntil { self.app.webViews.count == 0 })
        XCTAssertFalse(isOn(original))
        original.tap()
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
        XCTAssertTrue(title.exists && title.frame.maxY <= newest.frame.minY, "it opens at the top")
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
