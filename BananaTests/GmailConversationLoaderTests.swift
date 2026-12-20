import XCTest
import GRDB

final class GmailConversationLoaderTests: XCTestCase {
    actor Provider: GmailAPI {
        var full: GmailMessage
        var account = "a@example.com"
        var attachmentBody = GmailPartBody(size: 5, data: "SGVsbG8")
        var attachments: [String] = []
        var fullReads = 0
        var threadMessages: [GmailMessage]? = nil
        var calendarBodies: [String: GmailPartBody] = [:]
        private var holdCalendars = false
        private var calendarGate: CheckedContinuation<Void, Never>?
        func holdCalendarAttachments() { holdCalendars = true }
        func releaseCalendarAttachments() {
            holdCalendars = false
            calendarGate?.resume(); calendarGate = nil
        }
        func calendarCopies(distinct: Bool = false) {
            let first = Data("BEGIN:VCALENDAR\r\nUID:first\r\nEND:VCALENDAR".utf8)
            let second = distinct ? Data("BEGIN:VCALENDAR\r\nUID:other\r\nEND:VCALENDAR".utf8) : first
            func body(_ data: Data) -> GmailPartBody { GmailPartBody(size: data.count, data: data.base64EncodedString()) }
            calendarBodies = ["calendar-a": body(first), "calendar-b": body(second)]
            full.payload?.parts = [GmailPart(partId: "body", mimeType: "text/plain", body: GmailPartBody(size: 5, data: "SGVsbG8")),
                GmailPart(partId: "invite-a", mimeType: "text/calendar", filename: "invite.ics", body: GmailPartBody(attachmentId: "calendar-a", size: first.count)),
                GmailPart(partId: "invite-b", mimeType: "application/ics", filename: "invite.ics", body: GmailPartBody(attachmentId: "calendar-b", size: second.count))]
        }
        func singleInvitation() {
            let data = Data("BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:test-invitation\r\nEND:VEVENT\r\nEND:VCALENDAR".utf8)
            calendarBodies = ["calendar": GmailPartBody(size: data.count, data: data.base64EncodedString())]
            full.payload?.parts = [
                GmailPart(partId: "body", mimeType: "text/plain", body: GmailPartBody(size: 5, data: "SGVsbG8")),
                GmailPart(partId: "invite", mimeType: "application/octet-stream", filename: "invite.ics",
                          body: GmailPartBody(attachmentId: "calendar", size: data.count)),
            ]
        }
        init() {
            let json = #"{"id":"m1","threadId":"t1","historyId":"100","internalDate":"1000","labelIds":["INBOX"],"payload":{"partId":"0","mimeType":"multipart/mixed","headers":[{"name":"From","value":"sender@example.com"},{"name":"Subject","value":"Subject"}],"parts":[{"partId":"1","mimeType":"text/plain","body":{"attachmentId":"body-part","size":5}},{"partId":"2","mimeType":"application/pdf","filename":"report.pdf","body":{"attachmentId":"file-part","size":123}}]}}"#
            full = try! JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
        }
        func useOrganizationalSender() {
            full.payload?.headers = [
                GmailHeader(name: "From", value: "Newsroom <updates@news.plan.example>"),
                GmailHeader(name: "Subject", value: "Subject"),
                GmailHeader(name: "Authentication-Results", value:
                    "mx.google.com; dkim=pass header.i=@plan.example; "
                    + "spf=pass smtp.mailfrom=bounce@bounce.news.plan.example; dmarc=pass header.from=plan.example"),
            ]
        }
        func signatureOnly() {
            let html = Data("<p>Hi</p><img src=\"cid:logo@sig\">".utf8)
            full.payload?.mimeType = "multipart/related"
            full.payload?.parts = [
                GmailPart(partId: "html", mimeType: "text/html", body: GmailPartBody(size: html.count, data: html.base64EncodedString())),
                GmailPart(partId: "logo", mimeType: "image/png", filename: "image001.png", headers: [
                    GmailHeader(name: "Content-ID", value: "<logo@sig>"),
                    GmailHeader(name: "Content-Disposition", value: "attachment; filename=\"image001.png\"")],
                    body: GmailPartBody(attachmentId: "logo-part", size: 900))]
        }
        func wrongAccount() { account = "other@example.com" }
        func malformedBody() { attachmentBody.data = "not base64!" }
        func setThreadMessages(_ messages: [GmailMessage]) { threadMessages = messages }
        func profile(token: String) async throws -> GmailProfile { GmailProfile(emailAddress: account, messagesTotal: 1, historyId: 100) }
        func thread(token: String, id: String, format: GmailFormat) async throws -> GmailThread {
            XCTAssertEqual(format, .header)
            if let threadMessages {
                return GmailThread(id: id, historyId: 100, messages: threadMessages)
            }
            var metadata = full; metadata.payload?.parts = nil
            return GmailThread(id: "t1", historyId: 100, messages: [metadata])
        }
        func message(token: String, id: String, format: GmailFormat) async throws -> GmailMessage {
            XCTAssertEqual(format, .full); fullReads += 1; return full
        }
        func attachment(token: String, messageID: String, attachmentID: String) async throws -> GmailPartBody {
            XCTAssertEqual(messageID, "m1"); attachments.append(attachmentID)
            if holdCalendars, calendarBodies[attachmentID] != nil {
                await withCheckedContinuation { calendarGate = $0 }
            }
            return calendarBodies[attachmentID] ?? attachmentBody
        }
        func labels(token: String) async throws -> [GmailLabel] { [] }
        func listMessages(token: String, labelIDs: [String], query: String?, includeSpamTrash: Bool, pageToken: String?, maxResults: Int) async throws -> GmailIDPage { GmailIDPage(messages: [], nextPageToken: nil, resultSizeEstimate: 0) }
        func history(token: String, start: String, pageToken: String?, maxResults: Int) async throws -> GmailHistoryPage { throw GmailError.malformed }
        func modify(token: String, id: String, add: [String], remove: [String]) async throws { throw GmailError.malformed }
        func trash(token: String, id: String) async throws { throw GmailError.malformed }
        func untrash(token: String, id: String) async throws { throw GmailError.malformed }
    }
    private func setup() async throws -> (MailStores, Provider, GmailConversationLoader) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-full-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let stores = try await Task.detached { try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()) }.value
        let api = Provider()
        return (stores, api, GmailConversationLoader(stores: stores, writer: MailWriter(stores: stores, sink: nil), api: api, token: { _ in "fixture" }))
    }
    private let conversation = MailConversationID(account: "a@example.com", thread: "t1")
    private let message = MailMessageID(account: "a@example.com", message: "m1")

    func testThreadThenExternalBodyCommitsPreparedContentAndUsesWarmCache() async throws {
        let (stores, api, loader) = try await setup()
        let ids = try await loader.thread(conversation)
        XCTAssertEqual(ids, [message])
        try await loader.body(message)
        let prepared = try await MailBlobStore(stores: stores).prepared(account: message.account, messageID: message.message)
        XCTAssertEqual(prepared?.text.blocks.first?.runs.first?.text, "Hello")
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message") }
        XCTAssertEqual(state, 2)
        let parts = await api.attachments
        XCTAssertEqual(parts, ["body-part"], "Opening mail must not eagerly download attached files")
        try await loader.body(message)
        let reads = await api.fullReads
        XCTAssertEqual(reads, 1)
    }
    func testOnlyDocumentsMarkAConversationAsHavingFilesAndStoredMailCatchesUp() async throws {
        let (stores, api, loader) = try await setup()
        await api.signatureOnly()
        _ = try await loader.thread(conversation)
        try await loader.body(message)
        func paperclip() async throws -> (message: Bool, thread: Bool) {
            try await stores.index.read { db in
                let own = try XCTUnwrap(Int.fetchOne(db, sql: "SELECT flags FROM message"))
                let whole = try XCTUnwrap(Int.fetchOne(db, sql: "SELECT flags FROM thread"))
                return (MailMessageFlags(rawValue: own).contains(.hasAttachment), MailThreadFlags(rawValue: whole).contains(.hasAttachment))
            }
        }
        var flags = try await paperclip()
        XCTAssertFalse(flags.message)
        XCTAssertFalse(flags.thread)
        let read = try await MailConversationReader(stores: stores).conversation(conversation)
        XCTAssertEqual(read?.messages.first?.attachments.map(\.isBodyImage), [true])

        try await stores.blobs.write { db in
            let data = try XCTUnwrap(Data.fetchOne(db, sql: "SELECT structure FROM content"))
            var structure = try JSONDecoder().decode(MIMEStructure.self, from: MailBlobCodec.decode(data))
            for index in structure.attachments.indices { structure.attachments[index].isBodyImage = nil }
            try db.execute(sql: "UPDATE content SET structure=?", arguments: [try MailBlobCodec.encode(JSONEncoder().encode(structure))])
        }
        let account = message.account
        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET flags=flags|?", arguments: [MailMessageFlags.hasAttachment.rawValue])
            let thread = try XCTUnwrap(Int64.fetchOne(db, sql: "SELECT thread_pk FROM message"))
            try MailIndexWriter.rebuildThread(thread, facts: MailMessageImporter.facts(threadPK: thread, in: db), myAddresses: [account], in: db)
        }
        flags = try await paperclip()
        XCTAssertTrue(flags.thread)
        let promoted = try await loader.prepareStored(message)
        XCTAssertTrue(promoted)
        flags = try await paperclip()
        XCTAssertFalse(flags.message, "Mail stored before documents were told apart loses a signature's paperclip when it is prepared again")
        XCTAssertFalse(flags.thread)
        let reread = try await MailConversationReader(stores: stores).conversation(conversation)
        XCTAssertEqual(reread?.messages.first?.attachments.map(\.isBodyImage), [true])
    }
    func testOriginalCacheRecoversPreparationAndIndexWithoutNetwork() async throws {
        let (stores, api, loader) = try await setup()
        _ = try await loader.thread(conversation)
        try await loader.body(message)
        try await stores.blobs.write { try $0.execute(sql: "DELETE FROM prepared") }
        try await stores.index.write { try $0.execute(sql: "UPDATE message SET fetch_state=1,prep_state=0") }
        await api.wrongAccount()
        try await loader.body(message)
        let prepared = try await MailBlobStore(stores: stores).prepared(account: message.account, messageID: message.message)
        XCTAssertEqual(prepared?.text.blocks.first?.runs.first?.text, "Hello")
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message WHERE prep_state=2") }
        XCTAssertEqual(state, 2)
        let reads = await api.fullReads
        XCTAssertEqual(reads, 1)
    }
    func testCachedOriginalRepairsMissingSenderWithoutNetworkOrChangingMailState() async throws {
        let (stores, api, loader) = try await setup()
        await api.useOrganizationalSender()
        _ = try await loader.thread(conversation)
        try await loader.body(message)
        try await stores.index.write { db in
            try db.execute(sql: "UPDATE message SET from_addr=NULL,from_name=NULL")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier='sender-domain-recovery-v3'")
            let thread = try XCTUnwrap(Int64.fetchOne(db, sql: "SELECT thread_pk FROM message"))
            try MailIndexWriter.rebuildThread(thread, facts: MailMessageImporter.facts(threadPK: thread, in: db),
                                             myAddresses: [message.account], in: db)
        }
        let directories = stores.directories
        let reopened = try await Task.detached { try MailStores.open(directories, migrations: MailSlices.migrations()) }.value
        let queued = try await reopened.index.read { try Int.fetchOne($0, sql: "SELECT prep_state FROM message") }
        XCTAssertEqual(queued, 0, "Migration queues missing senders while retaining their headers and originals")
        await api.wrongAccount()
        let recovery = GmailConversationLoader(stores: reopened, writer: MailWriter(stores: reopened, sink: nil),
                                               api: api, token: { _ in "fixture" })
        try await recovery.body(message)
        let address = try await reopened.index.read { try String.fetchOne($0, sql: "SELECT from_addr FROM message") }
        XCTAssertEqual(address, "updates@news.plan.example")
        let people = try await reopened.index.read { try String.fetchOne($0, sql: "SELECT people FROM thread") }
        let summary = try JSONDecoder().decode([SummaryPerson].self, from: Data(try XCTUnwrap(people).utf8))
        XCTAssertEqual(summary.first?.a, "updates@news.plan.example", "The list summary must recover with the reader")
        let value = try await MailConversationReader(stores: reopened).conversation(conversation)
        XCTAssertEqual(value?.messages.first?.from.address, "updates@news.plan.example")
        let reads = await api.fullReads
        XCTAssertEqual(reads, 1, "Cached recovery must work offline")
    }

    func testGmailOrganizationalDMARCWithAlignedPassingIdentityReadsTheSender() throws {
        let from = ("From", "Newsroom <updates@news.plan.example>")
        let dmarc = "dmarc=pass header.from=plan.example"
        func headers(_ authentication: String, _ result: String = dmarc) -> MessageHeaders {
            MessageHeaders([from, ("Authentication-Results", "mx.google.com; " + authentication + "; " + result)])
        }
        let valid = try XCTUnwrap(headers("spf=pass smtp.mailfrom=bounce@news.plan.example").sender)
        XCTAssertEqual(valid.address, "updates@news.plan.example")
        XCTAssertEqual(valid.name, "Newsroom")
        XCTAssertEqual(headers("dkim=pass header.i=@plan.example").sender?.address, valid.address)
        XCTAssertEqual(headers("spf=pass smtp.mailfrom=bounce@bounce.news.plan.example").sender?.address, valid.address)
        XCTAssertEqual(headers("dkim=pass header.i=@signing.plan.example").sender?.address, valid.address)
        XCTAssertNil(headers("dkim=pass header.i=@unrelated.example").sender)
        XCTAssertNil(headers("dkim=pass header.i=@notplan.example").sender)
        let conflicting = dmarc + "; dmarc=pass header.from=sub.plan.example"
        let conflict = MessageHeaders([
            ("From", "Newsroom <updates@news.sub.plan.example>"),
            ("Authentication-Results", "mx.google.com; dkim=pass header.d=news.sub.plan.example; " + conflicting),
        ])
        XCTAssertNil(conflict.sender)
        XCTAssertNil(headers("dkim=pass header.i=@bad!.plan.example").sender)
        XCTAssertNil(headers("dkim=pass header.i=@news.plan.example", "dmarc=pass header.from=other.example").sender)
        XCTAssertNil(headers("spf=pass smtp.helo=news.plan.example").sender)
        XCTAssertNil(headers("spf=fail smtp.mailfrom=bounce@news.plan.example").sender)
        XCTAssertNil(headers("spf=pass smtp.mailfrom=bounce@news.plan.example",
                             "dmarc=fail header.from=plan.example").sender)
    }

    func testCorruptCachedSenderDoesNotHideAnOtherwiseValidPreparedBody() async throws {
        let (stores, _, loader) = try await setup()
        _ = try await loader.thread(conversation)
        try await loader.body(message)
        try await stores.index.write { try $0.execute(sql: "UPDATE message SET from_addr=NULL,from_name=NULL,prep_state=0") }
        try await stores.blobs.write { try $0.execute(sql: "UPDATE content SET headers=x'00'") }
        try await loader.body(message)
        let prepared = try await MailBlobStore(stores: stores).prepared(account: message.account, messageID: message.message)
        XCTAssertNotNil(prepared)
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT prep_state FROM message") }
        XCTAssertEqual(state, 2)
        let address = try await stores.index.read { try String.fetchOne($0, sql: "SELECT from_addr FROM message") }
        XCTAssertNil(address, "Unreadable evidence must never become a guessed sender")
    }

    func testCachedCalendarCopiesRequireIdenticalBytesAndKeepOriginalParts() async throws {
        for distinct in [false, true] {
            let (stores, api, loader) = try await setup()
            await api.calendarCopies(distinct: distinct)
            _ = try await loader.thread(conversation)
            try await loader.body(message)
            let before = try await MailConversationReader(stores: stores).conversation(conversation)
            XCTAssertEqual(before?.messages.first?.attachments.count, 2, "names and sizes do not establish equality")
            let coldReads = await api.attachments
            XCTAssertTrue(coldReads.isEmpty, "ordinary body preparation does not download calendar files")
            try await loader.verifyCalendarCopies(message)
            let after = try await MailConversationReader(stores: stores).conversation(conversation)
            XCTAssertEqual(after?.messages.first?.attachments.count, distinct ? 2 : 1)
            let stored = try await MailBlobStore(stores: stores).content(account: message.account, messageID: message.message)
            XCTAssertEqual(stored?.structure.attachments.count, 2, "both original parts remain fetchable")
            XCTAssertTrue(stored?.structure.uncheckedCalendarCopies.isEmpty == true)
            try await loader.verifyCalendarCopies(message)
            let reads = await api.attachments
            XCTAssertEqual(reads, ["calendar-a", "calendar-b"], "fingerprints survive warm cache reads")
            let prepared = try await MailBlobStore(stores: stores).prepared(account: message.account, messageID: message.message)
            XCTAssertNotNil(prepared)
        }
    }

    func testSeparatelyStoredCalendarInvitationIsAvailableAfterOneRead() async throws {
        let (stores, api, loader) = try await setup()
        await api.singleInvitation()
        _ = try await loader.thread(conversation)
        try await loader.body(message)
        let reader = MailConversationReader(stores: stores)
        let before = try await reader.conversation(conversation)
        XCTAssertNil(before?.invite)
        try await loader.verifyCalendarCopies(message)
        let after = try await reader.conversation(conversation)
        XCTAssertEqual(after?.invite, MailInvite(method: .request, uid: "test-invitation",
                                                 event: "BEGIN:VEVENT\r\nUID:test-invitation\r\nEND:VEVENT", detailsRead: true))
        XCTAssertEqual(after?.messages.first?.attachments.count, 1)
        try await loader.verifyCalendarCopies(message)
        let reads = await api.attachments
        XCTAssertEqual(reads, ["calendar"])
    }

    func testInvitationStoredWithoutReplyDetailsIsReadAgainOnce() async throws {
        let (stores, api, loader) = try await setup()
        await api.singleInvitation()
        _ = try await loader.thread(conversation)
        try await loader.body(message)
        try await loader.verifyCalendarCopies(message)
        let account = message.account.lowercased(), id = message.message
        try await stores.blobs.write { db in
            let stored = try XCTUnwrap(try Data.fetchOne(db, sql: "SELECT structure FROM content WHERE account=? AND gmail_id=? AND level=2",
                                                         arguments: [account, id]))
            var structure = try JSONDecoder().decode(MIMEStructure.self, from: MailBlobCodec.decode(stored))
            structure.invite?.event = nil
            structure.invite?.detailsVersion = nil
            let encoded = try MailBlobCodec.encode(JSONEncoder().encode(structure))
            try db.execute(sql: "UPDATE content SET structure=?,bytes=bytes-length(structure)+? WHERE account=? AND gmail_id=?",
                           arguments: [encoded, encoded.count, account, id])
        }
        let reader = MailConversationReader(stores: stores)
        let older = try await reader.conversation(conversation)
        XCTAssertEqual(older?.invite?.detailsRead, false)
        try await loader.verifyCalendarCopies(message)
        let after = try await reader.conversation(conversation)
        XCTAssertEqual(after?.invite?.detailsRead, true)
        XCTAssertEqual(after?.invite?.event, "BEGIN:VEVENT\r\nUID:test-invitation\r\nEND:VEVENT")
        try await loader.verifyCalendarCopies(message)
        let reads = await api.attachments
        XCTAssertEqual(reads, ["calendar", "calendar"])
    }

    func testCalendarVerificationFailurePreservesBothFilesAndPreparedBody() async throws {
        let (stores, api, loader) = try await setup()
        await api.calendarCopies()
        _ = try await loader.thread(conversation)
        try await loader.body(message)
        await api.wrongAccount()
        do { try await loader.verifyCalendarCopies(message); XCTFail("wrong mailbox") }
        catch { XCTAssertEqual(error as? GmailConversationLoader.Failure, .wrongAccount) }
        let value = try await MailConversationReader(stores: stores).conversation(conversation)
        XCTAssertEqual(value?.messages.first?.attachments.count, 2)
        let prepared = try await MailBlobStore(stores: stores).prepared(account: message.account, messageID: message.message)
        XCTAssertNotNil(prepared)
    }

    func testWrongAccountNeverImportsThread() async throws {
        let (stores, api, loader) = try await setup()
        await api.wrongAccount()
        do { _ = try await loader.thread(conversation); XCTFail() }
        catch { XCTAssertEqual(error as? GmailConversationLoader.Failure, .wrongAccount) }
        let count = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message") }
        XCTAssertEqual(count, 0)
    }
    func testMalformedExternalBodyNeverPromotesOrStoresCompleteContent() async throws {
        let (stores, api, loader) = try await setup()
        _ = try await loader.thread(conversation)
        await api.malformedBody()
        do { try await loader.body(message); XCTFail() }
        catch { XCTAssertEqual(error as? GmailConversationLoader.Failure, .incompleteBody) }
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message") }
        let content = try await MailBlobStore(stores: stores).content(account: message.account, messageID: message.message)
        XCTAssertEqual(state, 1); XCTAssertNil(content)
    }

    func testIngestCloudMessageCreatesPreparedThreadAndAttachmentTextIdempotently() async throws {
        let (stores, api, loader) = try await setup()
        let json = #"{"id":"m-cloud","threadId":"t-cloud","historyId":"250","internalDate":"5000","labelIds":["INBOX","UNREAD"],"snippet":"Hello from cloud","payload":{"partId":"0","mimeType":"text/plain","headers":[{"name":"From","value":"Noor Haddad <noor@plan.example>"},{"name":"Subject","value":"Direct Cloud Alert"}],"body":{"size":16,"data":"SGVsbG8gZnJvbSBjbG91ZA"}}}"#
        let wire = try JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
        let cloudText = [MailCloudText.Part(partId: "2", name: "brief.txt", text: "Quarter revenue plan")]

        let ingested = try await loader.ingestCloudMessage(wire, text: cloudText, account: "A@Example.com")
        XCTAssertTrue(ingested)
        let fullReads = await api.fullReads
        let attachmentReads = await api.attachments
        XCTAssertEqual(fullReads, 0)
        XCTAssertTrue(attachmentReads.isEmpty)

        let conv = try await MailConversationReader(stores: stores).conversation(
            MailConversationID(account: "a@example.com", thread: "t-cloud")
        )
        XCTAssertEqual(conv?.subject, "Direct Cloud Alert")
        XCTAssertEqual(conv?.messages.first?.body, .text)
        let prepared = try await MailBlobStore(stores: stores).prepared(account: "a@example.com", messageID: "m-cloud")
        XCTAssertEqual(prepared?.text.blocks.first?.runs.first?.text, "Hello from cloud")
        let storedText = try await stores.blobs.read { try MailCloudText.text(account: "a@example.com", gmailID: "m-cloud", in: $0) }
        XCTAssertTrue(storedText.contains("Quarter revenue plan"))
        let states = try await stores.index.read { db -> (Int, Int, Int)? in
            guard let row = try Row.fetchOne(db, sql: "SELECT fetch_state,prep_state,cloud_text FROM message WHERE gmail_id='m-cloud'") else { return nil }
            return (row[0], row[1], row[2])
        }
        XCTAssertEqual(states?.0, 2)
        XCTAssertEqual(states?.1, 2)
        XCTAssertEqual(states?.2, 2)

        let second = try await loader.ingestCloudMessage(wire, text: cloudText, account: "a@example.com")
        XCTAssertTrue(second)
    }

    func testTwentyMessageThreadImportRebuildsOnce() async throws {
        let (stores, api, loader) = try await setup()
        let messages = (0..<20).map { (index: Int) -> GmailMessage in
            let timestamp = Int64(1_700_000_000_000) + Int64(index) * 1_000
            return GmailMessage(
                id: "m\(index)",
                threadId: "t1",
                labelIds: index == 19 ? ["INBOX", "UNREAD"] : ["INBOX"],
                snippet: "Body \(index)",
                historyId: UInt64(100 + index),
                internalDate: timestamp,
                payload: GmailPart(headers: [
                    GmailHeader(name: "From", value: "Noor Haddad <noor@plan.example>"),
                    GmailHeader(name: "To", value: "a@example.com"),
                    GmailHeader(name: "Subject", value: "Twenty Messages"),
                ])
            )
        }
        await api.setThreadMessages(messages)
        try await stores.index.write { db in
            try db.execute(sql: """
                CREATE TABLE _test_thread_rebuilds(thread_pk INTEGER NOT NULL);
                CREATE TRIGGER _test_count_thread_rebuild AFTER UPDATE OF message_count ON thread BEGIN
                    INSERT INTO _test_thread_rebuilds(thread_pk) VALUES (NEW.thread_pk);
                END;
                """)
        }
        let ids = try await loader.thread(conversation)
        XCTAssertEqual(ids.count, 20)
        let rebuilds = try await stores.index.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM _test_thread_rebuilds") ?? 0
        }
        XCTAssertEqual(rebuilds, 1)
        let summaryCount = try await stores.index.read { db in
            try Int.fetchOne(db, sql: "SELECT message_count FROM thread WHERE gmail_id='t1'")
        }
        XCTAssertEqual(summaryCount, 20)
    }

    func testStoreCloudSavepointRollsBackFailingMessageWithoutRebuildingItsThread() async throws {
        let (stores, _, loader) = try await setup()
        let okWire = GmailMessage(
            id: "m-ok",
            threadId: "t-ok",
            labelIds: ["INBOX", "STARRED"],
            snippet: "Valid message",
            historyId: 200,
            internalDate: 1_700_000_001_000,
            payload: GmailPart(
                partId: "0",
                mimeType: "text/plain",
                headers: [
                    GmailHeader(name: "From", value: "Noor Haddad <noor@plan.example>"),
                    GmailHeader(name: "To", value: "a@example.com"),
                    GmailHeader(name: "Subject", value: "Valid"),
                ],
                body: GmailPartBody(size: 5, data: "SGVsbG8")
            )
        )
        let failWire = GmailMessage(
            id: "m-fail",
            threadId: "t-fail",
            labelIds: ["INBOX", "STARRED"],
            snippet: "Failing message",
            historyId: 201,
            internalDate: 1_700_000_002_000,
            payload: GmailPart(
                partId: "0",
                mimeType: "text/plain",
                headers: [
                    GmailHeader(name: "From", value: "Noor Haddad <noor@plan.example>"),
                    GmailHeader(name: "To", value: "a@example.com"),
                    GmailHeader(name: "Subject", value: "Failing"),
                ],
                body: GmailPartBody(size: 5, data: "SGVsbG8")
            )
        )
        try await stores.index.write { db in
            for (id, thread) in [("m-ok", "t-ok"), ("m-fail", "t-fail")] {
                let seed = GmailMessage(
                    id: id,
                    threadId: thread,
                    labelIds: ["INBOX"],
                    snippet: "Seed",
                    historyId: 100,
                    internalDate: 1_700_000_000_000,
                    payload: GmailPart(headers: [
                        GmailHeader(name: "From", value: "Noor Haddad <noor@plan.example>"),
                        GmailHeader(name: "To", value: "a@example.com"),
                        GmailHeader(name: "Subject", value: "Seed"),
                    ])
                )
                _ = try MailMessageImporter.apply(
                    FetchedMessage(wire: seed, floor: 100, headers: MessageHeaders(payload: seed.payload), structure: nil),
                    account: "a@example.com", myAddresses: ["a@example.com"], in: db)
            }
            try db.execute(sql: """
                CREATE TABLE _test_thread_rebuilds(thread_pk INTEGER NOT NULL);
                CREATE TRIGGER _test_count_thread_rebuild AFTER UPDATE OF message_count ON thread BEGIN
                    INSERT INTO _test_thread_rebuilds(thread_pk) VALUES (NEW.thread_pk);
                END;
                CREATE TRIGGER _test_fail_message BEFORE UPDATE ON message
                WHEN NEW.gmail_id = 'm-fail'
                BEGIN
                    SELECT RAISE(ABORT, 'injected failure');
                END;
                """)
        }
        let stored = try await loader.storeCloud([okWire, failWire], account: "a@example.com")
        XCTAssertEqual(stored.stored, ["m-ok"])
        XCTAssertEqual(stored.problems.count, 1)

        let states = try await stores.index.read { db -> [String: (Int, Int)] in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT gmail_id, fetch_state, prep_state FROM message").map {
                ($0[0] as String, ($0[1] as Int, $0[2] as Int))
            })
        }
        XCTAssertEqual(states["m-ok"]?.0, 2)
        XCTAssertEqual(states["m-ok"]?.1, 2)
        XCTAssertEqual(states["m-fail"]?.0, 1)
        XCTAssertEqual(states["m-fail"]?.1, 0)

        let failLabels = try await stores.index.read { db in
            try String.fetchAll(db, sql: """
                SELECT l.gmail_id FROM message m
                JOIN message_label ml ON ml.msg_pk = m.msg_pk
                JOIN label l ON l.label_pk = ml.label_pk
                WHERE m.gmail_id = 'm-fail' ORDER BY l.gmail_id
                """)
        }
        XCTAssertEqual(failLabels, ["INBOX"])

        let okThreadPK = try await stores.index.read { db in
            try Int64.fetchOne(db, sql: "SELECT thread_pk FROM thread WHERE gmail_id='t-ok'")
        }
        let rebuiltThreads = try await stores.index.read { db in
            try Int64.fetchAll(db, sql: "SELECT thread_pk FROM _test_thread_rebuilds")
        }
        XCTAssertEqual(rebuiltThreads, [try XCTUnwrap(okThreadPK)])
    }
}
