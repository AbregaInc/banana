import XCTest
import GRDB

final class MailMessageImporterTests: XCTestCase {
    private func stores() async throws -> MailStores {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-import-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try await Task.detached { try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations()) }.value
    }
    private func fetched(_ json: String, floor: UInt64 = 1) throws -> FetchedMessage {
        let wire = try JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
        return FetchedMessage(wire: wire, floor: floor, headers: MessageHeaders(payload: wire.payload), structure: nil)
    }
    private let original = #"{"id":"m1","threadId":"t1","historyId":"20","internalDate":"123000","labelIds":["INBOX","UNREAD"],"snippet":"Hello","payload":{"headers":[{"name":"From","value":"Sender <sender@example.com>"},{"name":"To","value":"a@example.com"},{"name":"Subject","value":"Subject"}]}}"#
    private func rows(_ stores: MailStores, view: MailViewKey = .unified(.inbox)) async throws -> [IndexRow] {
        try await MailIndexReader(stores: stores).page(PageRequest(view: view, account: nil, filters: [], before: nil, limit: 50))
    }
    func testArrivalBoundaryImportCostAgainstTriggerAblation() async throws {
        let budget = CostBudget(self)
        let reference = try await stores(), current = try await stores()
        try await reference.index.write {
            try $0.execute(sql: "DROP TRIGGER message_arrival_insert; DROP TRIGGER message_arrival_move")
        }
        let writers = [MailWriter(stores: reference, sink: nil), MailWriter(stores: current, sink: nil)]
        var samples: [[Double]] = [[], []]
        for batch in 0..<8 {
            let values = (0..<20).map { index -> FetchedMessage in
                let id = "m\(batch)-\(index)"
                let wire = GmailMessage(id: id, threadId: id, labelIds: ["INBOX", "UNREAD"], historyId: 1, internalDate: Int64(1000 + batch * 20 + index),
                    payload: GmailPart(headers: [GmailHeader(name: "Subject", value: "Import \(id)")]))
                return FetchedMessage(wire: wire, floor: 1, headers: MessageHeaders(payload: wire.payload), structure: nil)
            }
            for variant in (batch % 2 == 0 ? [0, 1] : [1, 0]) {
                let start = ContinuousClock.now
                _ = try await writers[variant].transact { db in
                    var change = MailStoreChange()
                    for value in values {
                        change.formUnion(try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: ["a@example.com"], in: db))
                    }
                    return change
                }
                let duration = start.duration(to: .now).components
                samples[variant].append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            }
        }
        let old = try await rows(reference), new = try await rows(current)
        XCTAssertEqual(old.map(\.thread), new.map(\.thread))
        XCTAssertEqual(old.map(\.subject), new.map(\.subject))
        XCTAssertTrue(new.allSatisfy { ($0.actionBoundary ?? 0) > 0 })
        if let path = ProcessInfo.processInfo.environment["MAIL_IMPORT_BENCHMARK_OUTPUT"] {
            let data = try JSONSerialization.data(withJSONObject: ["batchSize": 20,
                "samplesMS": ["withoutArrivalTriggers": samples[0], "withArrivalTriggers": samples[1]],
                "scope": "Alternating disk import batches; first then warm; temporary trigger ablation, not UI or eviction acceptance"], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path))
        }
        budget.expect(samples[0], below: 100, "import without arrival triggers")
        budget.expect(samples[1], below: 100, "import with arrival triggers")
        try budget.finish()
    }
    func testFetchedMetadataFeedsConversationRows() async throws {
        let stores = try await stores(), value = try fetched(original)
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(value, account: "A@EXAMPLE.COM", myAddresses: ["a@example.com"], in: db)
        }
        let rows = try await rows(stores)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.subject, "Subject")
        XCTAssertEqual(rows.first?.people.first?.a, "sender@example.com")
        XCTAssertEqual(rows.first?.account, "a@example.com")
        XCTAssertEqual(rows.first?.unread, true)
        let state = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT fetch_state FROM message") }
        XCTAssertEqual(state, 1)
    }
    func testOwnAddressInFromIsMineOnlyWhenGmailFiledItAsSent() async throws {
        let stores = try await stores()
        let forged = #"{"id":"f1","threadId":"t9","historyId":"30","internalDate":"124000","labelIds":["INBOX","UNREAD"],"payload":{"headers":[{"name":"From","value":"Me <a@example.com>"},{"name":"To","value":"Stranger <stranger@evil.example>"},{"name":"Subject","value":"Hi"}]}}"#
        let sent = #"{"id":"s1","threadId":"t8","historyId":"31","internalDate":"125000","labelIds":["SENT"],"payload":{"headers":[{"name":"From","value":"Me <a@example.com>"},{"name":"To","value":"Friend <friend@example.com>"},{"name":"Subject","value":"Yo"}]}}"#
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(try self.fetched(forged), account: "a@example.com", myAddresses: ["a@example.com"], in: db)
            try MailMessageImporter.apply(try self.fetched(sent), account: "a@example.com", myAddresses: ["a@example.com"], in: db)
        }
        let flags = try await stores.index.read { db in
            try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT gmail_id, flags FROM message").map {
                (String($0["gmail_id"] as String), MailMessageFlags(rawValue: $0["flags"]).contains(.fromMe)) })
        }
        XCTAssertEqual(flags["f1"], false, "a received message with my address in From is not mine")
        XCTAssertEqual(flags["s1"], true)
    }
    func testPartialAndStaleResponsesPreserveKnownData() async throws {
        let stores = try await stores()
        let values = try [fetched(original), fetched(#"{"id":"m1","threadId":"t1","historyId":"21"}"#),
            fetched(#"{"id":"m1","threadId":"t1","historyId":"21","payload":{"headers":[{"name":"Subject","value":null}]}}"#),
            fetched(#"{"id":"m1","threadId":"t1","historyId":"19","labelIds":[],"snippet":"stale"}"#)]
        for value in values {
            _ = try await stores.index.write { db in
                try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: [], in: db)
            }
        }
        let rows = try await rows(stores)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.subject, "Subject")
        XCTAssertEqual(rows.first?.snippet, "Hello")
        XCTAssertEqual(rows.first?.unread, true)
    }
    func testNewerLabelsReplaceProviderStateButKeepLocalOverlay() async throws {
        let stores = try await stores(), value = try fetched(original)
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: [], in: db)
            try db.execute(sql: "INSERT INTO overlay(msg_pk,label_pk,want) SELECT m.msg_pk,l.label_pk,0 FROM message m,label l WHERE l.gmail_id='INBOX'")
        }
        let refresh = try fetched(original, floor: 30)
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(refresh, account: "a@example.com", myAddresses: [], in: db)
        }
        let inbox = try await rows(stores)
        let done = try await rows(stores, view: .done(account: nil))
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertEqual(done.count, 1)
        XCTAssertEqual(done.first?.pending, 1)
        let rawInbox = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message_label ml JOIN label l ON l.label_pk=ml.label_pk WHERE l.gmail_id='INBOX'") }
        XCTAssertEqual(rawInbox, 1)
    }
    func testTombstonePreventsResurrection() async throws {
        let stores = try await stores(), value = try fetched(original)
        _ = try await stores.index.write { db in
            try db.execute(sql: "INSERT INTO account(account_pk,email) VALUES (1,'a@example.com')")
            try db.execute(sql: "INSERT INTO tombstone VALUES (1,'m1',1)")
            try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: [], in: db)
        }
        let count = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message") }
        XCTAssertEqual(count, 0)
    }
    func testThreadIdentityMismatchRollsBack() async throws {
        let stores = try await stores(), value = try fetched(original)
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: [], in: db)
        }
        let wrong = try fetched(#"{"id":"m1","threadId":"different","historyId":"30"}"#)
        do {
            _ = try await stores.index.write { db in
                try MailMessageImporter.apply(wrong, account: "a@example.com", myAddresses: [], in: db)
            }
            XCTFail()
        } catch MailMessageImporter.Failure.changedThread {}
        let count = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM thread") }
        XCTAssertEqual(count, 1)
    }
    func testExplicitEmptyLabelsRemoveInboxWithoutDeletingMessage() async throws {
        let stores = try await stores(), value = try fetched(original)
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: [], in: db)
        }
        let cleared = try fetched(#"{"id":"m1","threadId":"t1","historyId":"22","labelIds":[]}"#)
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(cleared, account: "a@example.com", myAddresses: [], in: db)
        }
        let inbox = try await rows(stores)
        let all = try await rows(stores, view: .allMail(account: nil))
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.subject, "Subject")
        XCTAssertEqual(all.first?.unread, false)
    }
    func testRepeatedImportDoesNotDuplicateAndAccountIDsAreIndependent() async throws {
        let stores = try await stores(), value = try fetched(original)
        for account in ["a@example.com", "b@example.com", "a@example.com"] {
            _ = try await stores.index.write { db in
                try MailMessageImporter.apply(value, account: account, myAddresses: [account], in: db)
            }
        }
        let rows = try await rows(stores)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(Set(rows.map(\.account)), ["a@example.com", "b@example.com"])
        let count = try await stores.index.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM message") }
        XCTAssertEqual(count, 2)
    }

    func testDMARCMismatchKeepsParsedSenderWithUnverifiedFlagAndRefusesFromMe() async throws {
        let stores = try await stores()
        let unverified = #"{"id":"u1","threadId":"tu1","historyId":"40","internalDate":"130000","labelIds":["INBOX","UNREAD"],"payload":{"headers":[{"name":"From","value":"Noor Haddad <noor@plan.example>"},{"name":"Authentication-Results","value":"mx.google.com; dmarc=fail header.from=other.example"},{"name":"To","value":"a@example.com"},{"name":"Subject","value":"Notice"}]}}"#
        let spoofedSent = #"{"id":"u2","threadId":"tu2","historyId":"41","internalDate":"131000","labelIds":["SENT"],"payload":{"headers":[{"name":"From","value":"Me <a@example.com>"},{"name":"Authentication-Results","value":"mx.google.com; dmarc=fail header.from=evil.example"},{"name":"To","value":"other@plan.example"},{"name":"Subject","value":"Spoof"}]}}"#
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(try self.fetched(unverified), account: "a@example.com", myAddresses: ["a@example.com"], in: db)
            try MailMessageImporter.apply(try self.fetched(spoofedSent), account: "a@example.com", myAddresses: ["a@example.com"], in: db)
        }
        let inboxRows = try await rows(stores)
        XCTAssertEqual(inboxRows.first?.people.first?.a, "noor@plan.example")
        XCTAssertEqual(inboxRows.first?.people.first?.n, "Noor Haddad")

        let conversation = try await MailConversationReader(stores: stores).conversation(
            MailConversationID(account: "a@example.com", thread: "tu1"))
        let msg = try XCTUnwrap(conversation?.messages.first)
        XCTAssertTrue(msg.isSenderUnverified)
        XCTAssertEqual(msg.from.address, "noor@plan.example")
        XCTAssertEqual(MailSenderPolicyTarget.orderedBlockTargets(for: msg.from.address), ["@plan.example", "noor@plan.example"])

        let display = MailMessageDisplay(msg)
        XCTAssertTrue(display.isSenderUnverified)
        XCTAssertEqual(display.face.address, "", "unverified sender suppresses verified brand logo lookup")

        let facts = try MailConversationFacts(XCTUnwrap(conversation))
        XCTAssertEqual(facts.participants.first?.address, "noor@plan.example")
        XCTAssertEqual(facts.participants.first?.isUnverified, true)

        let storedSpoof = try await stores.index.read { db in
            try Int.fetchOne(db, sql: "SELECT flags FROM message WHERE gmail_id='u2'") ?? 0
        }
        let spoofFlags = MailMessageFlags(rawValue: storedSpoof)
        XCTAssertFalse(spoofFlags.contains(.fromMe))
        XCTAssertTrue(spoofFlags.contains(.unverifiedSender))

        let allowedOvernight = try await stores.index.read { db in
            try MailOvernightDrafts.latestInbound(MailConversationID(account: "a@example.com", thread: "tu1"), in: db)
        }
        XCTAssertNil(allowedOvernight)
    }

    func testDelayedArrivalUsesReceivedDateAndRepairUpgradesStoredMessagesWithIndexedScan() async throws {
        let stores = try await stores()
        let mon: Int64 = 1_796_642_225_000
        let wed: Int64 = 1_796_841_176_000
        let delayedJSON = """
        {"id":"m-delay","threadId":"t-delay","historyId":"50","internalDate":"\(mon)","labelIds":["INBOX","UNREAD"],
         "payload":{"headers":[
            {"name":"Received","value":"by mx.plan.example with SMTP id abc; Wed, 9 Dec 2026 10:32:56 -0800 (PST)"},
            {"name":"From","value":"Noor Haddad <noor@plan.example>"},
            {"name":"To","value":"a@example.com"},
            {"name":"Subject","value":"Delayed Arrival"}
         ]}}
        """
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(try self.fetched(delayedJSON), account: "a@example.com", myAddresses: ["a@example.com"], nowMS: wed + 60_000, in: db)
        }
        let inbox = try await rows(stores)
        XCTAssertEqual(inbox.first?.lastDate, wed)
        XCTAssertEqual(inbox.first?.sortKey, wed)

        let feedFollowUp = #"{"id":"m-delay","threadId":"t-delay","historyId":"51","internalDate":"\#(mon)","labelIds":["INBOX"]}"#
        _ = try await stores.index.write { db in
            try MailMessageImporter.apply(try self.fetched(feedFollowUp), account: "a@example.com", myAddresses: ["a@example.com"], nowMS: wed + 120_000, in: db)
        }
        let afterFollowUp = try await rows(stores)
        XCTAssertEqual(afterFollowUp.first?.lastDate, wed)
        XCTAssertEqual(afterFollowUp.first?.sortKey, wed)

        let staleJSON = """
        {"id":"m-stale","threadId":"t-stale","historyId":"60","internalDate":"\(mon)","labelIds":["INBOX","UNREAD"],
         "payload":{"partId":"0","mimeType":"text/plain","headers":[
            {"name":"Received","value":"by mx.plan.example with SMTP id def; Wed, 9 Dec 2026 10:32:56 -0800 (PST)"},
            {"name":"From","value":"Sam Lee <sam@example.com>"},
            {"name":"To","value":"a@example.com"},
            {"name":"Subject","value":"Already Stored"}
         ],"body":{"size":5,"data":"SGVsbG8"}}}
        """
        let staleWire = try JSONDecoder().decode(GmailMessage.self, from: Data(staleJSON.utf8))
        let extraction = MIMEStructure.extract(staleWire.payload!)
        let headerBytes = try MailBlobCodec.encode(JSONEncoder().encode(staleWire.payload!.headers!))
        let structureBytes = try MailBlobCodec.encode(JSONEncoder().encode(extraction.structure))
        try await stores.index.write { db in
            try MailMessageImporter.apply(
                FetchedMessage(wire: staleWire, floor: 60, headers: MessageHeaders(payload: staleWire.payload), structure: extraction.structure),
                account: "a@example.com", myAddresses: ["a@example.com"], in: db)
            try db.execute(sql: "UPDATE message SET fetch_state=2, prep_state=2, internal_date=? WHERE gmail_id='m-stale'", arguments: [mon])
            let tpk = try Int64.fetchOne(db, sql: "SELECT thread_pk FROM thread WHERE gmail_id='t-stale'")!
            _ = try MailIndexWriter.rebuildThread(tpk, facts: try MailMessageImporter.facts(threadPK: tpk, in: db), myAddresses: ["a@example.com"], in: db)
        }
        try await stores.blobs.write { db in
            try db.execute(sql: """
                INSERT INTO content(account,gmail_id,thread_id,internal_date,fts_rowid,headers,structure,level,bytes,stored_at)
                VALUES ('a@example.com','m-stale','t-stale',?,2,?,?,2,0,1)
                """, arguments: [mon, headerBytes, structureBytes])
        }

        let writer = MailWriter(stores: stores, sink: nil)
        let plan = try await stores.index.read { db in
            try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN
                SELECT m.msg_pk, m.thread_pk, a.email, m.gmail_id, m.internal_date
                FROM message m JOIN account a ON a.account_pk=m.account_pk
                WHERE m.fetch_state=2 AND m.vis!=4
                ORDER BY m.msg_pk DESC LIMIT ?
                """, arguments: [MailReceivedDateRepair.scanLimit]).map { $0["detail"] as String }.joined(separator: "\n")
        }
        XCTAssertFalse(plan.contains("TEMP B-TREE"), plan)

        let repaired = try await MailReceivedDateRepair.runIfNeeded(stores: stores, writer: writer, nowMS: wed + 60_000)
        XCTAssertEqual(repaired, 1)
        let repairedRow = try await rows(stores).first { $0.thread == "t-stale" }
        XCTAssertEqual(repairedRow?.lastDate, wed)
        XCTAssertEqual(repairedRow?.sortKey, wed)
        let repairedBlobDate = try await stores.blobs.read { try Int64.fetchOne($0, sql: "SELECT internal_date FROM content WHERE gmail_id='m-stale'") }
        XCTAssertEqual(repairedBlobDate, wed)
        let secondRun = try await MailReceivedDateRepair.runIfNeeded(stores: stores, writer: writer, nowMS: wed + 60_000)
        XCTAssertEqual(secondRun, 0)
    }

    private func installRebuildCounter(in stores: MailStores) async throws {
        try await stores.index.write { db in
            try db.execute(sql: """
                CREATE TABLE _test_thread_rebuilds(thread_pk INTEGER NOT NULL);
                CREATE TRIGGER _test_count_thread_rebuild AFTER UPDATE OF message_count ON thread BEGIN
                    INSERT INTO _test_thread_rebuilds(thread_pk) VALUES (NEW.thread_pk);
                END;
                """)
        }
    }

    private func rebuildCount(in stores: MailStores) async throws -> Int {
        try await stores.index.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM _test_thread_rebuilds") ?? 0
        }
    }

    private func indexSnapshot(_ stores: MailStores) async throws -> (threads: [String], viewThreads: [String], visibilities: [String]) {
        try await stores.index.read { db in
            let threads = try Row.fetchAll(db, sql: """
                SELECT gmail_id, tie, last_date, message_count, fetched_count, unread_count, flags,
                       coalesce(subject, ''), coalesce(snippet, ''), coalesce(people, ''), people_total,
                       coalesce(recipients, ''), recipients_total, coalesce(labels, ''),
                       coalesce(wake_at, -1), coalesce(returned_at, -1), pending
                FROM thread ORDER BY gmail_id
                """).map { row in
                try (0..<17).map { column -> String in
                    guard column == 9 || column == 11 else { return String(describing: row[column] as DatabaseValue) }
                    let value: String = row[column]
                    guard !value.isEmpty else { return value }
                    let people = try JSONDecoder().decode([SummaryPerson].self, from: Data(value.utf8))
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = .sortedKeys
                    return String(decoding: try encoder.encode(people), as: UTF8.self)
                }.joined(separator: "|")
            }
            let viewThreads = try Row.fetchAll(db, sql: """
                SELECT v.key, vt.sort_key, vt.tie, t.gmail_id, vt.unread
                FROM view_thread vt
                JOIN view v ON v.view_pk = vt.view_pk
                JOIN thread t ON t.thread_pk = vt.thread_pk
                ORDER BY v.key, vt.sort_key, vt.tie, t.gmail_id
                """).map { row in
                (0..<5).map { String(describing: row[$0] as DatabaseValue) }.joined(separator: "|")
            }
            let visibilities = try Row.fetchAll(db, sql: "SELECT gmail_id, vis FROM message ORDER BY gmail_id").map { row in
                "\(row[0] as String)|\(row[1] as Int)"
            }
            return (threads, viewThreads, visibilities)
        }
    }

    private func sameThreadMessages(threadID: String, count: Int, baseHistory: UInt64 = 100) -> [FetchedMessage] {
        (0..<count).map { index in
            let id = "\(threadID)-m\(index)"
            let labels: [String]
            if index == count - 1 { labels = ["INBOX", "UNREAD", "STARRED", "Label_Custom"] }
            else if index == count - 2 { labels = ["TRASH"] }
            else if index == count - 3 { labels = ["SPAM"] }
            else if index % 3 == 0 { labels = ["SENT"] }
            else { labels = ["INBOX"] }
            let from = labels.contains("SENT")
                ? "Me <a@example.com>"
                : "Noor \(index) <noor\(index)@plan.example>"
            let wire = GmailMessage(
                id: id,
                threadId: threadID,
                labelIds: labels,
                snippet: "Snippet \(index)",
                historyId: baseHistory + UInt64(index),
                internalDate: Int64(1_700_000_000_000 + index * 1_000),
                sizeEstimate: 512 + index,
                payload: GmailPart(headers: [
                    GmailHeader(name: "From", value: from),
                    GmailHeader(name: "To", value: "a@example.com"),
                    GmailHeader(name: "Subject", value: "Long Thread \(threadID)"),
                ])
            )
            return FetchedMessage(wire: wire, floor: baseHistory + UInt64(index), headers: MessageHeaders(payload: wire.payload), structure: nil)
        }
    }

    func testSameThreadBatchRebuildsOnceAndMatchesPerMessageApply() async throws {
        let reference = try await stores(), batched = try await stores()
        try await installRebuildCounter(in: reference)
        try await installRebuildCounter(in: batched)
        let messages = sameThreadMessages(threadID: "t-long", count: 20)
        let referenceChange = try await reference.index.write { db in
            var change = MailStoreChange()
            for message in messages {
                change.formUnion(try MailMessageImporter.apply(message, account: "a@example.com", myAddresses: ["a@example.com"], in: db))
            }
            return change
        }
        let batchedChange = try await batched.index.write { db in
            var batch = MailMessageImporter.Batch()
            for message in messages {
                try batch.stage(message, account: "a@example.com", myAddresses: ["a@example.com"], in: db)
            }
            return try batch.rebuild(myAddresses: ["a@example.com"], in: db)
        }
        let referenceRebuilds = try await rebuildCount(in: reference)
        let batchedRebuilds = try await rebuildCount(in: batched)
        XCTAssertEqual(referenceRebuilds, 20)
        XCTAssertEqual(batchedRebuilds, 1)
        let transient = referenceChange.viewKeys.subtracting(batchedChange.viewKeys)
        let transientViews = try Set(transient.map { try JSONDecoder().decode(MailViewKey.self, from: Data($0.utf8)) })
        XCTAssertEqual(transientViews, [.done(account: nil), .done(account: "a@example.com")])
        var committedChange = referenceChange
        committedChange.viewKeys.subtract(transient)
        XCTAssertEqual(batchedChange, committedChange)
        XCTAssertTrue(batchedChange.labelsChanged)
        let expected = try await indexSnapshot(reference)
        let actual = try await indexSnapshot(batched)
        XCTAssertEqual(actual.threads, expected.threads)
        XCTAssertEqual(actual.viewThreads, expected.viewThreads)
        XCTAssertEqual(actual.visibilities, expected.visibilities)
    }

    func testStagedBatchImportBenchmarkAgainstPerMessageApply() async throws {
        let budget = CostBudget(self)
        let threadBaseline = try await stores(), threadBatched = try await stores()
        let feedBaseline = try await stores(), feedBatched = try await stores()
        let threadWriters = [MailWriter(stores: threadBaseline, sink: nil), MailWriter(stores: threadBatched, sink: nil)]
        let feedWriters = [MailWriter(stores: feedBaseline, sink: nil), MailWriter(stores: feedBatched, sink: nil)]
        var threadSamples: [[Double]] = [[], []]
        var feedSamples: [[Double]] = [[], []]

        for round in 0..<6 {
            let values = sameThreadMessages(threadID: "bench-t\(round)", count: 20, baseHistory: UInt64(1_000 + round * 100))
            for variant in (round % 2 == 0 ? [0, 1] : [1, 0]) {
                let start = ContinuousClock.now
                _ = try await threadWriters[variant].transact { db in
                    if variant == 0 {
                        var change = MailStoreChange()
                        for value in values {
                            change.formUnion(try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: ["a@example.com"], in: db))
                        }
                        return change
                    }
                    var batch = MailMessageImporter.Batch()
                    for value in values {
                        try batch.stage(value, account: "a@example.com", myAddresses: ["a@example.com"], in: db)
                    }
                    return try batch.rebuild(myAddresses: ["a@example.com"], in: db)
                }
                let duration = start.duration(to: .now).components
                threadSamples[variant].append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            }
        }

        for round in 0..<6 {
            let values = (0..<100).map { index -> FetchedMessage in
                let thread = "feed-r\(round)-t\(index % 25)"
                let id = "feed-r\(round)-m\(index)"
                let history = UInt64(10_000 + round * 200 + index)
                let labels = index % 5 == 0 ? ["INBOX", "UNREAD"] : ["INBOX"]
                let wire = GmailMessage(id: id, threadId: thread, labelIds: labels, historyId: history,
                                        internalDate: Int64(1_700_000_000_000 + round * 100_000 + index * 100))
                return FetchedMessage(wire: wire, floor: history, headers: MessageHeaders(payload: nil), structure: nil)
            }
            for variant in (round % 2 == 0 ? [0, 1] : [1, 0]) {
                let start = ContinuousClock.now
                _ = try await feedWriters[variant].transact { db in
                    if variant == 0 {
                        var change = MailStoreChange()
                        for value in values {
                            change.formUnion(try MailMessageImporter.apply(value, account: "a@example.com", myAddresses: ["a@example.com"], in: db))
                        }
                        return change
                    }
                    var batch = MailMessageImporter.Batch()
                    for value in values {
                        try batch.stage(value, account: "a@example.com", myAddresses: ["a@example.com"], in: db)
                    }
                    return try batch.rebuild(myAddresses: ["a@example.com"], in: db)
                }
                let duration = start.duration(to: .now).components
                feedSamples[variant].append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            }
        }

        let threadRef = try await indexSnapshot(threadBaseline)
        let threadNew = try await indexSnapshot(threadBatched)
        XCTAssertEqual(threadNew.threads, threadRef.threads)
        XCTAssertEqual(threadNew.viewThreads, threadRef.viewThreads)
        XCTAssertEqual(threadNew.visibilities, threadRef.visibilities)

        let feedRef = try await indexSnapshot(feedBaseline)
        let feedNew = try await indexSnapshot(feedBatched)
        XCTAssertEqual(feedNew.threads, feedRef.threads)
        XCTAssertEqual(feedNew.viewThreads, feedRef.viewThreads)
        XCTAssertEqual(feedNew.visibilities, feedRef.visibilities)

        if let path = ProcessInfo.processInfo.environment["MAIL_BATCH_IMPORT_BENCHMARK_OUTPUT"] {
            let data = try JSONSerialization.data(withJSONObject: [
                "sameThread20MS": ["perMessageApply": threadSamples[0], "stagedBatch": threadSamples[1]],
                "cloudFeed100MS": ["perMessageApply": feedSamples[0], "stagedBatch": feedSamples[1]],
            ], options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: path))
        }
        budget.expect(threadSamples[1], below: 100, "20-message same-thread staged batch import")
        budget.expect(feedSamples[1], below: 100, "100-entry multi-thread staged batch import")
        try budget.finish()
    }
}
