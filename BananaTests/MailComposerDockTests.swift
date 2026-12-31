#if DEBUG || MAIL_FIXTURES
import XCTest

@MainActor
final class MailComposerDockTests: XCTestCase {

    func testComposerArtworkScalesWithinTheTileWithoutChangingTargets() {
        let base = DS.Mail.composerGlyphHeight
        let regular = DS.Mail.composerGlyphSize(scaledHeight: base)
        XCTAssertEqual(regular.height, base)
        XCTAssertGreaterThanOrEqual(regular.width, base * 1.5)
        var previous = CGFloat.zero
        for factor: CGFloat in [0.8, 1, 1.1, 1.25, 1.6, 2, 3] {
            let size = DS.Mail.composerGlyphSize(scaledHeight: factor * base)
            XCTAssertGreaterThanOrEqual(size.height, previous)
            XCTAssertLessThanOrEqual(size.height, size.width)
            XCTAssertLessThanOrEqual(size.width, DS.Row.iconTile)
            XCTAssertLessThanOrEqual(DS.Row.iconTile, DS.Mail.controlTarget)
            previous = size.height
        }
        XCTAssertGreaterThan(previous, regular.height)
        #if os(iOS)
        XCTAssertGreaterThanOrEqual(DS.Mail.controlTarget, 44)
        #endif
    }

    func testSendRequiresAnAudienceAndLeavesUnfinishedAddressesForValidation() async {
        for field in MailRecipientField.all {
            let h = MailWriteHarness()
            let composer = await h.newMessage()
            XCTAssertFalse(composer.isSendButtonEnabled)
            composer.body = "See you soon."
            XCTAssertFalse(composer.isSendButtonEnabled)
            XCTAssertEqual(composer.sendProblem(), .nobody)
            composer.setText("unfinished@", of: field)
            XCTAssertTrue(composer.isSendButtonEnabled)
            XCTAssertEqual(composer.sendProblem(), .notAnAddress("unfinished@"))
            XCTAssertEqual(composer.problemField, field.field)
            composer.setText("team@plan.example", of: field)
            XCTAssertTrue(composer.isSendButtonEnabled)
            XCTAssertTrue(composer.people(in: field).isEmpty)
            XCTAssertNil(composer.sendProblem())
            XCTAssertEqual(composer.people(in: field).count, 1)
            XCTAssertTrue(composer.isSendButtonEnabled)
        }
    }

    func testReplyRequiresContentAndSendStaysUnavailableDuringPendingWork() async {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        XCTAssertFalse(composer.isSendButtonEnabled)
        composer.body = "Thursday works for me."
        XCTAssertTrue(composer.isSendButtonEnabled)
        composer.editingLink = true
        XCTAssertFalse(composer.isSendButtonEnabled)
        composer.editingLink = false
        composer.toggleTimePicker()
        XCTAssertFalse(composer.isSendButtonEnabled)
        composer.toggleTimePicker()
        XCTAssertTrue(composer.isSendButtonEnabled)
        let waiting = composer.files.beginImport(named: "Plan.pdf")
        XCTAssertFalse(composer.isSendButtonEnabled)
        composer.files.finishImport(waiting, url: nil)
        composer.body = ""
        XCTAssertFalse(composer.isSendButtonEnabled)
        composer.files.adopt([MailDraftAttachment(id: "file", name: "Plan.pdf", bytes: 10, file: nil, isExecutable: false)])
        XCTAssertTrue(composer.isSendButtonEnabled)
    }

    func testNoEmptyAddressedMessageEvenViaShortcut() async {
        let h = MailWriteHarness()
        let editor = await h.newMessage()
        editor.toText = "team@plan.example,"
        editor.subject = "  "
        editor.body = "\n\t"
        XCTAssertFalse(editor.isSendButtonEnabled)
        XCTAssertEqual(editor.sendProblem(), .nothing)
        h.session.sendComposer()
        XCTAssertTrue(h.composer === editor)
        XCTAssertEqual(editor.focusRequest?.field, .body)
        editor.body = "• \n  1. \n  • "
        XCTAssertFalse(editor.isSendButtonEnabled)
        editor.body = ""
        editor.subject = "Thanks"
        XCTAssertTrue(editor.isSendButtonEnabled)
        XCTAssertNil(editor.sendProblem())
        editor.subject = ""
        editor.files.adopt([MailDraftAttachment(id: "a", name: "Plan.pdf", bytes: 10, file: nil, isExecutable: false)])
        XCTAssertTrue(editor.isSendButtonEnabled)
        XCTAssertNil(editor.sendProblem())
    }

    func testMissingAttachmentPausesDeliveryAndRequiresUnchangedDraft() async throws {
        let h = MailWriteHarness()
        let editor = await h.reply(to: "q3")
        editor.body = "I’ve attached the plan."
        h.session.sendComposer(thenDone: true)
        let first = try XCTUnwrap(editor.attachmentQuestion)
        XCTAssertTrue(first.archive)
        XCTAssertTrue(h.composer === editor)
        h.session.sendComposer()
        XCTAssertEqual(editor.attachmentQuestion, first)
        editor.body = "Updated plan attached."
        h.session.confirmSendWithoutAttachment(first, in: editor)
        XCTAssertTrue(h.composer === editor)
        XCTAssertNil(editor.attachmentQuestion)
        h.session.sendComposer(thenDone: false)
        let next = try XCTUnwrap(editor.attachmentQuestion)
        XCTAssertFalse(next.archive)
        h.session.confirmSendWithoutAttachment(next, in: editor)
        XCTAssertNil(h.composer)
    }

    func testAttachmentQuestionUsesNewTextAndHonorsFilesAndSchedule() async throws {
        let h = MailWriteHarness()
        let editor = await h.newMessage()
        editor.toText = "team@plan.example,"
        editor.subject = "Invoice attached"
        editor.schedule = h.later(3600)
        h.session.sendComposer()
        let prompt = try XCTUnwrap(editor.attachmentQuestion)
        XCTAssertEqual(prompt.schedule, editor.schedule)
        editor.attachmentQuestion = nil
        editor.files.adopt([MailDraftAttachment(id: "a", name: "Plan.pdf", bytes: 10, file: nil, isExecutable: false)])
        XCTAssertNil(editor.attachmentCheck(archive: false))
        for input in ["See the attachment.", "Plan ATTACHED", "I’m attaching the new copy."] {
            XCTAssertTrue(MailComposerModel.mentionsAttachment(input), input)
        }
        for input in ["  > Please see attached", "Nothing attached", "No attachment", "You attached a plan", "unattached"] {
            XCTAssertFalse(MailComposerModel.mentionsAttachment(input), input)
        }
    }

    func testAForwardCanSendItsOriginalContentOnceAddressed() async {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3") { .forward($0) }
        XCTAssertFalse(composer.isSendButtonEnabled)
        composer.toText = "team@plan.example,"
        XCTAssertTrue(composer.isSendButtonEnabled)
        XCTAssertNil(composer.sendProblem())
    }

    func testPhoneFooterFitsWritingToolsAndSendBeforeWrapping() throws {
        for width in [CGFloat(320), 375, 390, 402, 414, 430, 440, 768] {
            for assistant in [false, true] {
                for action in [CGFloat(126), 158, 234] {
                    let available = width - 64
                    let proposal = try XCTUnwrap(MailComposerFooterFrames.sendProposal(
                        width: available, gap: 4, target: 44, toolSpacing: 0, assistant: assistant, compactSend: 108))
                    let sendWidth: CGFloat = proposal >= action ? action : 108
                    let frames = MailComposerFooterFrames(width: available, gap: 4, send: CGSize(width: sendWidth, height: 44)) { room in
                        let fixed = assistant ? 2 : 1
                        let group = (1...4).last { CGFloat($0 + fixed) * 44 <= (room ?? .infinity) } ?? 1
                        return CGSize(width: CGFloat(fixed + group) * 44, height: 44)
                    }
                    XCTAssertEqual(frames.size, CGSize(width: available, height: 44))
                    XCTAssertEqual(frames.send.minY, frames.tools.minY)
                    XCTAssertGreaterThanOrEqual(frames.send.minX - frames.tools.maxX, 4)
                    if width >= 375 { XCTAssertGreaterThanOrEqual(frames.tools.width, assistant ? 176 : 132) }
                    if width >= 390, action == 126 { XCTAssertEqual(frames.send.width, action) }
                }
            }
        }
    }

    func testSendProposalHonorsMeasuredIconWidthAndFallsBackToTwoRows() {
        func proposed(_ width: CGFloat?) -> CGFloat? {
            MailComposerFooterFrames.sendProposal(width: width, gap: 4, target: 44, toolSpacing: 4,
                                                   assistant: true, compactSend: 120)
        }
        XCTAssertNil(proposed(nil))
        XCTAssertNil(proposed(.infinity))
        XCTAssertEqual(proposed(259), 259)
        XCTAssertEqual(proposed(260), 120)
        XCTAssertEqual(proposed(303), 163)
        XCTAssertEqual(proposed(304), 120)
    }

    func testTheFooterCombinesAttachmentSourcesBeforeWrappingSend() {
        func layout(_ width: CGFloat?) -> MailComposerFooterFrames {
            MailComposerFooterFrames(width: width, gap: 4, send: CGSize(width: 130, height: 44)) { available in
                CGSize(width: (available ?? .infinity) >= 264 ? 264 : 220, height: 44)
            }
        }
        XCTAssertEqual(layout(nil), layout(398))
        XCTAssertEqual(layout(.infinity), layout(398))
        XCTAssertEqual(layout(398).tools.width, 264)
        XCTAssertEqual(layout(397).tools.width, 220)
        XCTAssertEqual(layout(354).size.height, 44)
        XCTAssertEqual(layout(353).tools.width, 264)
        XCTAssertEqual(layout(353).send.minY, 48)
        XCTAssertEqual(layout(353).send.maxX, 353)
        XCTAssertEqual(layout(263).tools.width, 220)
    }

    func testWrappedFooterMeasuresToolsOnlyOnceWhenSendCannotFitInline() {
        for width in stride(from: CGFloat(180), through: 360, by: 10) {
            let minimumTools: CGFloat = 132
            let action = CGSize(width: 240, height: 44)
            var probes: [CGFloat?] = []
            let frames = MailComposerFooterFrames(width: width, gap: 4, send: action, minimumTools: minimumTools) { available in
                probes.append(available)
                let chosen: CGFloat = (available ?? .infinity) >= 220 ? 220 : minimumTools
                return CGSize(width: chosen, height: 44)
            }
            XCTAssertEqual(probes.count, 1, "width \(width) should probe tools once without oscillating")
            XCTAssertEqual(probes.first ?? nil, width)
            XCTAssertEqual(frames.send.minY, 48)
        }
        XCTAssertEqual(MailComposerFooterFrames.toolSlots(width: 358, sendWidth: 130, gap: 4, target: 44, toolSpacing: 0, assistant: true), 3)
        XCTAssertEqual(MailComposerFooterFrames.toolSlots(width: 358, sendWidth: 138, gap: 4, target: 44, toolSpacing: 0, assistant: true), 2)
        XCTAssertEqual(MailComposerFooterFrames.toolSlots(width: 358, sendWidth: 230, gap: 4, target: 44, toolSpacing: 0, assistant: true), 4)
        XCTAssertEqual(MailComposerFooterFrames.toolSlots(width: 600, sendWidth: 130, gap: 4, target: 44, toolSpacing: 0, assistant: true), 4)
    }

    func testTheFooterKeepsTheFullSendTargetAndNeverOverlapsTheTools() {
        for width in stride(from: CGFloat(0), through: 1024, by: 2) {
            for action in [CGSize(width: 96, height: 28), CGSize(width: 120, height: 44), CGSize(width: 251, height: 64)] {
                let layout = MailComposerFooterFrames(width: width, gap: 4, send: action) { available in
                    CGSize(width: (available ?? 0) < 264 ? 220 : 264, height: 44)
                }
                let bounds = CGRect(origin: .zero, size: layout.size)
                XCTAssertTrue(bounds.contains(layout.tools))
                XCTAssertTrue(bounds.contains(layout.send))
                XCTAssertFalse(layout.tools.intersects(layout.send))
                XCTAssertEqual(layout.send.size, action)
                XCTAssertEqual(layout.send.maxX, bounds.maxX)
                XCTAssertEqual(layout.tools.minX, 0)
                if width >= max(220, action.width) { XCTAssertEqual(layout.size.width, width) }
                if layout.tools.maxY > layout.send.minY { XCTAssertEqual(layout.tools.midY, layout.send.midY) }
            }
        }
    }

    func testReplyFitsTheAvailableHeightWithoutStretchingShortDrafts() {
        XCTAssertNil(MailComposerDock.viewportHeight(content: nil, limit: nil, reserved: 60))
        XCTAssertEqual(MailComposerDock.viewportHeight(content: 156, limit: nil, reserved: 60), 156)
        XCTAssertEqual(MailComposerDock.viewportHeight(content: 156, limit: 443, reserved: 60), 156)
        XCTAssertEqual(MailComposerDock.viewportHeight(content: nil, limit: 443, reserved: 60), 383)
        XCTAssertEqual(MailComposerDock.viewportHeight(content: 512, limit: 443, reserved: 60), 383)
        XCTAssertEqual(MailComposerDock.viewportHeight(content: 512, limit: 163, reserved: 108), 55)
        XCTAssertEqual(MailComposerDock.viewportHeight(content: 512, limit: 30, reserved: 60), 0)
    }

    func testLongRepliesLeaveReadingRoomWithoutTrappingFieldsBehindTheKeyboard() throws {
        func layout(_ limit: CGFloat?, reading: Bool = true) -> MailComposerDock.Layout {
            .init(limit: limit, header: 44, footer: 48, spacing: 4, bottom: 8, target: 44, reading: reading)
        }
        let room = layout(440)
        XCTAssertTrue(room.pinsHandle)
        XCTAssertTrue(room.pinsFooter)
        XCTAssertEqual(room.fieldLimit, 244)
        XCTAssertEqual(layout(440, reading: false).fieldLimit, 332)
        XCTAssertNil(layout(nil).fieldLimit)
        XCTAssertTrue(layout(nil).pinsHandle)
        XCTAssertTrue(layout(nil).pinsFooter)
        for height in 0...900 {
            let plan = layout(CGFloat(height))
            let available = try XCTUnwrap(plan.fieldLimit)
            let header: CGFloat = plan.pinsHandle ? 48 : 0
            let footer: CGFloat = plan.pinsFooter ? 52 : 0
            XCTAssertGreaterThanOrEqual(available, 0)
            XCTAssertLessThanOrEqual(available + header + footer, max(0, CGFloat(height) - 8))
            if plan.pinsHandle {
                XCTAssertTrue(plan.pinsFooter)
                XCTAssertGreaterThanOrEqual(available, 88)
            } else if plan.pinsFooter {
                XCTAssertGreaterThanOrEqual(available, 44)
            } else {
                XCTAssertEqual(available, max(0, CGFloat(height) - 8))
            }
        }
    }

    func testAReplyOpensDockedAndANewMessageAtFullHeight() {
        XCTAssertEqual(MailComposerDock(new: false).mode, .docked)
        XCTAssertEqual(MailComposerDock(new: true).mode, .full)
    }

    func testExpandAndCollapse() {
        var dock = MailComposerDock(new: false)
        XCTAssertEqual(dock.handle(.expand), .keepFocus, "the caret and the keyboard stay")
        XCTAssertEqual(dock.mode, .full)
        XCTAssertEqual(dock.handle(.expand), .none)
        XCTAssertEqual(dock.mode, .full, "expanding the full box changes nothing")
        XCTAssertEqual(dock.handle(.collapse), .keepFocus)
        XCTAssertEqual(dock.mode, .docked)
        XCTAssertEqual(dock.handle(.collapse), .none)
        XCTAssertEqual(dock.mode, .docked)
    }

    func testTheHandleDragsUpToFullDownToDockedAndFurtherAway() {
        var dock = MailComposerDock(new: false)
        XCTAssertEqual(dock.handle(.dragEnded(translation: -20)), .none)
        XCTAssertEqual(dock.mode, .docked, "a wobble is nothing")
        XCTAssertEqual(dock.handle(.dragEnded(translation: -120)), .keepFocus)
        XCTAssertEqual(dock.mode, .full)
        XCTAssertEqual(dock.handle(.dragEnded(translation: 120)), .keepFocus)
        XCTAssertEqual(dock.mode, .docked)
        XCTAssertEqual(dock.handle(.dragEnded(translation: 100)), .none)
        XCTAssertEqual(dock.mode, .folded, "a short pull down folds it into the field")
        var docked = MailComposerDock(new: false)
        XCTAssertEqual(docked.handle(.dragEnded(translation: 400)), .putAway, "all the way down puts it away")
        var full = MailComposerDock(new: true)
        XCTAssertEqual(full.handle(.dragEnded(translation: 900)), .putAway)
    }

    func testExplicitMinimizeAndResumeKeepTheField() {
        var dock = MailComposerDock(new: false)
        XCTAssertEqual(dock.handle(.minimize), .none)
        XCTAssertEqual(dock.mode, .folded)
        XCTAssertEqual(dock.handle(.minimize), .none)
        XCTAssertEqual(dock.mode, .folded)
        XCTAssertEqual(dock.handle(.resume), .keepFocus)
        XCTAssertEqual(dock.mode, .docked)
        XCTAssertEqual(dock.handle(.minimize), .none)
        XCTAssertEqual(dock.handle(.expand), .keepFocus)
        XCTAssertEqual(dock.mode, .full)
    }

    func testShortAndSidewaysDragsCannotResizeOrCloseAnyState() {
        for mode in [MailComposerDock.Mode.docked, .full, .folded] {
            for delta in [CGSize(width: 0, height: 25), CGSize(width: 2, height: -59),
                          CGSize(width: 300, height: 200), CGSize(width: -500, height: -500),
                          CGSize(width: 0, height: CGFloat.infinity)] {
                var dock = MailComposerDock(mode: mode)
                let distance = MailComposerDock.verticalTravel(delta)
                XCTAssertEqual(dock.handle(.dragEnded(translation: Double(distance))), .none)
                XCTAssertEqual(dock.mode, mode)
            }
        }
        XCTAssertEqual(MailComposerDock.verticalTravel(CGSize(width: 15, height: -65)), -65)
        XCTAssertEqual(MailComposerDock.verticalTravel(CGSize(width: -20, height: 90)), 90)
    }

    func testTheFullEditorFirstReturnsToDocked() {
        var dock = MailComposerDock(new: true)
        XCTAssertEqual(dock.handle(.minimize), .none)
        XCTAssertEqual(dock.mode, .full)
        XCTAssertEqual(dock.handle(.resume), .none)
        XCTAssertEqual(dock.mode, .full)
    }

    func testTheAssistantsUndoHoldsOnlyWhileTheBodyIsWhatItWrote() {
        let undo = MailAssistantUndo(before: AttributedString("Thanks"), written: AttributedString("Yes, Friday works."))
        XCTAssertTrue(undo.isCurrent(AttributedString("Yes, Friday works.")))
        XCTAssertFalse(undo.isCurrent(AttributedString("Yes, Friday works. See you")))
    }

    private func session() -> (MailFixtureSource, MailSession) {
        let source = MailFixtureSource()
        let session = MailSession(source: source, now: source.now, deviceName: "Test",
                                  timers: MailTimers { _, _ in {} }, present: { _, _ in })
        session.enter()
        return (source, session)
    }

    private func id(_ key: String) -> MailConversationID {
        MailConversationID(account: MailFixtureConversations.account, thread: key)
    }

    func testTheSessionOpensTheDockAndPuttingItAwayKeepsTheDraft() async throws {
        let (source, session) = session()
        session.open(id("q3"))
        session.reply(.replyAll)
        let composer = try XCTUnwrap(session.composer)
        await composer.waitForDraft()
        XCTAssertEqual(session.navigation.dock?.mode, .docked)
        composer.body = "Thanks, I'll look at it tonight."
        session.dock(.minimize)
        XCTAssertEqual(session.navigation.dock?.mode, .folded)
        XCTAssertNotNil(session.composer, "folded is still writing")
        session.dock(.resume)
        XCTAssertEqual(composer.focusRequest?.field, .body)
        session.dock(.dragEnded(translation: 600))
        XCTAssertNil(session.composer)
        XCTAssertNil(session.navigation.dock)
        let kept = await source.conversation(id("q3"))?.draft
        XCTAssertNotNil(kept, "swiped away, the draft is kept")
    }

    func testANewMessageOpensAtFullHeightWithToFirst() async throws {
        let (_, session) = session()
        session.compose()
        let composer = try XCTUnwrap(session.composer)
        XCTAssertEqual(session.navigation.dock?.mode, .full)
        XCTAssertEqual(composer.focusRequest?.field, .to)
    }

    func testResumingANewMessageKeepsTheSubjectAndKeyboardInput() async throws {
        let (_, session) = session()
        session.compose()
        let composer = try XCTUnwrap(session.composer)
        await composer.waitForDraft()
        composer.focusLanded(on: .subject)
        composer.subject = "Planning"
        session.dock(.collapse)
        session.dock(.minimize)
        session.dock(.resume)
        XCTAssertEqual(composer.focusRequest?.field, .subject)
        composer.focusLanded(on: .subject)
        session.dock(.minimize)
        XCTAssertTrue(session.typing(.character("!"), shift: false, typed: "!", into: composer))
        XCTAssertEqual(session.navigation.dock?.mode, .docked)
        XCTAssertEqual(composer.focusRequest?.field, .subject)
        composer.focusLanded(on: .subject)
        XCTAssertEqual(composer.subject, "Planning!")
    }

    func testAttachingFromAMinimizedReplyRestoresTheComposerAndWaitsForThePicker() async throws {
        let (session, composer) = try await reply("q3")
        composer.body = "Review the agenda"
        session.dock(.minimize)
        XCTAssertTrue(session.perform(.attach))
        XCTAssertEqual(session.navigation.dock?.mode, .docked)
        XCTAssertTrue(composer.isChoosingFiles)
        XCTAssertTrue(composer.requiresExplicitClose)
        XCTAssertFalse(composer.canAttemptSend)
        XCTAssertFalse(session.perform(.discard))
        session.requestCloseComposer()
        XCTAssertTrue(session.composer === composer)
        composer.isChoosingFiles = false
        XCTAssertFalse(composer.requiresExplicitClose)
        XCTAssertTrue(composer.canAttemptSend)
        XCTAssertEqual(composer.body, "Review the agenda")
    }

    func testFoldedShortcutsAndInvalidSendRevealTheRightEditor() async throws {
        let (session, composer) = try await reply("q3")
        composer.body = "Keep the draft"
        session.dock(.minimize)
        XCTAssertTrue(session.perform(.recipient(.bcc)))
        XCTAssertEqual(session.navigation.dock?.mode, .docked)
        XCTAssertEqual(composer.focusRequest?.field, .bcc)
        composer.bccText = "unfinished@"
        composer.focusLanded(on: .body)
        session.dock(.minimize)
        XCTAssertTrue(session.perform(.send))
        XCTAssertTrue(session.composer === composer)
        XCTAssertEqual(session.navigation.dock?.mode, .docked)
        XCTAssertEqual(composer.focusRequest?.field, .bcc)
        XCTAssertEqual(composer.bccText, "unfinished@")
        XCTAssertEqual(composer.body, "Keep the draft")
        session.dock(.minimize)
        session.reply(.replyAll)
        XCTAssertEqual(session.navigation.dock?.mode, .docked)
        XCTAssertTrue(session.composer === composer)
    }

    private func reply(_ key: String, _ style: MailReplyStyle = .replyAll) async throws -> (MailSession, MailComposerModel) {
        let (_, session) = session()
        session.open(id(key))
        session.reply(style)
        let composer = try XCTUnwrap(session.composer)
        await composer.waitForDraft()
        await composer.refreshReplyChoices()
        return (session, composer)
    }

    func testTheDefaultIsReplyAllToEveryoneButHimself() async throws {
        let (_, composer) = try await reply("q3")
        XCTAssertEqual(composer.replyStyle, .replyAll)
        XCTAssertEqual(composer.to.map(\.address), ["sam@lee.example", "jane@parkdesign.example"])
        XCTAssertFalse((composer.to + composer.cc).contains { $0.isMe || $0.address == MailFixtureConversations.account })
        XCTAssertFalse(composer.replyAllIsReply)
    }

    func testResumedReplyAllDoesNotTreatTheOriginalAudienceAsNewRecipients() async throws {
        for style in [MailReplyStyle.reply, .forward] {
            let (session, editor) = try await reply("q3")
            let initial = try XCTUnwrap(editor.currentDraft())
            XCTAssertGreaterThan(initial.to.count + initial.cc.count, 1)
            editor.replaceAfterResolution(initial)
            editor.body = "I will check."
            let extra = MailPerson(name: "Noor", address: "other@plan.example", isMe: false, isKnown: true, fromTheirMail: false)
            editor.accept(extra, into: .bcc)
            editor.switchReply(to: style)
            await editor.waitForSwitch()
            XCTAssertTrue(session.composer === editor)
            XCTAssertEqual(editor.replyStyle, style)
            XCTAssertEqual(editor.body, "I will check.")
            XCTAssertEqual(editor.to.map(\.address), style == .reply ? Array(initial.to.prefix(1).map(\.address)) : [])
            XCTAssertTrue(editor.cc.isEmpty)
            XCTAssertEqual(editor.bcc.map(\.address), [extra.address])
        }
    }

    func testReplyChangesKeepSavedRecipientsInTheirFieldsAndNeverExposeABlindCopy() async throws {
        for resume in [false, true] {
            let (session, editor) = try await reply("q3", .reply)
            let hidden = MailPerson(name: "Noor", address: "hidden@plan.example", isMe: false, isKnown: true, fromTheirMail: false)
            editor.accept(hidden, into: .bcc)
            editor.body = "I will check."
            if resume { editor.replaceAfterResolution(try XCTUnwrap(editor.currentDraft())) }
            editor.switchReply(to: .replyAll)
            await editor.waitForSwitch()
            XCTAssertTrue(session.composer === editor)
            XCTAssertEqual(editor.bcc.map(\.address), [hidden.address])
            let other = try XCTUnwrap(editor.to.dropFirst().first)
            editor.move(other, to: .bcc)
            let copied = MailPerson(name: "Noor", address: "copied@plan.example", isMe: false, isKnown: true, fromTheirMail: false)
            let direct = MailPerson(name: "Noor", address: "direct@plan.example", isMe: false, isKnown: true, fromTheirMail: false)
            editor.accept(copied, into: .cc)
            editor.accept(direct, into: .to)
            if resume { editor.replaceAfterResolution(try XCTUnwrap(editor.currentDraft())) }
            for style in [MailReplyStyle.reply, .replyAll, .forward] {
                editor.switchReply(to: style)
                await editor.waitForSwitch()
                let current = try XCTUnwrap(editor.currentDraft())
                XCTAssertEqual(editor.replyStyle, style)
                XCTAssertEqual(current.bcc.map(\.address), [hidden.address, other.address])
                XCTAssertFalse((current.to + current.cc).contains { $0.address == other.address || $0.address == hidden.address })
                XCTAssertEqual(current.cc.map(\.address), [copied.address])
                XCTAssertTrue(current.to.contains { $0.address == direct.address })
            }
        }
    }

    func testSwitchingToReplyKeepsTheTextAndAPersonAddedByHand() async throws {
        let (_, composer) = try await reply("q3")
        composer.body = "Thanks, I'll look at it tonight."
        composer.accept(MailPerson(name: "Pat Quinn", address: "pat@quinn.example", isMe: false, isKnown: true, fromTheirMail: false), into: .cc)
        composer.switchReply(to: .reply)
        await composer.waitForSwitch()
        XCTAssertEqual(composer.replyStyle, .reply)
        XCTAssertEqual(composer.to.map(\.address), ["sam@lee.example"])
        XCTAssertEqual(composer.cc.map(\.address), ["pat@quinn.example"], "added by hand, kept where he put it")
        XCTAssertEqual(composer.body, "Thanks, I'll look at it tonight.")
        composer.switchReply(to: .replyAll)
        await composer.waitForSwitch()
        XCTAssertEqual(composer.to.map(\.address), ["sam@lee.example", "jane@parkdesign.example"])
        XCTAssertEqual(composer.body, "Thanks, I'll look at it tonight.")
    }

    func testForwardKeepsSenderSignatureChoiceScheduleAndCustomSubject() async throws {
        let (session, editor) = try await reply("q3")
        let alias = try XCTUnwrap(editor.identities.first { $0.address == MailFixtureConversations.alias })
        editor.changeFrom(to: alias)
        await editor.waitForIdentity()
        editor.removeSignature()
        let date = editor.clock().addingTimeInterval(7200)
        editor.chooseSchedule(date)
        editor.subject = "A new subject"
        editor.body = "Please take a look."
        editor.switchReply(to: .forward)
        XCTAssertFalse(editor.canAttemptSend)
        session.sendComposer()
        XCTAssertTrue(session.composer === editor)
        await editor.waitForSwitch()
        XCTAssertEqual(editor.replyStyle, .forward)
        XCTAssertTrue(editor.canAttemptSend)
        XCTAssertEqual(editor.focusRequest?.field, .to)
        let draft = try XCTUnwrap(editor.currentDraft())
        XCTAssertEqual(draft.from, alias)
        XCTAssertNil(draft.signature)
        XCTAssertEqual(draft.schedule?.at, date)
        XCTAssertEqual(draft.subject, "A new subject")
        XCTAssertEqual(MailPlainText.string(draft.body), "Please take a look.")
    }

    func testForwardGoesToNobodyAndCarriesTheOriginalsFiles() async throws {
        let (_, composer) = try await reply("q3")
        composer.body = "See below."
        composer.switchReply(to: .forward)
        await composer.waitForSwitch()
        XCTAssertEqual(composer.replyStyle, .forward)
        XCTAssertEqual(composer.to, [])
        XCTAssertEqual(composer.subject, "Fwd: Q3 numbers before Thursday")
        XCTAssertEqual(composer.body, "See below.")
        XCTAssertTrue(composer.quote?.attribution.contains("Forwarded message") == true)
        let (_, direct) = try await reply("q3", .forward)
        XCTAssertEqual(direct.focusRequest?.field, .to)
        XCTAssertEqual(composer.focusRequest?.field, .to)
        XCTAssertEqual(composer.files.items.map(\.name), direct.files.items.map(\.name))
        XCTAssertEqual(composer.quote?.attribution, direct.quote?.attribution)
    }

    func testWithOneOtherPersonReplyAllIsReply() async throws {
        let (_, composer) = try await reply("receipt")
        XCTAssertTrue(composer.replyAllIsReply)
        XCTAssertEqual(MailReplyStyle.replyAll.label(sameAsReply: true), "Reply")
        XCTAssertEqual(MailReplyStyle.replyAll.label(sameAsReply: false), "Reply all")
    }
}
#endif
