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
    }
}
