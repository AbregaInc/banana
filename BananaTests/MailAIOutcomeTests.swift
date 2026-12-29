#if !BANANA_PUBLIC
import XCTest
import GRDB

final class MailAIOutcomeTests: XCTestCase {
    private let picker = MailReplyPicker.Picker(reply: .needed, questions: [
        .init(question: "Cancel the pickup too?", control: .yesNo, options: [], quote: "Do you want me to cancel?"),
        .init(question: "Which day for the swap?", control: .pickOne, options: ["Tuesday", "Thursday"], quote: "Tuesday or Thursday"),
        .init(question: "Which crates?", control: .pickMany, options: ["Apples", "Pears", "Plums"], quote: "apples, pears or plums"),
    ])

    func testAnswersBecomeTheNextInstructionInTheEmailsOrder() {
        var form = MailPickerForm(picker)
        XCTAssertFalse(form.canWrite)
        form.choose("Yes", at: 0)
        form.choose("Plums", at: 2)
        form.choose("Apples", at: 2)
        XCTAssertEqual(form.instruction(), "Write my reply. My answers: Cancel the pickup too? → Yes; Which crates? → Apples, Plums")
        form.choose("Yes", at: 0)
        form.choose("Tuesday", at: 1)
        form.choose("Thursday", at: 1)
        form.other = "  Ask about the invoice  "
        XCTAssertEqual(form.instruction(),
                       "Write my reply. My answers: Which day for the swap? → Thursday; Which crates? → Apples, Plums; Ask about the invoice")
        XCTAssertEqual(form.summary(), "Which day for the swap? → Thursday\nWhich crates? → Apples, Plums\nAsk about the invoice")
    }

    func testFreeAnswerAloneAndTypedControls() {
        let typed = MailReplyPicker.Picker(reply: .needed, questions: [
            .init(question: "How many units?", control: .amount, options: [], quote: "How many?"),
            .init(question: "When can you come?", control: .dateTime, options: [], quote: "When?"),
            .init(question: "Which address?", control: .text, options: [], quote: "Where?"),
        ])
        var form = MailPickerForm(typed)
        form.other = "Say thanks"
        XCTAssertTrue(form.canWrite)
        XCTAssertEqual(form.instruction(), "Write my reply. Say thanks")
        form.other = ""
        form.texts[0] = " 20 "
        form.texts[2] = "   "
        form.dates[1] = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(form.instruction(formatDate: { _ in "Friday 3 pm" }),
                       "Write my reply. My answers: How many units? → 20; When can you come? → Friday 3 pm")
        XCTAssertEqual(form.options(0), [])
        XCTAssertLessThanOrEqual(MailPickerForm(typed).instruction().count, 1000)
    }

    func testDisplayStateForEachOutcome() {
        XCTAssertEqual(MailAIDisplay(.draft("Hi")), .draft("Hi"))
        XCTAssertTrue(MailAIDisplay(.draft("Hi")).isDraft)
        XCTAssertEqual(MailAIDisplay(.questions(picker)), .picker(picker))
        XCTAssertEqual(MailAIDisplay(.note("They already paid.")), .line("They already paid."))
        XCTAssertEqual(MailAIDisplay(.noReply("A shipping notice.")), .line("A shipping notice."))
        XCTAssertEqual(MailAIDisplay(.noReply("  ")), .line(MailAIDisplay.noReplyDefault))
        XCTAssertFalse(MailAIDisplay(.note("x")).isDraft)
    }

    func testStoredOutcomeRoundTripsEveryKind() throws {
        for outcome in [MailAIOutcome.questions(picker), .note("n"), .noReply("r"), .draft("d")] {
            let run = MailAIRun(outcome: outcome, model: "m", thinking: .low, tools: ["read_thread": 2])
            let data = try XCTUnwrap(MailAIStoredOutcome(run, anchor: "a1").data)
            let back = try XCTUnwrap(MailAIStoredOutcome.decode(data))
            XCTAssertEqual(back.anchor, "a1")
            XCTAssertEqual(back.run, run)
        }
    }

    func testOvernightOutcomeTableMigratesAndRoundTripsAcrossRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mail-ai-outcome-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let (directories, stores, store) = try await Task.detached {
            let directories = try MailDirectories(root: root)
            let stores = try MailStores.open(directories, migrations: MailSlices.migrations())
            return (directories, stores, try MailIntentStore(directories: directories))
        }.value
        let thread = MailConversationID(account: "a@example.com", thread: "t1")
        let run = MailAIRun(outcome: .questions(picker), model: "m", thinking: .low, tools: ["check_reply": 1])
        let payload = try XCTUnwrap(MailAIStoredOutcome(run, anchor: "m2").data)
        let gated = try await store.insertOvernightOutcome(payload, scope: "s", conversation: thread,
            anchor: MailMessageID(account: thread.account, message: "m2"), rfcID: "<m2@plan.example>", stores: stores, isEnabled: { true })
        XCTAssertFalse(gated)
        let none = try await store.overnightOutcome(scope: "s", conversation: thread)
        XCTAssertNil(none)
        try await store.recordOvernightOutcome(payload, scope: "s", conversation: thread, anchor: "m2")
        let reopened = try await Task.detached { try MailIntentStore(directories: directories) }.value
        let found = try await reopened.overnightOutcome(scope: "s", conversation: thread)
        XCTAssertEqual(found?.anchor, "m2")
        XCTAssertEqual(found.flatMap { MailAIStoredOutcome.decode($0.payload) }?.run, run)
        let otherScope = try await reopened.overnightOutcome(scope: "other", conversation: thread)
        XCTAssertNil(otherScope)
        let clearedMatch = try await reopened.clearOvernightOutcome(scope: "s", matching: MailOvernightRecord(
            scope: "s", conversation: thread, anchor: MailMessageID(account: thread.account, message: "m2"), payload: payload))
        XCTAssertTrue(clearedMatch)
        let cleared = try await reopened.overnightOutcome(scope: "s", conversation: thread)
        XCTAssertNil(cleared)
    }

    func testFeedbackCarriesTheOutcomeAndFactsNeverTheEmail() throws {
        let email = "Do you want me to cancel the apple crate pickup as well? Account 4471."
        let run = MailAIRun(outcome: .draft("Yes, please cancel it."), model: "qwen-mail", thinking: .low,
                            tools: ["read_thread": 1, "check_reply": 2])
        let feedback = MailAIFeedback(run: run, instruction: "Say yes", answers: nil, overnight: true)

        let rating = feedback.rating(.up)
        XCTAssertEqual(rating.kind, .rating)
        XCTAssertEqual(rating.page, "mail")
        XCTAssertNil(rating.note)
        XCTAssertTrue(rating.attachments.isEmpty, "the service refuses a rating with content")
        XCTAssertEqual(rating.context["tools"], .number(3))
        XCTAssertEqual(rating.context["model"], .text("qwen-mail"))
        XCTAssertEqual(rating.context["overnight"], .flag(true))

        let report = feedback.report(note: "  too formal ")
        XCTAssertEqual(report.kind, .problem)
        XCTAssertEqual(report.note, "too formal")
        XCTAssertEqual(report.context["rating"], .text("down"))
        let attachment = try XCTUnwrap(report.attachments.first)
        XCTAssertEqual(attachment.name, .ai)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: attachment.data) as? [String: Any])
        XCTAssertEqual(json["outcome"] as? String, "draft")
        XCTAssertEqual(json["text"] as? String, "Yes, please cancel it.")
        XCTAssertEqual(json["instruction"] as? String, "Say yes")
        XCTAssertEqual(json["thinking"] as? String, "low")
        XCTAssertEqual(json["tools"] as? [String: Int], ["read_thread": 1, "check_reply": 2])
        let body = String(decoding: try XCTUnwrap(report.body(device: .init(platform: "mac", channel: "dev", variant: "beta",
            version: "1", os: "26", model: "Mac"))), as: UTF8.self)
        XCTAssertFalse(body.contains("4471"))
        XCTAssertFalse(String(decoding: attachment.data, as: UTF8.self).contains(email))
        XCTAssertNil(feedback.report(note: " ").note)

        var form = MailPickerForm(picker)
        form.choose("No", at: 0)
        let asked = MailAIFeedback(run: MailAIRun(outcome: .questions(picker), model: nil, thinking: .off),
                                   instruction: nil, answers: form.summary()).payload
        XCTAssertEqual(asked.outcome, "questions")
        XCTAssertEqual(asked.questions, picker.questions.map(\.question))
        XCTAssertEqual(asked.answers, "Cancel the pickup too? → No")
        XCTAssertNil(asked.instruction)
    }

    @MainActor
    func testOvernightControlsNeverClaimMissingOrSupersededHumanContent() async throws {
        for missing in [true, false] {
            let source = MailFixtureSource()
            let session = MailSession(source: source, now: source.now, deviceName: "Test", present: { _, _ in })
            session.enter()
            let target = try XCTUnwrap(session.model.rows.first?.id)
            session.begin(.reply(target), requestFocus: false)
            let editor = try XCTUnwrap(session.composer)
            await editor.waitForDraft()
            let anchor = try XCTUnwrap(editor.replyToMessage)
            let conversation = try XCTUnwrap(editor.host)
            let current = try XCTUnwrap(editor.currentDraft())
            let original = "Thursday after lunch works."
            let human = "No. Keep the appointment as planned."
            let changed = MailDraft(id: MailOvernightDrafts.draftID(for: conversation, anchor: anchor),
                conversation: conversation, account: current.account, isReply: true, isForward: false,
                from: current.from, to: current.to, cc: current.cc, bcc: current.bcc, subject: current.subject,
                body: MailPlainText.text(human), signature: current.signature, quote: current.quote,
                attachments: [], format: .banana, schedule: nil, remindIfNoReply: nil, delivery: nil,
                encodedBytes: 0, editedAt: source.now, replyToMessage: anchor)
            editor.replaceAfterResolution(changed)
            let run = MailAIRun(outcome: .draft(original), model: "local", thinking: .low)
            let payload = try XCTUnwrap(MailAIStoredOutcome(run, anchor: anchor.message).data)
            let ai = MailComposerAssistantCoordinator()
            await ai.showOvernightOutcome(session: session, model: editor) { _ in missing ? nil : (anchor, payload) }
            XCTAssertNil(ai.aiDisplay)
            XCTAssertNil(ai.aiFeedback)
            XCTAssertFalse(ai.isCurrent(for: editor))
            XCTAssertFalse(editor.canUndoAssistantDraft)
            editor.undoAssistantDraft()
            XCTAssertEqual(editor.body, human)
            XCTAssertNil(editor.consumeVoiceDraftSent(finalBody: human))
        }
    }

    @MainActor
    func testReplacingAnOvernightDraftDuringLookupCannotRestoreTheOldOutcome() async throws {
        let source = MailFixtureSource()
        let session = MailSession(source: source, now: source.now, deviceName: "Mac", present: { _, _ in })
        session.enter()
        let target = try XCTUnwrap(session.model.rows.first?.id)

        session.begin(.reply(target), requestFocus: false)
        let draftComposer = try XCTUnwrap(session.composer)
        await draftComposer.waitForDraft()
        let anchor = try XCTUnwrap(draftComposer.replyToMessage)
        let conversation = try XCTUnwrap(draftComposer.host)
        let reply = try XCTUnwrap(draftComposer.currentDraft())
        let overnightDraft = MailDraft(
            id: MailOvernightDrafts.draftID(for: conversation, anchor: anchor),
            conversation: conversation, account: reply.account, isReply: true, isForward: false,
            from: reply.from, to: reply.to, cc: reply.cc, bcc: reply.bcc, subject: reply.subject,
            body: MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Thursday after lunch works.")])]),
            signature: reply.signature, quote: reply.quote, attachments: [], format: .banana,
            schedule: nil, remindIfNoReply: nil, delivery: nil, encodedBytes: 0, editedAt: source.now,
            replyToMessage: anchor
        )
        draftComposer.replaceAfterResolution(overnightDraft)

        let draftRun = MailAIRun(outcome: .draft("Thursday after lunch works."), model: "local", thinking: .low)
        let draftPayload = try XCTUnwrap(MailAIStoredOutcome(draftRun, anchor: anchor.message).data)
        let assistant = MailComposerAssistantCoordinator()
        await assistant.showOvernightOutcome(session: session, model: draftComposer) { _ in
            var updated = overnightDraft
            updated.editToken = "new-revision"
            updated.receivedOvernight = false
            draftComposer.replaceAfterResolution(updated)
            return (anchor, draftPayload)
        }
        XCTAssertNil(assistant.aiDisplay)
        XCTAssertNil(assistant.aiFeedback)
        XCTAssertNil(draftComposer.voiceDraftTracking)
        XCTAssertFalse(draftComposer.canUndoAssistantDraft)
        XCTAssertFalse(draftComposer.showsReceivedOvernightDraft)
        XCTAssertEqual(draftComposer.body, "Thursday after lunch works.")
    }

    @MainActor
    func testOvernightUndoAndDiscardRequireTheExactCurrentEditorAndUnchangedTextAndAudience() async throws {
        let source = MailFixtureSource()
        let session = MailSession(source: source, now: source.now, deviceName: "Mac", present: { _, _ in })
        session.enter()
        let target = try XCTUnwrap(session.model.rows.first?.id)

        session.begin(.reply(target), requestFocus: false)
        let draftComposer = try XCTUnwrap(session.composer)
        await draftComposer.waitForDraft()
        let anchor = try XCTUnwrap(draftComposer.replyToMessage)
        let conversation = try XCTUnwrap(draftComposer.host)
        let reply = try XCTUnwrap(draftComposer.currentDraft())
        let overnightDraft = MailDraft(
            id: MailOvernightDrafts.draftID(for: conversation, anchor: anchor),
            conversation: conversation, account: reply.account, isReply: true, isForward: false,
            from: reply.from, to: reply.to, cc: reply.cc, bcc: reply.bcc, subject: reply.subject,
            body: MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Thursday after lunch works.")])]),
            signature: reply.signature, quote: reply.quote, attachments: [], format: .banana,
            schedule: nil, remindIfNoReply: nil, delivery: nil, encodedBytes: 0, editedAt: source.now,
            replyToMessage: anchor
        )
        draftComposer.replaceAfterResolution(overnightDraft)

        let draftRun = MailAIRun(outcome: .draft("Thursday after lunch works."), model: "local", thinking: .low)
        let draftPayload = try XCTUnwrap(MailAIStoredOutcome(draftRun, anchor: anchor.message).data)
        let assistant = MailComposerAssistantCoordinator()
        await assistant.showOvernightOutcome(session: session, model: draftComposer) { _ in
            (anchor, draftPayload)
        }
        XCTAssertTrue(assistant.isCurrent(for: draftComposer))
        XCTAssertTrue(draftComposer.canUndoAssistantDraft)
        draftComposer.bcc = [MailPerson(name: "Noor", address: "other@plan.example", isMe: false, isKnown: true, fromTheirMail: false)]
        XCTAssertFalse(assistant.isCurrent(for: draftComposer))
        XCTAssertFalse(draftComposer.canUndoAssistantDraft)
        assistant.discardOvernight(session: session, model: draftComposer)
        XCTAssertTrue(session.composer === draftComposer)
        draftComposer.undoAssistantDraft()
        XCTAssertEqual(draftComposer.body, "Thursday after lunch works.")
        draftComposer.bcc = []
        draftComposer.files.adopt([MailDraftAttachment(id: "attachment", name: "file.pdf", bytes: 2, file: nil, isExecutable: false)])
        XCTAssertFalse(assistant.isCurrent(for: draftComposer))
        XCTAssertFalse(draftComposer.canUndoAssistantDraft)
        assistant.discardOvernight(session: session, model: draftComposer)
        XCTAssertTrue(session.composer === draftComposer)
        draftComposer.files.adopt([])
        draftComposer.body = "I cannot attend."
        draftComposer.undoAssistantDraft()
        XCTAssertEqual(draftComposer.body, "I cannot attend.")
        assistant.discardOvernight(session: session, model: draftComposer)
        XCTAssertTrue(session.composer === draftComposer)
        XCTAssertEqual(session.undoStack.count, 0)
        draftComposer.replaceAfterResolution(overnightDraft)
        XCTAssertFalse(assistant.isCurrent(for: draftComposer))
        XCTAssertFalse(draftComposer.canUndoAssistantDraft)
        assistant.discardOvernight(session: session, model: draftComposer)
        XCTAssertTrue(session.composer === draftComposer)
    }

    @MainActor
    func testOvernightQuestionsNeverReplaceWritingOrResumeAfterDismissal() async throws {
        for situation in ["already edited", "edited during generation", "dismissed during generation"] {
            let source = MailFixtureSource()
            let session = MailSession(source: source, now: source.now, deviceName: "Test", present: { _, _ in })
            session.enter()
            let id = try XCTUnwrap(session.model.rows.first?.id)
            session.begin(.reply(id), requestFocus: false)
            let model = try XCTUnwrap(session.composer)
            await model.waitForDraft()
            let anchor = try XCTUnwrap(model.replyToMessage)
            let run = MailAIRun(outcome: .questions(picker), model: "fixture", thinking: .off)
            let data = try XCTUnwrap(MailAIStoredOutcome(run, anchor: anchor.message).data)
            let assistant = MailComposerAssistantCoordinator()
            if situation == "already edited" { model.rich = AttributedString("My answer") }
            await assistant.showOvernightOutcome(session: session, model: model) { _ in (anchor, data) }
            if situation == "already edited" {
                XCTAssertNil(assistant.aiDisplay)
                XCTAssertEqual(model.body, "My answer")
                continue
            }
            XCTAssertNotNil(assistant.aiForm)
            assistant.aiForm?.choose("Yes", at: 0)
            var called = false
            assistant.writeFromPicker(session: session, model: model) { _, _, _, _ in
                called = true
                if situation == "edited during generation" { model.rich = AttributedString("My answer") }
                else { assistant.dismissAIResult(session: session) }
                return MailAIRun(outcome: .draft("Generated reply"), model: "fixture", thinking: .off)
            }
            await assistant.waitForAssistant()
            XCTAssertTrue(called)
            XCTAssertEqual(model.body, situation == "edited during generation" ? "My answer" : "")
            XCTAssertNil(assistant.suggestion)
            XCTAssertFalse(model.canUndoAssistantDraft)
        }
    }

    func testMalformedStoredPickerCannotSilentlyDropPartOfAQuestionnaire() throws {
        let run = MailAIRun(outcome: .questions(picker), model: "fixture", thinking: .off)
        var record = MailAIStoredOutcome(run, anchor: "message")
        record.questions[0].control = "unsupported"
        XCTAssertNil(record.run)
    }

    @MainActor
    func testSharedComposerAssistantCoordinatorLoadsOvernightOutcomesAndSubmitsPickerAnswers() async throws {
        let source = MailFixtureSource()
        let session = MailSession(source: source, now: source.now, deviceName: "Mac", present: { _, _ in })
        session.enter()
        let target = try XCTUnwrap(session.model.rows.first?.id)

        session.begin(.reply(target), requestFocus: false)
        let draftComposer = try XCTUnwrap(session.composer)
        await draftComposer.waitForDraft()
        let anchor = try XCTUnwrap(draftComposer.replyToMessage)
        let conversation = try XCTUnwrap(draftComposer.host)
        let reply = try XCTUnwrap(draftComposer.currentDraft())
        let overnightDraft = MailDraft(
            id: MailOvernightDrafts.draftID(for: conversation, anchor: anchor),
            conversation: conversation, account: reply.account, isReply: true, isForward: false,
            from: reply.from, to: reply.to, cc: reply.cc, bcc: reply.bcc, subject: reply.subject,
            body: MailText(blocks: [.init(kind: .paragraph, runs: [.init(text: "Thursday after lunch works.")])]),
            signature: reply.signature, quote: reply.quote, attachments: [], format: .banana,
            schedule: nil, remindIfNoReply: nil, delivery: nil, encodedBytes: 0, editedAt: source.now,
            replyToMessage: anchor
        )
        draftComposer.replaceAfterResolution(overnightDraft)

        let draftRun = MailAIRun(outcome: .draft("Thursday after lunch works."), model: "local", thinking: .low)
        let draftPayload = try XCTUnwrap(MailAIStoredOutcome(draftRun, anchor: anchor.message).data)
        let draftCoordinator = MailComposerAssistantCoordinator()
        await draftCoordinator.showOvernightOutcome(session: session, model: draftComposer) { _ in
            (anchor, draftPayload)
        }
        XCTAssertEqual(draftCoordinator.aiDisplay, .draft("Thursday after lunch works."))
        XCTAssertEqual(draftCoordinator.aiFeedback?.overnight, true)
        XCTAssertTrue(draftCoordinator.isCurrent(for: draftComposer))
        XCTAssertTrue(draftComposer.canUndoAssistantDraft)
        draftComposer.undoAssistantDraft()
        XCTAssertEqual(draftComposer.body, "")

        session.discardComposer()

        session.begin(.reply(target), requestFocus: false)
        let pickerComposer = try XCTUnwrap(session.composer)
        await pickerComposer.waitForDraft()
        let pickerAnchor = try XCTUnwrap(pickerComposer.replyToMessage)
        let pickerRun = MailAIRun(outcome: .questions(picker), model: "local", thinking: .low)
        let pickerPayload = try XCTUnwrap(MailAIStoredOutcome(pickerRun, anchor: pickerAnchor.message).data)
        let pickerCoordinator = MailComposerAssistantCoordinator()
        await pickerCoordinator.showOvernightOutcome(session: session, model: pickerComposer) { _ in
            (pickerAnchor, pickerPayload)
        }
        XCTAssertEqual(pickerCoordinator.aiDisplay, .picker(picker))
        XCTAssertEqual(pickerCoordinator.aiFeedback?.overnight, true)
        pickerCoordinator.aiForm?.choose("Yes", at: 0)
        var receivedInstruction: String?
        pickerCoordinator.writeFromPicker(session: session, model: pickerComposer) { instruction, _, _, _ in
            receivedInstruction = instruction
            return MailAIRun(outcome: .draft("Yes, please cancel the pickup too."), model: "local", thinking: .off)
        }
        await pickerCoordinator.waitForAssistant()
        XCTAssertEqual(receivedInstruction, "Write my reply. My answers: Cancel the pickup too? → Yes")
        XCTAssertEqual(pickerComposer.body, "Yes, please cancel the pickup too.")
        XCTAssertEqual(pickerCoordinator.aiDisplay, .draft("Yes, please cancel the pickup too."))
        XCTAssertEqual(pickerCoordinator.aiFeedback?.overnight, false)

        let noteCoordinator = MailComposerAssistantCoordinator()
        let noteRun = MailAIRun(outcome: .note("They already paid on Monday."), model: "local", thinking: .low)
        let notePayload = try XCTUnwrap(MailAIStoredOutcome(noteRun, anchor: pickerAnchor.message).data)
        await noteCoordinator.showOvernightOutcome(session: session, model: pickerComposer) { _ in
            (pickerAnchor, notePayload)
        }
        XCTAssertEqual(noteCoordinator.aiDisplay, .line("They already paid on Monday."))
        noteCoordinator.dismissAIResult(session: session)
        XCTAssertNil(noteCoordinator.aiDisplay)
    }
}
#endif
