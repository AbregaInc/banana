import XCTest

@MainActor final class MailAttachmentOpenerTests: XCTestCase {
    private final class Source: MailSource {
        enum Behaviour { case silent, fails, arrives }
        var behaviour = Behaviour.silent
        var asked: [MailAttachmentID] = []
        let progress = MailProgress()
        func attachmentProgress(_ id: MailAttachmentID) -> MailProgress { progress }
        func fetchAttachment(_ id: MailAttachmentID) {
            asked.append(id)
            progress.state = .queued
            if behaviour == .fails { progress.state = .failed(.unavailable) }
        }
    }

    private let id = MailAttachmentID(message: MailMessageID(account: "a@example.com", message: "m1"), part: "2")
    private func display(file: URL? = nil) -> MailAttachmentDisplay {
        MailAttachmentDisplay(MailAttachment(id: id, name: "Report.docx", mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                                             typeMismatch: false, bytes: 82_000, localFile: file, isBodyImage: false, isExecutable: false))
    }

    func testTransferFollowsSaveAccessAndLocalAvailabilityWithoutOfferingPrograms() {
        let url = URL(fileURLWithPath: "/tmp/Report.docx")
        XCTAssertEqual(display().transfer(canChooseDestination: false), .download)
        XCTAssertEqual(display(file: url).transfer(canChooseDestination: false), .share(url))
        XCTAssertEqual(display().transfer(canChooseDestination: true), .save)
        XCTAssertEqual(display(file: url).transfer(canChooseDestination: true), .save)
        var program = display(file: url)
        program.isProgram = true
        XCTAssertNil(program.transfer(canChooseDestination: true))
        XCTAssertNil(program.transfer(canChooseDestination: false))
    }

    func testSavingACachedAttachmentDoesNotPreviewOrFetchIt() {
        let source = Source()
        let opener = MailAttachmentOpener(source: source)
        let file = display(file: URL(fileURLWithPath: "/tmp/Report.docx"))
        opener.save(file)
        XCTAssertEqual(opener.export, file)
        XCTAssertNil(opener.preview)
        XCTAssertTrue(source.asked.isEmpty)
        opener.open(file)
        XCTAssertNil(opener.export)
        XCTAssertEqual(opener.preview, file.localFile)
        opener.save(file)
        XCTAssertNil(opener.preview)
        var program = file
        program.isProgram = true
        opener.save(program)
        XCTAssertNil(opener.export)
        XCTAssertNotNil(opener.notice)
    }

    func testAnUncachedSaveWaitsForItsFileAndNeverOpensQuickLook() async throws {
        let source = Source()
        let opener = MailAttachmentOpener(source: source)
        let attachment = MailAttachment(id: id, name: "Report.pdf", mimeType: "application/pdf", typeMismatch: false,
                                        bytes: 42, localFile: nil, isBodyImage: false, isExecutable: false)
        let sender = MailPerson(name: "Sender", address: "sender@plan.example", isMe: false, isKnown: false, fromTheirMail: false)
        var message = MailMessage(id: id.message, from: sender, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil,
                                  listName: nil, date: Date(), isUnread: false, isMine: false, firstLine: "Preview",
                                  body: .text, attachments: [attachment], delivery: nil, draft: nil)
        let file = MailAttachmentDisplay(message.attachments[0])
        opener.save(file)
        XCTAssertEqual(source.asked, [file.id])
        XCTAssertNil(opener.export)
        message.attachments[0].localFile = URL(fileURLWithPath: "/tmp/Report.pdf")
        opener.update([MailMessageDisplay(message)])
        XCTAssertEqual(opener.export?.id, file.id)
        XCTAssertNil(opener.waiting)
        XCTAssertNil(opener.preview)
        opener.download(file)
        XCTAssertEqual(opener.waiting, file.id)
        XCTAssertNil(opener.export)
        opener.update([MailMessageDisplay(message)])
        XCTAssertNil(opener.waiting)
        XCTAssertNil(opener.export)
        XCTAssertNil(opener.preview)
        XCTAssertEqual(source.asked, [file.id, file.id])
        opener.save(file)
        message.attachments[0].isExecutable = true
        opener.update([MailMessageDisplay(message)])
        XCTAssertNil(opener.export)
        XCTAssertNotNil(opener.notice)
        message.attachments[0].isExecutable = false
        opener.save(file)
        opener.update([])
        opener.update([MailMessageDisplay(message)])
        XCTAssertNil(opener.export)
        XCTAssertNil(opener.waiting)
    }

    func testAFailedFetchStopsTheSpinnerAndOffersARetry() async throws {
        let source = Source(); source.behaviour = .fails
        let opener = MailAttachmentOpener(source: source)
        opener.open(display())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(opener.waiting)
        XCTAssertTrue(opener.failed.contains(id))
        opener.open(display())
        XCTAssertEqual(source.asked, [id, id], "tapping a failed one asks again")
        XCTAssertFalse(opener.failed.contains(id), "and clears the failure while it tries")
    }

    func testASourceThatNeverAnswersEndsInAFailureAfterTheTimeout() async throws {
        let opener = MailAttachmentOpener(source: Source(), timeout: .milliseconds(150))
        opener.open(display())
        XCTAssertEqual(opener.waiting, id)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(opener.waiting, "it never spins for ever")
        XCTAssertTrue(opener.failed.contains(id))
    }

    func testTheFileArrivingOpensItAndClearsTheTimeout() async throws {
        let opener = MailAttachmentOpener(source: Source(), timeout: .milliseconds(150))
        let url = URL(fileURLWithPath: "/tmp/Report.docx")
        let found = await MailFixtureSource().conversation(MailConversationID(account: MailFixtureConversations.account, thread: "attachments"))
        var message = try XCTUnwrap(found?.messages.first { !$0.attachments.isEmpty })
        message.attachments[0].localFile = url
        let asked = MailAttachmentDisplay(message.attachments[0])
        opener.open(MailAttachmentDisplay(MailAttachment(id: asked.id, name: asked.name, mimeType: "application/pdf", typeMismatch: false, bytes: 1,
                                                         localFile: nil, isBodyImage: false, isExecutable: false)))
        opener.update([MailMessageDisplay(message)])
        XCTAssertEqual(opener.preview, url)
        XCTAssertNil(opener.waiting)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(opener.failed.isEmpty, "the timeout was cancelled")
    }

    func testAFileThatIsHereOpensWithoutAskingAnyone() {
        let source = Source()
        let opener = MailAttachmentOpener(source: source)
        let url = URL(fileURLWithPath: "/tmp/Report.docx")
        opener.open(display(file: url))
        XCTAssertEqual(opener.preview, url)
        XCTAssertEqual(source.asked, [])
    }
}
