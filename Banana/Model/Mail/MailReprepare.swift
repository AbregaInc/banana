#if !BANANA_PUBLIC
import Foundation
import GRDB

actor MailReprepare {
    static let piece = 64
    struct Step: Equatable, Sendable {
        var prepared = 0
        var more = false
    }
    private let stores: MailStores
    private let loader: GmailConversationLoader
    private let pause: @Sendable (TimeInterval) -> TimeInterval?
    private let since: @Sendable () -> Int64?
    private let windowMS: Int64?
    private let now: @Sendable () -> Int64
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var after: (date: Int64, account: String, id: String)?
    private var finished = false

    init(stores: MailStores, loader: GmailConversationLoader,
         pace: @escaping @Sendable () -> MailWorkPace = { .full },
         pause: (@Sendable (TimeInterval) -> TimeInterval?)? = nil,
         since: @escaping @Sendable () -> Int64? = { nil },
         windowMS: Int64? = nil,
         now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.stores = stores
        self.loader = loader
        self.pause = pause ?? { work in pace().pause(afterWorking: work) }
        self.since = since
        self.windowMS = windowMS
        self.now = now
        self.sleep = sleep
    }

    func stale(in conversation: MailConversationID) async throws -> [MailMessageID] {
        let account = conversation.account.lowercased()
        let ids = try await stores.index.read { db in
            try String.fetchAll(db, sql: """
                SELECT m.gmail_id FROM message m JOIN thread t ON t.thread_pk=m.thread_pk JOIN account a ON a.account_pk=t.account_pk
                WHERE a.email=? AND t.gmail_id=? AND m.fetch_state=2 AND m.vis!=4 ORDER BY m.internal_date DESC
                """, arguments: [account, conversation.thread])
        }
        guard !ids.isEmpty else { return [] }
        let version = MailHTMLPreparer.version
        return try await stores.blobs.read { db in
            try ids.filter { id in
                try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM content c LEFT JOIN prepared p ON p.account=c.account AND p.gmail_id=c.gmail_id
                    WHERE c.account=? AND c.gmail_id=? AND c.level=2
                      AND (p.gmail_id IS NULL OR p.prep_version != ? OR p.source_rev != c.content_rev))
                    """, arguments: [account, id, version]) == true
            }.map { MailMessageID(account: account, message: $0) }
        }
    }

    func restart() { after = nil; finished = false }

    func resumeOrRecheck() async throws {
        guard finished else { return }
        let version = MailHTMLPreparer.version, explicit = since(), windowMS = self.windowMS, nowMS = now()
        let page = try await stores.blobs.read { db in
            let cutoff = try Self.floor(explicit: explicit, windowMS: windowMS, nowMS: nowMS, in: db)
            return try Self.page(after: nil, limit: Self.piece, version: version, since: cutoff, in: db)
        }
        if !page.stale.isEmpty {
            after = nil
            finished = false
        }
    }

    func step() async throws -> Step {
        guard !finished else { return Step() }
        guard pause(0) != nil else { return Step() }
        let version = MailHTMLPreparer.version, position = after, explicit = since(), windowMS = self.windowMS, nowMS = now()
        let pageStart = ContinuousClock.now
        let page = try await stores.blobs.read { db in
            let cutoff = try Self.floor(explicit: explicit, windowMS: windowMS, nowMS: nowMS, in: db)
            return try Self.page(after: position, limit: Self.piece, version: version, since: cutoff, in: db)
        }
        guard let last = page.rows.last else { finished = true; return Step() }
        var step = Step(prepared: 0, more: true)
        if page.stale.isEmpty {
            let work = pageStart.duration(to: .now).components
            let seconds = max(0, Double(work.seconds) + Double(work.attoseconds) / 1e18)
            guard let wait = pause(seconds) else { return Step(prepared: 0, more: false) }
            if wait > 0 { try await sleep(wait) }
        } else {
            for id in page.stale {
                try Task.checkCancellation()
                let start = ContinuousClock.now
                if try await loader.prepareStored(id) { step.prepared += 1 }
                let work = start.duration(to: .now).components
                let seconds = max(0, Double(work.seconds) + Double(work.attoseconds) / 1e18)
                guard let wait = pause(seconds) else { return Step(prepared: step.prepared, more: false) }
                if wait > 0 { try await sleep(wait) }
            }
        }
        after = last
        if page.rows.count < Self.piece { finished = true; step.more = false }
        return step
    }

    static func floor(explicit: Int64?, windowMS: Int64?, nowMS: Int64, in db: Database) throws -> Int64? {
        if let explicit { return explicit }
        guard let windowMS else { return nil }
        guard let newest = try Int64.fetchOne(db, sql: """
            SELECT internal_date FROM content INDEXED BY content_by_date
            WHERE level=2 ORDER BY internal_date DESC LIMIT 1
            """) else { return nil }
        let anchor = min(nowMS, newest)
        return anchor > Int64.min + windowMS ? anchor - windowMS : Int64.min
    }

    static func page(after: (date: Int64, account: String, id: String)?, limit: Int, version: Int,
                     since: Int64? = nil,
                     in db: Database) throws -> (rows: [(date: Int64, account: String, id: String)], stale: [MailMessageID]) {
        var arguments: StatementArguments = [version]
        var conditions = ["c.level=2"]
        if let after {
            conditions.append("(c.internal_date, c.account, c.gmail_id) < (?, ?, ?)")
            arguments += [after.date, after.account, after.id]
        }
        if let since {
            conditions.append("c.internal_date >= ?")
            arguments += [since]
        }
        arguments += [limit]
        let rows = try Row.fetchAll(db, sql: """
            SELECT c.internal_date, c.account, c.gmail_id,
                   (p.gmail_id IS NULL OR p.prep_version != ? OR p.source_rev != c.content_rev) AS stale
            FROM content c INDEXED BY content_by_date
            LEFT JOIN prepared p ON p.account=c.account AND p.gmail_id=c.gmail_id
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY c.internal_date DESC, c.account DESC, c.gmail_id DESC LIMIT ?
            """, arguments: arguments)
        var looked: [(date: Int64, account: String, id: String)] = [], stale: [MailMessageID] = []
        for row in rows {
            let date: Int64 = row[0], account: String = row[1], id: String = row[2], isStale: Bool = row[3]
            looked.append((date, account, id))
            if isStale { stale.append(MailMessageID(account: account, message: id)) }
        }
        return (looked, stale)
    }
}

#endif
