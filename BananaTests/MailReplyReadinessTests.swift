#if DEBUG || MAIL_FIXTURES
import XCTest

@MainActor
final class MailReplyReadinessTests: XCTestCase {
    func testAReplyWithNothingWrittenIsNothingToSendAndStaysOpen() async throws {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        XCTAssertTrue(MailPlainText.isBlank(composer.body), "only the signature and the quote are there")
        XCTAssertTrue(composer.hasNothingToSay)
        h.session.sendComposer()
        XCTAssertEqual(h.toasts.last, MailToastText.nothingToSend)
        XCTAssertNotNil(h.composer, "nothing was sent and the reply stays open")
        XCTAssertEqual(composer.focusRequest?.field, .body, "focus goes to where the words belong")
        let thread = try await h.thread("q3")
        XCTAssertEqual(thread.messages.count, 3)
        composer.body = "  \n "
        XCTAssertTrue(composer.hasNothingToSay, "spaces are not words")
        composer.body = "Thanks, I will look before eleven."
        XCTAssertFalse(composer.hasNothingToSay)
    }

    func testAReplyToAllWithNothingWrittenIsAlsoNothingToSend() async {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3") { .replyAll($0) }
        XCTAssertTrue(composer.hasNothingToSay)
    }

    func testAForwardAndASubjectOnlyNewEmailCanStillBeSent() async {
        let h = MailWriteHarness()
        let forward = await h.reply(to: "q3") { .forward($0) }
        XCTAssertFalse(forward.hasNothingToSay, "a forward carries the forwarded email")
        let fresh = MailWriteHarness()
        let new = await fresh.newMessage()
        new.subject = "Thank you"
        XCTAssertFalse(new.hasNothingToSay, "a new email may be all subject")
    }

    func testSendSaysItArchivesExactlyWhenSendingWillArchive() async {
        let h = MailWriteHarness()
        let composer = await h.reply(to: "q3")
        h.session.navigation.setArchiveOnSend(true, persist: false)
        XCTAssertTrue(h.session.sendWillArchive(composer))
        h.session.navigation.setArchiveOnSend(false, persist: false)
        XCTAssertFalse(h.session.sendWillArchive(composer))
        XCTAssertTrue(h.session.sendWillArchive(composer, thenDone: true), "the send-and-archive shortcut still archives once")
        XCTAssertFalse(h.session.navigation.archiveOnSend, "and leaves the choice as it was")
        let fresh = MailWriteHarness()
        fresh.session.navigation.setArchiveOnSend(true, persist: false)
        let new = await fresh.newMessage()
        XCTAssertFalse(fresh.session.sendWillArchive(new), "a new email has no conversation to archive")
    }

    func testTheReplyFieldNamesTheAudienceItOpens() async throws {
        let h = MailWriteHarness()
        let group = try await h.thread("q3")
        let pair = try await h.thread("invite")
        XCTAssertEqual(MailReplyAudience.answeringEveryone(in: group), .replyAll)
        XCTAssertEqual(MailReplyAudience.answeringEveryone(in: pair), .reply)
        XCTAssertEqual(MailReplyAudience.spoken(.replyAll), "Reply all")
        XCTAssertEqual(MailReplyAudience.spoken(.reply), "Reply")
    }
}
#endif
