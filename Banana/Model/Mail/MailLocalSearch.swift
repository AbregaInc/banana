#if !BANANA_PUBLIC
import Foundation
import GRDB

struct MailLocalSearchQuery: Equatable, Sendable {
    var text: String
    var account: String?
    var filters: Set<MailFilter> = []
    var before: MailOrderKey?
    var limit: Int = 50
    var allowedAccounts: Set<String>? = nil

    var excludingThreads: [Int64] = []
    var includingThreads: [Int64] = []

    var rankText: String? {
        let parsed = definition
        guard filters.isEmpty, parsed?.canRun != false, parsed?.terms.allSatisfy({ $0.field == "text" }) != false
        else { return nil }
        let words = parsed?.text ?? text
        return words.isEmpty ? nil : words
    }

    var definition: LiveFilter? { LiveFilter.fromSearchExpression(text, scope: "mail") }
    var senderMatch: String? {
        let clauses = (definition?.terms ?? []).filter { $0.field == "person" }.map { term in
            let words = Self.prefixMatch(term.value) ?? "\"\""
            return "sender : (\(words))"
        }
        return clauses.isEmpty ? nil : clauses.joined(separator: " AND ")
    }

    var match: String? {
        let parts = [bodyMatch, senderMatch].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " AND ")
    }

    var bodyMatch: String? {
        Self.prefixMatch(definition?.text ?? text)
    }

    private static func prefixMatch(_ text: String) -> String? {
        let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return words.isEmpty ? nil : words.map { "\"" + $0 + "\"*" }.joined(separator: " AND ")
    }
}

enum MailLocalSearchSchema {
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v2-local-header-search") { db in
            try db.execute(sql: "CREATE VIRTUAL TABLE mail_header_search USING fts5(subject,snippet,sender,recipients, tokenize='unicode61 remove_diacritics 2')")
            func fields(_ prefix: String) -> String {
                """
                \(prefix)msg_pk, \(prefix)subject, \(prefix)snippet,
                coalesce(\(prefix)from_name,'') || ' ' || coalesce(\(prefix)from_addr,''),
                (SELECT group_concat(j.value,' ') FROM json_tree(coalesce(\(prefix)recipients,'{}')) j WHERE j.type='text')
                """
            }
            try db.execute(sql: "INSERT INTO mail_header_search(rowid,subject,snippet,sender,recipients) SELECT \(fields("")) FROM message")
            try db.execute(sql: """
                CREATE TRIGGER mail_search_insert AFTER INSERT ON message BEGIN
                    INSERT INTO mail_header_search(rowid,subject,snippet,sender,recipients) SELECT \(fields("new."));
                END;
                CREATE TRIGGER mail_search_update AFTER UPDATE OF subject,snippet,from_name,from_addr,recipients ON message BEGIN
                    DELETE FROM mail_header_search WHERE rowid=old.msg_pk;
                    INSERT INTO mail_header_search(rowid,subject,snippet,sender,recipients) SELECT \(fields("new."));
                END;
                CREATE TRIGGER mail_search_delete AFTER DELETE ON message BEGIN
                    DELETE FROM mail_header_search WHERE rowid=old.msg_pk;
                END;
                """)
        }
    }

    static func registerNewestFirst(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v3-thread-by-date") { db in
            try db.execute(sql: "CREATE INDEX thread_by_date ON thread(last_date DESC, tie DESC)")
        }
    }
}

extension MailIndexReader {
    func search(_ query: MailLocalSearchQuery) async throws -> [IndexRow] {
        try await stores.index.read { try Self.search(query, in: $0) }
    }

    static func search(_ query: MailLocalSearchQuery, in db: Database, includingBoundary: Bool = false,
                       newestFirstFrom newestFirstMatches: Int = MailTuning.searchNewestFirstMatches) throws -> [IndexRow] {
        guard let statement = try searchStatement(query, in: db, includingBoundary: includingBoundary, newestFirstFrom: newestFirstMatches)
        else { return [] }
        return try Row.fetchAll(db, sql: statement.sql, arguments: statement.arguments).map(Self.decode)
    }

    static func searchStatement(_ query: MailLocalSearchQuery, in db: Database, includingBoundary: Bool = false,
                                newestFirstFrom newestFirstMatches: Int = MailTuning.searchNewestFirstMatches)
        throws -> (sql: String, arguments: StatementArguments)? {
        guard (1...MailTuning.listCap).contains(query.limit), (query.before?.group ?? 0) == 0 else { throw Failure.invalidLimit }
        let definition = query.definition
        guard definition?.canRun != false else { return nil }
        guard query.match != nil || definition?.isEmpty == false else { return nil }
        var predicates = ["t.last_date > 0"]
        var arguments: [(any DatabaseValueConvertible)?] = []
        var newestFirst = false
        if let match = query.match {
            if query.includingThreads.isEmpty {
                newestFirst = try matches(match, reach: newestFirstMatches, in: db)
                predicates.append(newestFirst
                    ? "EXISTS (SELECT 1 FROM message m WHERE m.thread_pk=t.thread_pk AND m.msg_pk IN (SELECT rowid FROM mail_header_search WHERE mail_header_search MATCH ?))"
                    : "mail_header_search MATCH ?")
                arguments.append(match)
            } else {
                let slots = query.includingThreads.map { _ in "?" }.joined(separator: ",")
                predicates.append("(t.thread_pk IN (\(slots)) OR t.thread_pk IN (SELECT m.thread_pk FROM mail_header_search JOIN message m ON m.msg_pk=mail_header_search.rowid WHERE mail_header_search MATCH ?))")
                arguments += query.includingThreads.map { $0 as (any DatabaseValueConvertible)? }
                arguments.append(match)
            }
        }
        conditions(query, predicates: &predicates, arguments: &arguments)
        if let before = query.before {
            predicates.append("(t.last_date,t.tie) \(includingBoundary ? "<=" : "<") (?,?)"); arguments += [before.sortKey, before.tie]
        }
        arguments.append(query.limit)
        let from = newestFirst
            ? "thread t INDEXED BY thread_by_date CROSS JOIN account a ON a.account_pk=t.account_pk"
            : query.match != nil && query.includingThreads.isEmpty
            ? "mail_header_search JOIN message m ON m.msg_pk=mail_header_search.rowid JOIN thread t ON t.thread_pk=m.thread_pk JOIN account a ON a.account_pk=t.account_pk"
            : "thread t JOIN account a ON a.account_pk=t.account_pk"
        let sql = """
            WITH hits AS (
                SELECT \(newestFirst ? "" : "DISTINCT ")t.thread_pk,t.last_date,t.tie
                FROM \(from)
                WHERE \(predicates.joined(separator: " AND "))
                ORDER BY t.last_date DESC,t.tie DESC LIMIT ?
            )
            SELECT t.thread_pk,a.email,t.gmail_id,t.last_date,t.tie,t.unread_count>0,
                   t.message_count,t.flags,t.subject,t.snippet,t.people,t.people_total,
                   t.labels,t.wake_at,t.returned_at,t.waiting_until,t.pending,
                   t.last_date,t.recipients,t.recipients_total,t.arrival_seq
            FROM hits JOIN thread t ON t.thread_pk=hits.thread_pk
            JOIN account a ON a.account_pk=t.account_pk
            ORDER BY t.last_date DESC,t.tie DESC
            """
        return (sql, StatementArguments(arguments))
    }

    static func matches(_ match: String, reach count: Int, in db: Database) throws -> Bool {
        let found = try Int.fetchOne(db, sql: "SELECT count(*) FROM (SELECT 1 FROM mail_header_search WHERE mail_header_search MATCH ? LIMIT ?)",
                                     arguments: [match, count]) ?? 0
        return found >= count
    }

    static func conditions(_ query: MailLocalSearchQuery, predicates: inout [String],
                           arguments: inout [(any DatabaseValueConvertible)?]) {
        let definition = query.definition
        if !query.excludingThreads.isEmpty {
            predicates.append("t.thread_pk NOT IN (" + query.excludingThreads.map { _ in "?" }.joined(separator:",") + ")")
            arguments += query.excludingThreads.map { $0 as (any DatabaseValueConvertible)? }
        }
        if let interval = definition?.interval() {
            predicates.append("t.last_date >= ? AND t.last_date < ?")
            arguments += [Int64(interval.start.timeIntervalSince1970 * 1000), Int64(interval.end.timeIntervalSince1970 * 1000)]
        }
        for term in definition?.terms ?? [] {
            if term.field == "unread" { predicates.append(term.value == "true" ? "t.unread_count > 0" : "t.unread_count = 0") }
            if let flag = ["starred": MailThreadFlags.starred, "important": .important][term.field] {
                predicates.append("(t.flags & ?) \(term.value == "true" ? "!=" : "=") 0"); arguments.append(flag.rawValue)
            }
        }
        constrainAccounts(query.allowedAccounts, predicates: &predicates, arguments: &arguments)
        if let account = query.account { predicates.append("a.email=?"); arguments.append(account.lowercased()) }
        if query.filters.contains(.unread) { predicates.append("t.unread_count > 0") }
        for (filter, flag) in [(MailFilter.starred, MailThreadFlags.starred), (.important, .important), (.noReply, .lastIsMine)] where query.filters.contains(filter) {
            predicates.append("(t.flags & ?) != 0"); arguments.append(flag.rawValue)
        }
    }
}

#endif
