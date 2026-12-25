#if !BANANA_PUBLIC
import Foundation
import GRDB

enum MailMessageImporter {
    enum Failure: Error { case transactionRequired, invalidIdentity, changedThread, corruptRecipients }
    struct Recipients: Codable { var to: [String]; var cc: [String]; var bcc: [String] }

    struct Staged: Equatable, Sendable {
        let threadPK: Int64
        let msgPK: Int64
        let labelsChanged: Bool
    }

    struct Batch {
        private(set) var threads: [Int64] = []
        private var seenThreads = Set<Int64>()
        private var messagesByThread: [Int64: [Int64]] = [:]
        private(set) var labelsChanged = false

        mutating func record(_ staged: Staged?) {
            guard let staged else { return }
            if seenThreads.insert(staged.threadPK).inserted {
                threads.append(staged.threadPK)
            }
            messagesByThread[staged.threadPK, default: []].append(staged.msgPK)
            labelsChanged = labelsChanged || staged.labelsChanged
        }

        mutating func stage(_ fetched: FetchedMessage, account: String, myAddresses: Set<String>,
                            nowMS: Int64? = nil, in db: Database) throws {
            record(try MailMessageImporter.stage(fetched, account: account, myAddresses: myAddresses, nowMS: nowMS, in: db))
        }

        mutating func include(threadPK: Int64) {
            if seenThreads.insert(threadPK).inserted {
                threads.append(threadPK)
            }
        }

        @discardableResult
        func rebuild(myAddresses: Set<String>, in db: Database) throws -> MailStoreChange {
            guard db.isInsideTransaction else { throw Failure.transactionRequired }
            var change = MailStoreChange()
            let updateVis = try db.cachedStatement(sql: "UPDATE message SET vis=? WHERE msg_pk=?")
            for threadPK in threads {
                let facts = try MailMessageImporter.facts(threadPK: threadPK, in: db)
                if let stagedMessages = messagesByThread[threadPK], !stagedMessages.isEmpty {
                    let target = Set(stagedMessages)
                    for fact in facts where target.contains(fact.rowID) {
                        try updateVis.execute(arguments: [fact.vis, fact.rowID])
                    }
                }
                change.formUnion(try MailIndexWriter.rebuildThread(threadPK, facts: facts, myAddresses: myAddresses, in: db))
            }
            change.labelsChanged = change.labelsChanged || labelsChanged
            return change
        }
    }

    @discardableResult
    static func apply(_ fetched: FetchedMessage, account: String, myAddresses: Set<String>,
                      nowMS: Int64? = nil, in db: Database) throws -> MailStoreChange {
        var batch = Batch()
        try batch.stage(fetched, account: account, myAddresses: myAddresses, nowMS: nowMS, in: db)
        return try batch.rebuild(myAddresses: myAddresses, in: db)
    }

    @discardableResult
    static func stage(_ fetched: FetchedMessage, account: String, myAddresses: Set<String>,
                      nowMS: Int64? = nil, in db: Database) throws -> Staged? {
        guard db.isInsideTransaction else { throw Failure.transactionRequired }
        let account = account.lowercased(), wire = fetched.wire
        guard MailAddressRules.isValid(account), let id = wire.id, !id.isEmpty,
              let threadID = wire.threadId, !threadID.isEmpty else { throw Failure.invalidIdentity }
        try db.execute(sql: "INSERT OR IGNORE INTO account(email) VALUES (?)", arguments: [account])
        let accountPK = try Int64.fetchOne(db, sql: "SELECT account_pk FROM account WHERE email=?", arguments: [account])!
        if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM tombstone WHERE account_pk=? AND gmail_id=?)",
                             arguments: [accountPK, id]) == true { return nil }
        try db.execute(sql: "INSERT OR IGNORE INTO thread(account_pk,gmail_id,tie) VALUES (?,?,?)",
                       arguments: [accountPK, threadID, tie(account: account, thread: threadID)])
        let threadPK = try Int64.fetchOne(db, sql: "SELECT thread_pk FROM thread WHERE account_pk=? AND gmail_id=?",
                                        arguments: [accountPK, threadID])!
        try db.execute(sql: "INSERT OR IGNORE INTO message(account_pk,gmail_id,thread_pk) VALUES (?,?,?)",
                       arguments: [accountPK, id, threadPK])
        let stored = try Row.fetchOne(db, sql: "SELECT msg_pk,thread_pk,history_id,flags,vis,fetch_state FROM message WHERE account_pk=? AND gmail_id=?",
                                      arguments: [accountPK, id])!
        let msgPK: Int64 = stored[0], oldThread: Int64 = stored[1]
        guard oldThread == threadPK else { throw Failure.changedThread }
        let visibility: Int = stored[4]
        guard visibility != 4 else { return nil }
        let historyText: String? = stored[2]
        let oldHistory = historyText.flatMap(GmailNumber.unsigned)
        let incomingHistory = max(fetched.floor, wire.historyId ?? 0)
        if let oldHistory, incomingHistory < oldHistory { return nil }
        var labelsChanged = false
        var flags = MailMessageFlags(rawValue: stored[3])
        if let labels = wire.labelIds, incomingHistory >= (oldHistory ?? 0) {
            try db.execute(sql: "DELETE FROM message_label WHERE msg_pk=?", arguments: [msgPK])
            for label in Set(labels).sorted() {
                try db.execute(sql: "INSERT OR IGNORE INTO label(account_pk,gmail_id,name,kind) VALUES (?,?,?,?)",
                    arguments: [accountPK, label, label, SystemLabel(rawValue: label) == nil ? 1 : 0])
                labelsChanged = labelsChanged || db.changesCount > 0
                try db.execute(sql: "INSERT INTO message_label(msg_pk,label_pk) SELECT ?,label_pk FROM label WHERE account_pk=? AND gmail_id=?",
                               arguments: [msgPK, accountPK, label])
            }
            flags.insert(.labelsKnown)
            try db.execute(sql: "UPDATE message SET history_id=? WHERE msg_pk=?", arguments: [String(incomingHistory), msgPK])
        }
        let effectiveDate = MessageHeaders.effectiveInternalDateMS(wireDate: wire.internalDate, headers: fetched.headers, nowMS: nowMS)
        if wire.payload?.headers != nil && fetched.headers.isComplete {
            let headers = fetched.headers
            let parsed = headers.parsedSender
            let authenticated = parsed != nil && headers.isSenderAuthenticated
            let verifiedSender = authenticated ? parsed : nil
            let filedAsMine = wire.labelIds.map { $0.contains("SENT") || $0.contains("DRAFT") } ?? flags.contains(.fromMe)
            if let verifiedSender, myAddresses.contains(verifiedSender.key), filedAsMine { flags.insert(.fromMe) }
            else { flags.remove(.fromMe) }
            if parsed != nil && !authenticated { flags.insert(.unverifiedSender) }
            else { flags.remove(.unverifiedSender) }
            if let structure = fetched.structure {
                if structure.documents.isEmpty { flags.remove(.hasAttachment) } else { flags.insert(.hasAttachment) }
                if structure.invite == nil { flags.remove(.hasInvite) } else { flags.insert(.hasInvite) }
            }
            let recipients = Recipients(to: headers.to.mailboxes.map(\.key), cc: headers.cc.mailboxes.map(\.key),
                                        bcc: headers.bcc.mailboxes.map(\.key))
            let json = String(decoding: try JSONEncoder().encode(recipients), as: UTF8.self)
            if (stored[5] as Int) == 0 {
                func person(_ value: MailAddress) -> MailCorrespondents.Mailbox {
                    .init(address: value.key, name: MailAddressRules.displayName(value.name, address: value.address))
                }
                try MailCorrespondents.record(sender: verifiedSender.map(person),
                    recipients: (headers.to.mailboxes + headers.cc.mailboxes).map(person),
                    fromMe: flags.contains(.fromMe), date: effectiveDate ?? 0,
                    mine: myAddresses.union([account]), in: db)
            }
            try db.execute(sql: """
                UPDATE message SET fetch_state=max(fetch_state,1),from_addr=?,from_name=?,subject=?,
                  recipients=?,rfc_message_id=?,list_id=?,fts_dirty=1 WHERE msg_pk=?
                """, arguments: [parsed?.key, parsed.flatMap { MailAddressRules.displayName($0.name, address: $0.address) },
                    headers.subject, json, headers.value("Message-ID"), headers.value("List-ID"), msgPK])
        }
        try db.execute(sql: """
            UPDATE message SET flags=?,internal_date=max(internal_date,coalesce(?,internal_date)),
              snippet=coalesce(?,snippet),size_estimate=coalesce(?,size_estimate) WHERE msg_pk=?
            """, arguments: [flags.rawValue, effectiveDate, wire.snippet.map(MailHeaderText.display), wire.sizeEstimate, msgPK])
        return Staged(threadPK: threadPK, msgPK: msgPK, labelsChanged: labelsChanged)
    }

    static func facts(threadPK: Int64, reuseStatements: Bool = true, in db: Database) throws -> [MessageFacts] {
        try mapFacts(threadPK: threadPK, reuseStatements: reuseStatements, in: db) { facts, _, _ in facts }
    }

    static func batchedMessagesSQL(count: Int) -> String {
        let slots = Array(repeating: "?", count: max(1, count)).joined(separator: ",")
        return "SELECT * FROM message WHERE thread_pk IN (\(slots)) ORDER BY thread_pk, internal_date, gmail_id"
    }

    static func batchedLabelsSQL(count: Int) -> String {
        let slots = Array(repeating: "?", count: max(1, count)).joined(separator: ",")
        return """
            SELECT m.thread_pk,ml.msg_pk,l.gmail_id,l.name FROM message_label ml
            JOIN message m ON m.msg_pk=ml.msg_pk JOIN label l ON l.label_pk=ml.label_pk WHERE m.thread_pk IN (\(slots))
            """
    }

    static func batchedOverlaysSQL(count: Int) -> String {
        let slots = Array(repeating: "?", count: max(1, count)).joined(separator: ",")
        return """
            SELECT m.thread_pk,o.msg_pk,l.gmail_id,l.name,o.want,o.refused FROM overlay o
            JOIN message m ON m.msg_pk=o.msg_pk JOIN label l ON l.label_pk=o.label_pk WHERE m.thread_pk IN (\(slots))
            """
    }

    static func facts(threadPKs: [Int64], in db: Database) throws -> [Int64: [MessageFacts]] {
        guard !threadPKs.isEmpty else { return [:] }
        var seen = Set<Int64>()
        let unique = threadPKs.filter { seen.insert($0).inserted }
        var result: [Int64: [MessageFacts]] = [:]
        result.reserveCapacity(unique.count)
        let decoder = JSONDecoder()
        for offset in stride(from: 0, to: unique.count, by: 500) {
            let chunk = Array(unique[offset..<min(offset + 500, unique.count)])
            for pk in chunk { result[pk] = [] }
            let args = StatementArguments(chunk)
            let rows = try Row.fetchAll(db, sql: batchedMessagesSQL(count: chunk.count), arguments: args)
            let labelRows = try Row.fetchAll(db, sql: batchedLabelsSQL(count: chunk.count), arguments: args)
            var labels: [Int64: Set<String>] = [:]
            var namesByThread: [Int64: [String: String]] = [:]
            for row in labelRows {
                let threadPK: Int64 = row[0], pk: Int64 = row[1], id: String = row[2], name: String = row[3]
                labels[pk, default: []].insert(id)
                namesByThread[threadPK, default: [:]][id] = name
            }
            let overlays = try Row.fetchAll(db, sql: batchedOverlaysSQL(count: chunk.count), arguments: args)
            var pending = Set<Int64>(), refused = Set<Int64>()
            for row in overlays {
                let threadPK: Int64 = row[0], pk: Int64 = row[1], id: String = row[2], name: String = row[3]
                let want: Bool = row[4], wasRefused: Bool = row[5]
                if !wasRefused {
                    if want { labels[pk, default: []].insert(id) } else { labels[pk, default: []].remove(id) }
                }
                pending.insert(pk)
                namesByThread[threadPK, default: [:]][id] = name
                if wasRefused { refused.insert(pk) }
            }
            for row in rows {
                let threadPK: Int64 = row["thread_pk"]
                let (facts, _) = try makeFacts(row: row, labels: labels, names: namesByThread[threadPK] ?? [:],
                                               pending: pending, refused: refused, decoder: decoder)
                result[threadPK, default: []].append(facts)
            }
        }
        return result
    }

    static func mapFacts<Value>(threadPK: Int64, reuseStatements: Bool = true, in db: Database,
                                _ project: (MessageFacts, Recipients, Row) -> Value) throws -> [Value] {
        func statement(_ sql: String) throws -> Statement {
            try reuseStatements ? db.cachedStatement(sql: sql) : db.makeStatement(sql: sql)
        }
        let rows = try Row.fetchAll(statement("SELECT * FROM message WHERE thread_pk=? ORDER BY internal_date,gmail_id"), arguments: [threadPK])
        let labelRows = try Row.fetchAll(statement("""
            SELECT ml.msg_pk,l.gmail_id,l.name FROM message_label ml
            JOIN message m ON m.msg_pk=ml.msg_pk JOIN label l ON l.label_pk=ml.label_pk WHERE m.thread_pk=?
            """), arguments: [threadPK])
        var labels: [Int64: Set<String>] = [:], names: [String: String] = [:]
        for row in labelRows {
            let pk: Int64 = row[0], id: String = row[1], name: String = row[2]
            labels[pk, default: []].insert(id); names[id] = name
        }
        let overlays = try Row.fetchAll(statement("""
            SELECT o.msg_pk,l.gmail_id,l.name,o.want,o.refused FROM overlay o
            JOIN message m ON m.msg_pk=o.msg_pk JOIN label l ON l.label_pk=o.label_pk WHERE m.thread_pk=?
            """), arguments: [threadPK])
        var pending = Set<Int64>(), refused = Set<Int64>()
        for row in overlays {
            let pk: Int64 = row[0], id: String = row[1], name: String = row[2], want: Bool = row[3]
            let wasRefused: Bool = row[4]
            if !wasRefused {
                if want { labels[pk, default: []].insert(id) } else { labels[pk, default: []].remove(id) }
            }
            pending.insert(pk); names[id] = name
            if wasRefused { refused.insert(pk) }
        }
        let decoder = JSONDecoder()
        return try rows.map { row in
            let (facts, recipients) = try makeFacts(row: row, labels: labels, names: names,
                                                    pending: pending, refused: refused, decoder: decoder)
            return project(facts, recipients, row)
        }
    }

    private static func makeFacts(row: Row, labels: [Int64: Set<String>], names: [String: String],
                                  pending: Set<Int64>, refused: Set<Int64>,
                                  decoder: JSONDecoder) throws -> (MessageFacts, Recipients) {
        let pk: Int64 = row["msg_pk"], flags = MailMessageFlags(rawValue: row["flags"])
        let json: String? = row["recipients"]
        var recipients = Recipients(to: [], cc: [], bcc: [])
        if let json {
            guard let decoded = try? decoder.decode(Recipients.self, from: Data(json.utf8)) else { throw Failure.corruptRecipients }
            recipients = decoded
        }
        let effective = labels[pk] ?? []
        var banana: [String: String] = [:]
        for id in effective { if let name = names[id], name.hasPrefix("Banana/") { banana[name] = id } }
        let storedVis: Int = row["vis"]
        let vis = storedVis >= 3 ? storedVis : effective.contains("TRASH") ? 1 : effective.contains("SPAM") ? 2 : 0
        let facts = MessageFacts(gmailID: row["gmail_id"], rowID: pk, arrivalSequence: row["arrival_seq"], internalDate: row["internal_date"],
            fetchState: row["fetch_state"], vis: vis, labels: effective, labelsKnown: flags.contains(.labelsKnown),
            bananaLabels: banana.keys.sorted(),
            fromName: row["from_name"], fromAddress: row["from_addr"] ?? "", isFromMe: flags.contains(.fromMe),
            toAddresses: recipients.to, ccAddresses: recipients.cc, subject: row["subject"] ?? "",
            snippet: row["snippet"] ?? "", hasAttachment: flags.contains(.hasAttachment), hasInvite: flags.contains(.hasInvite),
            listID: row["list_id"], hasUndeliveredIntent: pending.contains(pk), hasRefusedIntent: refused.contains(pk),
            isSenderUnverified: flags.contains(.unverifiedSender), bananaLabelIDs: banana)
        return (facts, recipients)
    }

    static func tie(account: String, thread: String) -> Int64 {
        var hash: UInt64 = 14695981039346656037
        for byte in (account + "\u{0}" + thread).utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return Int64(bitPattern: hash)
    }
}

enum MailReceivedDateRepair {
    static let metaKey = "received-date-repair-v1"
    static let scanLimit = 1_000

    static func runIfNeeded(stores: MailStores, writer: MailWriter, nowMS: Int64) async throws -> Int {
        let alreadyDone = try await stores.index.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key=?", arguments: [metaKey]) != nil
        }
        guard !alreadyDone else { return 0 }
        let candidates = try await stores.index.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.msg_pk, m.thread_pk, a.email, m.gmail_id, m.internal_date
                FROM message m JOIN account a ON a.account_pk=m.account_pk
                WHERE m.fetch_state=2 AND m.vis!=4
                ORDER BY m.msg_pk DESC LIMIT ?
                """, arguments: [scanLimit]).map { row -> (msgPK: Int64, threadPK: Int64, account: String, gmailID: String, storedDate: Int64) in
                (row[0], row[1], row[2], row[3], row[4])
            }
        }
        guard !candidates.isEmpty else {
            _ = try await writer.transact { db in
                try db.execute(sql: "INSERT OR IGNORE INTO meta(key,value) VALUES(?,'1')", arguments: [metaKey])
                return MailStoreChange()
            }
            return 0
        }
        let updates: [(msgPK: Int64, threadPK: Int64, account: String, gmailID: String, effectiveDate: Int64)] = try await stores.blobs.read { db in
            let statement = try db.cachedStatement(sql: "SELECT headers FROM content WHERE account=? AND gmail_id=?")
            var out: [(Int64, Int64, String, String, Int64)] = []
            for item in candidates {
                guard let blob = try Data.fetchOne(statement, arguments: [item.account, item.gmailID]),
                      let raw = try? MailBlobCodec.decode(blob),
                      let headerList = try? JSONDecoder().decode([GmailHeader].self, from: raw) else { continue }
                let headers = MessageHeaders(payload: GmailPart(headers: headerList))
                if let effective = MessageHeaders.effectiveInternalDateMS(wireDate: item.storedDate, headers: headers, nowMS: nowMS),
                   effective > item.storedDate {
                    out.append((item.msgPK, item.threadPK, item.account, item.gmailID, effective))
                }
            }
            return out
        }
        try Task.checkCancellation()
        if !updates.isEmpty {
            try await stores.blobs.write { db in
                let statement = try db.cachedStatement(sql: "UPDATE content SET internal_date=max(internal_date,?) WHERE account=? AND gmail_id=?")
                for item in updates {
                    try statement.execute(arguments: [item.effectiveDate, item.account, item.gmailID])
                }
            }
        }
        _ = try await writer.transact { db in
            var change = MailStoreChange()
            var threads: [(pk: Int64, account: String)] = []
            var seenThreads = Set<Int64>()
            let statement = try db.cachedStatement(sql: "UPDATE message SET internal_date=max(internal_date,?) WHERE msg_pk=?")
            for item in updates {
                try statement.execute(arguments: [item.effectiveDate, item.msgPK])
                if seenThreads.insert(item.threadPK).inserted {
                    threads.append((item.threadPK, item.account))
                }
            }
            for thread in threads {
                let facts = try MailMessageImporter.facts(threadPK: thread.pk, in: db)
                change.formUnion(try MailIndexWriter.rebuildThread(thread.pk, facts: facts, myAddresses: [thread.account], in: db))
            }
            try db.execute(sql: "INSERT OR IGNORE INTO meta(key,value) VALUES(?,'1')", arguments: [metaKey])
            return change
        }
        return updates.count
    }
}

#endif
