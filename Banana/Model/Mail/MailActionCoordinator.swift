#if !BANANA_PUBLIC
import Foundation
import GRDB

actor MailActionCoordinator {
    enum Failure: Error {
        case missingConversation
        case projectionAfterCommit(sequence: Int64, underlying: any Error)
    }
    let stores: MailStores
    let intent: MailIntentStore
    let writer: MailWriter
    private var tail: Task<Void, Never>?
    init(stores: MailStores, intent: MailIntentStore, writer: MailWriter) {
        self.stores = stores; self.intent = intent; self.writer = writer
        writer.keep(intent)
    }
    struct Target: Sendable {
        let id: MailConversationID
        let asOf: Int64
        var messageArrivalCeiling: Int64 = .max
    }
    struct Applied: Sendable {
        let sequence: Int64?
        let count: Int
        let before: [Assertion]
        let projectionError: (any Error)?
        var inverseGroup: Int64? = nil
    }
    func apply(_ change: MailChange, to id: MailConversationID, asOf: Int64, at: Int64) async throws -> Int64? {
        let result = try await apply(change, to: [Target(id: id, asOf: asOf)], at: at)
        if let sequence = result.sequence, let error = result.projectionError {
            throw Failure.projectionAfterCommit(sequence: sequence, underlying: error)
        }
        return result.sequence
    }

    func apply(_ change: MailChange, to targets: [Target], sequence: Int64? = nil, at: Int64) async throws -> Applied {
        let prior = tail
        let stores = stores, intent = intent, writer = writer
        let work = Task<Applied, Error> {
            await prior?.value
            let prepared = try await stores.index.read { db -> ([Assertion], [Assertion], Int) in
                var desired: [Assertion] = [], before: [Assertion] = [], count = 0
                var seen = Set<MailConversationID>()
                var banana: [String: [String: String]] = [:]
                for target in targets where seen.insert(target.id).inserted {
                    let id = target.id
                    guard let pk = try Int64.fetchOne(db, sql: "SELECT t.thread_pk FROM thread t JOIN account a ON a.account_pk=t.account_pk WHERE a.email=? AND t.gmail_id=?", arguments: [id.account, id.thread]) else { throw Failure.missingConversation }
                    let facts = try MailMessageImporter.facts(threadPK: pk, in: db).filter { $0.arrivalSequence <= target.messageArrivalCeiling }
                    if banana[id.account] == nil { banana[id.account] = try Self.bananaLabelIDs(account: id.account, in: db) }
                    let assertions = try OutboxRules.assertions(for: change, account: id.account, messages: facts, asOf: target.asOf,
                                                                bananaLabelIDs: banana[id.account] ?? [:])
                    if !assertions.isEmpty { count += 1 }
                    let labels = Dictionary(uniqueKeysWithValues: facts.map { ($0.gmailID, $0.labels) })
                    desired += assertions
                    before += assertions.map { value in
                        Assertion(account: value.account, messageID: value.messageID, labelRef: value.labelRef,
                                  want: labels[value.messageID]?.contains(value.labelRef) == true, origin: .person)
                    }
                }
                return (desired, before, count)
            }
            guard !prepared.0.isEmpty else {
                return Applied(sequence: nil, count: 0, before: [], projectionError: nil)
            }
            let committed = try await intent.record(change, assertions: prepared.0, conversations: prepared.2, at: at, sequence: sequence)
            do {
                for (account, assertions) in Dictionary(grouping: prepared.0, by: \.account) {
                    try await Self.project(account: account, messages: Array(Set(assertions.map(\.messageID))).sorted(), through: 0, intent: intent, writer: writer)
                }
                _ = try await writer.transact { _ in MailStoreChange(through: UInt64(committed)) }
                return Applied(sequence: committed, count: prepared.2, before: prepared.1, projectionError: nil)
            } catch {
                return Applied(sequence: committed, count: prepared.2, before: prepared.1, projectionError: error)
            }
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }
    enum Selection: Sendable {
        case list(view: MailViewKey, account: String?, filters: Set<MailFilter>, from: MailOrderKey?)
        case search(MailLocalSearchQuery)
    }

    func apply(_ change: MailChange, selection: Selection, sequence: Int64, at: Int64) async throws -> Applied {
        let prior = tail, stores = stores, intent = intent, writer = writer
        let work = Task<Applied, Error> {
            await prior?.value
            let stage = UUID().uuidString
            do {
                try await stores.withIndexSnapshot { snapshot in
                    try Task.checkCancellation()
                    let fetch: @Sendable (Database, MailOrderKey?) throws -> [IndexRow]
                    switch selection {
                    case .list(let view, let account, let filters, let from):
                        let request = PageRequest(view: view, account: account, filters: filters, before: from, limit: 100)
                        guard let list = try await snapshot.read({ try MailIndexReader.ResolvedList(request, in: $0) }) else { return }
                        fetch = { db, cursor in
                            try list.page(after: cursor, in: db, includingBoundary: cursor == nil).rows
                        }
                    case .search(let search):
                        fetch = { db, cursor in
                            var query = search
                            query.before = cursor ?? query.before
                            query.limit = 100
                            return try MailIndexReader.search(query, in: db, includingBoundary: cursor == nil)
                        }
                    }
                    var cursor: MailOrderKey?
                    var bananaCache: [String: [String: String]] = [:]
                    var buffered: [MailIntentStore.StagedAssertion] = []
                    buffered.reserveCapacity(500)
                    while true {
                        try Task.checkCancellation()
                        let boundary = cursor, knownLabels = bananaCache
                        let page = try await snapshot.read { db -> (last: IndexRow?, prepared: [MailIntentStore.StagedAssertion], addedLabels: [String: [String: String]]) in
                            let rows = try fetch(db, boundary)
                            guard let last = rows.last else { return (nil, [], [:]) }
                            var addedLabels: [String: [String: String]] = [:]
                            for row in rows where knownLabels[row.account] == nil && addedLabels[row.account] == nil {
                                addedLabels[row.account] = try Self.bananaLabelIDs(account: row.account, in: db)
                            }
                            let factsByThread = try MailMessageImporter.facts(threadPKs: rows.map(\.threadPK), in: db)
                            var prepared: [MailIntentStore.StagedAssertion] = []
                            for row in rows {
                                let facts = factsByThread[row.threadPK] ?? []
                                let labels = Dictionary(uniqueKeysWithValues: facts.map { ($0.gmailID, $0.labels) })
                                let bananaIDs = knownLabels[row.account] ?? addedLabels[row.account] ?? [:]
                                for assertion in try OutboxRules.assertions(for: change, account: row.account, messages: facts, asOf: row.lastDate,
                                                                            bananaLabelIDs: bananaIDs) {
                                    prepared.append(MailIntentStore.StagedAssertion(thread: row.thread, assertion: assertion,
                                        previous: labels[assertion.messageID]?.contains(assertion.labelRef) == true))
                                }
                            }
                            return (last, prepared, addedLabels)
                        }
                        guard let last = page.last else { break }
                        for (account, ids) in page.addedLabels { bananaCache[account] = ids }
                        for value in page.prepared {
                            buffered.append(value)
                            if buffered.count == 500 {
                                try await intent.appendStage(stage, values: buffered)
                                buffered.removeAll(keepingCapacity: true)
                            }
                        }
                        cursor = MailOrderKey(group: 0, sortKey: last.sortKey, tie: last.tie)
                    }
                    if !buffered.isEmpty { try await intent.appendStage(stage, values: buffered) }
                }
                let count = try await intent.commitStage(stage, change: change, sequence: sequence, at: at)
                guard count > 0 else { return Applied(sequence: nil, count: 0, before: [], projectionError: nil) }
                do {
                    try await Self.projectGroup(sequence, intent: intent, writer: writer)
                    _ = try await writer.transact { _ in MailStoreChange(through: UInt64(sequence)) }
                    return Applied(sequence: sequence, count: count, before: [], projectionError: nil, inverseGroup: sequence)
                } catch {
                    return Applied(sequence: sequence, count: count, before: [], projectionError: error, inverseGroup: sequence)
                }
            } catch {
                try? await Task.detached { try await intent.discardStage(stage) }.value
                throw error
            }
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }

    private static func projectGroup(_ group: Int64, intent: MailIntentStore, writer: MailWriter) async throws {
        var cursor: MailIntentStore.Cursor?
        while true {
            let page = try await intent.assertions(group: group, after: cursor)
            guard let last = page.last else { break }
            for (account, assertions) in Dictionary(grouping: page, by: { $0.assertion.account }) {
                try await project(account: account, messages: Array(Set(assertions.map { $0.assertion.messageID })).sorted(), through: 0, intent: intent, writer: writer)
            }
            cursor = MailIntentStore.Cursor(last)
        }
    }

    func undo(_ applied: Applied, change: MailChange, sequence: Int64, at: Int64) async throws -> Applied {
        let prior = tail, intent = intent, writer = writer
        let work = Task<Applied, Error> {
            await prior?.value
            guard (!applied.before.isEmpty || applied.inverseGroup != nil), applied.count > 0 else {
                return Applied(sequence: nil, count: 0, before: [], projectionError: nil)
            }
            let committed: Int64
            if let group = applied.inverseGroup {
                _ = try await intent.commitStoredInverse(group, change: change, sequence: sequence, at: at)
                committed = sequence
            } else {
                committed = try await intent.recordInverse(of: change, assertions: applied.before,
                    conversations: applied.count, at: at, sequence: sequence)
            }
            do {
                if applied.inverseGroup != nil { try await Self.projectGroup(committed, intent: intent, writer: writer) }
                for (account, assertions) in Dictionary(grouping: applied.before, by: \.account) {
                    try await Self.project(account: account, messages: Array(Set(assertions.map(\.messageID))).sorted(), through: 0, intent: intent, writer: writer)
                }
                _ = try await writer.transact { _ in MailStoreChange(through: UInt64(committed)) }
                return Applied(sequence: committed, count: applied.count, before: [], projectionError: nil)
            } catch {
                return Applied(sequence: committed, count: applied.count, before: [], projectionError: error)
            }
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }

    func retry(group: Int64) async throws {
        let prior = tail, intent = intent, writer = writer
        let work = Task {
            await prior?.value
            try await intent.retry(group: group)
            do {
                var cursor: MailIntentStore.Cursor?
                while true {
                    let page = try await intent.assertions(group: group, after: cursor)
                    guard let last = page.last else { break }
                    for (account, assertions) in Dictionary(grouping: page, by: { $0.assertion.account }) {
                        try await Self.project(account: account, messages: Array(Set(assertions.map { $0.assertion.messageID })).sorted(), through: 0, intent: intent, writer: writer)
                    }
                    cursor = MailIntentStore.Cursor(last)
                }
            } catch { throw Failure.projectionAfterCommit(sequence: group, underlying: error) }
        }
        tail = Task { _ = try? await work.value }
        try await work.value
    }

    func refresh(account: String, messages: [String]) async throws {
        let prior = tail, intent = intent, writer = writer
        let work = Task {
            await prior?.value
            try await Self.project(account: account, messages: Array(Set(messages)).sorted(), through: 0, intent: intent, writer: writer)
        }
        tail = Task { _ = try? await work.value }
        try await work.value
    }
    func recover(resetDelivery: Bool = true) async throws {
        let prior = tail, stores = stores, intent = intent, writer = writer
        let work = Task {
            await prior?.value
            if resetDelivery { try await intent.recoverInterruptedDelivery() }
            var after: Int64 = 0
            while true {
                let cursor = after
                let (rows, last) = try await stores.index.read { db -> ([(Int64, String, String)], Int64?) in
                    let batch = try Int64.fetchAll(db, sql: """
                        SELECT DISTINCT msg_pk FROM overlay WHERE msg_pk>? ORDER BY msg_pk LIMIT 100
                        """, arguments: [cursor])
                    guard let last = batch.last else { return ([], nil) }
                    let rows = try Row.fetchAll(db, sql: """
                        SELECT m.msg_pk,a.email,m.gmail_id FROM message m
                        JOIN account a ON a.account_pk=m.account_pk
                        WHERE m.msg_pk IN (SELECT msg_pk FROM overlay WHERE msg_pk>? AND msg_pk<=?)
                        ORDER BY m.msg_pk
                        """, arguments: [cursor, last]).map { row -> (Int64, String, String) in
                            (row[0], row[1], row[2])
                        }
                    return (rows, last)
                }
                guard let last else { break }
                for (account, values) in Dictionary(grouping: rows, by: { $0.1 }) {
                    try await Self.project(account: account, messages: values.map { $0.2 }, through: 0, intent: intent, writer: writer)
                }
                after = last
            }
            var cursor: MailIntentStore.Cursor?
            while true {
                let page = try await intent.assertions(after: cursor)
                guard let last = page.last else { break }
                for (account, values) in Dictionary(grouping: page, by: { $0.assertion.account }) {
                    try await Self.project(account: account, messages: Array(Set(values.map { $0.assertion.messageID })).sorted(), through: 0, intent: intent, writer: writer)
                }
                cursor = MailIntentStore.Cursor(last)
            }
        }
        tail = Task { _ = try? await work.value }
        try await work.value
    }
    static let ruleThreadsSQL = """
        SELECT DISTINCT m.thread_pk FROM account a
        JOIN label l ON l.account_pk=a.account_pk
        CROSS JOIN message_label ml ON ml.label_pk=l.label_pk
        CROSS JOIN message m ON m.msg_pk=ml.msg_pk AND m.account_pk=a.account_pk
        JOIN thread t ON t.thread_pk=m.thread_pk
        WHERE a.email=? AND l.kind=2 AND (l.name LIKE 'Banana/Snoozed/%' OR l.name=?)
        AND (t.wake_at IS NULL OR (t.wake_at<=? AND t.returned_at IS NULL))
        ORDER BY m.thread_pk LIMIT 500
        """

    func deriveRules(account: String, now: Int64, sequence: Int64, at: Int64) async throws -> Int {
        let prior = tail, stores = stores, intent = intent, writer = writer
        let work = Task<Int, Error> {
            await prior?.value
            let purged = try await intent.discardUndeliveredRuleAssertions(account: account)
            if !purged.isEmpty {
                for offset in stride(from: 0, to: purged.count, by: 100) {
                    try await Self.project(account: account, messages: Array(purged[offset..<min(offset + 100, purged.count)]), through: 0, intent: intent, writer: writer)
                }
            }
            let (assertions, count) = try await stores.index.read { db -> ([Assertion], Int) in
                let threads = try Int64.fetchAll(db, sql: Self.ruleThreadsSQL, arguments: [account, BananaLabelRules.returned, now])
                guard !threads.isEmpty else { return ([], 0) }
                let ids = try Self.bananaLabelIDs(account: account, in: db)
                var result: [Assertion] = [], count = 0
                for thread in threads {
                    let facts = try MailMessageImporter.facts(threadPK: thread, in: db)
                    guard !facts.contains(where: { $0.hasUndeliveredIntent || $0.hasRefusedIntent }) else { continue }
                    let due = BananaLabelRules.due(facts, account: account, ids: ids, now: now)
                    if !due.isEmpty { result += due; count += 1 }
                }
                return (result, count)
            }
            guard !assertions.isEmpty else { return 0 }
            _ = try await intent.record(.unsnooze, account: account, assertions: assertions, conversations: count, at: at, sequence: sequence)
            let messages = Array(Set(assertions.map(\.messageID))).sorted()
            for offset in stride(from: 0, to: messages.count, by: 100) {
                try await Self.project(account: account, messages: Array(messages[offset..<min(offset + 100, messages.count)]), through: 0, intent: intent, writer: writer)
            }
            _ = try await writer.transact { _ in MailStoreChange(through: UInt64(sequence)) }
            return count
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }

    func adopt(account: String, name: String, id: String, messages: [String]) async throws {
        let prior = tail, intent = intent, writer = writer
        let work = Task {
            await prior?.value
            _ = try await writer.transact { db in
                try MailActionIndex.adopt(account: account, name: name, id: id, in: db)
                return MailStoreChange(labelsChanged: true)
            }
            for offset in stride(from: 0, to: messages.count, by: 100) {
                try await Self.project(account: account, messages: Array(messages[offset..<min(offset + 100, messages.count)]), through: 0, intent: intent, writer: writer)
            }
            _ = try await writer.transact { db in
                try MailActionIndex.adopt(account: account, name: name, id: id, in: db)
                return MailStoreChange(labelsChanged: true)
            }
        }
        tail = Task { _ = try? await work.value }
        try await work.value
    }

    static func bananaLabelIDs(account: String, in db: Database) throws -> [String: String] {
        var result: [String: String] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT l.name,l.gmail_id FROM label l JOIN account a ON a.account_pk=l.account_pk
            WHERE a.email=? AND l.kind=2 AND l.gmail_id NOT LIKE 'name:%'
            """, arguments: [account]) { result[row[0]] = row[1] }
        return result
    }

    private static func project(account: String, messages: [String], through: UInt64, intent: MailIntentStore, writer: MailWriter) async throws {
        for offset in stride(from: 0, to: messages.count, by: 20) {
            let batch = Array(messages[offset..<min(offset + 20, messages.count)])
            let values = try await intent.assertions(account: account, messages: batch)
            _ = try await writer.transact { db in
                try MailActionIndex.replace(account: account, messages: batch, assertions: values, through: messages.count <= 20 ? through : 0, rebuild: messages.count <= 20, in: db)
            }
        }
        if messages.count > 20 {
            _ = try await writer.transact { db in
                try MailActionIndex.rebuild(account: account, messages: messages, through: through, in: db)
            }
        }
    }
}

#endif
