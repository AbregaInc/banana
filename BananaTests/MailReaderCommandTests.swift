import XCTest

final class MailReaderCommandTests: XCTestCase {
    func testSpamCommandMarksOrReturnsDependingOnTheMailbox() {
        let mark = MailSpamCommand(inSpam: false)
        XCTAssertEqual(mark.action, .spam)
        XCTAssertEqual(mark.title, "Mark as spam")
        XCTAssertEqual(mark.help, "Mark as spam (!)")
        XCTAssertEqual(mark.menuIdentifier, "mail.action.spam")
        XCTAssertEqual(mark.quickIdentifier, "mail.quick.spam")
        let back = MailSpamCommand(inSpam: true)
        XCTAssertEqual(back.action, .notSpam)
        XCTAssertEqual(back.title, "Not spam")
        XCTAssertEqual(back.quickIdentifier, "mail.quick.notSpam")
        XCTAssertNotEqual(mark.icon, back.icon)
    }

    func testBlockingAlwaysAsksFirstAndUnblockingDoesNot() {
        let block = command(blocked: false)
        XCTAssertEqual(block.step, .confirm)
        XCTAssertEqual(block.title, "Block sender")
        XCTAssertEqual(block.menuIdentifier, "mail.sender.block")
        XCTAssertEqual(block.quickIdentifier, "mail.quick.block")
        let unblock = command(blocked: true)
        XCTAssertEqual(unblock.step, .change(blocked: false))
        XCTAssertEqual(unblock.title, "Unblock sender")
        XCTAssertEqual(unblock.quickIdentifier, "mail.quick.unblock")
        XCTAssertNotEqual(block.icon, unblock.icon)
        let domain = MailSenderBlockCommand(isDomain: true, label: "dispatch.example", blocked: false, pending: false,
                                            desiredBlocked: false, failed: false)
        XCTAssertEqual(domain.title, "Block dispatch.example")
        XCTAssertEqual(domain.menuIdentifier, "mail.domain.block")
    }

    func testAPendingBlockCanBeCancelledAndAFailedOneKeepsItsRetry() {
        let pending = command(blocked: false, pending: true, desired: true)
        XCTAssertEqual(pending.title, "Cancel blocking sender")
        XCTAssertEqual(pending.step, .change(blocked: false))
        let failed = command(blocked: false, desired: true, failed: true)
        XCTAssertEqual(failed.title, "Retry blocking sender")
        XCTAssertEqual(failed.step, .confirm)
        let failedUnblock = command(blocked: true, desired: false, failed: true)
        XCTAssertEqual(failedUnblock.title, "Retry unblocking sender")
        XCTAssertEqual(failedUnblock.step, .change(blocked: false))
    }

    private func command(blocked: Bool, pending: Bool = false, desired: Bool = false,
                         failed: Bool = false) -> MailSenderBlockCommand {
        MailSenderBlockCommand(isDomain: false, label: "noor@plan.example", blocked: blocked, pending: pending,
                               desiredBlocked: desired, failed: failed)
    }
}
