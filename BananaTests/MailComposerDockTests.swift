#if DEBUG || MAIL_FIXTURES
import XCTest

@MainActor
final class MailComposerDockTests: XCTestCase {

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

    func testReadingFoldsTheDockedBoxAndATapResumesInTheText() {
        var dock = MailComposerDock(new: false)
        XCTAssertEqual(dock.handle(.threadDraggedDown), .none)
        XCTAssertEqual(dock.mode, .folded)
        XCTAssertEqual(dock.handle(.threadDraggedDown), .none)
        XCTAssertEqual(dock.mode, .folded)
        XCTAssertEqual(dock.handle(.resume), .focusBody)
        XCTAssertEqual(dock.mode, .docked)
        XCTAssertEqual(dock.handle(.keyboardHidden), .none)
        XCTAssertEqual(dock.mode, .folded, "the keyboard put away folds it too")
        XCTAssertEqual(dock.handle(.expand), .focusBody)
        XCTAssertEqual(dock.mode, .full)
    }

    func testTheFullEditorIsNotFoldedByTheThreadOrTheKeyboard() {
        var dock = MailComposerDock(new: true)
        XCTAssertEqual(dock.handle(.threadDraggedDown), .none)
        XCTAssertEqual(dock.handle(.keyboardHidden), .none)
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
        session.dock(.threadDraggedDown)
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
