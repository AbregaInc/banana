#if !BANANA_PUBLIC
import Foundation
import GRDB

struct MailStores: Sendable {

    let index: DatabasePool
    let blobs: DatabasePool
    let searchWriter: DatabaseQueue
    let searchReader: DatabaseQueue

    let displayCacheWriter = MailDisplayCacheWriter()
    let directories: MailDirectories

    static let attachedIndexName = "idx"
    static let attachedBlobsName = "blobs"

    static func open(_ directories: MailDirectories, migrations: MailMigrations) throws -> MailStores {
        MailMainQueueGuard.requireOffMainQueue("MailStores.open", store: nil)

        let index = try opening(.index) {
            try DatabasePool(path: directories.indexDatabase.path(percentEncoded: false), configuration: configuration(Settings.index))
        }
        try migrate(index, with: migrations.index, file: .index)

        let blobs = try opening(.blobs) {
            try DatabasePool(path: directories.blobsDatabase.path(percentEncoded: false), configuration: configuration(Settings.blobs))
        }
        try migrate(blobs, with: migrations.blobs, file: .blobs)

        let searchWriter = try opening(.search) {
            try DatabaseQueue(path: directories.searchDatabase.path(percentEncoded: false),
                              configuration: configuration(Settings.searchWriter))
        }
        try migrate(searchWriter, with: migrations.search, file: .search)

        let searchReader = try opening(.search) {
            try DatabaseQueue(
                path: directories.searchDatabase.path(percentEncoded: false),
                configuration: configuration(Settings.searchReader, attaching: [
                    Attachment(url: directories.indexDatabase, name: attachedIndexName,
                               cacheKiB: Settings.searchReaderIndexCacheKiB),
                    Attachment(url: directories.blobsDatabase, name: attachedBlobsName,
                               cacheKiB: Settings.searchReaderBlobsCacheKiB),
                ]))
        }

        return MailStores(index: index, blobs: blobs, searchWriter: searchWriter,
                          searchReader: searchReader, directories: directories)
    }

    func checkpointOversizedLogs() {
        MailMainQueueGuard.requireOffMainQueue("MailStores.checkpointOversizedLogs", store: nil)
        let writers: [(String, any DatabaseWriter)] = [
            (directories.indexDatabase.path(percentEncoded: false), index), (directories.blobsDatabase.path(percentEncoded: false), blobs),
            (directories.searchDatabase.path(percentEncoded: false), searchWriter),
        ]
        for (path, writer) in writers {
            var info = stat()
            guard stat(path + "-wal", &info) == 0, Int64(info.st_size) > MailKnobs.checkpointOverBytes else { continue }
            if (try? writer.writeWithoutTransaction({ try $0.checkpoint(.truncate) })) == nil {
                _ = try? writer.writeWithoutTransaction { try $0.checkpoint(.passive) }
            }
        }
    }

    static func openIndexForCounting(at url: URL) throws -> DatabaseQueue {
        MailMainQueueGuard.requireOffMainQueue("MailStores.openIndexForCounting", store: .index)
        return try opening(.index) {
            try DatabaseQueue(path: url.path(percentEncoded: false), configuration: configuration(Settings.indexCount))
        }
    }

    func withIndexSnapshot<T>(isolation: isolated (any Actor)? = #isolation,
                              _ body: (DatabaseSnapshot) async throws -> T) async throws -> T {
        let index = self.index
        let snapshot = try await Task.detached { try index.makeSnapshot() }.value
        let value: T
        do {
            value = try await body(snapshot)
        } catch {
            try? snapshot.close()
            throw error
        }
        try snapshot.close()
        return value
    }

    func openIntent() throws -> DatabaseQueue {
        try Self.openIntentQueue(at: directories.intentDatabase)
    }

    static func openIntentQueue(at url: URL) throws -> DatabaseQueue {
        MailMainQueueGuard.requireOffMainQueue("MailStores.openIntentQueue", store: .intent)

        return try opening(.intent) {
            let queue = try DatabaseQueue(path: url.path(percentEncoded: false), configuration: configuration(Settings.intent))
            try queue.writeWithoutTransaction { db in
                try makeDurable(db)
                let synchronous = try Int.fetchOne(db, sql: "PRAGMA synchronous")
                let fullfsync = try Int.fetchOne(db, sql: "PRAGMA fullfsync")
                guard synchronous == Pragmas.synchronousFull, fullfsync == 1 else {
                    throw MailStoreError.notDurable
                }
            }
            return queue
        }
    }

    private struct Settings {
        var label: String
        var file: MailStoreFile
        var qos: DispatchQoS
        var cacheKiB: Int
        var readers: Int?
        var readonly = false
        var incrementalAutoVacuum = false
        var fullSync = false
        var checkpointsItself = false

        static let index = Settings(label: "mail.index", file: .index, qos: .userInitiated, cacheKiB: 4096, readers: 2,
                                    checkpointsItself: true)
        static let blobs = Settings(label: "mail.blobs", file: .blobs, qos: .utility, cacheKiB: 2048, readers: 2,
                                    incrementalAutoVacuum: true)
        static let searchWriter = Settings(label: "mail.search.write", file: .search, qos: .utility, cacheKiB: 4096)
        static let searchReaderIndexCacheKiB = 3072
        static let searchReaderBlobsCacheKiB = 1024
        static let searchReader = Settings(label: "mail.search.read", file: .search, qos: .userInitiated,
                                           cacheKiB: 4096, readonly: true)
        static let indexCount = Settings(label: "mail.index.count", file: .index, qos: .utility, cacheKiB: 256,
                                         readonly: true)
        static let intent = Settings(label: "mail.intent", file: .intent, qos: .userInitiated, cacheKiB: 1024,
                                     fullSync: true, checkpointsItself: true)
    }

    private enum Pragmas {
        static let busyTimeoutMilliseconds = 2000
        static let synchronousFull = 2
    }

    private struct Attachment {
        var url: URL
        var name: String
        var cacheKiB: Int
    }

    private static func configuration(_ settings: Settings,
                                      attaching files: [Attachment] = []) -> Configuration {
        var configuration = Configuration()
        configuration.label = settings.label
        configuration.qos = settings.qos
        configuration.foreignKeysEnabled = false
        configuration.publicStatementArguments = false
        configuration.readonly = settings.readonly
        #if os(iOS)
        configuration.observesSuspensionNotifications = true
        #endif
        if let readers = settings.readers { configuration.maximumReaderCount = readers }
        if !settings.readonly { configuration.journalMode = .wal }

        configuration.prepareDatabase { db in
            if !db.configuration.readonly {
                if settings.incrementalAutoVacuum {
                    try db.execute(sql: "PRAGMA auto_vacuum = INCREMENTAL")
                }
                try db.execute(sql: "PRAGMA journal_mode = WAL")
            }
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            try db.execute(sql: "PRAGMA busy_timeout = \(Pragmas.busyTimeoutMilliseconds)")
            try db.execute(sql: "PRAGMA cache_size = -\(settings.cacheKiB)")
            if !db.configuration.readonly {
                if settings.checkpointsItself {
                    try db.execute(sql: "PRAGMA wal_autocheckpoint = 0")
                } else {
                    let pageBytes = try Int64.fetchOne(db, sql: "PRAGMA page_size") ?? 4096
                    try db.execute(sql: "PRAGMA wal_autocheckpoint = \(MailKnobs.checkpointOverBytes / max(512, pageBytes))")
                }
                try db.execute(sql: "PRAGMA journal_size_limit = \(MailKnobs.checkpointOverBytes)")
                if !settings.fullSync {
                    try db.execute(sql: "PRAGMA checkpoint_fullfsync = ON")
                }
            }
            if settings.fullSync {
                try makeDurable(db)
            }
            for file in files {
                try db.execute(sql: "ATTACH DATABASE ? AS \(file.name)", arguments: [file.url.path(percentEncoded: false)])
                try db.execute(sql: "PRAGMA \(file.name).cache_size = -\(file.cacheKiB)")
            }
            let file = settings.file
            db.trace(options: .statement) { _ in
                MailMainQueueGuard.requireOffMainQueue("a statement", store: file)
            }
        }
        return configuration
    }

    private static func makeDurable(_ db: Database) throws {
        try db.execute(sql: "PRAGMA synchronous = FULL")
        try db.execute(sql: "PRAGMA fullfsync = ON")
    }

    static func migrate(_ writer: some DatabaseWriter,
                        with migrator: DatabaseMigrator,
                        file: MailStoreFile) throws {
        try opening(file) {
            let superseded = try writer.read { try migrator.hasBeenSuperseded($0) }
            if superseded { throw MailStoreError.newerThanThisVersion(file) }
            try migrator.migrate(writer)
        }
    }

    private static func opening<T>(_ file: MailStoreFile, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as DatabaseError {
            throw MailStoreError.cannotOpen(file, code: error.resultCode)
        }
    }
}

struct MailMigrations {
    var index = DatabaseMigrator()
    var blobs = DatabaseMigrator()
    var search = DatabaseMigrator()
}

enum MailStoreFile: String, MailJournalCode {
    case index, blobs, search, intent
}

enum MailStoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case newerThanThisVersion(MailStoreFile)
    case notDurable
    case cannotOpen(MailStoreFile, code: ResultCode)

    var description: String {
        switch self {
        case .newerThanThisVersion(let file): return "MailStoreError.newerThanThisVersion(\(file.rawValue))"
        case .notDurable: return "MailStoreError.notDurable"
        case .cannotOpen(let file, let code): return "MailStoreError.cannotOpen(\(file.rawValue), \(code.rawValue))"
        }
    }
}

enum MailMainQueueGuard {

    enum Policy: Equatable, Sendable {
        case trap
        case reportAndContinue
    }

    static let defaultPolicy: Policy = {
        #if DEBUG
        return .trap
        #else
        return .reportAndContinue
        #endif
    }()

    private static let lock = NSLock()
    private static var override: ((StaticString) -> Void)?
    private static var policy = defaultPolicy
    private static var journal = MailJournal.silent
    private static var counts: [String: Int] = [:]

    static func requireOffMainQueue(_ what: StaticString, store: MailStoreFile?) {
        guard pthread_main_np() != 0 else { return }
        violated(what, store: store)
    }

    static func use(journal: MailJournal) {
        lock.lock(); defer { lock.unlock() }
        self.journal = journal
    }

    static func violationCount(_ what: StaticString, store: MailStoreFile?) -> Int {
        lock.lock(); defer { lock.unlock() }
        return counts[key(what, store)] ?? 0
    }

    private static func violated(_ what: StaticString, store: MailStoreFile?) {
        lock.lock()
        let replaced = override
        let current = policy
        lock.unlock()

        if let replaced { replaced(what); return }
        switch current {
        case .trap:
            dispatchPrecondition(condition: .notOnQueue(.main))
            preconditionFailure("mail's SQLite is not for the main thread (invariant 10): \(what)")
        case .reportAndContinue:
            record(what, store: store)
        }
    }

    private static func record(_ what: StaticString, store: MailStoreFile?) {
        lock.lock()
        let name = key(what, store)
        let seen = (counts[name] ?? 0) + 1
        counts[name] = seen
        let line = journal.line
        lock.unlock()

        guard seen == 1 else { return }
        var fields: [MailJournalField] = [.code("event", MailGuardViolation.onMainThread), .flag(what, true), .count("calls", seen)]
        if let store { fields.insert(.code("file", store), at: 0) }
        line(.store, fields)
    }

    private static func key(_ what: StaticString, _ store: MailStoreFile?) -> String {
        "\(what)|\(store?.rawValue ?? "")"
    }

    static func replaceForTesting(_ replacement: ((StaticString) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        override = replacement
    }

    static func setPolicyForTesting(_ policy: Policy, journal: MailJournal) {
        lock.lock(); defer { lock.unlock() }
        self.policy = policy
        self.journal = journal
        counts = [:]
    }

    static func resetForTesting() {
        lock.lock(); defer { lock.unlock() }
        override = nil
        policy = defaultPolicy
        journal = .silent
        counts = [:]
    }
}

enum MailGuardViolation: String, MailJournalCode {
    case onMainThread
}

#endif
