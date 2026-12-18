#if !BANANA_PUBLIC
import Foundation
import GRDB

enum MailBodySearchSchema {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1-body-search") { db in
            let version = try String.fetchOne(db, sql: "SELECT sqlite_version()") ?? "0"
            let parts = version.split(separator: ".").compactMap { Int($0) }
            let contentless = (parts.first ?? 0, parts.dropFirst().first ?? 0) >= (3, 43)
            try db.execute(sql: """
                CREATE VIRTUAL TABLE msg_fts USING fts5(body,
                  \(contentless ? "content='', contentless_delete=1," : "")
                  tokenize='unicode61 remove_diacritics 2', prefix='2 3');
                CREATE TABLE body_doc(rowid INTEGER PRIMARY KEY, msg_pk INTEGER NOT NULL);
                CREATE INDEX body_doc_by_message ON body_doc(msg_pk);
                """)
        }
    }

    static func registerIndex(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v15-body-search-queue") { db in
            try db.execute(sql: "CREATE INDEX message_body_fts_queue ON message(internal_date DESC) WHERE prep_state = 2 AND fts_state < 2")
        }
    }

    static func rowID(date: Int64?, message: Int64) -> Int64 {
        (max(0, date ?? 0) << 20) | (message & 0xFFFFF)
    }
}

actor MailSearchIndexer {
    private let stores: MailStores
    private let markIndexed: @Sendable ([Int64]) async throws -> Void
    private let pause: @Sendable (TimeInterval) -> TimeInterval?
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var task: Task<Void, Never>?
    private var again = false
    var basePause: TimeInterval { ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.25 : 0.025 }

    init(stores: MailStores,
         pace: @escaping @Sendable () -> MailWorkPace = { .full },
         pause: (@Sendable (TimeInterval) -> TimeInterval?)? = nil,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         markIndexed: @escaping @Sendable ([Int64]) async throws -> Void) {
        self.stores = stores
        self.markIndexed = markIndexed
        self.pause = pause ?? { work in pace().pause(afterWorking: work) }
        self.sleep = sleep
    }

    nonisolated func kick() { Task { await self.start() } }
    nonisolated func stop() { Task { await self.cancel() } }

    private func start() {
        again = true
        guard task == nil else { return }
        task = Task(priority: .utility) { await self.drain() }
    }
    private func cancel() { task?.cancel(); task = nil }

    private func drain() async {
        while again, !Task.isCancelled {
            again = false
            do {
                while !Task.isCancelled {
                    guard pause(0) != nil else { break }
                    let start = ContinuousClock.now
                    guard try await indexBatch() > 0 else { break }
                    let elapsed = start.duration(to: .now).components
                    let seconds = max(0, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
                    guard let wait = pause(seconds) else { break }
                    try await sleep(max(wait, basePause))
                }
            } catch { break }
        }
        task = nil
    }

    @discardableResult
    func indexBatch(limit: Int = MailKnobs.indexerBatchMessages) async throws -> Int {
        let queued = try await stores.index.read { db in
            try Row.fetchAll(db, sql: """
                SELECT m.msg_pk,m.internal_date,a.email,m.gmail_id FROM message m
                JOIN account a ON a.account_pk=m.account_pk
                WHERE m.prep_state=2 AND m.fts_state<2 ORDER BY m.internal_date DESC LIMIT ?
                """, arguments: [limit]).map { row -> (pk: Int64, date: Int64?, account: String, id: String) in
                (row[0], row[1], row[2], row[3])
            }
        }
        guard !queued.isEmpty else { return 0 }
        try Task.checkCancellation()
        let texts: [Int64: String] = try await stores.blobs.read { db in
            var result: [Int64: String] = [:]
            for message in queued {
                guard let data = try Data.fetchOne(db, sql: "SELECT text FROM prepared WHERE account=? AND gmail_id=?",
                                                   arguments: [message.account, message.id]),
                      let text = String(data: try MailBlobCodec.decode(data), encoding: .utf8) else { continue }
                result[message.pk] = String(text.prefix(16_000))
            }
            return result
        }
        try Task.checkCancellation()
        try await stores.searchWriter.write { db in
            for message in queued {
                for old in try Int64.fetchAll(db, sql: "SELECT rowid FROM body_doc WHERE msg_pk=?", arguments: [message.pk]) {
                    try db.execute(sql: "DELETE FROM msg_fts WHERE rowid=?", arguments: [old])
                }
                try db.execute(sql: "DELETE FROM body_doc WHERE msg_pk=?", arguments: [message.pk])
                guard let text = texts[message.pk], !text.isEmpty else { continue }
                let rowID = MailBodySearchSchema.rowID(date: message.date, message: message.pk)
                try db.execute(sql: "DELETE FROM msg_fts WHERE rowid=?", arguments: [rowID])
                try db.execute(sql: "INSERT OR REPLACE INTO body_doc(rowid,msg_pk) VALUES (?,?)", arguments: [rowID, message.pk])
                try db.execute(sql: "INSERT INTO msg_fts(rowid,body) VALUES (?,?)", arguments: [rowID, text])
            }
        }
        try await markIndexed(queued.map(\.pk))
        return queued.count
    }

    static func mark(_ messages: [Int64], in db: Database) throws -> MailStoreChange {
        guard !messages.isEmpty else { return MailStoreChange() }
        try db.execute(sql: "UPDATE message SET fts_state=2,fts_dirty=0 WHERE prep_state=2 AND msg_pk IN ("
                       + Array(repeating: "?", count: messages.count).joined(separator: ",") + ")",
                       arguments: StatementArguments(messages))
        return MailStoreChange()
    }
}

enum MailLocalSearch {
    static let bodyScan = 400

    static func rows(_ query: MailLocalSearchQuery, stores: MailStores) async throws -> (rows: [IndexRow], more: Bool) {
        let header = try await MailIndexReader(stores: stores).search(query)
        guard query.bodyMatch != nil, query.definition?.canRun != false else { return (header, header.count == query.limit) }
        let body = try await stores.searchReader.read { try bodyThreads(query, in: $0) }
        let known = Set(header.map(\.threadPK))
        let missing = body.threads.filter { !known.contains($0) }
        var all = header
        if !missing.isEmpty {
            all += try await stores.index.read { db in
                try Row.fetchAll(db, sql: """
                    SELECT t.thread_pk,a.email,t.gmail_id,t.last_date,t.tie,t.unread_count>0,
                           t.message_count,t.flags,t.subject,t.snippet,t.people,t.people_total,
                           t.labels,t.wake_at,t.returned_at,t.waiting_until,t.pending,
                           t.last_date,t.recipients,t.recipients_total,t.arrival_seq
                    FROM thread t JOIN account a ON a.account_pk=t.account_pk
                    WHERE t.thread_pk IN (\(Array(repeating: "?", count: missing.count).joined(separator: ",")))
                    """, arguments: StatementArguments(missing)).map(MailIndexReader.decode)
            }
        }
        all.sort { ($0.sortKey, $0.tie) > ($1.sortKey, $1.tie) }
        let more = header.count == query.limit || body.more || all.count > query.limit
        return (Array(all.prefix(query.limit)), more)
    }

    static func hasContinuation(_ query: MailLocalSearchQuery, stores: MailStores) async throws -> Bool {
        guard let match = query.match, query.before == nil else {
            return try await !rows(query, stores: stores).rows.isEmpty
        }
        return try await stores.searchReader.read { db in
            var predicates = ["mail_header_search MATCH ?", "t.last_date > 0"]
            var arguments: [(any DatabaseValueConvertible)?] = [match]
            MailIndexReader.conditions(query, predicates: &predicates, arguments: &arguments)
            let found = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM idx.mail_header_search
                CROSS JOIN idx.message m ON m.msg_pk=mail_header_search.rowid
                CROSS JOIN idx.thread t ON t.thread_pk=m.thread_pk CROSS JOIN idx.account a ON a.account_pk=t.account_pk
                WHERE \(predicates.joined(separator: " AND ")))
                """, arguments: StatementArguments(arguments))
            if found == true { return true }
            return try !bodyThreads(query, in: db).threads.isEmpty
        }
    }

    static func threads(matching match: String, senderMatch: String?, viewKey: String, accounts: Set<String>,
                        interval: DateInterval?, in db: Database) throws -> [Int64] {
        let statement = threadsStatement(matching: match, senderMatch: senderMatch, viewKey: viewKey,
                                         accounts: accounts, interval: interval)
        var seen = Set<Int64>(), threads: [Int64] = []
        for pk in try Int64.fetchAll(db, sql: statement.sql, arguments: statement.arguments) where seen.insert(pk).inserted {
            threads.append(pk)
        }
        return threads
    }

    static func threadsStatement(matching match: String, senderMatch: String?, viewKey: String, accounts: Set<String>,
                                 interval: DateInterval?) -> (sql: String, arguments: StatementArguments) {
        let index = MailStores.attachedIndexName
        var predicates = ["msg_fts MATCH ?", "m.vis=0", "v.sort_key>0"]
        var arguments: [(any DatabaseValueConvertible)?] = [viewKey, match]
        MailIndexReader.constrainAccounts(accounts, predicates: &predicates, arguments: &arguments)
        if let interval {
            predicates.append("t.last_date >= ? AND t.last_date < ?")
            arguments += [Int64(interval.start.timeIntervalSince1970 * 1000), Int64(interval.end.timeIntervalSince1970 * 1000)]
        }
        if let senderMatch {
            predicates.append("m.msg_pk IN (SELECT rowid FROM \(index).mail_header_search WHERE mail_header_search MATCH ?)")
            arguments.append(senderMatch)
        }
        arguments.append(bodyScan)
        return ("""
            SELECT t.thread_pk FROM msg_fts f
            JOIN body_doc d ON d.rowid=f.rowid
            JOIN \(index).message m ON m.msg_pk=d.msg_pk AND m.fts_state=2
            JOIN \(index).thread t ON t.thread_pk=m.thread_pk
            JOIN \(index).account a ON a.account_pk=t.account_pk
            JOIN \(index).view_thread v ON v.thread_pk=t.thread_pk AND v.view_pk=(SELECT view_pk FROM \(index).view WHERE key=?)
            WHERE \(predicates.joined(separator: " AND "))
            ORDER BY f.rowid DESC LIMIT ?
            """, StatementArguments(arguments))
    }

    static func bodyThreads(_ query: MailLocalSearchQuery, in db: Database) throws -> (threads: [Int64], more: Bool) {
        guard let match = query.bodyMatch else { return ([], false) }
        var predicates = ["msg_fts MATCH ?", "t.last_date > 0"]
        var arguments: [(any DatabaseValueConvertible)?] = [match]
        MailIndexReader.conditions(query, predicates: &predicates, arguments: &arguments)
        if let sender = query.senderMatch {
            predicates.append("""
                m.msg_pk IN (SELECT rowid FROM \(MailStores.attachedIndexName).mail_header_search
                             WHERE mail_header_search MATCH ?)
                """)
            arguments.append(sender)
        }
        if let before = query.before {
            predicates.append("f.rowid < ?"); arguments.append(MailBodySearchSchema.rowID(date: before.sortKey + 1, message: 0))
            predicates.append("(t.last_date,t.tie) < (?,?)"); arguments += [before.sortKey, before.tie]
        }
        arguments.append(bodyScan)
        let rows = try Int64.fetchCursor(db, sql: """
            SELECT t.thread_pk FROM msg_fts f
            JOIN body_doc d ON d.rowid=f.rowid
            JOIN \(MailStores.attachedIndexName).message m ON m.msg_pk=d.msg_pk AND m.fts_state=2
            JOIN \(MailStores.attachedIndexName).thread t ON t.thread_pk=m.thread_pk
            JOIN \(MailStores.attachedIndexName).account a ON a.account_pk=t.account_pk
            WHERE \(predicates.joined(separator: " AND "))
            ORDER BY f.rowid DESC LIMIT ?
            """, arguments: StatementArguments(arguments))
        var seen = Set<Int64>(), threads: [Int64] = []
        var scanned = 0
        while let pk = try rows.next() {
            scanned += 1
            if seen.insert(pk).inserted { threads.append(pk) }
            if threads.count > query.limit { break }
        }
        return (Array(threads.prefix(query.limit)), scanned == bodyScan || threads.count > query.limit)
    }
}

#endif
