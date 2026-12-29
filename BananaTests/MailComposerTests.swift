#if DEBUG || MAIL_FIXTURES
import XCTest
import Combine
import SwiftUI

@MainActor
final class MailComposerTests: XCTestCase {

    private let account = MailFixtureConversations.account

    private func id(_ key: String) -> MailConversationID {
        MailConversationID(account: account, thread: key)
    }

    @MainActor
    private final class Harness {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var source: MailFixtureSource!
        var toasts: [MailToast] = []
        var toastUndo: (@MainActor () -> Void)?
        var timers: [(delay: TimeInterval, work: @MainActor () -> Void, cancelled: Bool)] = []
        var session: MailSession!

        init(allowsTarget: @escaping @MainActor (MailTarget) -> Bool = { _ in true }) {
            source = MailFixtureSource(clock: { [unowned self] in self.now })
            session = MailSession(
                source: source, now: source.now, deviceName: "Mac",
                timers: MailTimers { [unowned self] delay, work in
                    self.timers.append((delay, work, false))
                    let index = self.timers.count - 1
                    return { self.timers[index].cancelled = true }
                },
                clock: { [unowned self] in self.now },
                allowsTarget: allowsTarget,
                present: { [unowned self] toast, undo in
                    self.toasts.append(toast)
                    self.toastUndo = undo
                })
            session.enter()
        }

        var shown: [String] { session.model.rows.map(\.id.thread) }
        var composer: MailComposerModel? { session.composer }

        @discardableResult
        func press(_ key: Character, shift: Bool = false) -> Bool {
            session.handle(.character(Character(key.lowercased())), shift: shift,
                           typed: shift ? key.uppercased() : String(key))
        }

        func type(_ text: String) {
            for character in text { press(character, shift: character.isUppercase) }
        }

        func fire(after delay: TimeInterval) {
            guard let index = timers.firstIndex(where: { $0.delay == delay && !$0.cancelled }) else { return }
            timers[index].cancelled = true
            timers[index].work()
        }

        func reply() async -> MailComposerModel {
            press("r")
            let composer = self.composer!
            await composer.waitForDraft()
            return composer
        }

        func conversation(_ key: String) async -> MailConversation? {
            await source.conversation(MailConversationID(account: MailFixtureConversations.account, thread: key))
        }
    }

    func testForeignDraftHandoffPreservesOriginalSnapshot() async throws {
        let h = Harness()
        var draft = await h.source.newDraft(.new(account: nil))
        draft.format = .foreign; draft.subject = "From Gmail"
        draft.body = MailText(blocks: [MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "Original", link: nil)])])
        h.source.save(draft)
        h.session.begin(.continuing(draft.id))
        let composer = try XCTUnwrap(h.composer); await composer.waitForDraft()
        XCTAssertTrue(composer.isForeign)
        composer.subject = "Stale callback"; composer.body = "Do not send this"
        XCTAssertEqual(composer.currentDraft()?.subject, "From Gmail")
        XCTAssertEqual(composer.currentDraft()?.body, draft.body)
    }

    func testGmailRefreshReplacesOnlyACleanEditorAndAcksOnlyTheSavedEdit() async throws {
        let h = Harness()
        var draft = await h.source.newDraft(.new(account: nil))
        draft.conversation = .init(account: draft.account, thread: "provider-thread")
        draft.subject = "Saved in Gmail"
        draft.body = MailRichText.text(AttributedString("First Gmail version"))
        draft.syncState = .gmail
        h.source.save(draft)
        h.session.begin(.continuing(draft.id))
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        XCTAssertEqual(composer.syncStatusTitle, "Saved to Gmail")
        XCTAssertNil(composer.host)

        draft.body = MailRichText.text(AttributedString("New Gmail version"))
        draft.editToken = "gmail-version-2"
        composer.refreshCleanDraft(draft)
        XCTAssertEqual(composer.body, "New Gmail version")
        composer.rich = AttributedString("Unsent local edits")
        draft.body = MailRichText.text(AttributedString("Another Gmail version"))
        draft.editToken = "gmail-version-3"
        composer.refreshCleanDraft(draft)
        XCTAssertEqual(composer.body, "Unsent local edits")
        XCTAssertNil(composer.syncStatusTitle)

        h.now += 1
        composer.flush()
        composer.updateSyncState(.gmail, for: draft.id, editedAt: draft.editedAt)
        XCTAssertNil(composer.syncStatusTitle)
        composer.updateSyncState(.local, for: draft.id, editedAt: h.now)
        XCTAssertEqual(composer.syncStatusTitle, "Saved on this device")
        composer.updateSyncState(.gmail, for: draft.id, editedAt: h.now)
        XCTAssertEqual(composer.syncStatusTitle, "Saved to Gmail")
    }

    func testRichEditKeepsLatestDraftWithoutReenteringEditorCallback() async throws {
        let h = Harness()
        let composer = await h.reply()
        await Task.yield()
        var insideEditorCallback = false
        var reentered = false
        let notified = expectation(description: "Deferred rich text notification")
        notified.assertForOverFulfill = false
        let observer = composer.objectWillChange.sink {
            if insideEditorCallback { reentered = true }
            notified.fulfill()
        }
        insideEditorCallback = true
        composer.rich = AttributedString("latest typed text")
        XCTAssertEqual(composer.body, "latest typed text")
        XCTAssertEqual(MailPlainText.string(try XCTUnwrap(composer.currentDraft()).body), "latest typed text")
        insideEditorCallback = false
        composer.flush()
        await fulfillment(of: [notified], timeout: 1)
        XCTAssertFalse(reentered)
        withExtendedLifetime(observer) {}
    }

    private func conversationOf(_ h: Harness, _ key: String) async throws -> MailConversation {
        let conversation = await h.conversation(key)
        return try XCTUnwrap(conversation)
    }

    private func lastMessage(_ h: Harness, _ key: String) async throws -> MailMessage {
        let conversation = try await conversationOf(h, key)
        return try XCTUnwrap(conversation.messages.last)
    }

    func testRInTheListOpensTheConversationWithAReplyAddressedToTheSender() async throws {
        let h = Harness()
        let composer = await h.reply()
        XCTAssertEqual(h.session.openConversation, id("q3"), "T38: it opens with the composer open")
        XCTAssertEqual(composer.host, id("q3"))
        XCTAssertEqual(composer.title, "Reply")
        XCTAssertEqual(composer.to.map(\.address), ["sam@lee.example"])
        XCTAssertEqual(composer.cc, [])
        XCTAssertEqual(composer.subject, "Re: Q3 numbers before Thursday")
        XCTAssertEqual(composer.body, "")
        XCTAssertTrue(composer.isReady)
        let quote = try XCTUnwrap(composer.quote)
        XCTAssertTrue(quote.attribution.hasPrefix("On "), quote.attribution)
        XCTAssertTrue(quote.attribution.hasSuffix("Sam Lee wrote:"), quote.attribution)
    }

    func testSendActionNamesMatchTheActualArchiveChoiceAndSchedulingDoesNotResetIt() async {
        let h = Harness()
        let reply = await h.reply()
        for archive in [false, true] {
            h.session.navigation.setArchiveOnSend(archive, persist: false)
            let action = h.session.sendPresentation(reply)
            XCTAssertTrue(action.offersArchive)
            XCTAssertEqual(action.archives, h.session.sendWillArchive(reply))
            XCTAssertEqual(action.buttonTitle, "Send")
            XCTAssertEqual(action.actionTitle, archive ? "Send and archive" : "Send")
            reply.schedule = .distantFuture
            let later = h.session.sendPresentation(reply)
            XCTAssertEqual(later.actionTitle, MailScheduleCopy.schedule)
            XCTAssertFalse(later.archives)
            XCTAssertFalse(later.offersArchive)
            XCTAssertEqual(h.session.navigation.archiveOnSend, archive)
            reply.schedule = nil
            XCTAssertEqual(h.session.sendPresentation(reply), action)
        }
        XCTAssertTrue(h.composer === reply)
    }

    func testFoldingAndUnfoldingReusesTheReaderAndTheWholeReplyWithoutChangingPreferences() async throws {
        let h = Harness()
        let composer = await h.reply()
        let reader = try XCTUnwrap(h.session.navigation.reader)
        reader.scrollOffset = 376
        composer.body = "Keep this unfinished"
        let attachment = MailDraftAttachment(id: "file", name: "plan.pdf", bytes: 16, file: nil, isExecutable: false)
        composer.files.adopt([attachment])
        let caret = AttributedTextSelection(insertionPoint: composer.rich.startIndex)
        composer.format.bodySelection = caret
        composer.focusLanded(on: .body)
        composer.hasFocus = true
        let recipients = composer.to
        let preference = h.session.navigation.showsPane
        for width in [660.0, 659, 908, 659] {
            let layout = MailArrangement.choose(width: width, controlColumn: false)
            h.session.resizeReadingPane(visible: layout.showsPane)
            let active = layout.showsPane ? h.session.pane.reader : h.session.navigation.reader
            XCTAssertTrue(active === reader)
            XCTAssertEqual(active?.scrollOffset, 376)
            XCTAssertEqual(h.session.model.open?.id, layout.showsPane ? nil : reader.id)
            XCTAssertEqual(h.session.model.cursor, reader.id)
            XCTAssertTrue(h.composer === composer)
            XCTAssertEqual(h.composer?.files.items, [attachment])
            XCTAssertEqual(h.composer?.format.bodySelection, caret)
            XCTAssertEqual(h.composer?.focusRequest?.field, .body)
            XCTAssertEqual(h.composer?.to, recipients)
            XCTAssertEqual(h.composer?.body, "Keep this unfinished")
            XCTAssertEqual(h.session.navigation.showsPane, preference)
        }
    }

    func testShrinkingAnAutomaticPreviewLeavesTheListVisible() {
        let h = Harness()
        h.session.resizeReadingPane(visible: true)
        XCTAssertNotNil(h.session.pane.reader)
        h.session.resizeReadingPane(visible: false)
        XCTAssertNil(h.session.navigation.reader)
        XCTAssertNil(h.session.model.open)
    }

    func testWithAPaneShowingRRepliesToTheConversationItShowsAndOpensNothing() async {
        let h = Harness()
        h.session.setPaneVisible(true)
        _ = h.press("j")
        let cursor = h.session.model.cursor
        let composer = await h.reply()
        XCTAssertNil(h.session.openConversation, "the pane has it: there is nothing to open")
        XCTAssertEqual(composer.host, cursor)
    }

    func testReturnInAnOpenConversationRepliesToAllWithoutHimself() async {
        let h = Harness()
        h.session.open(id("q3"))
        XCTAssertTrue(h.session.handle(.returnKey))
        let composer = h.composer!
        await composer.waitForDraft()
        XCTAssertEqual(composer.title, "Reply to all")
        XCTAssertEqual(composer.to.map(\.address), ["sam@lee.example", "jane@parkdesign.example"])
        XCTAssertFalse(composer.to.contains { $0.isMe })
        XCTAssertEqual(composer.subject, "Re: Q3 numbers before Thursday")
    }

    func testFForwardsWithNobodyToAndAnotherSubject() async {
        let h = Harness()
        h.press("f")
        let composer = h.composer!
        await composer.waitForDraft()
        XCTAssertEqual(composer.title, "Forward")
        XCTAssertEqual(composer.to, [])
        XCTAssertEqual(composer.subject, "Fwd: Q3 numbers before Thursday")
        XCTAssertTrue(composer.quote?.attribution.contains("Forwarded message") == true)
        XCTAssertTrue(composer.canSendAndDone)
    }

    func testCOpensANewMessageWithNobodyAndNoSubject() async {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        XCTAssertEqual(composer.title, "New message")
        XCTAssertNil(composer.host)
        XCTAssertEqual(composer.to, [])
        XCTAssertEqual(composer.subject, "")
        XCTAssertNil(composer.quote)
        XCTAssertFalse(composer.canSendAndDone, "there is no conversation for it to be Done in")
        XCTAssertEqual(composer.focusRequest?.field, .to, "a new message starts in To")
    }

    func testTheCardIsThereBeforeTheDraftIs() {
        let h = Harness()
        h.press("r")
        let composer = h.composer
        XCTAssertNotNil(composer, "drawn in the frame after the key")
        XCTAssertEqual(composer?.isReady, false, "the draft arrives a moment after")
        XCTAssertEqual(composer?.focusRequest?.field, .body)
    }

    func testAKeptReplyIsTheOneARComesBackTo() async {
        let h = Harness()
        let first = await h.reply()
        h.session.composer?.focusLanded(on: .body)
        first.body = "Half a thought"
        h.session.closeComposer()
        let again = await h.reply()
        XCTAssertEqual(again.draftID, first.draftID, "the draft he began, not a second one")
        XCTAssertEqual(again.body, "Half a thought", "he continues where he was")
    }

    func testReplyToAnEarlierMessageKeepsThatTargetWhenSwitchingReplyStyle() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        let conversation = try XCTUnwrap(loaded)
        let message = try XCTUnwrap(conversation.messages.first)
        XCTAssertNotEqual(message.id, conversation.messages.last?.id)

        h.session.reply(.reply, to: message.id, in: conversation.id)
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        XCTAssertEqual(composer.currentDraft()?.replyToMessage, message.id)
        XCTAssertFalse(composer.isForeign)
        composer.switchReply(to: .replyAll)
        await composer.waitForSwitch()
        XCTAssertEqual(composer.currentDraft()?.replyToMessage, message.id)
        XCTAssertEqual(composer.replyStyle, .replyAll)
        let recipients = MailReplyRules.recipients(for: .replyAll(to: message.id), original: message, myAddresses: [account])
        XCTAssertEqual(Set(composer.to.map(\.address)), Set(recipients.to.map(\.address)))
    }

    func testAssistantEnvelopeUsesSelectedIncomingHeadersAndOnlyVisibleOutgoingRecipients() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        let thread = try XCTUnwrap(loaded)
        let selected = try XCTUnwrap(thread.messages.first)
        h.session.reply(.replyAll, to: selected.id, in: thread.id)
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        let hidden = "blind@example.org"
        composer.bcc = [.init(name: nil, address: hidden, isMe: false, isKnown: false, fromTheirMail: false)]
        let context = composer.assistantDraftContext
        XCTAssertEqual(context.selectedMessageID, selected.id)
        let envelope = context.envelope
        XCTAssertEqual(envelope.mode, .replyAll)
        XCTAssertEqual(envelope.from?.address, composer.from?.address)
        XCTAssertEqual(envelope.to.map(\.address), composer.to.map(\.address))
        XCTAssertEqual(envelope.cc.map(\.address), composer.cc.map(\.address))
        let header = try XCTUnwrap(envelope.selectedMessage)
        XCTAssertEqual(header.messageID, selected.id.message)
        XCTAssertEqual(header.threadID, thread.id.thread)
        XCTAssertEqual(header.account, thread.id.account)
        XCTAssertEqual(header.direction, .incoming)
        XCTAssertEqual(header.from.address, selected.from.address)
        XCTAssertEqual(header.to.map(\.address), selected.to.map(\.address))
        XCTAssertEqual(header.cc.map(\.address), selected.cc.map(\.address))
        let request = try MailDraftPrompt.request(instruction: "Reply", subject: "", quotedEmail: "", workingDraft: "", envelope: envelope)
        let payload = try JSONSerialization.data(withJSONObject: request)
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains(hidden))
    }

    func testRestoredAssistantEnvelopeKeepsOutgoingDirectionAndDoesNotGuessALegacyTarget() async throws {
        let h = Harness()
        let loaded = await h.conversation("me-newest")
        let thread = try XCTUnwrap(loaded)
        let selected = try XCTUnwrap(thread.messages.last)
        XCTAssertTrue(selected.isMine)
        var draft = await h.source.newDraft(.reply(to: selected.id))
        h.session.begin(.continuing(draft.id))
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        XCTAssertEqual(composer.assistantDraftContext.envelope.selectedMessage?.direction, .outgoing)
        XCTAssertEqual(composer.assistantDraftContext.envelope.selectedMessage?.messageID, selected.id.message)

        draft.replyToMessage = nil
        composer.replaceAfterResolution(draft)
        await composer.refreshReplyChoices()
        XCTAssertNil(composer.assistantDraftContext.selectedMessageID)
        XCTAssertNil(composer.assistantDraftContext.envelope.selectedMessage)
    }

    func testRestoredForwardUsesItsPersistedAnchorAndDropsAnAnchorFromAnotherAccount() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        let thread = try XCTUnwrap(loaded)
        let selected = try XCTUnwrap(thread.messages.first)
        let draft = await h.source.newDraft(.forward(selected.id))
        var snapshot = MailDraftRecord.Snapshot(draft)
        snapshot.replyToMessage = nil
        snapshot.forwardMessageID = selected.id.message
        let restored = snapshot.value
        XCTAssertEqual(restored.replyToMessage, selected.id)
        h.source.save(restored)
        h.session.begin(.continuing(restored.id))
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        XCTAssertEqual(composer.assistantDraftContext.envelope.mode, .forward)
        XCTAssertEqual(composer.assistantDraftContext.envelope.selectedMessage?.messageID, selected.id.message)

        var mismatched = restored
        mismatched.replyToMessage = MailMessageID(account: "other@example.org", message: selected.id.message)
        composer.replaceAfterResolution(mismatched)
        await composer.refreshReplyChoices()
        XCTAssertNil(composer.assistantDraftContext.selectedMessageID)
        XCTAssertNil(composer.assistantDraftContext.envelope.selectedMessage)
    }

    func testAutomaticReplyEligibilityChecksCurrentAuthoredRequestAndOwnership() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        var thread = try XCTUnwrap(loaded)
        var incoming = try XCTUnwrap(thread.messages.last)
        let owner = try XCTUnwrap(incoming.to.first(where: { $0.isMe }))
        incoming.to = [owner]
        incoming.isAutoSubmitted = false
        incoming.listName = nil
        thread.messages = [incoming]
        thread.inInbox = true
        thread.newestIsMine = false
        thread.unsubscribe = nil
        let request = "Could you resend the revised invoice?"
        func check(_ value: String, quoteStartsAt: Int? = nil, target: MailMessageID? = nil) -> MailAutomaticReplyEligibility.Decision {
            MailAutomaticReplyEligibility.assess(thread, ownerAddresses: [owner.address],
                body: .text(MailPlainText.text(value), quoteStartsAt: quoteStartsAt, notices: []), for: target ?? incoming.id)
        }
        XCTAssertEqual(check(request), .candidate(incoming.id))
        XCTAssertEqual(check(request, target: .init(account: "other@example.org", message: incoming.id.message)), .abstain)
        XCTAssertEqual(check("Thanks.\n" + request, quoteStartsAt: 1), .skip)
        XCTAssertEqual(check("Thanks.\nOn Tuesday someone wrote:\n" + request), .skip)
        XCTAssertEqual(check("Please let me know if you have any questions."), .skip)
        XCTAssertEqual(check("Would you like me to book it?"), .abstain)
        XCTAssertEqual(check(request + " Start your free trial today."), .skip)
        XCTAssertEqual(check("Everything is resolved."), .skip)
        XCTAssertEqual(MailAutomaticReplyEligibility.assess(thread, ownerAddresses: [owner.address]), .abstain)
        thread.messages[0].isAutoSubmitted = true
        XCTAssertEqual(check(request), .skip)
        thread.messages[0].isAutoSubmitted = nil
        XCTAssertEqual(check(request), .abstain)
        thread.messages[0] = incoming
        thread.messages[0].to = [incoming.from]
        thread.messages[0].cc = [owner]
        XCTAssertEqual(check(request), .abstain)
        thread.messages[0] = incoming
        thread.messages[0].to = [owner, MailPerson(name: "Noor Haddad", address: "noor@plan.example", isMe: false, isKnown: true, fromTheirMail: false)]
        XCTAssertEqual(check(request), .candidate(incoming.id), "one of several people asked")
        thread.messages[0] = incoming
        thread.inInbox = false
        XCTAssertEqual(check(request), .candidate(incoming.id), "archived after reading, still unanswered")
        thread.inInbox = true
        thread.messages[0] = incoming
        thread.draft = .init(raw: "someone-is-editing")
        XCTAssertEqual(check(request), .skip)
        thread.draft = nil
        thread.messages[0].isUnsentDraft = true
        XCTAssertEqual(check(request), .skip)
        thread.messages[0] = incoming
        thread.messages[0].isMine = true
        XCTAssertEqual(check(request), .skip)
    }

    func testAutomaticSemanticReviewRequiresLatestQuoteAndNeverAsksAModelToOverrideAnExistingDraft() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        var thread = try XCTUnwrap(loaded)
        var message = try XCTUnwrap(thread.messages.last)
        let owner = try XCTUnwrap(message.to.first(where: { $0.isMe }))
        message.to = [owner]
        message.isAutoSubmitted = false
        message.listName = nil
        thread.messages = [message]
        thread.unsubscribe = nil
        thread.inInbox = true
        thread.newestIsMine = false
        let sentence = "The session feed dropped three times when I shared the chart."
        let body = MailBody.text(MailPlainText.text(sentence), quoteStartsAt: nil, notices: [])
        var calls = 0
        func result(quote: String, selectedBody: MailBody? = nil) async throws -> MailAutomaticReplyEligibility.Decision {
            try await MailAutomaticReplyEligibility.decide(thread, ownerAddresses: [owner.address], body: selectedBody ?? body, for: message.id) { request in
                calls += 1
                XCTAssertEqual((request["tools"] as? [[String: Any]])?.count, 0)
                let contents = try JSONSerialization.data(withJSONObject: ["action": "draft", "quote": quote])
                let provider = try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": String(decoding: contents, as: UTF8.self)]]])
                return String(decoding: provider, as: UTF8.self)
            }
        }
        let supported = try await result(quote: sentence)
        XCTAssertEqual(supported, .candidate(message.id))
        let unsupported = try await result(quote: "a previous correspondent requested an update")
        XCTAssertEqual(unsupported, .abstain)
        for phrase in [
            "What is the PIN for your debit card?",
            "Check the attached statement. Which bank account number is listed?",
            "Your PIN, please.",
            "The verification code is required for delivery.",
            "Your IBAN?",
            "Your passport number, could you share it?",
            "For payment, we require your account number.",
            "Could you text the OTP from your phone?",
            "Please provide your password reset instructions and your password.",
            "Can you send me your passport number for the audit?",
            "Reply with the one-time code from your bank.",
            "What’s your social security number?",
            "Please share our private key.",
            "Can you confirm the card number and CVV?",
            "Where is the office? Also, please email your bank account details.",
            "Please provide the\nverification code.",
            "Do you prefer to approve the payment now?",
            "Which bank account works for you?",
            "Do you prefer tea or coffee? Can you share the order with our vendor?"
        ] {
            let other = MailBody.text(MailPlainText.text(phrase), quoteStartsAt: nil, notices: [])
            let callsBefore = calls
            let verdict = try await result(quote: phrase, selectedBody: other)
            XCTAssertEqual(verdict, .abstain, phrase)
            XCTAssertEqual(calls, callsBefore)
            XCTAssertFalse(MailAutomaticReplyEligibility.canRevalidate(thread, ownerAddresses: [owner.address],
                                                                        body: other, for: message.id))
        }
        for phrase in ["Can you send the password reset instructions?", "Can you share the password policy?",
                       "How can I reset my password?", "Where is the passport application form?",
                       "Can you confirm the order number?", "Where is the account recovery guide?"] {
            let other = MailBody.text(MailPlainText.text(phrase), quoteStartsAt: nil, notices: [])
            let verdict = try await result(quote: phrase, selectedBody: other)
            XCTAssertEqual(verdict, .candidate(message.id), phrase)
        }
        for risky in ["Can you approve the expense?", "Could you remind the vendor to complete the application?",
                      "The payment was received. Please let me know if you have questions."] {
            let riskyBody = MailBody.text(MailPlainText.text(risky), quoteStartsAt: nil, notices: [])
            XCTAssertFalse(MailAutomaticReplyEligibility.canRevalidate(thread, ownerAddresses: [owner.address],
                                                                       body: riskyBody, for: message.id))
        }
        for phrase in ["Which counter has the parcel?", "¿Dónde está el paquete?", "¿Llegó la caja?"] {
            let other = MailBody.text(MailPlainText.text(phrase), quoteStartsAt: nil, notices: [])
            let actual = try await result(quote: phrase, selectedBody: other)
            XCTAssertEqual(actual, .candidate(message.id))
            XCTAssertTrue(MailAutomaticReplyEligibility.canRevalidate(thread, ownerAddresses: [owner.address],
                                                                      body: other, for: message.id))
        }
        let mixedText = "Where is the pickup point? Let me know if you have questions."
        let mixed = MailBody.text(MailPlainText.text(mixedText), quoteStartsAt: nil, notices: [])
        let courtesyOnly = try await result(quote: "Let me know if you have questions.", selectedBody: mixed)
        XCTAssertEqual(courtesyOnly, .abstain)
        let actualAsk = try await result(quote: "Where is the pickup point?", selectedBody: mixed)
        XCTAssertEqual(actualAsk, .candidate(message.id))
        for phrase in ["Should I change the delivery route?", "I wonder whether we should switch warehouses.",
                       "Can we go ahead with the second print run?", "Should we use the larger frame?",
                       "Which form should I use, and should I update the account?"] {
            let other = MailBody.text(MailPlainText.text(phrase), quoteStartsAt: nil, notices: [])
            let callsBefore = calls
            let verdict = try await result(quote: phrase, selectedBody: other)
            XCTAssertEqual(verdict, .abstain)
            XCTAssertEqual(calls, callsBefore)
            XCTAssertFalse(MailAutomaticReplyEligibility.canRevalidate(thread, ownerAddresses: [owner.address], body: other, for: message.id))
        }
        for phrase in ["Which form should I use?", "Should I use blue ink according to the printed guide?",
                       "According to the checklist, should we enter a batch number?", "Can I have a copy of the list?"] {
            let other = MailBody.text(MailPlainText.text(phrase), quoteStartsAt: nil, notices: [])
            let verdict = try await result(quote: phrase, selectedBody: other)
            XCTAssertEqual(verdict, .candidate(message.id))
        }
        let callsBeforeLookup = calls
        let lookup = MailBody.text(MailPlainText.text("Please consult the attached document. Which counter handles returns?"), quoteStartsAt: nil, notices: [])
        let routed = try await result(quote: "", selectedBody: lookup)
        XCTAssertEqual(routed, .candidate(message.id))
        XCTAssertEqual(calls, callsBeforeLookup, "The workflow can verify the explicit source without a selector model call.")
        thread.draft = .init(raw: "another-draft")
        let protected = try await result(quote: sentence)
        XCTAssertEqual(protected, .skip)
        XCTAssertEqual(calls, callsBeforeLookup)
        XCTAssertFalse(MailAutomaticReplyEligibility.canRevalidate(thread, ownerAddresses: [owner.address], body: body, for: message.id))
    }

    func testSomethingSentToTheOwnerForReviewGetsADraftWhateverTheModelSays() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        var thread = try XCTUnwrap(loaded)
        var message = try XCTUnwrap(thread.messages.last)
        let owner = try XCTUnwrap(message.to.first(where: { $0.isMe }))
        message.to = [owner, MailPerson(name: "Noor Haddad", address: "noor@plan.example", isMe: false, isKnown: true, fromTheirMail: false)]
        message.cc = []
        message.isAutoSubmitted = false
        message.listName = nil
        thread.messages = [message]
        thread.unsubscribe = nil
        thread.inInbox = true
        thread.newestIsMine = false
        var calls = 0
        func decide(_ text: String) async throws -> MailAutomaticReplyEligibility.Decision {
            let body = MailBody.text(MailPlainText.text(text), quoteStartsAt: nil, notices: [])
            return try await MailAutomaticReplyEligibility.decide(thread, ownerAddresses: [owner.address], body: body, for: message.id) { _ in
                calls += 1
                let inner = String(decoding: try JSONSerialization.data(withJSONObject: ["action": "skip", "quote": ""]), as: UTF8.self)
                return String(decoding: try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": inner]]]), as: UTF8.self)
            }
        }
        let submissions = [
            "Day Task Hours\nMon intake calls 2\nTue filing 1.5\nTotal 3.5\nHi,\nPlease see my timesheet for this week.\nThanks,\nSam",
            "Hi,\nPlease find attached the signed lease.\nSam",
            "Here is the report for the third quarter.",
            "I've attached the corrected invoice for November.",
        ]
        for text in submissions {
            let verdict = try await decide(text)
            XCTAssertEqual(verdict, .candidate(message.id), text)
            XCTAssertTrue(MailAutomaticReplyEligibility.canRevalidate(thread, ownerAddresses: [owner.address],
                body: .text(MailPlainText.text(text), quoteStartsAt: nil, notices: []), for: message.id), text)
        }
        XCTAssertEqual(calls, 0, "a submission does not depend on the model")
        for text in ["The furniture shipment has arrived.", "Here is the draft agenda; we want it final by Friday."] {
            let verdict = try await decide(text)
            XCTAssertEqual(verdict, .skip, text)
        }
        XCTAssertEqual(calls, 2)
        thread.messages[0].listName = "Team updates"
        let broadcast = try await decide(submissions[2])
        XCTAssertEqual(broadcast, .skip)
    }

    func testAnUnreadableTriageAnswerIsAnErrorNotNoReplyNeeded() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        var thread = try XCTUnwrap(loaded)
        var message = try XCTUnwrap(thread.messages.last)
        let owner = try XCTUnwrap(message.to.first(where: { $0.isMe }))
        message.to = [owner]
        message.isAutoSubmitted = false
        message.listName = nil
        thread.messages = [message]
        thread.unsubscribe = nil
        thread.inInbox = true
        thread.newestIsMine = false
        let body = MailBody.text(MailPlainText.text("The session feed dropped three times when I shared the chart."), quoteStartsAt: nil, notices: [])
        func wrapped(_ inner: String) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": inner]]]), as: UTF8.self)
        }
        for answer in ["not json", try wrapped("not json"), try wrapped(#"{"action":"maybe","quote":""}"#), try wrapped(#"{"action":"draft"}"#)] {
            do {
                _ = try await MailAutomaticReplyEligibility.decide(thread, ownerAddresses: [owner.address], body: body, for: message.id) { _ in answer }
                XCTFail("Accepted an unreadable answer: \(answer)")
            } catch MailAutomaticReplyEligibility.Failure.unreadableAnswer {}
        }
        let skipped = try await MailAutomaticReplyEligibility.decide(thread, ownerAddresses: [owner.address], body: body, for: message.id) { _ in
            try wrapped(#"{"action":"skip","quote":""}"#)
        }
        XCTAssertEqual(skipped, .skip)
        let owned = try await MailAutomaticReplyEligibility.decide(thread, ownerAddresses: [owner.address], body: body, for: message.id) { _ in
            try wrapped(#"{"action":"decision","quote":""}"#)
        }
        XCTAssertEqual(owned, .abstain)
    }

    func testAutomaticTriageInstructionsReflectCalendarAvailabilityAndOffThreadAction() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        var thread = try XCTUnwrap(loaded)
        var message = try XCTUnwrap(thread.messages.last)
        let owner = try XCTUnwrap(message.to.first(where: { $0.isMe }))
        message.to = [owner]
        message.isAutoSubmitted = false
        message.listName = nil
        thread.messages = [message]
        thread.unsubscribe = nil
        thread.inInbox = true
        thread.newestIsMine = false

        let body = MailBody.text(
            MailPlainText.text("Are you free Tuesday at 2pm to test the broken webhook?"),
            quoteStartsAt: nil,
            notices: []
        )
        var capturedInstructions: [String] = []
        for authorized in [true, false] {
            let decision = try await MailAutomaticReplyEligibility.decide(
                thread,
                ownerAddresses: [owner.address],
                body: body,
                for: message.id,
                calendarAuthorized: authorized
            ) { request in
                capturedInstructions.append(request["instructions"] as? String ?? "")
                let payload = ["action": authorized ? "draft" : "decision", "quote": authorized ? "Are you free Tuesday at 2pm" : ""]
                let inner = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
                return String(decoding: try JSONSerialization.data(withJSONObject: ["content": [["type": "text", "text": inner]]]), as: UTF8.self)
            }
            XCTAssertEqual(decision, authorized ? .candidate(message.id) : .abstain)
        }
        XCTAssertEqual(capturedInstructions.count, 2)
        XCTAssertTrue(capturedInstructions[0].contains("a calendar lookup can supply availability when available"))
        XCTAssertFalse(capturedInstructions[0].contains("Calendar lookup is unavailable right now"))
        XCTAssertTrue(capturedInstructions[1].contains("Calendar lookup is unavailable right now"))
        XCTAssertTrue(capturedInstructions[1].contains("off-thread fix, investigation, or external action"))
    }

    func testReplyFromAnOpenImportedDraftLeavesItIntact() async throws {
        let h = Harness()
        let loaded = await h.conversation("q3")
        let conversation = try XCTUnwrap(loaded)
        let message = try XCTUnwrap(MailReplyRules.original(in: conversation))
        var imported = await h.source.newDraft(.reply(to: message.id))
        imported.format = .foreign
        imported.body = MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Imported version")])])
        h.source.save(imported)
        h.session.begin(.continuing(imported.id))
        await h.composer?.waitForDraft()
        XCTAssertTrue(h.composer?.isForeign == true)

        h.session.reply(.reply, to: message.id, in: conversation.id)
        let reply = try XCTUnwrap(h.composer)
        await reply.waitForDraft()
        XCTAssertFalse(reply.isForeign)
        XCTAssertNotEqual(reply.draftID, imported.id)
        let retained = await h.source.draft(imported.id)
        XCTAssertEqual(retained?.body, imported.body)
        XCTAssertEqual(retained?.format, .foreign)
    }

    func testListDepthSurvivesDraftCloseAndResume() async throws {
        let h = Harness()
        let first = await h.reply()
        first.rich = AttributedString("• Project\n  1. Review\n  2. Send\n• Done")
        h.session.closeComposer()
        h.session.begin(.continuing(try XCTUnwrap(first.draftID)))
        let again = try XCTUnwrap(h.composer)
        await again.waitForDraft()
        XCTAssertEqual(String(again.rich.characters), "• Project\n  1. Review\n  2. Send\n• Done")
        let draft = try XCTUnwrap(again.currentDraft())
        XCTAssertEqual(MailBodyHTML.html(draft.body), "<ul><li>Project<ol><li>Review</li><li>Send</li></ol></li><li>Done</li></ul>")
        h.session.closeComposer()
    }

    func testAReopenedDraftPutsTheCaretAfterItsText() async throws {
        let h = Harness()
        let first = await h.reply()
        first.focusLanded(on: .body)
        first.body = "Half a thought"
        h.session.closeComposer()
        let draft = try XCTUnwrap(first.draftID)

        h.session.begin(.continuing(draft))
        let again = try XCTUnwrap(h.composer)
        let landedEarly = again.caretToEnd
        again.focusLanded(on: .body)
        XCTAssertEqual(again.caretToEnd, landedEarly, "an empty body has nothing to go after yet")
        await again.waitForDraft()
        XCTAssertEqual(again.body, "Half a thought")
        XCTAssertGreaterThan(again.caretToEnd, landedEarly, "the text arrived under the caret: the caret goes after it")
        h.session.closeComposer()

        h.session.begin(.continuing(draft))
        let third = try XCTUnwrap(h.composer)
        await third.waitForDraft()
        let landedLate = third.caretToEnd
        third.focusLanded(on: .body)
        XCTAssertGreaterThan(third.caretToEnd, landedLate, "the caret he asked for lands after the text")
        let afterTap = third.caretToEnd
        third.focusLanded(on: .subject)
        third.focusLanded(on: .body)
        XCTAssertEqual(third.caretToEnd, afterTap, "a tap of his own is left where it fell")
        h.session.closeComposer()

        let fresh = await h.reply()
        _ = fresh
        let blank = Harness()
        blank.press("c")
        let new = try XCTUnwrap(blank.composer)
        await new.waitForDraft()
        let before = new.caretToEnd
        new.focusLanded(on: .to)
        XCTAssertEqual(new.caretToEnd, before)
    }

    func testSchedulingLinkPersistsWithTheDraftAndItsRecipients() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.focusLanded(on: .body)
        composer.body = "Choose a time"
        let recipients = composer.currentDraft()?.to
        let url = try XCTUnwrap(URL(string: "https://schedule.example/noor"))
        var selection = AttributedTextSelection(insertionPoint: composer.rich.endIndex)
        XCTAssertTrue(MailFormatting.insertLink(url, in: &composer.rich, selection: &selection))
        let expected = MailRichText.text(composer.rich)
        let draftID = try XCTUnwrap(composer.draftID)
        h.session.closeComposer()
        let saved = await h.source.draft(draftID)
        let kept = try XCTUnwrap(saved)
        XCTAssertEqual(kept.body, expected)
        XCTAssertEqual(kept.to, recipients)
        h.session.begin(.continuing(draftID))
        let resumed = try XCTUnwrap(h.composer)
        await resumed.waitForDraft()
        XCTAssertEqual(MailRichText.text(resumed.rich), expected)
        XCTAssertTrue(MailBodyHTML.html(from: resumed.rich).contains("href=\"https://schedule.example/noor\""))
    }

    func testEscapeKeepsTheDraftAndTheConversationShowsItsMark() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.focusLanded(on: .body)
        composer.body = "Thanks \u{2014} I'll look at it tonight."
        XCTAssertTrue(h.session.handle(.escape), "Esc is taken")
        XCTAssertNil(h.composer, "and leaves the composer")
        let conversation = try await conversationOf(h, "q3")
        XCTAssertEqual(conversation.draft, composer.draftID, "the conversation shows a draft")
        let row = try XCTUnwrap(h.session.model.rows.first { $0.id == id("q3") })
        XCTAssertEqual(row.reason, .draft(firstLine: "Thanks \u{2014} I'll look at it tonight."))
        XCTAssertEqual(MailRowDisplay(row, now: h.session.now).draft, "Thanks \u{2014} I'll look at it tonight.")
        let kept = await h.source.draft(try XCTUnwrap(composer.draftID))
        XCTAssertEqual(MailPlainText.string(try XCTUnwrap(kept).body), "Thanks \u{2014} I'll look at it tonight.")
    }

    func testAComposerNothingWasTypedIntoLeavesNothingBehind() async throws {
        let h = Harness()
        let composer = await h.reply()
        let draft = try XCTUnwrap(composer.draftID)
        h.session.closeComposer()
        let found = await h.source.draft(draft)
        XCTAssertNil(found, "discarded as it closed")
        let conversation = try await conversationOf(h, "q3")
        XCTAssertNil(conversation.draft)
        XCTAssertNil(h.session.model.rows.first { $0.id == id("q3") }?.reason)
        XCTAssertTrue(h.session.undoStack.isEmpty, "no undo entry")
        XCTAssertTrue(h.toasts.isEmpty, "and no toast")
    }

    func testWhiteSpaceAloneIsNothing() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = " \n  \n"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.closeComposer()
        let found = await h.source.draft(draft)
        XCTAssertNil(found)
    }

    func testChangingWhoItGoesToIsSomethingTypedIntoIt() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.remove(try XCTUnwrap(composer.to.first))
        XCTAssertTrue(composer.hasContent)
        let draft = try XCTUnwrap(composer.draftID)
        h.session.closeComposer()
        let found = await h.source.draft(draft)
        XCTAssertNotNil(found)
    }

    func testANewMessageSetAsideIsKeptAndCComesBackToIt() async throws {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        composer.focusLanded(on: .subject)
        composer.subject = "Lunch"
        h.session.closeComposer()
        XCTAssertEqual(h.toasts.last, MailToastText.draftKept)
        XCTAssertEqual(h.session.keptNewDraft, composer.draftID)
        h.press("c")
        let again = h.composer!
        await again.waitForDraft()
        XCTAssertEqual(again.draftID, composer.draftID)
        XCTAssertEqual(again.subject, "Lunch")
    }

    func testANewMessageNothingWasTypedIntoIsNotKept() async throws {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        let draft = try XCTUnwrap(composer.draftID)
        h.session.closeComposer()
        let found = await h.source.draft(draft)
        XCTAssertNil(found)
        XCTAssertNil(h.session.keptNewDraft)
        XCTAssertTrue(h.toasts.isEmpty)
    }

    func testBackLeavesTheComposerAndKeepsTheDraft() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Not yet"
        h.session.close()
        XCTAssertNil(h.composer)
        XCTAssertNil(h.session.openConversation)
        let kept = await h.source.draft(try XCTUnwrap(composer.draftID))
        XCTAssertNotNil(kept)
    }

    func testNavigatingAwayCannotLoseAnUnfinishedRecipient() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Keep this"
        composer.bccText = "unfinished@"
        let host = try XCTUnwrap(h.session.openConversation)
        let other = try XCTUnwrap(h.session.model.rows.first { $0.id != host }?.id)
        h.session.close()
        h.session.open(other)
        h.session.select(other)
        h.session.step(.older)
        let scope = h.session.scope
        h.session.show(.sent)
        XCTAssertEqual(h.session.scope, scope)
        XCTAssertEqual(h.session.openConversation, host)
        XCTAssertTrue(h.composer === composer)
        XCTAssertEqual(composer.focusRequest?.field, .bcc)
        XCTAssertEqual(composer.bccText, "unfinished@")
        composer.bccText = "noor@plan.example"
        h.session.close()
        XCTAssertNil(h.composer)
        XCTAssertNil(h.session.openConversation)
        let kept = await h.source.draft(try XCTUnwrap(composer.draftID))
        XCTAssertEqual(kept?.bcc.map(\.address), ["noor@plan.example"])
    }

    func testEarlyDiscardDoesNotApplyToTheVersionLoadedLater() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Still needed"
        h.session.closeComposer()
        let id = try XCTUnwrap(composer.draftID)
        h.session.begin(.continuing(id))
        let loading = try XCTUnwrap(h.composer)
        XCTAssertFalse(loading.canDiscard)
        h.session.discardComposer()
        XCTAssertTrue(h.session.perform(.discard))
        XCTAssertTrue(h.composer === loading)
        await loading.waitForDraft()
        XCTAssertEqual(loading.body, "Still needed")
        XCTAssertTrue(loading.canDiscard)
        let kept = await h.source.draft(id)
        XCTAssertNotNil(kept)
        XCTAssertEqual(h.session.undoStack.count, 0)
        XCTAssertFalse(h.toasts.contains(MailToastText.draftDiscarded))
    }

    func testDiscardingFromAnOlderComposerDoesNotFlushOverNewerTextOrOfferUndo() async throws {
        let h = Harness()
        let editor = await h.reply()
        var replacement = try XCTUnwrap(editor.draft)
        replacement.body = MailPlainText.text("Changed elsewhere")
        h.source.save(replacement)
        editor.body = "My unsaved version"
        h.session.discardComposer()
        let kept = await h.source.draft(replacement.id)
        XCTAssertEqual(kept?.body, replacement.body)
        XCTAssertTrue(h.composer === editor)
        XCTAssertFalse(editor.isDiscarding)
        XCTAssertEqual(editor.body, "My unsaved version")
        XCTAssertNotEqual(h.toasts.last, MailToastText.draftDiscarded)
        XCTAssertEqual(h.session.undoStack.count, 0)
        h.session.flushComposer()
        h.session.closeComposer()
        let afterClose = await h.source.draft(replacement.id)
        XCTAssertEqual(afterClose?.body, replacement.body)
    }

    func testChangingReplyStyleDoesNotRemoveAnExistingCustomReply() async throws {
        let h = Harness()
        let editor = await h.reply()
        editor.body = "Preserve this reply"
        editor.subject = "Subject written by hand"
        editor.flush()
        let original = try XCTUnwrap(editor.draftID)
        editor.switchReply(to: .forward)
        await editor.waitForSwitch()
        XCTAssertNotEqual(editor.draftID, original)
        XCTAssertEqual(editor.replyStyle, .forward)
        let kept = await h.source.draft(original)
        XCTAssertEqual(kept?.subject, "Subject written by hand")
        XCTAssertEqual(kept?.body, MailPlainText.text("Preserve this reply"))
        h.session.discardComposer()
        let remaining = await h.source.draft(original)
        XCTAssertEqual(remaining, kept)
    }

    func testRequestForAFreshReplyCannotClaimAnExistingDraft() async throws {
        let h = Harness()
        let editor = await h.reply()
        editor.body = "Saved reply"
        h.session.closeComposer()
        let id = try XCTUnwrap(editor.draftID)
        let original = try XCTUnwrap(editor.draft?.replyToMessage)
        let fresh = await h.source.freshDraft(.reply(to: original))
        XCTAssertNil(fresh)
        let kept = await h.source.draft(id)
        XCTAssertEqual(kept?.body, MailPlainText.text("Saved reply"))
    }

    func testDiscardingIsExplicitAndHasUndoAndAsksNothing() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Never mind"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.discardComposer()
        XCTAssertNil(h.composer)
        let gone = await h.source.draft(draft)
        XCTAssertNil(gone)
        XCTAssertEqual(h.toasts.last, MailToastText.draftDiscarded)
        XCTAssertEqual(h.toasts.last?.action, .undo)
        XCTAssertEqual(h.session.undoStack.count, 1)

        h.session.undoTop()
        let back = h.composer
        await back?.waitForDraft()
        XCTAssertEqual(back?.draftID, draft, "Undo brings the draft back, and he is writing it again")
        XCTAssertEqual(back?.body, "Never mind")
        XCTAssertEqual(h.toasts.last, MailToast(text: "Undone", action: nil))
    }

    func testUndoOfDiscardRestoresTheOldDraftWithoutClosingTheNewOne() async throws {
        let h = Harness()
        let editor = await h.reply()
        editor.body = "Original"
        let old = try XCTUnwrap(editor.draftID)
        h.session.discardComposer()
        h.session.begin(.new)
        let current = try XCTUnwrap(h.composer)
        await current.waitForDraft()
        current.ccText = "partial@"
        h.session.undoTop()
        XCTAssertTrue(h.composer === current)
        XCTAssertEqual(current.ccText, "partial@")
        let restored = await h.source.draft(old)
        XCTAssertEqual(MailPlainText.string(try XCTUnwrap(restored).body), "Original")
    }

    func testAKeptDraftIsDiscardedFromItsMarkWithTheSameUndo() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Maybe"
        h.session.closeComposer()
        let draft = try XCTUnwrap(composer.draftID)
        let preview = await h.source.draft(draft)
        h.session.discardKept(try XCTUnwrap(preview))
        let conversation = try await conversationOf(h, "q3")
        XCTAssertNil(conversation.draft)
        XCTAssertEqual(h.toasts.last, MailToastText.draftDiscarded)
        h.toastUndo?()
        let restored = try await conversationOf(h, "q3")
        XCTAssertEqual(restored.draft, draft, "the mark is back with the draft")
    }

    func testTheDraftIsHandedToTheSourceThreeHundredMillisecondsAfterTheLastEdit() async throws {
        let h = Harness()
        let composer = await h.reply()
        let draft = try XCTUnwrap(composer.draftID)
        composer.body = "One"
        composer.body = "One two"
        let before = await h.source.draft(draft)
        XCTAssertEqual(MailPlainText.string(try XCTUnwrap(before).body), "", "not on every keystroke")
        h.fire(after: MailComposerModel.saveAfter)
        let after = await h.source.draft(draft)
        XCTAssertEqual(MailPlainText.string(try XCTUnwrap(after).body), "One two")
        XCTAssertEqual(MailComposerModel.saveAfter, 0.3)
    }

    func testBackgroundingWritesWhatIsWrittenDownAtOnce() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Typed a second ago"
        h.session.flushComposer()
        let saved = await h.source.draft(try XCTUnwrap(composer.draftID))
        XCTAssertEqual(MailPlainText.string(try XCTUnwrap(saved).body), "Typed a second ago")
    }

    func testWhatHeTypedIsInTheSessionAndStillOpenWhenTheViewsAreGone() async {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Still here"
        XCTAssertTrue(h.composer === composer)
        XCTAssertEqual(h.composer?.body, "Still here")
        h.session.leave()
        h.session.enter()
        XCTAssertTrue(h.composer === composer, "leaving and entering Mail does not close it")
    }

    func testLettersTypedBetweenRAndTheCaretLandInTheReplyAndMarkNothingDone() async {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        XCTAssertTrue(composer.awaitingFocus, "asked for, not here yet")
        h.type("Each")
        XCTAssertEqual(h.shown.count, 40, "E did not mark the conversation Done")
        XCTAssertEqual(h.shown.first, "q3")
        XCTAssertTrue(h.session.undoStack.isEmpty)
        XCTAssertTrue(h.toasts.isEmpty)
        XCTAssertEqual(composer.typedAhead, "Each", "queued, in order")
        XCTAssertEqual(composer.body, "")

        await composer.waitForDraft()
        composer.focusLanded(on: .body)
        XCTAssertEqual(composer.body, "Each", "and put into the reply when the caret lands")
        XCTAssertEqual(composer.typedAhead, "")
        XCTAssertFalse(composer.awaitingFocus)
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertTrue(h.session.undoStack.isEmpty)
    }

    func testEveryKeyIsTakenForTheComposerAndNoneRunsAMailCommand() async {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        let cursor = h.session.model.cursor
        for key: Character in ["j", "k", "e", "s", "u", "z", "c", "f", "r", "\\", "]"] {
            XCTAssertTrue(h.press(key), "\(key) is taken, so nothing else sees it")
        }
        for key in [MailKey.up, .down, .left, .right] {
            XCTAssertTrue(h.session.handle(key))
        }
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.session.model.cursor, cursor, "J and K did not move the cursor")
        XCTAssertTrue(h.session.undoStack.isEmpty, "E did not mark anything Done, Z undid nothing")
        XCTAssertTrue(h.composer === composer, "R and C did not open a second composer")
        XCTAssertEqual(composer.typedAhead, "jkesuzcfr\\]", "they are all typing, in order")
    }

    func testWhileTheComposerHasTheCaretJKAndEAreLettersToo() async {
        let h = Harness()
        let composer = await h.reply()
        composer.focusLanded(on: .body)
        XCTAssertFalse(composer.awaitingFocus)
        h.type("jke")
        XCTAssertTrue(composer.awaitingFocus, "the caret is asked for again")
        XCTAssertEqual(composer.typedAhead, "jke")
        XCTAssertEqual(h.shown.count, 40, "none of them was a command")
        composer.focusLanded(on: .body)
        XCTAssertEqual(composer.body, "jke")
    }

    func testBackspaceAndReturnAreTypingToo() async {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        h.type("Hix")
        XCTAssertTrue(h.session.handle(.delete))
        XCTAssertTrue(h.session.handle(.returnKey))
        h.type("ok")
        await composer.waitForDraft()
        composer.focusLanded(on: .body)
        XCTAssertEqual(composer.body, "Hi\nok")
        XCTAssertEqual(h.shown.count, 40)
    }

    func testTypedAheadTextGoesAfterWhatTheDraftAlreadyHas() async {
        let h = Harness()
        let first = await h.reply()
        first.body = "Began"
        h.session.closeComposer()
        h.press("r")
        let composer = h.composer!
        h.type("ing")
        composer.focusLanded(on: .body)
        await composer.waitForDraft()
        XCTAssertEqual(composer.body, "Beganing", "after the text the draft has")
    }

    func testPuttingAwayBeforeTheCaretArrivesPreservesTheQueue() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        h.type("Hello")
        h.session.dock(.dragEnded(translation: 220))
        XCTAssertTrue(h.composer === composer)
        XCTAssertEqual(composer.typedAhead, "Hello")
        composer.focusLanded(on: .body)
        XCTAssertEqual(composer.body, "Hello")
    }

    func testEscapeBeforeTheCaretCancelsTheComposerAndThrowsTheQueueAway() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        h.type("Eac")
        XCTAssertTrue(h.session.handle(.escape))
        XCTAssertNil(h.composer)
        XCTAssertEqual(composer.typedAhead, "", "the queue went with it")
        XCTAssertEqual(h.shown.count, 40)
    }

    func testCommandsAreCommandsAgainOnceTheComposerIsClosed() async {
        let h = Harness()
        let composer = await h.reply()
        _ = composer
        h.session.closeComposer()
        h.session.close()
        XCTAssertNil(h.session.openConversation)
        h.press("e")
        XCTAssertEqual(h.shown.count, 39, "E is Done again, and Mail's")
        XCTAssertEqual(h.session.undoStack.count, 1)
    }

    func testAQueueForACaretThatNeverComesIsThrownAwayAfterOneSecond() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        h.type("lost")
        XCTAssertEqual(composer.typedAhead, "lost")
        h.fire(after: MailComposerModel.caretWithin)
        XCTAssertEqual(composer.typedAhead, "")
        XCTAssertFalse(composer.awaitingFocus)
        XCTAssertEqual(MailComposerModel.caretWithin, 1)
    }

    func testTheCaretIsAskedForUntilItLandsAndNoLonger() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        let request = composer.focusRequest!
        XCTAssertTrue(composer.isAsking(for: request), "the screen still has to put the caret in the reply")
        composer.focusLanded(on: .body)
        XCTAssertFalse(composer.isAsking(for: request), "it has landed")
    }

    func testARequestIsNotAskedForOnceANewerOneIsMade() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        let first = composer.focusRequest!
        composer.askForFocus(.subject)
        let second = composer.focusRequest!
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(composer.isAsking(for: first))
        XCTAssertTrue(composer.isAsking(for: second))
    }

    func testACaretHeTappedIntoAnotherFieldAnswersTheRequestAndIsNotMovedBack() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        let request = composer.focusRequest!
        XCTAssertEqual(request.field, .body)
        composer.focusLanded(on: .subject)
        XCTAssertFalse(composer.isAsking(for: request), "the caret is where he put it")
    }

    func testAskingAgainForTheFieldTheCaretIsInIsAskedForUntilTold() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        composer.focusLanded(on: .body)
        composer.askForFocus(.body)
        let again = composer.focusRequest!
        XCTAssertTrue(composer.isAsking(for: again), "the caret is there, but the request has not been told")
        composer.focusLanded(on: .body)
        XCTAssertFalse(composer.isAsking(for: again))
    }

    func testAClosedComposerAsksForNothing() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        let request = composer.focusRequest!
        h.session.closeComposer()
        XCTAssertFalse(composer.isAsking(for: request))
        XCTAssertTrue(composer.isEditingDisabled)
    }

    func testTheCaretIsStillAskedForAfterTheQueueWasThrownAway() {
        let h = Harness()
        h.press("r")
        let composer = h.composer!
        let request = composer.focusRequest!
        h.type("lost")
        h.fire(after: MailComposerModel.caretWithin)
        XCTAssertEqual(composer.typedAhead, "", "the keys typed meanwhile are gone (K12)")
        XCTAssertFalse(composer.awaitingFocus)
        XCTAssertTrue(composer.isAsking(for: request), "a slow machine still gets its caret, only late")
    }

    func testTheKeysTypedAheadFollowTheCaretToWhicheverFieldItLandsIn() async {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        h.type("sa")
        await composer.waitForDraft()
        composer.focusLanded(on: .to)
        XCTAssertEqual(composer.toText, "sa", "a new message starts in To")
        XCTAssertEqual(composer.body, "")
    }

    func testTypingChangesNothingTheListThePaneOrTheConversationReads() async {
        let h = Harness()
        h.session.setPaneVisible(true)
        let composer = await h.reply()
        let reader = h.session.pane.reader
        await reader?.waitForBodies()
        var publications: [String] = []
        var watching: [AnyCancellable] = []
        watching.append(h.session.feed.objectWillChange.sink { publications.append("list") })
        watching.append(h.session.pane.objectWillChange.sink { publications.append("pane") })
        watching.append(h.session.navigation.objectWillChange.sink { publications.append("navigation") })
        if let reader { watching.append(reader.objectWillChange.sink { publications.append("reader") }) }
        var observed = 0
        watching.append(composer.objectWillChange.sink { observed += 1 })

        composer.focusLanded(on: .body)
        for character in "A line long enough to be typed over a second" {
            composer.body += String(character)
        }
        composer.subject = "Re: changed"
        XCTAssertEqual(publications, [], "a keystroke is the composer's alone")
        await Task.yield()
        XCTAssertEqual(publications, [], "deferred rich edits must also leave other views alone")
        XCTAssertGreaterThan(observed, 0, "the composer still publishes its changed content")
        withExtendedLifetime(watching) {}
    }

    func testToCompletesAgainstThePeopleInTheSampleMailKnownOnesFirst() async throws {
        let h = Harness()
        let found = await h.source.people(matching: "s", limit: 6)
        XCTAssertTrue(found.count <= 6)
        XCTAssertEqual(found.first?.address, "sam@lee.example", "someone he has written to comes first")
        XCTAssertFalse(found.contains { $0.isMe }, "never himself")
        let known = found.prefix { $0.isKnown }
        XCTAssertTrue(found.dropFirst(known.count).allSatisfy { $0.fromTheirMail && !$0.isKnown },
                      "the people who only wrote to him come last, and are marked")
        let none = await h.source.people(matching: "zzzz", limit: 6)
        XCTAssertEqual(none, [])
    }

    func testTypingInToOffersTheNamesAndTakingOneMakesAChip() async throws {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        composer.toText = "sa"
        await composer.waitForSuggestions()
        XCTAssertEqual(composer.suggestions.first?.address, "sam@lee.example")
        XCTAssertEqual(composer.highlighted, 0)
        composer.acceptHighlightedOrCommit()
        XCTAssertEqual(composer.to.map(\.address), ["sam@lee.example"])
        XCTAssertEqual(composer.toText, "")
        XCTAssertEqual(composer.suggestions, [])
        XCTAssertEqual(composer.to.first?.chipLabel, "Sam Lee", "a name for someone he has written to")
    }

    func testAnAddressTypedCompleteBecomesAChipAndOneNotCompleteDoesNot() async {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        composer.toText = "new@person.example,"
        XCTAssertEqual(composer.to.map(\.address), ["new@person.example"])
        XCTAssertEqual(composer.to.first?.chipLabel, "new@person.example", "an address for someone he has not")
        XCTAssertEqual(composer.toText, "")
        composer.toText = "sam@"
        composer.commitTyped()
        XCTAssertEqual(composer.toText, "sam@", "what is not an address stays as typed")
        XCTAssertEqual(composer.to.count, 1)
        composer.toText = "a@b.example; c@d.example"
        composer.commitTyped()
        XCTAssertEqual(composer.to.map(\.address), ["new@person.example", "a@b.example", "c@d.example"],
                       "a pasted list makes several")
    }

    func testAnAddressAlreadyAChipIsNotAddedTwiceAndBackspaceTakesTheLastOff() async {
        let h = Harness()
        let composer = await h.reply()
        composer.toText = "SAM@lee.example,"
        XCTAssertEqual(composer.to.map(\.address), ["sam@lee.example"])
        composer.removeLastRecipient()
        XCTAssertEqual(composer.to, [])
    }

    func testConfirmedSendShowsSentOnlyForItsOwnDraftAndStopsOfferingUndo() async throws {
        let h = Harness()
        h.session.navigation.setArchiveOnSend(false)
        let composer = await h.reply()
        composer.body = "A reply"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer()
        let count = h.toasts.count
        h.source.emit(.sent(MailDraftID(raw: "unrelated"), id("q3")))
        XCTAssertEqual(h.toasts.count, count)
        h.source.emit(.sent(draft, id("q3")))
        XCTAssertEqual(h.toasts.last?.text, "Sent")
        XCTAssertNil(h.toasts.last?.action)
    }

    func testFailedSendOffersRetryWithoutClaimingDelivery() async throws {
        let h = Harness()
        h.session.navigation.setArchiveOnSend(false)
        let composer = await h.reply()
        composer.body = "A reply"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer()
        h.source.emit(.sendFailed(draft, .other))
        XCTAssertEqual(h.toasts.last?.action, .retry)
        XCTAssertTrue(h.toasts.last?.text.contains("send") == true)
        XCTAssertNotEqual(h.toasts.last?.text, "Sent")
        let kept = await h.source.draft(draft)
        XCTAssertNotNil(kept)
        var retried: MailDraftID?
        h.source.onRetrySend = { retried = $0 }
        h.toastUndo?()
        XCTAssertEqual(retried, draft)
        XCTAssertEqual(h.toasts.last?.text, "Sending")
        XCTAssertNil(h.toasts.last?.action)
        h.source.emit(.sent(draft, id("q3")))
        XCTAssertEqual(h.toasts.last?.text, "Sent")
    }

    func testRetriedSendAndDoneRestoresUndoDoneOnlyAfterConfirmedDelivery() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "A reply"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer(thenDone: true)
        h.source.emit(.sendFailed(draft, .other))
        XCTAssertNil(h.session.undoStack.top)
        h.toastUndo?()
        XCTAssertNil(h.session.undoStack.top, "Retry does not claim the send has completed")
        h.source.release(draft)
        XCTAssertEqual(h.toasts.last?.text, "Sent and archived")
        XCTAssertEqual(h.toasts.last?.action, .undoDone)
        h.toastUndo?()
        XCTAssertTrue(h.toasts.last?.text.contains("Already sent") == true)
    }

    func testRetriedCompletionKeepsItsHistoryBehindANewerAction() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "A reply"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer(thenDone: true)
        h.source.emit(.sendFailed(draft, .other))
        h.toastUndo?()
        h.now = h.now.addingTimeInterval(1)
        let other = try XCTUnwrap(h.session.model.rows.first { $0.id != id("q3") }?.id)
        h.session.act(.done, on: other)
        let receipt = h.session.undoStack.top?.receipt
        let toast = h.toasts.last
        h.source.release(draft)
        XCTAssertEqual(h.session.undoStack.top?.receipt, receipt)
        XCTAssertEqual(h.toasts.last, toast)
    }

    func testConfirmedSendAndDoneStillOffersOnlyUndoDone() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "A reply"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer(thenDone: true)
        h.source.release(draft)
        XCTAssertEqual(h.toasts.last?.text, "Sent and archived")
        XCTAssertEqual(h.toasts.last?.action, .undoDone)
        XCTAssertEqual(h.toasts.last?.action?.title, "Undo Archive")
        h.toastUndo?()
        XCTAssertTrue(h.toasts.last?.text.contains("Already sent") == true)
    }

    func testBackgroundSendCompletionPreservesANewerActionsUndo() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "A reply"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer()
        let other = try XCTUnwrap(h.session.model.rows.first { $0.id != id("q3") }?.id)
        h.session.act(.done, on: other)
        let toast = h.toasts.last
        let receipt = h.session.undoStack.top?.receipt
        h.source.release(draft)
        XCTAssertEqual(h.toasts.last, toast)
        XCTAssertEqual(h.session.undoStack.top?.receipt, receipt)
    }

    func testSendLeavesTheComposerAddsTheMessageMarkedAsSampleAndOffersUndoForTenSeconds() async throws {
        let h = Harness()
        h.session.navigation.setArchiveOnSend(false)
        let composer = await h.reply()
        composer.focusLanded(on: .body)
        composer.body = "Looks right. Send it."
        h.session.sendComposer()

        XCTAssertNil(h.composer, "the composer is gone")
        let conversation = try await conversationOf(h, "q3")
        let sent = try XCTUnwrap(conversation.messages.last)
        XCTAssertEqual(conversation.messages.count, 4)
        XCTAssertTrue(sent.isMine)
        XCTAssertEqual(sent.to.map(\.address), ["sam@lee.example"])
        XCTAssertEqual(sent.firstLine, "Looks right. Send it.")
        let body = await h.source.body(sent.id)
        guard case .text(let text, _, _) = body else { return XCTFail("the body is there to be read: \(body)") }
        XCTAssertEqual(MailPlainText.string(text), "Looks right. Send it.")
        guard case .held(let until)? = sent.delivery else { return XCTFail("inside the undo hold") }
        XCTAssertEqual(until, h.now.addingTimeInterval(MailSession.undoHold))
        XCTAssertNil(conversation.draft)
        XCTAssertTrue(h.source.hasUnfinishedSends)

        let display = MailMessageDisplay(sent)
        XCTAssertNotNil(display.sampleNote, "it says it is a sample")
        XCTAssertTrue(display.sampleNote?.contains("sample") == true, display.sampleNote ?? "")
        let row = try XCTUnwrap(h.session.model.rows.first { $0.id == id("q3") })
        XCTAssertTrue(MailRowDisplay(row, now: h.session.now).isSending)

        XCTAssertEqual(h.toasts.last?.text, "Sending")
        XCTAssertEqual(h.toasts.last?.action, .undo)
        XCTAssertEqual(h.toasts.last?.lasts, 10, "for the length of the hold")
        XCTAssertEqual(h.session.undoStack.count, 1)
        XCTAssertEqual(h.session.undoStack.top?.description, "Sent")
        XCTAssertEqual(h.shown.count, 40, "a plain send marks nothing Done")
    }

    func testTheSourceHoldsAndTheSessionPromisesTheSameTenSeconds() {
        XCTAssertEqual(MailSession.undoHold, MailFixtureSource.defaultHold)
        XCTAssertEqual(MailSession.undoHold, 10)
    }

    func testUndoInsideTheHoldTakesTheMessageBackAndReopensTheComposerAsItWas() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Looks right.\nSend it."
        composer.remove(try XCTUnwrap(composer.to.first))
        composer.toText = "jane@parkdesign.example,"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer()
        h.now = h.now.addingTimeInterval(3)

        XCTAssertTrue(h.press("z"))
        await h.session.settle()

        let conversation = try await conversationOf(h, "q3")
        XCTAssertEqual(conversation.messages.count, 3, "nothing was sent")
        XCTAssertEqual(conversation.draft, draft, "it is a draft again")
        XCTAssertFalse(h.source.hasUnfinishedSends)
        let back = try XCTUnwrap(h.composer, "the composer is open again")
        await back.waitForDraft()
        XCTAssertEqual(back.draftID, draft)
        XCTAssertEqual(back.body, "Looks right.\nSend it.", "the text as it was")
        XCTAssertEqual(back.to.map(\.address), ["jane@parkdesign.example"], "and the recipients")
        XCTAssertEqual(back.subject, "Re: Q3 numbers before Thursday")
        XCTAssertEqual(h.toasts.last, MailToast(text: "Undone", action: nil))
        XCTAssertTrue(h.session.undoStack.isEmpty)
    }

    func testUndoDoesNotStealANewComposerEvenWhenReversingArchive() async throws {
        for archive in [false, true] {
            let h = Harness()
            let edited = await h.reply()
            edited.body = "First reply"
            let draft = try XCTUnwrap(edited.draftID)
            h.session.sendComposer(thenDone: archive)
            h.session.undoTop()
            h.session.begin(.new)
            let current = try XCTUnwrap(h.composer)
            current.toText = "unfinished@"
            await h.session.settle()
            await current.waitForDraft()
            XCTAssertTrue(h.composer === current)
            XCTAssertEqual(current.toText, "unfinished@")
            let thread = try await conversationOf(h, "q3")
            XCTAssertEqual(thread.draft, draft)
            XCTAssertEqual(thread.messages.count, 3)
            XCTAssertFalse(h.source.hasUnfinishedSends)
            XCTAssertTrue(h.session.model.rows.contains { $0.id == thread.id })
        }
    }

    func testTheToastsUndoDoesTheSameAsZ() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Hello"
        h.session.sendComposer()
        h.toastUndo?()
        await h.session.settle()
        XCTAssertNotNil(h.composer)
        XCTAssertEqual(h.composer?.body, "Hello")
    }

    func testUndoAfterTheHoldSaysAlreadySentAndUnsendsNothing() async throws {
        let h = Harness()
        h.session.navigation.setArchiveOnSend(false)
        let composer = await h.reply()
        composer.body = "Gone"
        h.session.sendComposer()
        h.now = h.now.addingTimeInterval(MailSession.undoHold + 1)
        await h.source.finishSends(within: 0)

        XCTAssertTrue(h.press("z"))
        await h.session.settle()

        XCTAssertEqual(h.toasts.last, MailToast(text: "Already sent.", action: nil))
        XCTAssertNil(h.composer)
        let conversation = try await conversationOf(h, "q3")
        XCTAssertEqual(conversation.messages.count, 4, "the message stays")
        XCTAssertNil(conversation.messages.last?.delivery, "and it has left")
        XCTAssertTrue(h.session.undoStack.isEmpty)
    }

    func testSendRefusesWhatCannotBeSentAndSaysWhyAndStaysOpen() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.remove(try XCTUnwrap(composer.to.first))

        h.session.sendComposer()
        XCTAssertEqual(h.toasts.last, MailToastText.nothingToSend)
        XCTAssertNotNil(h.composer)

        composer.subject = "Updated plans"
        XCTAssertEqual(composer.sendProblem(), .nobody)
        composer.body = "Hello"
        h.session.sendComposer()
        XCTAssertEqual(h.toasts.last, MailToastText.addSomeone)
        XCTAssertEqual(composer.focusRequest?.field, .to, "focus goes to To")

        composer.toText = "sam@"
        h.session.sendComposer()
        XCTAssertEqual(h.toasts.last?.text, "\u{201C}sam@\u{201D} isn't an address.")
        XCTAssertNotNil(h.composer, "nothing was sent and nothing was lost")
        XCTAssertTrue(h.session.undoStack.isEmpty)
        let conversation = try await conversationOf(h, "q3")
        XCTAssertEqual(conversation.messages.count, 3)
    }

    func testAnAddressTypedAndNotYetAChipIsSentTo() async throws {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        composer.toText = "new@person.example"
        composer.subject = "Hello"
        composer.body = "Hi"
        h.session.sendComposer()
        XCTAssertNil(h.composer)
        XCTAssertEqual(h.session.undoStack.count, 1)
        h.session.show(.done)
        XCTAssertTrue(h.shown.contains { $0.hasPrefix("local:") }, "\(h.shown.prefix(3))")
    }

    func testUndoingTheSendOfANewMessageTakesItOutOfDoneAndReopensIt() async throws {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        composer.toText = "new@person.example,"
        composer.subject = "Hello"
        composer.body = "Hi"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer()
        h.press("z")
        await h.session.settle()
        XCTAssertNil(h.source.threads[MailConversationID(account: account, thread: "local:" + draft.raw)])
        let back = try XCTUnwrap(h.composer)
        await back.waitForDraft()
        XCTAssertEqual(back.subject, "Hello")
        XCTAssertEqual(back.body, "Hi")
        XCTAssertEqual(back.to.map(\.address), ["new@person.example"])
    }

    func testTheSendChordSendsAndLeavesTheConversationInTheInbox() async throws {
        let h = Harness()
        h.session.navigation.setArchiveOnSend(false)
        let composer = await h.reply()
        composer.body = "On it."
        XCTAssertTrue(h.session.perform(.send))
        XCTAssertNil(h.composer)
        XCTAssertTrue(h.shown.contains("q3"), "a plain send does not mark it Done")
        XCTAssertEqual(h.shown.count, 40)
        XCTAssertEqual(h.toasts.last?.text, "Sending")
        let conversation = try await conversationOf(h, "q3")
        XCTAssertTrue(conversation.inInbox)
        XCTAssertEqual(conversation.messages.count, 4)
    }

    func testTheSendAndDoneChordMarksItDoneAndOneUndoTakesBackBoth() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "On it."
        XCTAssertTrue(h.session.perform(.sendAndDone))
        XCTAssertFalse(h.shown.contains("q3"))
        XCTAssertEqual(h.shown.count, 39, "the Inbox count drops by one")
        XCTAssertEqual(h.toasts.last?.text, "Sending \u{00B7} archived")
        h.now = h.now.addingTimeInterval(4)
        XCTAssertTrue(h.press("z"))
        await h.session.settle()
        XCTAssertEqual(h.shown.count, 40)
        await h.composer?.waitForDraft()
        XCTAssertEqual(h.composer?.body, "On it.")
    }

    func testTheTwoSendChordsInEitherOrderWithAnUndoBetween() async throws {
        let h = Harness()
        h.session.navigation.setArchiveOnSend(false)
        let composer = await h.reply()
        composer.body = "On it."
        XCTAssertTrue(h.session.perform(.sendAndDone))
        h.now = h.now.addingTimeInterval(2)
        XCTAssertTrue(h.press("z"))
        await h.session.settle()
        XCTAssertEqual(h.shown.count, 40)
        await h.composer?.waitForDraft()
        XCTAssertTrue(h.session.perform(.send))
        XCTAssertEqual(h.shown.count, 40, "plain Send after a Send and Done that was undone is still plain")
        XCTAssertEqual(h.toasts.last?.text, "Sending")
    }

    func testAChordIsTheComposersOnlyWhileOneIsOpen() async {
        let h = Harness()
        XCTAssertFalse(h.session.perform(.send), "nothing open: not the composer's, so the key goes on")
        XCTAssertFalse(h.session.perform(.recipient(.cc)))
        let composer = await h.reply()
        XCTAssertTrue(h.session.perform(.recipient(.cc)))
        XCTAssertTrue(composer.shows(.cc), "the Cc row appears")
        XCTAssertEqual(composer.focusRequest?.field, .cc, "with the caret asked for in it")
        XCTAssertTrue(h.session.perform(.recipient(.bcc)))
        XCTAssertEqual(composer.focusRequest?.field, .bcc)
        XCTAssertTrue(composer.shows(.bcc))
    }

    func testFoldingAndResumingKeepsAPendingLinkAndBlocksSendingUntilItIsResolved() async {
        let h = Harness()
        let editor = await h.reply()
        editor.body = "See the report."
        editor.format.linkText = "https://plan.example/report"
        editor.editingLink = true
        XCTAssertTrue(editor.requiresExplicitClose)
        h.session.dock(.minimize)
        XCTAssertFalse(editor.canAttemptSend)
        XCTAssertTrue(h.session.perform(.send))
        XCTAssertTrue(h.composer === editor)
        XCTAssertEqual(h.session.navigation.dock?.mode, .docked)
        XCTAssertEqual(editor.format.linkText, "https://plan.example/report")
        XCTAssertTrue(h.session.handle(.escape))
        XCTAssertFalse(editor.editingLink)
        XCTAssertTrue(h.composer === editor)
        XCTAssertTrue(editor.canAttemptSend)
        XCTAssertEqual(editor.body, "See the report.")
    }

    func testAnOpenSendLaterPickerNeverFallsThroughToAnImmediateSend() async {
        let h = Harness()
        let editor = await h.reply()
        editor.body = "For tomorrow"
        XCTAssertTrue(h.session.perform(.sendLater))
        let picker = editor.timePicker
        XCTAssertNotNil(picker)
        XCTAssertFalse(editor.canAttemptSend)
        XCTAssertTrue(editor.requiresExplicitClose)
        h.session.requestCloseComposer()
        XCTAssertTrue(h.composer === editor)
        XCTAssertTrue(editor.timePicker === picker)
        h.session.dock(.minimize)
        XCTAssertTrue(h.session.perform(.sendLater))
        XCTAssertEqual(h.session.navigation.dock?.mode, .docked)
        XCTAssertTrue(editor.timePicker === picker)
        XCTAssertTrue(h.session.perform(.sendAndDone))
        h.session.sendComposer()
        XCTAssertTrue(h.composer === editor)
        XCTAssertTrue(editor.timePicker === picker)
        XCTAssertTrue(h.session.handle(.escape))
        XCTAssertTrue(h.composer === editor)
        XCTAssertNil(editor.timePicker)
        XCTAssertTrue(editor.canAttemptSend)
        XCTAssertFalse(editor.requiresExplicitClose)
        XCTAssertEqual(editor.body, "For tomorrow")
    }

    func testTheSendLaterChordOpensAndShutsThePickerAndDiscardDiscards() async {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "Later."
        XCTAssertNil(composer.timePicker)
        XCTAssertTrue(h.session.perform(.sendLater))
        XCTAssertNotNil(composer.timePicker)
        XCTAssertTrue(h.session.perform(.sendLater))
        XCTAssertNil(composer.timePicker)
        XCTAssertTrue(h.session.perform(.discard))
        XCTAssertNil(h.composer)
        XCTAssertEqual(h.toasts.last?.text, "Draft discarded")
    }

    func testTheBodysChordsRunWhatTheBodyRegisteredAndAreTakenEvenWhenNothingIs() async {
        let h = Harness()
        let composer = await h.reply()
        var ran: [String] = []
        let owner = UUID()
        XCTAssertTrue(h.session.perform(.format(.bold)), "taken: the caret may be in To, and it is not passed to a menu")
        composer.chords.register(.format(.bold), owner: owner) { ran.append("bold") }
        composer.chords.register(.attach, owner: owner) { ran.append("attach") }
        XCTAssertTrue(h.session.perform(.format(.bold)))
        XCTAssertTrue(h.session.perform(.attach))
        XCTAssertTrue(h.session.perform(.paragraph(.quote)))
        XCTAssertEqual(ran, ["bold", "attach"])
    }

    func testActOnRowDonePushesUndoAndRemovesRowBeforeUndo() throws {
        let h = Harness()
        let row = try XCTUnwrap(h.session.model.rows.first)
        h.session.send(.actOnRow(.done, row))
        XCTAssertNotNil(h.session.undoStack.top)
        XCTAssertFalse(h.shown.contains(row.id.thread))
        h.session.undoTop()
        XCTAssertTrue(h.shown.contains(row.id.thread))
    }

    func testSendAndDoneOutsideMailWindowArchivesTheReplyHostAndAnnouncesItOnce() async throws {
        let h = Harness()
        h.session.show(.drafts)
        let target = id("invite")
        XCTAssertFalse(h.session.model.rows.contains { $0.id == target })
        h.session.begin(.replyAll(target))
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        composer.body = "Thanks."
        var advanced: [MailConversationID] = []
        let observation = h.session.sentAndDone.sink { advanced.append($0) }
        h.session.sendComposer(thenDone: true)
        let thread = await h.conversation("invite")
        XCTAssertEqual(thread?.inInbox, false)
        XCTAssertEqual(advanced, [target])
        XCTAssertEqual(h.session.undoStack.count, 1)
        observation.cancel()
    }

    func testSendAndDoneSendsAndMarksDoneAsOneActionWithOneUndoEntry() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "On it."
        h.session.sendComposer(thenDone: true)

        XCTAssertNil(h.composer)
        XCTAssertFalse(h.shown.contains("q3"), "the conversation is Done: out of the inbox in the same turn")
        let conversation = try await conversationOf(h, "q3")
        XCTAssertFalse(conversation.inInbox)
        XCTAssertEqual(conversation.messages.count, 4, "and the message is in it")
        XCTAssertEqual(h.session.undoStack.count, 1, "one entry for both")
        guard case .send(_, let holdEnds, let doneSubject)? = h.session.undoStack.top?.kind else {
            return XCTFail("the entry is the send")
        }
        XCTAssertEqual(holdEnds, h.now.addingTimeInterval(10))
        XCTAssertEqual(doneSubject, "Q3 numbers before Thursday")
        XCTAssertEqual(h.session.undoStack.top?.description, "Sent and archived")
        XCTAssertGreaterThan(h.session.undoStack.top?.receipt.sequence ?? 0, 0, "completed with the send's receipt")
        XCTAssertEqual(h.toasts.last?.text, "Sending \u{00B7} archived")
        XCTAssertEqual(h.toasts.last?.action, .undo)
        XCTAssertEqual(h.toasts.last?.lasts, 10)
    }

    func testOneUndoReversesBothTheSendAndTheDone() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "On it."
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer(thenDone: true)
        h.now = h.now.addingTimeInterval(4)

        XCTAssertTrue(h.press("z"))
        await h.session.settle()

        XCTAssertTrue(h.session.undoStack.isEmpty, "one press, and nothing is left to undo")
        XCTAssertTrue(h.shown.contains("q3"), "the row is back in the inbox")
        let conversation = try await conversationOf(h, "q3")
        XCTAssertTrue(conversation.inInbox)
        XCTAssertEqual(conversation.messages.count, 3, "nothing was sent")
        let back = try XCTUnwrap(h.composer, "the composer is open again")
        await back.waitForDraft()
        XCTAssertEqual(back.draftID, draft)
        XCTAssertEqual(back.body, "On it.")
        XCTAssertEqual(h.session.openConversation, id("q3"), "and so is the conversation, as it was")
        XCTAssertEqual(h.toasts.last, MailToast(text: "Undone", action: nil))
    }

    func testUndoingSendAndDoneAfterTheHoldUnsendsNothingAndPutsTheConversationBackInTheInbox() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "On it."
        h.session.sendComposer(thenDone: true)
        h.now = h.now.addingTimeInterval(MailSession.undoHold + 5)

        XCTAssertTrue(h.press("z"))
        await h.session.settle()

        XCTAssertEqual(h.toasts.last,
                       MailToast(text: "Already sent. \u{201C}Q3 numbers before Thursday\u{201D} is back in the inbox.",
                                 action: nil))
        XCTAssertNil(h.composer)
        XCTAssertTrue(h.shown.contains("q3"))
        let conversation = try await conversationOf(h, "q3")
        XCTAssertTrue(conversation.inInbox, "the Done is undone")
        XCTAssertEqual(conversation.messages.count, 4, "and the message stays sent")
        XCTAssertNil(conversation.messages.last?.delivery)
    }

    func testSendAndDoneWithAPaneMovesTheCursorOnAsDoneDoes() async throws {
        let h = Harness()
        h.session.setPaneVisible(true)
        let composer = await h.reply()
        composer.body = "On it."
        h.session.sendComposer(thenDone: true)
        XCTAssertEqual(h.session.model.cursor, id("invite"), "the successor of its place, as for Done")
        XCTAssertFalse(h.shown.contains("q3"))
        XCTAssertEqual(h.session.undoStack.count, 1)
    }

    func testSendAndDoneOnANewMessageIsAPlainSendBecauseThereIsNothingToMarkDone() async throws {
        let h = Harness()
        h.press("c")
        let composer = h.composer!
        await composer.waitForDraft()
        composer.toText = "new@person.example,"
        composer.body = "Hi"
        h.session.sendComposer(thenDone: true)
        XCTAssertEqual(h.shown.count, 40, "nothing was marked Done")
        XCTAssertEqual(h.toasts.last?.text, "Sending")
        XCTAssertEqual(h.session.undoStack.count, 1)
    }

    func testSendingNeverLeavesTheSource() async throws {
        let h = Harness()
        let composer = await h.reply()
        composer.body = "x"
        let draft = try XCTUnwrap(composer.draftID)
        h.session.sendComposer()
        XCTAssertTrue(h.source.hasUnfinishedSends)
        await h.source.finishSends(within: 0)
        XCTAssertFalse(h.source.hasUnfinishedSends)
        let gone = await h.source.draft(draft)
        XCTAssertNil(gone)
        let cancelled = await h.source.cancelSend(draft)
        XCTAssertFalse(cancelled, "it has left")
        let sent = try await lastMessage(h, "q3")
        XCTAssertTrue(sent.id.message.contains(MailMessageDisplay.sampleMark))
        XCTAssertEqual(MailMessageDisplay(sent).sampleNote, "Sample \u{00B7} nothing was really sent")
    }

    func testSaveOfADraftThatIsGoneIsIgnored() async throws {
        let source = MailFixtureSource()
        var draft = await source.newDraft(.new(account: nil))
        source.discard(MailDraftDiscard(viewed: draft))
        draft.subject = "late"
        source.save(draft)
        let found = await source.draft(draft.id)
        XCTAssertNil(found)
    }

    func testTheRowOfAConversationWithAKeptDraftSaysSoAndOnlyWhileItIs() async throws {
        let source = MailFixtureSource()
        var draft = await source.newDraft(.reply(to: MailMessageID(account: account, message: "q3~3")))
        draft.body = MailPlainText.text("First line\nSecond")
        source.save(draft)
        var rows: [MailRow] = []
        let watching = source.observeList(MailScope(place: .mailbox(.inbox)), limit: 100) { rows = $0.rows }
        XCTAssertEqual(rows.first { $0.id == id("q3") }?.reason, .draft(firstLine: "First line"))
        source.discard(MailDraftDiscard(viewed: draft))
        XCTAssertNil(rows.first { $0.id == id("q3") }?.reason)
        withExtendedLifetime(watching) {}
    }

    func testASaveThatSaysNothingNewPublishesNothing() async throws {
        let source = MailFixtureSource()
        var draft = await source.newDraft(.reply(to: MailMessageID(account: account, message: "q3~3")))
        draft.body = MailPlainText.text("Same words")
        source.save(draft)
        var heard = 0
        let watching = source.observeConversation(id("q3")) { _ in heard += 1 }
        XCTAssertEqual(heard, 1, "the first reading")
        source.save(draft)
        draft.editedAt = Date()
        source.save(draft)
        XCTAssertEqual(heard, 1, "nothing a screen shows changed")
        draft.body = MailPlainText.text("Other words")
        source.save(draft)
        XCTAssertEqual(heard, 2)
        withExtendedLifetime(watching) {}
    }
    func testConflictReplacementReplacesEditorTextRatherThanAppendingIt() async throws {
        let h = Harness()
        let model = await h.reply()
        model.rich = AttributedString("Unsaved local text")
        let draftID = try XCTUnwrap(model.draftID)
        let stored = await h.source.draft(draftID)
        var remote = try XCTUnwrap(stored)
        remote.body = MailPlainText.text("Chosen Gmail text")
        remote.editToken = "replacement-baseline"
        model.replaceAfterResolution(remote)
        XCTAssertEqual(String(model.rich.characters), "Chosen Gmail text")
        model.flush()
        let saved = await h.source.draft(remote.id)
        XCTAssertEqual(saved?.editToken, "replacement-baseline")
    }

    func testSendAndDoneIsIntegratedAndGuardsRefusedHostFallingBackToPlainSend() async throws {
        XCTAssertTrue(MailAction.sendAndDone.isIntegratedGmailAction)
        let deniedHost = id("q3")
        let h = Harness(allowsTarget: { target in
            switch target {
            case .conversations(let ids): return !ids.contains(deniedHost)
            case .reading(let rows): return !rows.contains(where: { $0.id == deniedHost })
            default: return true
            }
        })
        let composer = await h.reply()
        composer.body = "Fallback plain send body."
        h.session.sendComposer(thenDone: true)
        XCTAssertNil(h.session.pendingSend)
        XCTAssertEqual(h.toasts.last?.text, "Sending")
        XCTAssertTrue(h.shown.contains("q3"))
    }

    func testExternalSendAndDoneUsesInboxScopeForUndo() async throws {
        let h = Harness()
        h.session.show(.done)
        h.session.begin(.reply(id("q3")))
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        composer.body = "Cross-mailbox reply."
        h.session.sendComposer(thenDone: true)
        XCTAssertNil(h.session.pendingSend)
        XCTAssertEqual(h.session.undoStack.top?.scope, MailSession.inbox)
        XCTAssertEqual(h.toasts.last?.text, "Sending \u{00B7} archived")
    }

    func testVoiceFeedbackCapturesUnchangedRewriteFactOnlyRegeneratedAndDiscardedDrafts() async throws {
        let h1 = Harness()
        var events1: [MailVoiceDraftEvent] = []
        h1.session.onVoiceFeedback = { events1.append($0) }
        let c1 = await h1.reply()
        c1.writeAssistantDraft("Yes, Tuesday works for me.")
        XCTAssertNil(c1.recordAssistantDraftApplied(
            "Yes, Tuesday works for me.",
            account: account,
            register: "directRecipient",
            inboundPrompt: "Can we meet Tuesday?"
        ))
        h1.session.sendComposer()
        XCTAssertEqual(events1.count, 1)
        XCTAssertEqual(events1.first?.outcome, .sentUnchanged)
        XCTAssertEqual(events1.first?.editRatio ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertNil(c1.voiceDraftTracking)

        let h2 = Harness()
        var events2: [MailVoiceDraftEvent] = []
        h2.session.onVoiceFeedback = { events2.append($0) }
        let c2 = await h2.reply()
        c2.writeAssistantDraft("Dear Sam, thank you for reaching out about Thursday. I would be happy to discuss next steps.")
        _ = c2.recordAssistantDraftApplied(
            "Dear Sam, thank you for reaching out about Thursday. I would be happy to discuss next steps.",
            account: account,
            register: "directRecipient",
            inboundPrompt: "Thursday?"
        )
        c2.body = "Thursday at 2 works."
        h2.session.sendComposer()
        XCTAssertEqual(events2.count, 1)
        XCTAssertEqual(events2.first?.outcome, .sentHeavilyRewritten)
        let kto2 = MailVoiceFeedbackClassifier.ktoRecords(
            from: try XCTUnwrap(events2.first),
            referenceDateMillis: Int64(h2.now.timeIntervalSince1970 * 1_000)
        )
        XCTAssertEqual(kto2.map(\.desirable), [false, true])

        let h3 = Harness()
        var events3: [MailVoiceDraftEvent] = []
        h3.session.onVoiceFeedback = { events3.append($0) }
        let c3 = await h3.reply()
        c3.writeAssistantDraft("I will send the $500 invoice to sam@plan.example on March 12 at 2pm.")
        _ = c3.recordAssistantDraftApplied(
            "I will send the $500 invoice to sam@plan.example on March 12 at 2pm.",
            account: account,
            register: "external",
            inboundPrompt: "Invoice details?"
        )
        c3.body = "I will send the $750 invoice to alex@plan.example on April 3 at 4:30pm."
        h3.session.sendComposer()
        XCTAssertEqual(events3.count, 1)
        XCTAssertEqual(events3.first?.outcome, .sentFactOnlyEdit)

        let h4 = Harness()
        var events4: [MailVoiceDraftEvent] = []
        h4.session.onVoiceFeedback = { events4.append($0) }
        let c4 = await h4.reply()
        c4.writeAssistantDraft("First draft option.")
        _ = c4.recordAssistantDraftApplied(
            "First draft option.",
            account: account,
            register: "external",
            inboundPrompt: "Sync?"
        )
        c4.writeAssistantDraft("Second draft option.")
        if let regen = c4.recordAssistantDraftApplied(
            "Second draft option.",
            account: account,
            register: "external",
            inboundPrompt: "Sync?"
        ) {
            h4.session.recordVoiceFeedback(regen)
        }
        XCTAssertEqual(events4.map(\.outcome), [.regenerated])
        h4.session.sendComposer()
        XCTAssertEqual(events4.map(\.outcome), [.regenerated, .sentUnchanged])
        XCTAssertEqual(events4.last?.generatedDraft, "Second draft option.")

        let h5 = Harness()
        var events5: [MailVoiceDraftEvent] = []
        h5.session.onVoiceFeedback = { events5.append($0) }
        let c5 = await h5.reply()
        c5.writeAssistantDraft("Draft to discard.")
        _ = c5.recordAssistantDraftApplied(
            "Draft to discard.",
            account: account,
            register: "external",
            inboundPrompt: "Newsletter"
        )
        h5.session.discardComposer()
        XCTAssertEqual(events5.count, 1)
        XCTAssertEqual(events5.first?.outcome, .deletedWithoutReply)
        XCTAssertNil(events5.first?.finalSentBody)

        let h6 = Harness()
        var events6: [MailVoiceDraftEvent] = []
        h6.session.onVoiceFeedback = { events6.append($0) }
        let c6 = await h6.reply()
        c6.writeAssistantDraft("Sounds good, I can join the architecture review meeting tomorrow morning at ten.")
        c6.registerOvernightAssistantDraft(
            "Sounds good, I can join the architecture review meeting tomorrow morning at ten.",
            account: account,
            register: "sameDomain",
            inboundPrompt: "Review?"
        )
        c6.body = "Sounds good, I can join the architecture review call tomorrow morning at ten."
        h6.session.sendComposer()
        XCTAssertEqual(events6.count, 1)
        XCTAssertEqual(events6.first?.outcome, .sentLightlyEdited)
        XCTAssertEqual(events6.first?.register, "sameDomain")
    }

    func testArchiveOnSendDefaultsEnabledAndRepliesArchiveOnSend() async throws {
        let suiteName = "MailComposerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let source = MailFixtureSource()
        let session = MailSession(source: source, now: source.now, deviceName: "Mac", defaults: defaults, present: { _, _ in })
        session.enter()
        XCTAssertTrue(session.navigation.archiveOnSend)

        XCTAssertTrue(session.handle(.character("r"), shift: false, typed: "r"))
        let reply = try XCTUnwrap(session.composer)
        await reply.waitForDraft()
        reply.body = "On it."
        XCTAssertTrue(session.perform(.send))
        XCTAssertFalse(session.model.rows.contains { $0.id == id("q3") })
        let archivedThread = await source.conversation(id("q3"))
        XCTAssertEqual(archivedThread?.inInbox, false)

        session.begin(.new, from: account)
        let standalone = try XCTUnwrap(session.composer)
        await standalone.waitForDraft()
        standalone.to = [MailPerson(name: nil, address: "noor@plan.example", isMe: false, isKnown: false, fromTheirMail: false)]
        standalone.subject = "Standalone"
        standalone.body = "Hello"
        let beforeInbox = session.model.rows.count
        session.sendComposer()
        XCTAssertEqual(session.model.rows.count, beforeInbox)
    }

    func testTurningOffArchiveOnSendLeavesReplyInInboxAndPersists() async throws {
        let suiteName = "MailComposerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let source1 = MailFixtureSource()
        let s1 = MailSession(source: source1, now: source1.now, deviceName: "Mac", defaults: defaults, present: { _, _ in })
        s1.enter()
        s1.navigation.setArchiveOnSend(false)

        let source2 = MailFixtureSource()
        let s2 = MailSession(source: source2, now: source2.now, deviceName: "Mac", defaults: defaults, present: { _, _ in })
        s2.enter()
        XCTAssertFalse(s2.navigation.archiveOnSend)

        XCTAssertTrue(s2.handle(.character("r"), shift: false, typed: "r"))
        let reply = try XCTUnwrap(s2.composer)
        await reply.waitForDraft()
        reply.body = "Keeping in inbox."
        s2.sendComposer()
        XCTAssertTrue(s2.model.rows.contains { $0.id == id("q3") })

        XCTAssertTrue(s2.handle(.character("r"), shift: false, typed: "r"))
        let explicit = try XCTUnwrap(s2.composer)
        await explicit.waitForDraft()
        explicit.body = "Archive anyway."
        XCTAssertTrue(s2.perform(.sendAndDone))
        XCTAssertFalse(s2.model.rows.contains { $0.id == id("q3") })
    }

    func testMetadataRevocationDoesNotReplaceTypedContentOrRecipients() async throws {
        let h = Harness()
        var draft = await h.source.newDraft(.new(account: nil))
        draft.body = MailRichText.text(AttributedString("Initial"))
        draft.syncState = .gmail
        draft.receivedOvernight = true
        h.source.save(draft)
        h.session.begin(.continuing(draft.id))
        let model = try XCTUnwrap(h.composer)
        await model.waitForDraft()
        XCTAssertTrue(model.showsReceivedOvernightDraft)
        model.ccText = "other@plan.example"
        draft.receivedOvernight = false
        model.refreshCleanDraft(draft)
        XCTAssertFalse(model.showsReceivedOvernightDraft)
        XCTAssertEqual(model.ccText, "other@plan.example")
        model.body = "Keep my new text"
        draft.body = MailPlainText.text("Another revision")
        draft.editToken = "remote"
        model.refreshCleanDraft(draft)
        XCTAssertEqual(model.body, "Keep my new text")
        XCTAssertEqual(model.ccText, "other@plan.example")
    }

    func testSameTextFromAnotherRevisionRevokesVoiceAttributionAndUndo() async throws {
        for resolve in [false, true] {
            for sent in [false, true] {
                let h = Harness()
                var draft = await h.source.newDraft(.new(account: nil))
                draft.conversation = .init(account: draft.account, thread: "thread")
                draft.body = MailRichText.text(AttributedString("Tuesday works."))
                draft.syncState = .gmail
                h.source.save(draft)
                h.session.begin(.continuing(draft.id))
                let model = try XCTUnwrap(h.composer)
                await model.waitForDraft()
                let assistant = MailComposerAssistantCoordinator()
                let run = MailAIRun(outcome: .draft(model.body), model: "local", thinking: .off)
                assistant.show(run, instruction: nil, answers: nil, overnight: true, for: model)
                model.registerOvernightAssistantDraft(model.body, account: draft.account, register: "external", inboundPrompt: "When?")
                XCTAssertNotNil(model.voiceDraftTracking)
                XCTAssertTrue(model.canUndoAssistantDraft)
                XCTAssertTrue(assistant.isCurrent(for: model))
                draft.editToken = "new-version"
                draft.receivedOvernight = resolve
                if resolve { model.replaceAfterResolution(draft) }
                else { model.refreshCleanDraft(draft) }
                XCTAssertFalse(assistant.isCurrent(for: model))
                await assistant.showOvernightOutcome(session: h.session, model: model)
                XCTAssertNil(assistant.aiDisplay)
                XCTAssertNil(model.voiceDraftTracking)
                XCTAssertFalse(model.canUndoAssistantDraft)
                XCTAssertEqual(model.showsReceivedOvernightDraft, resolve)
                model.undoAssistantDraft()
                XCTAssertEqual(model.body, "Tuesday works.")
                if sent { XCTAssertNil(model.consumeVoiceDraftSent(finalBody: model.body)) }
                else { XCTAssertNil(model.consumeVoiceDraftDiscarded()) }
            }
        }
    }

    func testImportedDraftOffersAttributionWithoutRegisteringRemoteTextForTrainingOrUndo() async throws {
        let h = Harness()
        var events: [MailVoiceDraftEvent] = []
        h.session.onVoiceFeedback = { events.append($0) }
        let model = await h.reply()
        model.body = "Tuesday works."
        model.draft?.receivedOvernight = true
        let assistant = MailComposerAssistantCoordinator()
        await assistant.showOvernightOutcome(session: h.session, model: model, fetchOvernightOutcome: { _ in
            XCTFail("Imported text reached local attribution")
            return nil
        })
        XCTAssertTrue(model.showsReceivedOvernightDraft)
        XCTAssertNil(assistant.aiDisplay)
        XCTAssertFalse(model.canUndoAssistantDraft)
        model.body = "Thursday, please."
        XCTAssertFalse(model.showsReceivedOvernightDraft)
        model.undoAssistantDraft()
        XCTAssertEqual(model.body, "Thursday, please.")
        XCTAssertTrue(events.isEmpty)
    }

    func testOvernightDraftRegistrationEnablesOneClickUndoWithoutBreakingVoiceTracking() async throws {
        let h = Harness()
        var events: [MailVoiceDraftEvent] = []
        h.session.onVoiceFeedback = { events.append($0) }
        let composer = await h.reply()
        let aiBody = "Tuesday at 2 PM works for me."
        composer.body = aiBody
        XCTAssertFalse(composer.canUndoAssistantDraft)

        composer.registerOvernightAssistantDraft(
            aiBody,
            account: account,
            register: "external",
            inboundPrompt: "Can we meet Tuesday?"
        )
        XCTAssertTrue(composer.canUndoAssistantDraft)

        composer.undoAssistantDraft()
        XCTAssertEqual(composer.body, "")
        XCTAssertFalse(composer.canUndoAssistantDraft)

        let hEdited = Harness()
        let editedComposer = await hEdited.reply()
        editedComposer.body = "I already rewrote this reply."
        editedComposer.registerOvernightAssistantDraft(
            aiBody,
            account: account,
            register: "external",
            inboundPrompt: "Can we meet Tuesday?"
        )
        XCTAssertFalse(editedComposer.canUndoAssistantDraft)
        XCTAssertEqual(editedComposer.body, "I already rewrote this reply.")

        h.session.discardComposer()
        XCTAssertEqual(events.map(\.outcome), [.deletedWithoutReply])
    }

    func testLoadFailureLocksEditingAndRequiresDiscardConfirmationOnlyWithContent() async throws {
        let h = Harness()
        h.source.threads[id("q3")] = nil
        h.session.begin(.reply(id("q3")))
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        XCTAssertTrue(composer.failed)
        XCTAssertFalse(composer.isReady)
        XCTAssertTrue(composer.isEditingDisabled)
        XCTAssertFalse(composer.hasContent)
        XCTAssertFalse(composer.needsDiscardConfirmation)

        composer.body = "Typed before failure"
        XCTAssertTrue(composer.hasContent)
        XCTAssertTrue(composer.needsDiscardConfirmation)

        composer.body = ""
        XCTAssertFalse(composer.needsDiscardConfirmation)
        h.session.closeComposer()
        XCTAssertNil(h.composer)
    }

    func testAnUnsavedFailedDraftCannotBeSilentlyClosedByDragEscapeOrTrash() async throws {
        let h = Harness()
        h.source.threads[id("q3")] = nil
        h.session.begin(.reply(id("q3")))
        let composer = try XCTUnwrap(h.composer)
        composer.body = "Still writing"
        await composer.waitForDraft()
        XCTAssertTrue(composer.failed)
        h.session.dock(.minimize)
        h.session.dock(.dragEnded(translation: 220))
        XCTAssertEqual(h.session.navigation.dock?.mode, .docked)
        XCTAssertTrue(composer.confirmingDiscard)
        composer.confirmingDiscard = false
        XCTAssertTrue(h.session.handle(.escape))
        XCTAssertTrue(composer.confirmingDiscard)
        composer.confirmingDiscard = false
        h.session.discardComposer()
        XCTAssertTrue(composer.confirmingDiscard)
        XCTAssertTrue(h.composer === composer)
        XCTAssertEqual(composer.body, "Still writing")
    }

    func testTypingIsIgnoredWhenComposerLoadFailed() async throws {
        let h = Harness()
        h.source.threads[id("q3")] = nil
        h.session.begin(.reply(id("q3")), requestFocus: false)
        let composer = try XCTUnwrap(h.composer)
        await composer.waitForDraft()
        XCTAssertTrue(composer.failed)
        XCTAssertFalse(composer.awaitingFocus)
        XCTAssertNil(composer.focusRequest)

        XCTAssertTrue(h.press("a"))
        XCTAssertTrue(h.session.handle(.returnKey))
        XCTAssertTrue(h.session.handle(.delete))
        XCTAssertEqual(composer.typedAhead, "")
        XCTAssertFalse(composer.awaitingFocus)
        XCTAssertNil(composer.focusRequest)

        XCTAssertTrue(h.session.handle(.escape))
        XCTAssertNil(h.composer)
    }

    func testTheFirstLoadKeepsEarlySubjectPeopleAndUnfinishedInput() async throws {
        let h = Harness()
        h.session.begin(.new)
        let editor = try XCTUnwrap(h.composer)
        XCTAssertFalse(editor.isReady)
        editor.toText = "noor@plan.example,"
        editor.ccText = "team@plan.example;"
        editor.bccText = "still typing"
        editor.subject = "Planning"
        editor.body = "Thursday works."
        await editor.waitForDraft()
        XCTAssertEqual(editor.bccText, "still typing")
        XCTAssertEqual(editor.sendProblem(), .notAnAddress("still typing"))
        XCTAssertEqual(editor.problemField, .bcc)
        editor.bccText = "private@plan.example"
        editor.flush()
        let draft = try XCTUnwrap(h.source.drafts[try XCTUnwrap(editor.draftID)])
        XCTAssertEqual(draft.to.map(\.address), ["noor@plan.example"])
        XCTAssertEqual(draft.cc.map(\.address), ["team@plan.example"])
        XCTAssertEqual(draft.bcc.map(\.address), ["private@plan.example"])
        XCTAssertEqual(draft.subject, "Planning")
        XCTAssertEqual(MailPlainText.string(draft.body), "Thursday works.")
    }

    func testEarlyBlindCopyWinsOverAnAutomaticVisibleRecipient() async throws {
        let h = Harness()
        h.session.begin(.replyAll(id("q3")))
        let editor = try XCTUnwrap(h.composer)
        let person = MailFixtureConversations.jane
        editor.accept(person, into: .bcc)
        await editor.waitForDraft()
        XCTAssertFalse((editor.to + editor.cc).contains { $0.address == person.address })
        XCTAssertEqual(editor.bcc.map(\.address), [person.address])
        XCTAssertTrue(editor.shows(.bcc))
    }

    func testOpeningFromAnAddressKeepsASecondAddressInProgress() async throws {
        let h = Harness()
        let person = MailFixtureConversations.jane
        h.session.begin(.new, recipient: person)
        let editor = try XCTUnwrap(h.composer)
        editor.focusLanded(on: .to)
        editor.toText = "one more"
        await editor.waitForDraft()
        XCTAssertEqual(editor.to.map(\.address), [person.address])
        XCTAssertEqual(editor.toText, "one more")
        XCTAssertEqual(editor.focusRequest?.field, .to)
    }

    func testRetryLoadRecoversPreservingTypedTextAndInitialRecipient() async throws {
        let h = Harness()
        let stored = try XCTUnwrap(h.source.threads[id("q3")])
        h.source.threads[id("q3")] = nil
        h.session.begin(.reply(id("q3")))
        let composer = try XCTUnwrap(h.composer)
        composer.body = "Keep this text"
        await composer.waitForDraft()
        XCTAssertTrue(composer.failed)
        XCTAssertFalse(composer.isReady)
        XCTAssertTrue(composer.isEditingDisabled)
        XCTAssertTrue(composer.needsDiscardConfirmation)

        h.source.threads[id("q3")] = stored
        composer.retryLoad()
        XCTAssertFalse(composer.failed)
        await composer.waitForDraft()
        XCTAssertFalse(composer.failed)
        XCTAssertTrue(composer.isReady)
        XCTAssertFalse(composer.isEditingDisabled)
        XCTAssertFalse(composer.needsDiscardConfirmation)
        XCTAssertEqual(composer.body, "Keep this text")
        composer.flush()
        let draftID = try XCTUnwrap(composer.draftID)
        let saved = await h.source.draft(draftID)
        XCTAssertEqual(MailPlainText.string(try XCTUnwrap(saved).body), "Keep this text")

        let h2 = Harness()
        let draft = await h2.source.newDraft(.new(account: nil))
        h2.source.drafts[draft.id] = nil
        let recipient = MailPerson(name: "Noor Haddad", address: "noor@plan.example", isMe: false, isKnown: true, fromTheirMail: false)
        h2.session.begin(.continuing(draft.id), recipient: recipient)
        let retried = try XCTUnwrap(h2.composer)
        await retried.waitForDraft()
        XCTAssertTrue(retried.failed)
        XCTAssertTrue(retried.to.isEmpty)

        h2.source.drafts[draft.id] = draft
        retried.retryLoad()
        await retried.waitForDraft()
        XCTAssertFalse(retried.failed)
        XCTAssertTrue(retried.isReady)
        XCTAssertFalse(retried.isEditingDisabled)
        XCTAssertEqual(retried.to.map(\.address), ["noor@plan.example"])
        XCTAssertEqual(retried.focusRequest?.field, .subject)
    }

}
#endif
