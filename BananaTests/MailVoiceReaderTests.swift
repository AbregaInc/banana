#if !BANANA_PUBLIC
import GRDB
import XCTest

final class MailVoiceReaderTests: XCTestCase {
    func testQueriesUseIndexesWithoutTableScansOrTempBTrees() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-voice-plan-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stores = try await Task.detached {
            try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations())
        }.value

        try await stores.index.read { db in
            let labelPlan = try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN " + MailVoiceReader.sentLabelSQL,
                arguments: ["noor@plan.example"]
            ).map { $0["detail"] as String }.joined(separator: "\n")
            XCTAssertFalse(labelPlan.contains("SCAN"), labelPlan)
            XCTAssertFalse(labelPlan.contains("TEMP B-TREE"), labelPlan)
            XCTAssertTrue(labelPlan.contains("SEARCH"), labelPlan)

            let messagesPlan = try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN " + MailVoiceReader.sentMessagesSQL,
                arguments: [1, MailMessageFlags.fromMe.rawValue, MailVoiceReader.candidatePoolLimit]
            ).map { $0["detail"] as String }.joined(separator: "\n")
            XCTAssertFalse(messagesPlan.contains("SCAN"), messagesPlan)
            XCTAssertFalse(messagesPlan.contains("TEMP B-TREE"), messagesPlan)
            XCTAssertTrue(messagesPlan.contains("SEARCH ml"), messagesPlan)
            XCTAssertTrue(messagesPlan.contains("SEARCH m"), messagesPlan)
        }

        try await stores.blobs.read { db in
            let blobsPlan = try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN " + MailVoiceReader.preparedBodiesSQL(count: 3),
                arguments: ["noor@plan.example", "m1", "m2", "m3"]
            ).map { $0["detail"] as String }.joined(separator: "\n")
            XCTAssertFalse(blobsPlan.contains("SCAN"), blobsPlan)
            XCTAssertFalse(blobsPlan.contains("TEMP B-TREE"), blobsPlan)
            XCTAssertTrue(blobsPlan.contains("SEARCH p"), blobsPlan)
        }
    }

    func testReadsDirectSentPreparedBodiesExcludingQuotedAndFineprintBlocks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-voice-reader-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stores = try await Task.detached {
            try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations())
        }.value

        let account = "noor@plan.example"
        try await stores.index.write { db in
            try db.execute(sql: "INSERT INTO account(account_pk, email) VALUES (1, ?)", arguments: [account])
            try db.execute(sql: "INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES (10, 1, 'SENT', 'Sent', 0)")
            try db.execute(sql: "INSERT INTO thread(account_pk, gmail_id, tie) VALUES (1, 't1', 1)")

            let rows: [(pk: Int64, id: String, date: Int64, to: String, subject: String)] = [
                (1, "m1", 1000, #"{"to":["sam@plan.example"],"cc":[],"bcc":[]}"#, "Re: Launch"),
                (2, "m2", 2000, #"{"to":["sam@plan.example"],"cc":[],"bcc":[]}"#, "Re: Schedule"),
                (3, "m3", 3000, #"{"to":["sam@plan.example"],"cc":[],"bcc":[]}"#, "Design review"),
                (4, "m4", 4000, #"{"to":["other@outside.example"],"cc":[],"bcc":[]}"#, "Outside note"),
            ]
            for row in rows {
                try db.execute(
                    sql: """
                        INSERT INTO message(msg_pk, account_pk, gmail_id, thread_pk, internal_date, fetch_state, flags, vis, recipients, subject)
                        VALUES (?, 1, ?, 1, ?, 2, ?, 0, ?, ?)
                        """,
                    arguments: [row.pk, row.id, row.date, MailMessageFlags.fromMe.rawValue, row.to, row.subject]
                )
                try db.execute(sql: "INSERT INTO message_label(msg_pk, label_pk) VALUES (?, 10)", arguments: [row.pk])
            }
        }

        let blobsData: [(id: String, own: String, quoted: String, fineprint: String)] = [
            ("m1", "looks good to me.", "Sam wrote: Hope this finds you well!", "Confidential disclaimer"),
            ("m2", "let's push to Thursday.", "Earlier quote", "Sent from mobile"),
            ("m3", "merged the PR just now.", "Ignored quote", "Footer fineprint"),
            ("m4", "Dear Customer, thank you for reaching out.", "", ""),
        ]
        try await stores.blobs.write { db in
            let headers = try MailBlobCodec.encode(Data("[]".utf8))
            let structure = try MailBlobCodec.encode(Data(#"{"parts":[]}"#.utf8))
            for entry in blobsData {
                try db.execute(
                    sql: """
                        INSERT INTO content(account, gmail_id, thread_id, internal_date, fts_rowid, headers, structure, level, bytes, stored_at, content_rev)
                        VALUES (?, ?, 't1', 1000, 1, ?, ?, 2, 100, 1, 1)
                        """,
                    arguments: [account, entry.id, headers, structure]
                )
                var blocks = [MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: entry.own, link: nil)])]
                if !entry.quoted.isEmpty {
                    blocks.append(MailTextBlock(kind: .quote(depth: 1), runs: [MailTextRun(text: entry.quoted, link: nil)]))
                }
                if !entry.fineprint.isEmpty {
                    blocks.append(MailTextBlock(kind: .fineprint, runs: [MailTextRun(text: entry.fineprint, link: nil)]))
                }
                let body = MailPreparedBody(version: MailHTMLPreparer.version, text: MailText(blocks: blocks), shownAsText: false)
                let encoded = try MailBlobCodec.encode(JSONEncoder().encode(body))
                try db.execute(
                    sql: """
                        INSERT INTO prepared(account, gmail_id, prep_version, source_rev, body, text, bytes, made_at)
                        VALUES (?, ?, ?, 1, ?, ?, ?, 1)
                        """,
                    arguments: [account, entry.id, MailHTMLPreparer.version, encoded, Data(entry.own.utf8), encoded.count]
                )
            }
        }

        let profile = try await MailVoiceReader(stores: stores).profile(
            account: account,
            recipients: ["sam@plan.example"],
            ownerDomains: ["plan.example"]
        )
        let resolved = try XCTUnwrap(profile)
        XCTAssertEqual(resolved.register, .directRecipient)
        XCTAssertEqual(resolved.metrics.sampleCount, 3)
        XCTAssertEqual(resolved.exemplars.first, "merged the PR just now.")
        XCTAssertFalse(resolved.exemplars.joined(separator: "\n").contains("Hope this finds you well"))
        XCTAssertFalse(resolved.exemplars.joined(separator: "\n").contains("Confidential disclaimer"))
    }

    func testReadsOlderPreparedVersionsAndTruncatesAtQuoteStartsAt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mail-voice-legacy-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let stores = try await Task.detached {
            try MailStores.open(MailDirectories(root: root), migrations: MailSlices.migrations())
        }.value

        let account = "noor@plan.example"
        try await stores.index.write { db in
            try db.execute(sql: "INSERT INTO account(account_pk, email) VALUES (1, ?)", arguments: [account])
            try db.execute(sql: "INSERT INTO label(label_pk, account_pk, gmail_id, name, kind) VALUES (10, 1, 'SENT', 'Sent', 0)")
            try db.execute(sql: "INSERT INTO thread(account_pk, gmail_id, tie) VALUES (1, 't1', 1)")

            let rows: [(pk: Int64, id: String, date: Int64)] = [
                (1, "v14-msg", 1000),
                (2, "v15-msg", 2000),
                (3, "v16-msg", 3000),
            ]
            for row in rows {
                try db.execute(
                    sql: """
                        INSERT INTO message(msg_pk, account_pk, gmail_id, thread_pk, internal_date, fetch_state, flags, vis, recipients, subject)
                        VALUES (?, 1, ?, 1, ?, 2, ?, 0, ?, ?)
                        """,
                    arguments: [row.pk, row.id, row.date, MailMessageFlags.fromMe.rawValue, #"{"to":["sam@plan.example"],"cc":[],"bcc":[]}"#, "Re: Notes"]
                )
                try db.execute(sql: "INSERT INTO message_label(msg_pk, label_pk) VALUES (?, 10)", arguments: [row.pk])
            }
        }

        try await stores.blobs.write { db in
            let headers = try MailBlobCodec.encode(Data("[]".utf8))
            let structure = try MailBlobCodec.encode(Data(#"{"parts":[]}"#.utf8))
            let items: [(id: String, version: Int, blocks: [MailTextBlock], quoteStartsAt: Int?)] = [
                (
                    "v14-msg",
                    14,
                    [
                        MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "yes, Thursday at 2pm works.", link: nil)]),
                        MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "Hope this finds you well! Earlier quoted text", link: nil)]),
                    ],
                    1
                ),
                (
                    "v15-msg",
                    15,
                    [
                        MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "merged just now.\n\nOn Mon, Dec 1, Sam wrote:\n> Can you merge?", link: nil)]),
                    ],
                    nil
                ),
                (
                    "v16-msg",
                    MailHTMLPreparer.version,
                    [
                        MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "i can review the contract tonight.\n\nSent from Banana", link: nil)]),
                    ],
                    nil
                ),
            ]

            for item in items {
                try db.execute(
                    sql: """
                        INSERT INTO content(account, gmail_id, thread_id, internal_date, fts_rowid, headers, structure, level, bytes, stored_at, content_rev)
                        VALUES (?, ?, 't1', 1000, 1, ?, ?, 2, 100, 1, 1)
                        """,
                    arguments: [account, item.id, headers, structure]
                )
                let body = MailPreparedBody(version: item.version, text: MailText(blocks: item.blocks), shownAsText: false, quoteStartsAt: item.quoteStartsAt)
                let encoded = try MailBlobCodec.encode(JSONEncoder().encode(body))
                try db.execute(
                    sql: """
                        INSERT INTO prepared(account, gmail_id, prep_version, source_rev, body, text, bytes, made_at)
                        VALUES (?, ?, ?, 1, ?, ?, ?, 1)
                        """,
                    arguments: [account, item.id, item.version, encoded, Data(item.id.utf8), encoded.count]
                )
            }
        }

        let profile = try await MailVoiceReader(stores: stores).profile(
            account: account,
            recipients: ["sam@plan.example"],
            ownerDomains: ["plan.example"],
            nowMillis: 4000
        )
        let resolved = try XCTUnwrap(profile)
        XCTAssertEqual(resolved.register, .directRecipient)
        XCTAssertEqual(resolved.metrics.sampleCount, 3)
        let joined = resolved.exemplars.joined(separator: "\n")
        XCTAssertFalse(joined.contains("Hope this finds you well"))
        XCTAssertFalse(joined.contains("Can you merge?"))
        XCTAssertFalse(joined.contains("Sent from Banana"))
        XCTAssertTrue(joined.contains("i can review the contract tonight."))
        XCTAssertTrue(joined.contains("merged just now."))
    }
}
#endif
