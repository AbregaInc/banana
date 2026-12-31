import Foundation
import GRDB
import os

final class LocalEditJournal: @unchecked Sendable {
    typealias Entry = LocalIntents.Entry

    nonisolated(unsafe) static var report: @Sendable (String) -> Void = { text in
        Logger(subsystem: "com.boris.banana", category: "space-sync").error("\(text, privacy: .public)")
    }

    let file: URL?
    private let queue: DatabaseQueue
    private let lock = NSLock()
    private var lastGen: Int64
    private let failed: @Sendable (String) -> Void

    static let noteSQL = """
        INSERT INTO edit (type, id, intent, gen) VALUES (?, ?, ?, ?)
        ON CONFLICT(type, id) DO UPDATE SET gen = excluded.gen,
            intent = CASE WHEN excluded.intent = 'offered' AND edit.intent <> 'offered' THEN edit.intent
                          ELSE excluded.intent END
        """
    static let idsSQL = "SELECT id FROM edit WHERE type = ?"
    static let resolveSQL = "DELETE FROM edit WHERE type = ? AND id = ? AND gen <= ?"
    static let entriesSQL = "SELECT type, id, intent, gen FROM edit"

    static func url(account: String, in directory: URL = AppSupport.directory) -> URL {
        RecordMirror.url(account: account, in: directory).deletingPathExtension().appendingPathExtension("edits.sqlite")
    }

    init(url: URL, failed: @escaping @Sendable (String) -> Void = { LocalEditJournal.report($0) }) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var marked = folder
        try? marked.setResourceValues(excluded)
        var config = GRDB.Configuration()
        config.journalMode = .wal
        #if os(iOS)
        config.observesSuspensionNotifications = true
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: folder.path(percentEncoded: false))
        #endif
        config.prepareDatabase { db in try db.execute(sql: "PRAGMA wal_autocheckpoint = 0") }
        let opened = try DatabaseQueue(path: url.path(percentEncoded: false), configuration: config)
        #if os(iOS)
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path(percentEncoded: false) + suffix
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: path)
            }
        }
        #endif
        try Self.migrator.migrate(opened)
        lastGen = try opened.read { try Int64.fetchOne($0, sql: "SELECT MAX(gen) FROM edit") } ?? 0
        try opened.writeWithoutTransaction { _ = try $0.cachedStatement(sql: Self.noteSQL) }
        queue = opened
        file = url
        self.failed = failed
    }

    init(failed: @escaping @Sendable (String) -> Void = { LocalEditJournal.report($0) }) throws {
        let opened = try DatabaseQueue()
        try Self.migrator.migrate(opened)
        queue = opened
        lastGen = 0
        file = nil
        self.failed = failed
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE edit (
                    type TEXT NOT NULL, id TEXT NOT NULL, intent TEXT NOT NULL, gen INTEGER NOT NULL,
                    PRIMARY KEY (type, id)) WITHOUT ROWID;
                """)
        }
        return migrator
    }

    @discardableResult
    func note(_ type: String, _ ids: [String], _ intent: LocalIntents.Intent) -> Int64? {
        guard !ids.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let gen = lastGen + 1
        do {
            try queue.write { db in
                let statement = try db.cachedStatement(sql: Self.noteSQL)
                for id in ids { try statement.execute(arguments: [type, id, intent.rawValue, gen]) }
            }
            lastGen = gen
            return gen
        } catch {
            failed("couldn't keep \(ids.count) \(type) edit(s) on disk: \(error)")
            return nil
        }
    }

    func entries() -> [String: [String: Entry]] {
        do {
            return try queue.read { db in
                var out: [String: [String: Entry]] = [:]
                for row in try Row.fetchAll(db, sql: Self.entriesSQL) {
                    guard let intent = LocalIntents.Intent(rawValue: row["intent"]) else { continue }
                    out[row["type"], default: [:]][row["id"]] = Entry(intent: intent, gen: row["gen"])
                }
                return out
            }
        } catch {
            failed("couldn't read the edits kept on disk: \(error)")
            return [:]
        }
    }

    func ids(type: String) -> Set<String> {
        do {
            return try queue.read { Set(try String.fetchAll($0, sql: Self.idsSQL, arguments: [type])) }
        } catch {
            failed("couldn't read the \(type) edits kept on disk: \(error)")
            return []
        }
    }

    func resolve(_ type: String, _ done: [String: Int64]) {
        guard !done.isEmpty else { return }
        do {
            try queue.write { db in
                let statement = try db.cachedStatement(sql: Self.resolveSQL)
                for (id, gen) in done { try statement.execute(arguments: [type, id, gen]) }
            }
            if file != nil { try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA wal_checkpoint(TRUNCATE)") } }
        } catch {
            failed("couldn't clear \(done.count) \(type) edit(s) that reached the outbox: \(error)")
        }
    }

    var count: Int { (try? queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM edit") }) ?? 0 }

    func close() { try? queue.close() }

    func queryPlan(_ sql: String, _ arguments: StatementArguments) throws -> String {
        try queue.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
                .map { $0["detail"] as String }.joined(separator: "\n")
        }
    }
}

extension LocalEditJournal {
    private static let opened = OpenJournals()

    static func shared(account: String, in directory: URL = AppSupport.directory) -> LocalEditJournal? {
        opened.journal(at: url(account: account, in: directory))
    }

    static func forBoundAccount(_ binding: SyncAccountBinding = .current) -> LocalEditJournal? {
        guard SpaceSyncFlag.isOn, BananaService.isAvailable,
              let account = binding.account else { return nil }
        return shared(account: account)
    }

    static func discard(account: String, in directory: URL = AppSupport.directory) {
        let target = url(account: account, in: directory)
        opened.close(at: target)
        for path in [target.path(percentEncoded: false), target.path(percentEncoded: false) + "-wal", target.path(percentEncoded: false) + "-shm", target.path(percentEncoded: false) + "-journal"] {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}

private final class OpenJournals: @unchecked Sendable {
    private let lock = NSLock()
    private var byPath: [String: LocalEditJournal] = [:]

    func journal(at url: URL) -> LocalEditJournal? {
        lock.lock()
        defer { lock.unlock() }
        if let open = byPath[url.path(percentEncoded: false)] { return open }
        do {
            let journal = try LocalEditJournal(url: url)
            byPath[url.path(percentEncoded: false)] = journal
            return journal
        } catch {
            LocalEditJournal.report("couldn't open the edits kept on disk: \(error)")
            return nil
        }
    }

    func close(at url: URL) {
        lock.lock()
        let open = byPath.removeValue(forKey: url.path(percentEncoded: false))
        lock.unlock()
        open?.close()
    }
}
