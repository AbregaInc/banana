import Contacts
import XCTest

final class MailComposeUITest: MailUITestCase {
    func testSendingConfirmsDeliveryAfterTheUndoHold() {
        launch()
        beginReply(to: "q3")
        typeIntoBody("Thanks for the update.")
        hideKeyboard()
        let send = button(MailID.send)
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        if !send.isHittable { app.swipeUp() }
        send.tap()
        XCTAssertTrue(waitForToast(containing: "Sending", timeout: 5))
        XCTAssertTrue(undoButton.exists)
        XCTAssertTrue(waitUntil(timeout: 15) { self.toastText == "Sent and archived" })
        XCTAssertTrue(waitGone(undoButton, timeout: 3))
        snap("delivery-confirmed")
    }

    func testSendAndDoneIsReachableWhileTypingAReply() throws {
        try XCTSkipIf(isPad, "The compact reply sheet is used on iPhone")
        launch()
        beginReply(to: "q3")
        typeIntoBody("Thanks.")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertFalse(element(MailID.archiveOnSend).exists)
        let action = button(MailID.send)
        XCTAssertEqual(action.label, "Send and archive")
        XCTAssertTrue(action.isHittable)
        XCTAssertLessThanOrEqual(action.frame.maxY, keyboard.frame.minY + 1)
        let options = element(MailID.send + ".options")
        XCTAssertTrue(options.isHittable)
        XCTAssertFalse(options.frame.intersects(action.frame))
        XCTAssertLessThanOrEqual(options.frame.maxY, keyboard.frame.minY + 1)
        snap("reply-keyboard-send-and-done")
        action.tap()
        XCTAssertTrue(waitGone(body, timeout: 5))
    }

    private func beginReply(to key: String, _ style: String = "Reply") {
        if hasPane {
            row(key).tap()
            Thread.sleep(forTimeInterval: 0.6)
        } else {
            openConversation(key)
        }
        reply(style)
    }

    func testMessageReplyActionOpensEditableComposer() {
        launch()
        if hasPane { row("q3").tap() } else { openConversation("q3") }
        let action = app.buttons["mail.message.reply.q3~3"]
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        action.tap()
        XCTAssertTrue(chip("sam@lee.example").waitForExistence(timeout: 5))
        typeIntoBody("Thanks for the update.")
        XCTAssertTrue(bodyText.contains("Thanks for the update."))
        XCTAssertFalse(app.buttons["Edit as text"].exists)
    }

    func testReplyKeepDraftFindItFinishSendUndoAndSendAgain() {
        launch()
        beginReply(to: "q3")
        snap("00-composer")
        XCTAssertTrue(chip("sam@lee.example").waitForExistence(timeout: 5), "a reply goes to the sender\n\(app.debugDescription)")
        typeIntoBody("Thanks, tonight.")
        XCTAssertTrue(bodyText.contains("Thanks, tonight."), "typed: \(bodyText)")
        snap("01-typed")
        leaveComposerKeepingDraft()
        snap("02-left")
        XCTAssertFalse(body.exists, "the composer is gone")
        if element(MailID.back).exists {
            XCTAssertTrue(element(MailID.draftMarker).waitForExistence(timeout: 5), "the conversation shows the kept draft (6.3.8)")
            snap("02b-draft-marker")
            element(MailID.back).tap()
        }

        show(place: "Drafts")
        let draftRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MailID.list + ".row.draft-row:")).firstMatch
        XCTAssertTrue(draftRow.waitForExistence(timeout: 5), "the reply's draft is listed in Drafts: \(visibleRowKeys())")
        snap("03-drafts")
        XCTAssertEqual(headerCount(), 1)
        draftRow.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 10), "choosing the draft opens its composer\n\(app.debugDescription)")
        Thread.sleep(forTimeInterval: 0.6)
        snap("04-reopened")
        XCTAssertTrue(bodyText.contains("Thanks, tonight."), "the draft's text is back: \(bodyText)")

        body.tap()
        Thread.sleep(forTimeInterval: 0.3)
        body.typeText(" More tomorrow.")
        hideKeyboard()
        let send = button(MailID.send)
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        if !send.isHittable { app.swipeUp() }
        send.tap()
        XCTAssertTrue(waitForToast(containing: "Sending", timeout: 5), "the toast reads Sending (6.3.6)")
        XCTAssertTrue(waitGone(body, timeout: 3), "the composer is gone after Send")
        snap("05-sending")
        XCTAssertTrue(undoButton.waitForExistence(timeout: 2), "Undo is on the toast")
        undoButton.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 10), "Undo reopened the composer\n\(app.debugDescription)")
        Thread.sleep(forTimeInterval: 0.6)
        snap("06-undone-send")
        XCTAssertTrue(bodyText.contains("Thanks, tonight. More tomorrow."), "with its text: \(bodyText)")
        hideKeyboard()
        if button(MailID.send).label == "Send and archive" {
            element(MailID.send + ".options").tap()
            app.buttons.matching(NSPredicate(format: "label == 'Send'")).firstMatch.tap()
        }
        XCTAssertEqual(button(MailID.send).label, "Send")
        let again = button(MailID.send)
        if !again.isHittable { app.swipeUp() }
        again.tap()
        XCTAssertTrue(waitForToast(containing: "Sending", timeout: 5))
        XCTAssertTrue(element("toast").staticTexts["Sent"].firstMatch.waitForExistence(timeout: 15),
                      "delivery confirmation replaces the undo hold")
        XCTAssertTrue(waitGone(undoButton, timeout: 3), "confirmed delivery can no longer be undone")
        snap("07-after-hold")
        if hasPane {
            show(place: "Inbox")
            Thread.sleep(forTimeInterval: 0.5)
            row("q3").tap()
            Thread.sleep(forTimeInterval: 0.8)
        }
        XCTAssertTrue(conversationShows("Thanks, tonight. More tomorrow.", timeout: 3)
                      || { app.swipeUp(); return conversationShows("Thanks, tonight. More tomorrow.", timeout: 3) }(),
                      "the sent message is in the conversation")
        XCTAssertTrue(conversationShows("nothing was really sent", timeout: 3), "marked as a sample")
        snap("08-sent-card")
    }

    func testReplyToAllGoesToEveryoneButMe() {
        launch()
        beginReply(to: "q3", "Reply to all")
        Thread.sleep(forTimeInterval: 0.8)
        snap("00-reply-all")
        XCTAssertTrue(chip("sam@lee.example").waitForExistence(timeout: 5), "Sam in To")
        XCTAssertTrue(chip("jane@parkdesign.example").exists, "Jane carried along")
        XCTAssertFalse(chip("noor@plan.example").exists, "never to himself")
        let sam = chip("sam@lee.example").frame, jane = chip("jane@parkdesign.example").frame
        note("Reply to all chips: Sam at y=\(Int(sam.minY)), Jane at y=\(Int(jane.minY)); Cc row shown: \(app.textFields[MailID.composerCc].exists)")
        XCTAssertEqual(Int(sam.minY), Int(jane.minY), "both in the To row, as the rule says")
        XCTAssertFalse(app.textFields[MailID.composerCc].exists, "no Cc row: the original had no Cc")
    }

    func testForwardCarriesTheFilesAndRefusesOverTheLimit() {
        launch()
        XCTAssertTrue(scrollToRow("attachments"), "\(visibleRowKeys())")
        beginReply(to: "attachments", "Forward")
        Thread.sleep(forTimeInterval: 1.2)
        snap("00-forward")
        for name in ["Services-agreement-signed.pdf", "logo-mark.png", "brand-assets.zip"] {
            XCTAssertTrue(element(MailID.attachmentChip(name)).waitForExistence(timeout: 5), "\(name) came along\n\(app.debugDescription)")
        }
        let summary = element(MailID.attachmentsSummary)
        XCTAssertTrue(summary.exists)
        note("forward summary line: \(summary.label)")
        XCTAssertTrue(summary.label.contains("Gmail takes"), "a forward over the limit says so (6.3.5): \(summary.label)")
        typeIntoBody("FYI")
        toField.tap()
        toField.typeText("sam@lee.example,")
        hideKeyboard()
        XCTAssertTrue(chip("sam@lee.example").waitForExistence(timeout: 3))
        let send = button(MailID.send)
        if !send.isHittable { app.swipeUp() }
        send.tap()
        XCTAssertTrue(waitForToast(containing: "Too large", timeout: 3), "Send refuses a message over the limit")
        XCTAssertTrue(body.exists, "and the composer stays")
        snap("01-refused")
        element(MailID.attachmentRemove("brand-assets.zip")).tap()
        XCTAssertTrue(waitForToast(containing: "Removed", timeout: 3), "the chip's x says so with Undo")
        XCTAssertTrue(waitGone(element(MailID.attachmentChip("brand-assets.zip")), timeout: 3))
        XCTAssertFalse(element(MailID.attachmentsSummary).label.contains("Gmail takes"), "under the limit now")
        snap("02-under-limit")
        let send2 = button(MailID.send)
        if !send2.isHittable { app.swipeUp() }
        send2.tap()
        XCTAssertTrue(waitForToast(containing: "Sending", timeout: 3), "the forward goes")
        snap("03-forward-sent")
    }

    func testNewMessageWithToCcBccFromCompletionAndATypedStranger() {
        launch()
        element(MailID.compose).tap()
        XCTAssertTrue(toField.waitForExistence(timeout: 10), "a new message\n\(app.debugDescription)")
        let sender = element(MailID.composerFrom)
        XCTAssertTrue(sender.waitForExistence(timeout: 5))
        XCTAssertTrue(subjectField.waitForExistence(timeout: 5))
        let fields = [sender.frame, toField.frame, subjectField.frame]
        for frame in fields {
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertEqual(frame.minX, fields[0].minX, accuracy: 1)
        }
        for (first, second) in zip(fields, fields.dropFirst()) {
            XCTAssertEqual(first.maxY, second.minY, accuracy: 1)
        }
        snap("00-new")
        toField.tap()
        toField.typeText("sa")
        let sam = element(MailID.suggestion("sam@lee.example"))
        XCTAssertTrue(sam.waitForExistence(timeout: 5), "completion offers Sam\n\(app.debugDescription)")
        XCTAssertGreaterThanOrEqual(sam.frame.height, 44)
        XCTAssertLessThanOrEqual(sam.frame.minX, toField.frame.minX)
        XCTAssertGreaterThanOrEqual(sam.frame.maxX, toField.frame.maxX)
        XCTAssertEqual(sam.frame.minY, toField.frame.maxY, accuracy: 1)
        XCTAssertTrue(sam.label.contains("sam@lee.example"))
        XCTAssertEqual(sam.value as? String, "Highlighted")
        snap("01-suggestions")
        sam.tap()
        XCTAssertTrue(chip("sam@lee.example").waitForExistence(timeout: 3))
        subjectField.tap()
        subjectField.typeText("Lunch")
        body.tap()
        let summary = element(MailID.composerRecipients)
        XCTAssertTrue(summary.waitForExistence(timeout: 3))
        summary.tap()
        XCTAssertTrue(toField.waitForExistence(timeout: 3))
        XCTAssertTrue(chip("sam@lee.example").exists)
        XCTAssertEqual(subjectField.value as? String, "Lunch")
        element(MailID.composerReveal("Cc")).tap()
        let cc = app.textFields[MailID.composerCc].firstMatch
        XCTAssertTrue(cc.waitForExistence(timeout: 3), "the Cc row appears")
        cc.tap()
        cc.typeText("ja")
        let jane = element(MailID.suggestion("jane@parkdesign.example"))
        XCTAssertTrue(jane.waitForExistence(timeout: 5), "completion in Cc")
        jane.tap()
        XCTAssertTrue(chip("jane@parkdesign.example").waitForExistence(timeout: 3))
        element(MailID.composerReveal("Bcc")).tap()
        let bcc = app.textFields[MailID.composerBcc].firstMatch
        XCTAssertTrue(bcc.waitForExistence(timeout: 3), "the Bcc row appears")
        bcc.tap()
        bcc.typeText("an")
        let ana = element(MailID.suggestion("ana@northwind.example"))
        XCTAssertTrue(ana.waitForExistence(timeout: 5), "completion in Bcc")
        ana.tap()
        XCTAssertTrue(chip("ana@northwind.example").waitForExistence(timeout: 3))
        toField.tap()
        toField.typeText("nobody@nowhere.example,")
        XCTAssertTrue(chip("nobody@nowhere.example").waitForExistence(timeout: 3), "a stranger's address becomes a chip on the comma")
        snap("02-four-chips")
        XCTAssertTrue(toField.exists)
        XCTAssertFalse(summary.exists)
        typeIntoBody("Thursday?")
        hideKeyboard()
        snap("03-ready")
        let send = button(MailID.send)
        if !send.isHittable { app.swipeUp() }
        send.tap()
        XCTAssertTrue(waitForToast(containing: "Sending", timeout: 3))
        snap("04-sent")
    }

    func testChangingFromSwapsTheSignatureAndItCanBeRemovedAndPutBack() {
        launch()
        element(MailID.compose).tap()
        XCTAssertTrue(toField.waitForExistence(timeout: 10))
        let from = element(MailID.composerFrom)
        XCTAssertTrue(from.waitForExistence(timeout: 5), "From shows: there are three addresses to send as")
        XCTAssertTrue(element(MailID.composerSignature).exists, "the default address signs")
        XCTAssertTrue(proseExists(containing: "Abrega Inc. \u{00B7} plan.example"), "with its own words")
        snap("00-default-signature")
        from.tap()
        let alias = element(MailID.composerFromChoice("hello@plan.example"))
        XCTAssertTrue(alias.waitForExistence(timeout: 3), "the list of addresses")
        snap("01-from-open")
        alias.tap()
        XCTAssertTrue(proseExists(containing: "I read this address every morning.", timeout: 5), "the signature changed with From")
        snap("02-alias-signature")
        from.tap()
        element(MailID.composerFromChoice("noor@work.example")).tap()
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(element(MailID.composerSignature).exists, "an address with no signature signs nothing")
        XCTAssertFalse(element(MailID.composerSignaturePutBack).exists, "and offers nothing to put back")
        snap("03-no-signature")
        from.tap()
        element(MailID.composerFromChoice("noor@plan.example")).tap()
        XCTAssertTrue(proseExists(containing: "Abrega Inc. \u{00B7} plan.example", timeout: 5), "back to the first")
        element(MailID.composerSignatureMenu).tap()
        element(MailID.composerSignatureRemove).tap()
        XCTAssertTrue(waitGone(element(MailID.composerSignature), timeout: 3), "removed")
        let putBack = element(MailID.composerSignaturePutBack)
        XCTAssertTrue(putBack.waitForExistence(timeout: 3), "the way back")
        snap("04-removed")
        putBack.tap()
        XCTAssertTrue(element(MailID.composerSignature).waitForExistence(timeout: 5), "put back")
        snap("05-put-back")
    }

    func testThreeAttachmentsRemoveOneUndoAndOneOverTheLimit() {
        launch(open: "q3", state: "attach")
        for name in ["agreement.pdf", "logo-mark.png", "q3-numbers.csv"] {
            XCTAssertTrue(element(MailID.attachmentChip(name)).waitForExistence(timeout: 10), "\(name)\n\(app.debugDescription)")
        }
        snap("00-three")
        XCTAssertTrue(element(MailID.attachmentsSummary).label.hasPrefix("3 attachments"), element(MailID.attachmentsSummary).label)
        element(MailID.attachmentRemove("logo-mark.png")).tap()
        XCTAssertTrue(waitGone(element(MailID.attachmentChip("logo-mark.png")), timeout: 3), "off at once")
        XCTAssertTrue(waitForToast(containing: "Removed \u{201C}logo-mark.png\u{201D}", timeout: 3), "the toast names it")
        snap("01-removed")
        XCTAssertTrue(undoButton.isHittable, "the toast's Undo is in front of the composer")
        undoButton.tap()
        XCTAssertTrue(element(MailID.attachmentChip("logo-mark.png")).waitForExistence(timeout: 5), "Undo put it back")
        let order = ["agreement.pdf", "logo-mark.png", "q3-numbers.csv"].map { element(MailID.attachmentChip($0)).frame }
        note("chips after undo, x: \(order.map { Int($0.minX) }), y: \(order.map { Int($0.minY) })")
        snap("02-undone")
        element(MailID.attachmentChip("agreement.pdf")).tap()
        let quickLook = app.navigationBars.firstMatch
        let shown = quickLook.waitForExistence(timeout: 5)
        snap("03-quick-look")
        note("Quick Look came up for agreement.pdf: \(shown)")
        if shown {
            let done = app.buttons["Done"].firstMatch
            if done.waitForExistence(timeout: 3) { done.tap() } else { app.swipeDown() }
        }
        app.terminate()

        launch(open: "q3", state: "attach-over")
        let notice = element(MailID.attachmentsNotice)
        XCTAssertTrue(notice.waitForExistence(timeout: 15), "a file over the limit is refused in words\n\(app.debugDescription)")
        note("over-limit notice: \(notice.label)")
        XCTAssertTrue(notice.label.contains("recording.mov"), notice.label)
        XCTAssertFalse(element(MailID.attachmentChip("recording.mov")).exists, "and is not a chip")
        snap("04-over-limit")
    }

    func testThePaperclipOffersPhotosFilesAndPaste() {
        launch(open: "q3", state: "reply")
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        let attach = button(MailID.attach)
        XCTAssertTrue(attach.waitForExistence(timeout: 5))
        attach.tap()
        snap("00-attach-menu")
        for item in ["Photos", "Files", "Paste"] {
            XCTAssertTrue(menuItem(item).waitForExistence(timeout: 3), "\(item) in the paperclip's menu")
        }
        menuItem("Photos").tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), "The photo picker can be dismissed")
        snap("01-photo-picker")

        let grid = app.otherElements["PXGGridLayout-Index:0"]
        let firstPhoto = grid.images.firstMatch
        if firstPhoto.exists && firstPhoto.isHittable {
            firstPhoto.tap()
            let add = app.buttons["Add"].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            add.tap()
            let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", MailID.attachments + ".")).firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 10), "A selected picture becomes an attachment")
            snap("02-after-photo")
        } else {
            cancel.tap()
        }

        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8), "The photo picker must close before reopening the paperclip")
        XCTAssertTrue(waitUntil(timeout: 5) { attach.isHittable })
        attach.tap()
        let files = menuItem("Files")
        XCTAssertTrue(files.waitForExistence(timeout: 5), "The paperclip must reopen after the photo picker")
        files.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 8), "The document picker can be dismissed")
        snap("03-file-picker")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
    }

    func testFormatsFromTheBarThenSendShowsThem() {
        launch(open: "q3", state: "reply")
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        body.tap()
        Thread.sleep(forTimeInterval: 0.5)
        app.typeText("\n")
        button(MailID.formatBold).tap()
        XCTAssertTrue(button(MailID.formatBold).isSelected, "bold is on for what is typed next")
        app.typeText("strong")
        button(MailID.formatBold).tap()
        app.typeText(" ")
        button(MailID.formatItalic).tap()
        app.typeText("slanted")
        button(MailID.formatItalic).tap()
        app.typeText(" ")
        button(MailID.formatUnderline).tap()
        app.typeText("underlined")
        button(MailID.formatUnderline).tap()
        snap("00-three-styles")
        app.typeText("\nfirst")
        button(MailID.formatBullets).tap()
        XCTAssertTrue(bodyText.contains("\u{2022} first"), bodyText)
        app.typeText("\n")
        Thread.sleep(forTimeInterval: 0.3)
        app.typeText("second")
        app.typeText("\n")
        Thread.sleep(forTimeInterval: 0.3)
        app.typeText("\n")
        app.typeText("one")
        button(MailID.formatNumbers).tap()
        app.typeText("\n")
        Thread.sleep(forTimeInterval: 0.3)
        app.typeText("two")
        app.typeText("\n")
        Thread.sleep(forTimeInterval: 0.3)
        app.typeText("\n")
        button(MailID.formatQuote).tap()
        app.typeText("quoted words")
        snap("01-all-formats")
        let text = bodyText
        note("body after the formats: \(text.debugDescription)")
        XCTAssertTrue(text.contains("\u{2022} first\n\u{2022} second"), "Return goes on with the next bullet: \(text)")
        XCTAssertTrue(text.contains("1. one\n2. two"), "and the next number: \(text)")
        hideKeyboard()
        let send = button(MailID.send)
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.5)
        var lastFrame = send.frame
        _ = waitUntil(timeout: 2) {
            Thread.sleep(forTimeInterval: 0.25)
            let current = send.frame
            let settled = current == lastFrame && send.isHittable
            lastFrame = current
            return settled
        }
        if !send.isHittable { app.swipeUp() }
        send.tap()
        XCTAssertTrue(waitForToast(containing: "Sending", timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        if !conversationShows("quoted words", timeout: 2) { app.swipeUp() }
        snap("02-sent-formatted")
        XCTAssertTrue(conversationShows("quoted words", timeout: 3), "the quote is in the sent message")
        XCTAssertTrue(conversationShows("slanted", timeout: 3))
        XCTAssertTrue(conversationShows("first", timeout: 2), "the list items")
    }

    func testScheduleWithAPresetThenReschedulesCancelsUndoesAndSendsNow() {
        launch()
        beginReply(to: "q3")
        typeIntoBody("Later, then.")
        hideKeyboard()
        let options = element(MailID.send + ".options")
        if !options.isHittable { app.swipeUp() }
        options.tap()
        let later = element(MailID.composerSendLater)
        XCTAssertTrue(later.waitForExistence(timeout: 5))
        later.tap()
        XCTAssertTrue(element(MailID.timePicker).waitForExistence(timeout: 5), "the picker\n\(app.debugDescription)")
        snap("00-picker")
        let tomorrow = element(MailID.timePickerRow("tomorrow"))
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 3))
        note("tomorrow row: \(tomorrow.label)")
        tomorrow.tap()
        XCTAssertTrue(waitGone(element(MailID.timePicker), timeout: 3), "choosing closes the picker in the same frame (6.5.4)")
        let line = element(MailID.composerSchedule)
        XCTAssertTrue(line.waitForExistence(timeout: 3), "the read-back line")
        note("schedule line: \(line.label)")
        let schedule = button(MailID.send)
        XCTAssertEqual(schedule.label, "Schedule", "the button now says Schedule (6.3.6)")
        snap("01-scheduled-line")
        if !schedule.isHittable { app.swipeUp() }
        schedule.tap()
        XCTAssertTrue(waitForToast(containing: "Scheduled for", timeout: 5), "the toast")
        XCTAssertTrue(waitGone(body, timeout: 3))
        snap("02-after-schedule")
        XCTAssertTrue(revealScheduledBanner(), "the message's card says it is scheduled\n\(app.debugDescription)")
        snap("03-banner")

        show(place: "Scheduled")
        Thread.sleep(forTimeInterval: 0.6)
        snap("04-scheduled-place")
        XCTAssertTrue(row("q3").waitForExistence(timeout: 5), "it is listed in Scheduled: \(visibleRowKeys())")
        row("q3").tap()
        Thread.sleep(forTimeInterval: 0.8)
        snap("05-scheduled-opened")
        XCTAssertTrue(revealScheduledBanner(), "the conversation with its scheduled card\n\(app.debugDescription)")

        element(MailID.scheduledReschedule).tap()
        let field = app.textFields[MailID.timePickerField].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the picker in the card")
        field.tap()
        field.typeText("fri 9")
        let typed = element(MailID.timePickerRow("typed"))
        XCTAssertTrue(typed.waitForExistence(timeout: 3), "the typed time is read: \(app.debugDescription)")
        note("typed 'fri 9' reads as: \(typed.label)")
        snap("06-typed-fri-9")
        typed.tap()
        XCTAssertTrue(waitForToast(containing: "Rescheduled for", timeout: 5), "rescheduled")
        snap("07-rescheduled")
        XCTAssertTrue(revealScheduledBanner())
        let confirmation = app.buttons["Dismiss"].firstMatch
        if confirmation.exists { confirmation.tap() }
        XCTAssertTrue(element(MailID.scheduledCancel).isHittable)
        element(MailID.scheduledCancel).tap()
        XCTAssertTrue(waitForToast(containing: "Back to a draft", timeout: 5))
        let marked = hasPane || element(MailID.draftMarker).waitForExistence(timeout: 2) || body.exists
        XCTAssertTrue(undoButton.waitForExistence(timeout: 2), "Undo is on the toast")
        undoButton.tap()
        snap("08-cancelled-then-undo")
        XCTAssertTrue(marked, "a draft again")
        if hasPane {
            XCTAssertTrue(row("q3").waitForExistence(timeout: 8), "Undo schedules it again: \(visibleRowKeys())")
            row("q3").tap()
            Thread.sleep(forTimeInterval: 0.8)
        }
        XCTAssertTrue(revealScheduledBanner(), "Undo schedules it again\n\(app.debugDescription)")
        snap("09-undo-cancel")
        element(MailID.scheduledSendNow).tap()
        XCTAssertTrue(waitForToast(containing: "Sending", timeout: 5), "Send now goes through the ordinary hold")
        snap("10-send-now")
    }

    func testTypedTimesAreReadBack() {
        launch(open: "q3", state: "picker")
        let field = app.textFields[MailID.timePickerField].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        var readings: [String: String] = [:]
        for phrase in ["tomorrow 8am", "fri 9", "in 2 hours", "nonsense words", "8am", "yesterday"] {
            field.tap()
            field.press(forDuration: 1.0)
            let all = app.menuItems["Select All"]
            if all.waitForExistence(timeout: 2) { all.tap() } else { app.typeKey("a", modifierFlags: .command) }
            field.typeText(phrase)
            Thread.sleep(forTimeInterval: 0.5)
            let typed = element(MailID.timePickerRow("typed"))
            let past = element(MailID.timePickerPast)
            readings[phrase] = typed.exists ? typed.label : (past.exists ? "PAST" : "not a time")
            snap("typed-\(phrase.replacingOccurrences(of: " ", with: "-"))")
        }
        note("typed times: \(readings)")
        XCTAssertNotEqual(readings["tomorrow 8am"], "not a time")
        XCTAssertNotEqual(readings["fri 9"], "not a time")
        XCTAssertNotEqual(readings["in 2 hours"], "not a time")
        XCTAssertEqual(readings["nonsense words"], "not a time", "words that are not a time show nothing (6.5.2)")
    }

    func testTheLateState() {
        launch(open: "q3", state: "late")
        XCTAssertTrue(element(MailID.scheduledBanner).waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(revealScheduledBanner(), "the late card is reachable\n\(app.debugDescription)")
        snap("00-late")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Not sent yet'")).firstMatch.exists, "the late words (7.7)")
        for id in [MailID.scheduledSendNow, MailID.scheduledKeep, MailID.scheduledReschedule, MailID.scheduledEdit] {
            XCTAssertTrue(element(id).exists, "\(id) offered")
        }
        element(MailID.scheduledKeep).tap()
        XCTAssertTrue(waitForToast(containing: "Kept as a draft", timeout: 5))
        snap("01-kept")
        show(place: "Drafts")
        let draftRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", MailID.list + ".row.draft-row:")).firstMatch
        XCTAssertTrue(draftRow.waitForExistence(timeout: 5), "the draft is in Drafts: \(visibleRowKeys())")
        snap("02-drafts")
    }
}

final class MobileMessagesInteractionTests: XCTestCase {
    func testDefaultInboxUsesMailNavigation() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BANANA_MIXED_INBOX_REVIEW"] == "1", "Requires the local Messages review app")
        let app = XCUIApplication(bundleIdentifier: "org.example.banana.messages.panelreview")
        app.launchArguments = ["--ui-preview", "--tab", "mail", "--mail-fixtures", "--disable-icloud", "--mail-open", "q3"]
        app.launch()
        let back = app.buttons[MailID.back]
        XCTAssertTrue(back.waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons.matching(identifier: MailID.back).count, 1)
        XCTAssertFalse(app.navigationBars.buttons["Back"].exists)
        capture("Default mail reader")
        back.tap()
        XCTAssertTrue(app.descendants(matching: .any)[MailID.list].firstMatch.waitForExistence(timeout: 5))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func reviewApp() throws -> XCUIApplication {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BANANA_MIXED_INBOX_REVIEW"] == "1", "Requires the seeded local Messages review app")
        let app = XCUIApplication(bundleIdentifier: "org.example.banana.messages.panelreview")
        continueAfterFailure = false
        return app
    }

    private func open(_ app: XCUIApplication, _ route: String, _ key: String) {
        app.launchArguments = ["--ui-preview", "--tab", "mail", "--mail-fixtures", "--disable-icloud", route, key]
        app.launch()
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 15))
        XCTAssertTrue(element.isHittable)
        element.tap()
    }

    func testAnOpenChatHasNoSearchFieldBelowItsMessageEntry() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", "1@g.us")
        let back = app.buttons[MailID.back]
        XCTAssertTrue(back.waitForExistence(timeout: 15))
        XCTAssertFalse(app.textFields["shell.field"].exists)
        XCTAssertFalse(app.buttons["shell.switcher"].exists)
        capture("WhatsApp chat without the search field")
        tap(back)
        XCTAssertTrue(app.textFields["shell.field"].waitForExistence(timeout: 5))
        capture("Inbox with the search field back")
    }

    func testGroupSenderOpensContactCard() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", "1@g.us")
        tap(app.buttons["whatsapp.sender.0"])
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 5))
        capture("WhatsApp sender card")
        tap(app.buttons["sheet.close"].firstMatch)
    }

    private static let busyGroup = "2@g.us"
    private static let busyLatest = "busy-095"

    private func bubble(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)["whatsapp.bubble." + id].firstMatch
    }

    private func reader(_ app: XCUIApplication) -> XCUIElement {
        app.scrollViews.containing(NSPredicate(format: "identifier BEGINSWITH 'whatsapp.bubble.'")).firstMatch
    }

    private func waitForFixturePhotos(_ app: XCUIApplication) {
        let waiting = app.buttons.matching(NSPredicate(format: "label ENDSWITH '.jpg' OR label == 'Retry attachment'"))
        XCTAssertTrue(waitUntil(timeout: 30) { waiting.count == 0 }, "the fixture photos never loaded")
    }

    private func assertStaysShown(_ message: XCUIElement, in reader: XCUIElement, atBottom: Bool, while seconds: TimeInterval, _ name: String) {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            let shown = message.frame, view = reader.frame
            XCTAssertGreaterThanOrEqual(shown.minY, view.minY - 1, "\(name) scrolled above the reader: \(shown) in \(view)")
            XCTAssertLessThanOrEqual(shown.maxY, view.maxY + 1, "\(name) slid below the reader: \(shown) in \(view)")
            if atBottom { XCTAssertLessThan(view.maxY - shown.maxY, 40, "\(name) is not the last thing shown: \(shown) in \(view)") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        } while Date() < end
    }

    func testABusyGroupOpensAtItsLatestMessageAndStaysThereWhileItSettles() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.busyGroup)
        let latest = bubble(app, Self.busyLatest)
        XCTAssertTrue(latest.waitForExistence(timeout: 15))
        let view = reader(app)
        XCTAssertTrue(view.exists)
        waitForFixturePhotos(app)
        assertStaysShown(latest, in: view, atBottom: true, while: 3, "The latest message")
        capture("Busy group after its photos and portraits settle")
    }

    func testAChatOpenedAtAMessageStaysThereWhileTheChatSettles() throws {
        let app = try reviewApp()
        app.launchArguments = ["--ui-preview", "--tab", "mail", "--mail-fixtures", "--disable-icloud",
                               "--messages-open-chat", Self.busyGroup, "--messages-open-message", "busy-041"]
        app.launch()
        let found = bubble(app, "busy-041")
        XCTAssertTrue(found.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Jump to latest"].waitForExistence(timeout: 5))
        let view = reader(app)
        waitForFixturePhotos(app)
        assertStaysShown(found, in: view, atBottom: false, while: 3, "The message the chat opened at")
        capture("A chat opened at a message")
        tap(app.buttons["Jump to latest"])
        assertStaysShown(bubble(app, Self.busyLatest), in: view, atBottom: true, while: 2, "The latest message after Jump to latest")
    }

    func testSwipesOnAPhotoScrollOrReplyWithoutOpeningIt() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.busyGroup)
        let photo = bubble(app, "busy-092")
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        waitForFixturePhotos(app)
        let before = photo.frame
        let middle = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 110, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.05)
        XCTAssertTrue(app.staticTexts["Replying to Lena Park"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(photo.isHittable, "Swiping to reply opened the photo")
        let again = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let start = photo.frame.minY
        again.press(forDuration: 0.05, thenDragTo: again.withOffset(CGVector(dx: 0, dy: 160)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertGreaterThan(photo.frame.minY, start + 80, "A vertical swipe on the photo did not scroll the chat from \(before)")
        XCTAssertTrue(photo.isHittable, "Scrolling from the photo opened it")
        capture("Swiping on a photo")
    }

    func testEarlierMessagesKeepTheFirstShownMessageInPlace() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.busyGroup)
        XCTAssertTrue(bubble(app, Self.busyLatest).waitForExistence(timeout: 15))
        waitForFixturePhotos(app)
        let view = reader(app)
        let first = bubble(app, "busy-021")
        for _ in 0..<40 where !(first.exists && first.isHittable) { view.swipeDown() }
        XCTAssertTrue(first.isHittable)
        let previous = bubble(app, "busy-020")
        for _ in 0..<5 where !previous.exists {
            let middle = view.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 60)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(previous.waitForExistence(timeout: 10))
        assertStaysShown(first, in: view, atBottom: false, while: 2, "The first message shown before the earlier page loaded")
        let oldest = bubble(app, "busy-000")
        for _ in 0..<20 where !(oldest.exists && oldest.isHittable) { view.swipeDown() }
        XCTAssertTrue(oldest.isHittable)
        capture("Earlier messages loaded above the first shown message")
    }

    private static let unreadGroup = "3@g.us"
    private static let recentGroup = "4@g.us"

    private func unreadBand(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["whatsapp.unread"].firstMatch
    }

    private func assertBand(_ band: XCUIElement, below earlier: XCUIElement, above first: XCUIElement, _ name: String) {
        XCTAssertLessThanOrEqual(earlier.frame.maxY, band.frame.minY + 1, "\(name): the band is above the last read message")
        XCTAssertLessThanOrEqual(band.frame.maxY, first.frame.minY + 1, "\(name): the band is below the first unread message")
    }

    func testALongUnreadRunOpensAtItsBandAndKeepsItInPlaceWhilePhotosLoad() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.unreadGroup)
        let band = unreadBand(app)
        XCTAssertTrue(band.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(band.label, "10 unread messages")
        let first = bubble(app, "unread-026")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let view = reader(app)
        waitForFixturePhotos(app)
        assertStaysShown(band, in: view, atBottom: false, while: 3, "The unread band")
        assertBand(band, below: bubble(app, "unread-025"), above: first, "Long run")
        XCTAssertLessThan(band.frame.minY - view.frame.minY, view.frame.height * 0.35, "The band is not near the top: \(band.frame) in \(view.frame)")
        XCTAssertGreaterThan(bubble(app, "unread-025").frame.maxY, view.frame.minY, "No read message shows above the band")
        let latest = bubble(app, "unread-039")
        XCTAssertTrue(!latest.exists || latest.frame.minY > view.frame.maxY, "The chat opened at its latest message")
        capture("A long unread run opens at its band")
    }

    func testAShortUnreadRunKeepsItsBandUntilTheChatIsReopenedRead() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.recentGroup)
        let band = unreadBand(app)
        XCTAssertTrue(band.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(band.label, "2 unread messages")
        let latest = bubble(app, "recent-023")
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        let view = reader(app)
        assertStaysShown(latest, in: view, atBottom: true, while: 2, "The latest message")
        assertBand(band, below: bubble(app, "recent-021"), above: bubble(app, "recent-022"), "Short run")
        capture("A short unread run keeps the latest message at the bottom")
        assertStaysShown(band, in: view, atBottom: false, while: 5, "The band after the chat is read")

        app.terminate()
        open(app, "--messages-open-chat", Self.recentGroup)
        XCTAssertTrue(bubble(app, "recent-023").waitForExistence(timeout: 15))
        XCTAssertFalse(waitUntil(timeout: 4) { self.unreadBand(app).exists }, "A read chat opened with a band")
    }

    func testAGroupMemberCardMessagesThemAndOffersToSaveTheirNumber() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.busyGroup)
        tap(app.buttons["whatsapp.sender." + Self.busyLatest])
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["+15550100106"].exists)
        tap(app.buttons["contact.card.addToContacts"])
        let create = app.descendants(matching: .any)["Create New Contact"].firstMatch
        let existing = app.descendants(matching: .any)["Add to Existing Contact"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 10) && create.isHittable, app.debugDescription)
        XCTAssertTrue(existing.waitForExistence(timeout: 5) && existing.isHittable, app.debugDescription)
        capture("Adding a group member to Contacts")
        tap(app.navigationBars["Add to Contacts"].buttons.firstMatch)
        capture("Group member card")
        tap(app.buttons["contact.card.message"])
        XCTAssertTrue(app.navigationBars["Contact"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Tariq Bell"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 10) { !self.bubble(app, Self.busyLatest).exists })
        capture("A new chat with a group member")
    }

    func testSavingAGroupMemberReturnsToTheirCard() throws {
        let store = CNContactStore()
        try XCTSkipUnless(CNContactStore.authorizationStatus(for: .contacts) == .authorized,
                          "Grant the test runner Contacts access: this test deletes the contact it saves")
        func removeSaved() throws {
            let keys = [CNContactPhoneNumbersKey] as [CNKeyDescriptor]
            let saved = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: "Tariq Bell"), keysToFetch: keys)
                .filter { $0.phoneNumbers.contains { $0.value.stringValue.filter(\.isNumber).hasSuffix("15550100106") } }
            guard !saved.isEmpty else { return }
            let request = CNSaveRequest()
            for contact in saved { request.delete(contact.mutableCopy() as! CNMutableContact) }
            try store.execute(request)
        }
        try removeSaved()
        addTeardownBlock { try? removeSaved() }
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.busyGroup)
        tap(app.buttons["whatsapp.sender." + Self.busyLatest])
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 5))
        tap(app.buttons["contact.card.addToContacts"])
        tap(app.descendants(matching: .any)["Create New Contact"].firstMatch)
        tap(app.buttons["Done"].firstMatch)
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["contact.card.message"].exists)
        XCTAssertFalse(app.buttons["contact.card.addToContacts"].exists)
        capture("A group member's card after saving them")
    }

    func testAGroupMemberKnownOnlyByALinkedIdentityCanBeMessagedButNotSaved() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", Self.busyGroup)
        tap(app.buttons["whatsapp.sender.busy-093"])
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["contact.card.message"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["contact.card.addToContacts"].exists)
        capture("Group member known only by a linked identity")
        tap(app.buttons["contact.card.message"])
        XCTAssertTrue(app.navigationBars["Contact"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Omar Aziz"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 10) { !self.bubble(app, Self.busyLatest).exists })
        capture("A new chat with a member known by a linked identity")
    }

    func testAChatsMoreMenuReportsAProblemWithTheConversation() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", "1@g.us")
        XCTAssertTrue(app.buttons["whatsapp.sender.0"].waitForExistence(timeout: 15))
        tap(app.buttons.matching(NSPredicate(format: "label == 'More'")).firstMatch)
        capture("WhatsApp chat More menu")
        tap(app.buttons["report.problem"].firstMatch)
        XCTAssertTrue(app.staticTexts["Conversation details"].waitForExistence(timeout: 6), app.debugDescription)
        capture("Report a Problem from a WhatsApp chat")
        tap(app.buttons["report.cancel"])
    }

    private func reactionChoice(_ app: XCUIApplication, _ emoji: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ OR label == %@", "whatsapp.react." + emoji, emoji))
            .firstMatch
    }

    private func clearReaction(_ app: XCUIApplication, on bubble: XCUIElement) {
        let pill = app.buttons["whatsapp.reactions"].firstMatch
        guard pill.waitForExistence(timeout: 2) else { return }
        tap(pill)
        tap(app.buttons["whatsapp.reactors.mine"].firstMatch)
        XCTAssertTrue(waitUntil(timeout: 5) { !pill.exists })
        let dismiss = app.buttons["Dismiss"].firstMatch
        if dismiss.waitForExistence(timeout: 20) { dismiss.tap() }
    }

    func testHoldingAMessageReactsAtOnceAndAFailedReactionOffersRetry() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", "1@g.us")
        let bubble = app.descendants(matching: .any)["whatsapp.bubble.0"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 15))
        clearReaction(app, on: bubble)
        bubble.press(forDuration: 1.0)
        let heart = reactionChoice(app, "❤️")
        XCTAssertTrue(heart.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(reactionChoice(app, "👍").exists)
        XCTAssertTrue(app.buttons["whatsapp.react.more"].firstMatch.exists || app.buttons["More Reactions"].firstMatch.exists)
        XCTAssertTrue(app.buttons["whatsapp.copy"].firstMatch.exists)
        capture("Holding a WhatsApp message")
        heart.tap()
        let pill = app.buttons["whatsapp.reactions"].firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 2), "the reaction didn't show at once")
        XCTAssertTrue(pill.label.contains("yours ❤️"), pill.label)
        capture("A reaction shown before WhatsApp confirms it")
        let retry = app.buttons["whatsapp.reaction.retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 30), "an undelivered reaction offers no Retry: \(app.debugDescription)")
        XCTAssertTrue(pill.exists, "a failed reaction stops showing")
        capture("A reaction WhatsApp didn't take")
        tap(retry)
        XCTAssertTrue(pill.label.contains("yours ❤️"))
        app.terminate()
        open(app, "--messages-open-chat", "1@g.us")
        XCTAssertTrue(app.buttons["whatsapp.reactions"].firstMatch.waitForExistence(timeout: 15), "the reaction didn't outlive a relaunch")
        clearReaction(app, on: bubble)
    }

    func testDoubleTappingAMessageOffersTheReactionBar() throws {
        let app = try reviewApp()
        open(app, "--messages-open-chat", "1@g.us")
        let bubble = app.descendants(matching: .any)["whatsapp.bubble.0"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 15))
        clearReaction(app, on: bubble)
        bubble.doubleTap()
        let bar = app.descendants(matching: .any)["whatsapp.reactionBar"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
        capture("Double-tapping a WhatsApp message")
        tap(app.buttons["whatsapp.bar.👍"].firstMatch)
        let pill = app.buttons["whatsapp.reactions"].firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 2))
        XCTAssertTrue(pill.label.contains("yours 👍"), pill.label)
        clearReaction(app, on: bubble)
        XCTAssertFalse(pill.exists)
    }

    func testSendAndDoneAdvancesMixedInbox() throws {
        let app = try reviewApp()
        open(app, "--mail-open", "q3")
        tap(app.buttons["mail.sender.q3~3"])
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 5))
        tap(app.buttons["contact.card.messageDetails"])
        XCTAssertTrue(app.descendants(matching: .any)["mail.details.sheet"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["mail.details.close"])
        tap(app.buttons["mail.reader.more"])
        tap(app.buttons["Reply to all"])
        let body = app.textViews[MailID.composerBody]
        tap(body)
        body.typeText("Fixture reply")
        XCTAssertFalse(app.switches[MailID.archiveOnSend].firstMatch.exists)
        let done = app.buttons[MailID.send]
        XCTAssertEqual(done.label, "Send and archive")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let keyboardIsVisible = NSPredicate { _, _ in
            keyboard.frame.intersection(app.frame).height > 100
        }
        expectation(for: keyboardIsVisible, evaluatedWith: keyboard)
        waitForExpectations(timeout: 5)
        XCTAssertLessThanOrEqual(done.frame.maxY, keyboard.frame.minY + 1)
        capture("Send and Done above keyboard")
        tap(done)
        XCTAssertTrue(body.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["mail.reader.more"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["mail.sender.q3~3"].exists)
    }

    func testInboxRowAvatarOpensConversationAndConversationAvatarOpensContactCard() throws {
        let app = try reviewApp()
        app.launchArguments = ["--ui-preview", "--tab", "mail", "--mail-fixtures", "--messages-lanes", "--disable-icloud"]
        app.launch()
        let emailRow = app.descendants(matching: .any)[MailID.row("q3")].firstMatch
        XCTAssertTrue(emailRow.waitForExistence(timeout: 15))
        emailRow.coordinate(withNormalizedOffset: CGVector(dx: 0.095, dy: 0.35)).tap()
        XCTAssertTrue(app.buttons["mail.avatar.q3~3"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Contact"].exists)
        tap(app.buttons["mail.avatar.q3~3"])
        XCTAssertTrue(app.navigationBars["Contact"].waitForExistence(timeout: 5))
        tap(app.buttons["sheet.close"].firstMatch)
        if app.buttons[MailID.back].exists { tap(app.buttons[MailID.back]) }
        let whatsAppRow = app.descendants(matching: .any)[MailID.row("1@g.us")].firstMatch
        XCTAssertTrue(whatsAppRow.waitForExistence(timeout: 10))
        whatsAppRow.coordinate(withNormalizedOffset: CGVector(dx: 0.095, dy: 0.35)).tap()
        XCTAssertTrue(app.buttons["whatsapp.sender.0"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Contact"].exists)
    }

    func testTheEndOfTheInboxSaysHistoryIsStillBackfilling() throws {
        let app = try reviewApp()
        app.launchArguments = ["--ui-preview", "--tab", "mail", "--mail-fixtures", "--messages-lanes", "--disable-icloud", "--messages-backfilling"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)[MailID.row("1@g.us")].firstMatch.waitForExistence(timeout: 15))
        let line = app.staticTexts["Backfilling, about 4 min left"]
        for _ in 0..<12 where !line.exists { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        for _ in 0..<2 { app.swipeUp() }
        let search = app.textFields["shell.field"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let clearOfTheBar = NSPredicate { _, _ in line.frame.maxY <= search.frame.minY }
        expectation(for: clearOfTheBar, evaluatedWith: line)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.staticTexts["No more mail"].exists)
        capture("Backfilling at the end of the inbox")
    }

}
