import XCTest

final class AssistantMailQueryTests: XCTestCase {
    func testMailboxParsingAndCursors() throws {
        XCTAssertEqual(try AssistantMailQuery.Mailbox.parse("sent"), .sent)
        XCTAssertEqual(try AssistantMailQuery.Mailbox.parse("Draft"), .drafts)
        XCTAssertEqual(try AssistantMailQuery.Mailbox.parse("  ALL "), .all)
        XCTAssertNil(try AssistantMailQuery.Mailbox.parse("   "))
        XCTAssertThrowsError(try AssistantMailQuery.Mailbox.parse("spam"))

        let cursor = AssistantMailQuery.encodeKeysetCursor(sortKey: 1_760_000_000_000, tie: -42)
        XCTAssertEqual(cursor, "k:1760000000000:-42")
        let decoded = try AssistantMailQuery.decodeKeysetCursor(cursor)
        XCTAssertEqual(decoded?.sortKey, 1_760_000_000_000)
        XCTAssertEqual(decoded?.tie, -42)
        XCTAssertNil(try AssistantMailQuery.decodeKeysetCursor(nil))
        XCTAssertNil(try AssistantMailQuery.decodeKeysetCursor("  "))
        XCTAssertThrowsError(try AssistantMailQuery.decodeKeysetCursor("bad"))
        XCTAssertThrowsError(try AssistantMailQuery.decodeKeysetCursor("k:01:2"))
        XCTAssertThrowsError(try AssistantMailQuery.decodeKeysetCursor(123))

        XCTAssertEqual(AssistantMailQuery.encodeMessageCursor(offset: 6), "m:6")
        XCTAssertEqual(try AssistantMailQuery.decodeMessageCursor("m:6"), 6)
        XCTAssertEqual(try AssistantMailQuery.decodeMessageCursor(nil), 0)
        XCTAssertThrowsError(try AssistantMailQuery.decodeMessageCursor("m:-1"))
        XCTAssertThrowsError(try AssistantMailQuery.decodeMessageCursor("m:201"))
        XCTAssertThrowsError(try AssistantMailQuery.decodeMessageCursor("k:1:2"))
    }

    func testParseInboxAndSearch() throws {
        let inbox = try AssistantMailQuery.ListRequest.parseInbox([:])
        XCTAssertEqual(inbox.mailbox, .inbox)
        XCTAssertEqual(inbox.limit, 12)
        XCTAssertNil(inbox.unread)

        let sentPage = try AssistantMailQuery.ListRequest.parseInbox([
            "mailbox": "sent",
            "unread": false,
            "limit": 40,
            "cursor": "k:900:12",
        ])
        XCTAssertEqual(sentPage.mailbox, .sent)
        XCTAssertEqual(sentPage.unread, false)
        XCTAssertEqual(sentPage.limit, 25)
        XCTAssertEqual(sentPage.before?.sortKey, 900)
        XCTAssertEqual(sentPage.before?.tie, 12)
        XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseInbox(["limit": 0]))
        XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseInbox(["unread": "yes"]))

        XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseSearch([:]))
        XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseSearch(["hasAttachment": false]))

        let search = try AssistantMailQuery.ListRequest.parseSearch([
            "mailbox": "starred",
            "query": "invoice",
            "sender": "Noor",
            "period": "lastMonth",
            "hasAttachment": true,
            "label": "Travel",
            "limit": 8,
        ])
        XCTAssertEqual(search.mailbox, .starred)
        XCTAssertEqual(search.query, "invoice")
        XCTAssertEqual(search.sender, "Noor")
        XCTAssertEqual(search.period, "lastMonth")
        XCTAssertEqual(search.hasAttachment, true)
        XCTAssertEqual(search.label, "Travel")
        XCTAssertEqual(search.limit, 8)

        let sentOnly = try AssistantMailQuery.ListRequest.parseSearch(["mailbox": "sent"])
        XCTAssertEqual(sentOnly.mailbox, .sent)
        XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseSearch(["query": "!!!"]))
        XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseSearch(["period": "lastYear"]))
    }

    func testParseThreadAndAttachmentRequestsAndPaginationNote() throws {
        let byKey = try AssistantMailQuery.ThreadRequest.parse(["selectionKey": "abc_123-def"])
        XCTAssertEqual(byKey.selectionKey, "abc_123-def")
        XCTAssertNil(byKey.query)
        XCTAssertEqual(byKey.maxThreads, 1)
        XCTAssertEqual(byKey.messageLimit, 6)
        XCTAssertEqual(byKey.messageOffset, 0)
        XCTAssertFalse(byKey.includeDrafts)

        let draftsDefault = try AssistantMailQuery.ThreadRequest.parse(["mailbox": "drafts", "maxThreads": 9, "limit": 20, "cursor": "m:6"])
        XCTAssertEqual(draftsDefault.mailbox, .drafts)
        XCTAssertTrue(draftsDefault.includeDrafts)
        XCTAssertEqual(draftsDefault.maxThreads, 4)
        XCTAssertEqual(draftsDefault.messageLimit, 10)
        XCTAssertEqual(draftsDefault.messageOffset, 6)

        XCTAssertThrowsError(try AssistantMailQuery.ThreadRequest.parse([:]))
        XCTAssertThrowsError(try AssistantMailQuery.ThreadRequest.parse(["selectionKey": "bad key!"]))

        let att = try AssistantMailQuery.AttachmentRequest.parse(["filename": "quote.pdf", "maxChars": 9999])
        XCTAssertEqual(att.filename, "quote.pdf")
        XCTAssertEqual(att.maxChars, 4000)
        let attSmall = try AssistantMailQuery.AttachmentRequest.parse(["query": "budget", "maxChars": 100])
        XCTAssertEqual(attSmall.maxChars, 500)
        XCTAssertThrowsError(try AssistantMailQuery.AttachmentRequest.parse([:]))

        XCTAssertNil(AssistantMailQuery.paginationNote(hasMore: false, nextCursor: "k:1:2", returnedCount: 5, tool: "read_mail_inbox"))
        let note = AssistantMailQuery.paginationNote(hasMore: true, nextCursor: "k:1:2", returnedCount: 5, tool: "read_mail_inbox")
        XCTAssertEqual(note, "Showing 5 results. Call read_mail_inbox again with cursor \"k:1:2\" to read more.")

        let remoteSearch = try AssistantMailQuery.ListRequest.parseSearch(["query": "contract", "includeRemote": true])
        XCTAssertEqual(remoteSearch.includeRemote, true)
        let remoteThread = try AssistantMailQuery.ThreadRequest.parse(["query": "contract", "includeRemote": true])
        XCTAssertEqual(remoteThread.includeRemote, true)

        let dlAtt = try AssistantMailQuery.AttachmentRequest.parse(["filename": "report.pdf", "download": true])
        XCTAssertTrue(dlAtt.download)
        XCTAssertFalse(att.download)

        let frontierAtt = try AssistantMailQuery.AttachmentRequest.parse(["filename": "schedule.pdf"], frontier: true)
        XCTAssertTrue(frontierAtt.download)
        XCTAssertEqual(frontierAtt.maxChars, 16_000)
        XCTAssertEqual(frontierAtt.maxFiles, 6)
        XCTAssertEqual(frontierAtt.maxPages, 24)
        XCTAssertEqual(frontierAtt.maxExtractBytes, 10_485_760)
        let frontierExplicitNoDl = try AssistantMailQuery.AttachmentRequest.parse(["filename": "schedule.pdf", "download": false, "maxChars": 99_999], frontier: true)
        XCTAssertFalse(frontierExplicitNoDl.download)
        XCTAssertEqual(frontierExplicitNoDl.maxChars, 32_000)
    }

    func testSandboxRequestParsingAndSmolVMCommandInvariants() throws {
        let parsed = try AssistantSandboxRequest.parse([
            "code": "print(1 + 1)",
            "language": "python",
            "mailAttachments": [["selectionKey": "abc123", "filename": "schedule.pdf"]],
            "inlineFiles": [["name": "notes.json", "content": "{\"ok\":true}"]],
            "timeoutSeconds": 120,
        ])
        XCTAssertEqual(parsed.language, .python)
        XCTAssertEqual(parsed.timeoutSeconds, 60)
        XCTAssertEqual(parsed.mailAttachments.count, 1)
        XCTAssertEqual(parsed.inlineFiles.map(\.name), ["notes.json"])

        XCTAssertThrowsError(try AssistantSandboxRequest.parse(["code": "   "]))
        XCTAssertThrowsError(try AssistantSandboxRequest.parse(["code": "print(1)", "language": "ruby"]))
        XCTAssertThrowsError(try AssistantSandboxRequest.parse([
            "code": "print(1)",
            "inlineFiles": [["name": "../escape.txt", "content": "x"]],
        ]))
        XCTAssertThrowsError(try AssistantSandboxRequest.parse([
            "code": "print(1)",
            "inlineFiles": [["name": "_banana_run.py", "content": "x"]],
        ]))

        let smolfile = SmolVMCommandBuilder.offlineSmolfileContent()
        XCTAssertTrue(smolfile.contains("net = false"))

        let base = URL(filePath: "/tmp/banana-sandbox-test")
        let createArgs = SmolVMCommandBuilder.machineCreateArguments(
            stateDir: base.appending(path: "state"),
            sidecarPath: base.appending(path: "banana-offline.smolmachine"),
            inputDir: base.appending(path: "in"),
            outputDir: base.appending(path: "out"),
            packagesDir: base.appending(path: "pkg")
        )
        XCTAssertFalse(createArgs.contains("--net"))
        XCTAssertTrue(createArgs.contains("/tmp/banana-sandbox-test/in:/input:ro"))
        XCTAssertTrue(createArgs.contains("/tmp/banana-sandbox-test/out:/output:rw"))
        XCTAssertTrue(createArgs.contains("/tmp/banana-sandbox-test/pkg:/opt/banana-py:ro"))

        let execArgs = SmolVMCommandBuilder.machineExecArguments(
            stateDir: base.appending(path: "state"),
            language: .python
        )
        XCTAssertTrue(execArgs.contains("PYTHONPATH=/opt/banana-py"))
        XCTAssertEqual(Array(execArgs.suffix(2)), ["python3", "/input/_banana_run.py"])
    }

    func testMailDraftReplyAndTriageRequests() throws {
        let draft = try AssistantMailQuery.MailDraftRequest.parse([
            "to": ["Sam@plan.example"],
            "cc": ["kyle@plan.example"],
            "subject": "Quarterly Plan",
            "body": "Let us meet Thursday.",
            "account": "noor@plan.example",
        ])
        XCTAssertEqual(draft.to, ["sam@plan.example"])
        XCTAssertEqual(draft.cc, ["kyle@plan.example"])
        XCTAssertEqual(draft.account, "noor@plan.example")
        XCTAssertThrowsError(try AssistantMailQuery.MailDraftRequest.parse(["to": [], "subject": "Hi", "body": "Body"]))
        XCTAssertThrowsError(try AssistantMailQuery.MailDraftRequest.parse(["to": ["not-an-email"], "subject": "Hi", "body": "Body"]))
        XCTAssertThrowsError(try AssistantMailQuery.MailDraftRequest.parse(["to": ["a@example.com"], "subject": " ", "body": "Body"]))

        let reply = try AssistantMailQuery.MailReplyRequest.parse([
            "selectionKey": "k_thread_1",
            "mode": "reply_all",
            "body": "Sounds great!",
        ])
        XCTAssertEqual(reply.mode, .replyAll)
        XCTAssertEqual(reply.selectionKey, "k_thread_1")
        XCTAssertThrowsError(try AssistantMailQuery.MailReplyRequest.parse(["mode": "forward", "query": "Budget", "body": "FYI"]))
        let forward = try AssistantMailQuery.MailReplyRequest.parse(["mode": "forward", "query": "Budget", "to": ["elena@plan.example"], "body": "FYI"])
        XCTAssertEqual(forward.mode, .forward)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9, minute: 0))!

        for actionName in ["archive", "unarchive", "mark_read", "mark_unread", "star", "unstar", "unsnooze", "trash", "unsubscribe"] {
            let req = try AssistantMailQuery.MailTriageRequest.parse(["action": actionName, "query": "Budget"], now: now, calendar: cal)
            XCTAssertEqual(req.action.rawValue, actionName)
        }

        let snooze = try AssistantMailQuery.MailTriageRequest.parse([
            "action": "snooze",
            "selectionKeys": ["k_1", "k_2"],
            "snoozeUntilDay": "tomorrow",
            "snoozeUntilTime": "14:30",
        ], now: now, calendar: cal)
        XCTAssertEqual(snooze.action, .snooze)
        XCTAssertEqual(snooze.selectionKeys, ["k_1", "k_2"])
        XCTAssertNotNil(snooze.snoozeUntil)

        XCTAssertThrowsError(try AssistantMailQuery.MailTriageRequest.parse([
            "action": "snooze",
            "query": "Budget",
            "snoozeUntilDay": "tomorrow",
            "ifNoReply": true,
        ], now: now, calendar: cal))

        let labelReq = try AssistantMailQuery.MailTriageRequest.parse(["action": "add_label", "query": "Invoice", "label": "Finance"], now: now, calendar: cal)
        XCTAssertEqual(labelReq.label, "Finance")
        XCTAssertThrowsError(try AssistantMailQuery.MailTriageRequest.parse(["action": "add_label", "query": "Invoice"], now: now, calendar: cal))
        XCTAssertThrowsError(try AssistantMailQuery.MailTriageRequest.parse(["action": "add_label", "query": "Invoice", "label": "Spam"], now: now, calendar: cal))
        XCTAssertThrowsError(try AssistantMailQuery.MailTriageRequest.parse(["action": "archive", "mailbox": "trash"], now: now, calendar: cal))
    }

    func testDisjunctiveFTSAndGmailExpressions() {
        XCTAssertEqual(AssistantMailQuery.ftsMatch(for: "bank statement"), "\"bank\"* AND \"statement\"*")
        XCTAssertEqual(AssistantMailQuery.ftsMatch(for: "401k OR IRA"), "\"401k\"* OR \"IRA\"*")
        XCTAssertEqual(
            AssistantMailQuery.ftsMatch(for: "bank account OR credit card OR IRA OR 401k OR HSA"),
            "(\"bank\"* AND \"account\"*) OR (\"credit\"* AND \"card\"*) OR \"IRA\"* OR \"401k\"* OR \"HSA\"*"
        )
        XCTAssertEqual(AssistantMailQuery.ftsMatch(for: "or and"), "\"or\"* AND \"and\"*")
        XCTAssertNil(AssistantMailQuery.ftsMatch(for: "   !!!  "))

        let identity: (String) -> String? = { raw in
            let cleaned = raw.filter { !"\"(){}".contains($0) }
            return cleaned.isEmpty ? nil : cleaned
        }
        XCTAssertEqual(
            AssistantMailQuery.gmailQueryExpression(for: "bank statement", sanitizeWord: identity),
            "bank statement"
        )
        XCTAssertEqual(
            AssistantMailQuery.gmailQueryExpression(for: "401k OR IRA", sanitizeWord: identity),
            "401k OR IRA"
        )
        XCTAssertEqual(
            AssistantMailQuery.gmailQueryExpression(for: "bank account OR credit card OR HSA", sanitizeWord: identity),
            "(bank account) OR (credit card) OR HSA"
        )
        XCTAssertNil(AssistantMailQuery.gmailQueryExpression(for: "   ", sanitizeWord: identity))
    }

    func testUnsupportedSpamAndTrashFoldersAreRejectedInSwift() {
        for folder in ["spam", "junk", "trash", "bin", "deleted"] {
            XCTAssertThrowsError(try AssistantMailQuery.Mailbox.parse(folder))
            XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseInbox(["mailbox": folder]))
            XCTAssertThrowsError(try AssistantMailQuery.ListRequest.parseSearch(["label": folder]))
            XCTAssertThrowsError(try AssistantMailQuery.ThreadRequest.parse(["label": folder]))
        }
    }
}
