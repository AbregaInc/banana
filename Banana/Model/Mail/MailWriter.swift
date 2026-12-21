#if !BANANA_PUBLIC
import Foundation
import GRDB

protocol MailWriterWork: AnyObject {
    func absorb(_ next: MailWriterWork) -> Bool
    func writeIntent() throws
    func writeIndex(_ db: Database) throws -> MailStoreChange
    func failed(_ error: Error)
}

protocol MailWriterLog: AnyObject {
    func checkpointIfDue()
    func truncateCheckpoint()
}

struct MailStoreChange: Equatable, Sendable {
    var viewKeys: Set<String> = []
    var conversations: Set<MailConversationID> = []
    var labelsChanged = false
    var through: UInt64 = 0

    mutating func formUnion(_ other: MailStoreChange) {
        viewKeys.formUnion(other.viewKeys)
        conversations.formUnion(other.conversations)
        labelsChanged = labelsChanged || other.labelsChanged
        through = max(through, other.through)
    }
}

protocol MailChangeSink: AnyObject {
    func committed(_ change: MailStoreChange)
}

final class MailWriter: @unchecked Sendable {

    private let stores: MailStores
    private let sink: MailChangeSink?
    private let queue = DispatchQueue(label: "mail.writer", qos: .userInitiated)
    private let checkpointer: MailLogCheckpointer

    private enum Item {
        case work(MailWriterWork)
        case task(@Sendable () -> Void)
    }

    private let lock = NSLock()
    private var waiting: [Item] = []
    private var kept: [MailWriterLog] = []
    private var draining = false

    private static let queueKey = DispatchSpecificKey<Void>()

    init(stores: MailStores, sink: MailChangeSink?) {
        self.stores = stores
        self.sink = sink
        self.checkpointer = MailLogCheckpointer(
            logPath: stores.directories.indexDatabase.path(percentEncoded: false) + "-wal")
        queue.setSpecific(key: Self.queueKey, value: ())
    }

    var passiveCheckpointsRun: Int { checkpointer.passiveCheckpointsRun }

    static var isOnWriterQueue: Bool {
        DispatchQueue.getSpecific(key: queueKey) != nil
    }

    func keep(_ log: MailWriterLog) {
        lock.lock(); kept.append(log); lock.unlock()
    }

    private func keptLogs() -> [MailWriterLog] {
        lock.lock(); defer { lock.unlock() }
        return kept
    }

    func submit(_ work: MailWriterWork) {
        enqueue(.work(work))
    }

    func submit(task: @escaping @Sendable () -> Void) {
        enqueue(.task(task))
    }

    func perform<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            enqueue(.task {
                do { continuation.resume(returning: try body()) }
                catch { continuation.resume(throwing: error) }
            })
        }
    }

    func maintainSearchIndex(_ update: @escaping @Sendable (Database) throws -> Void) async throws {
        try await perform {
            defer { self.checkpoints() }
            try self.stores.index.write(update)
        }
    }

    func transact(_ body: @escaping (Database) throws -> MailStoreChange) async throws -> MailStoreChange {
        try await perform {
            defer { self.checkpoints() }
            let change = try self.stores.index.write(body)
            self.sink?.committed(change)
            return change
        }
    }

    func transactValue<T: Sendable>(_ body: @escaping (Database) throws -> (T, MailStoreChange)) async throws -> T {
        try await perform {
            defer { self.checkpoints() }
            let (value, change) = try self.stores.index.write(body)
            self.sink?.committed(change)
            return value
        }
    }

    func truncateCheckpoint() async {
        _ = try? await perform { [self] in
            _ = checkpointer.truncate(on: stores.index)
            for log in keptLogs() { log.truncateCheckpoint() }
        }
    }

    private func enqueue(_ item: Item) {
        lock.lock()
        waiting.append(item)
        let start = !draining
        draining = true
        lock.unlock()
        if start { queue.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            lock.lock()
            let items = waiting
            waiting = []
            if items.isEmpty { draining = false }
            lock.unlock()
            if items.isEmpty { return }
            process(items)
        }
    }

    private func process(_ items: [Item]) {
        var pieces: [MailWriterWork] = []
        for item in items {
            switch item {
            case .work(let piece):
                pieces.append(piece)
            case .task(let task):
                run(pieces); pieces = []
                task()
            }
        }
        run(pieces)
    }

    private func run(_ pieces: [MailWriterWork]) {
        guard var head = pieces.first else { return }
        for next in pieces.dropFirst() {
            if head.absorb(next) { continue }
            commit(head)
            head = next
        }
        commit(head)
    }

    private func commit(_ piece: MailWriterWork) {
        defer { checkpoints() }

        do {
            try piece.writeIntent()
        } catch {
            piece.failed(error)
            return
        }

        let change: MailStoreChange
        do {
            change = try stores.index.write { db in try piece.writeIndex(db) }
        } catch {
            piece.failed(error)
            return
        }
        sink?.committed(change)
    }

    private func checkpoints() {
        checkpointer.afterPiece(on: stores.index)
        for log in keptLogs() { log.checkpointIfDue() }
    }
}

enum MailCheckpointRule {
    static func isDue(logBytes: Int64,
                      limit: Int64 = MailKnobs.checkpointOverBytes,
                      standing: Int64) -> Bool {
        logBytes > max(limit, standing)
    }

    static func clamped(standing: Int64, logBytes: Int64) -> Int64 {
        min(standing, logBytes)
    }
}

final class MailLogCheckpointer {

    private let logPath: String
    private let limit: Int64
    private var standing: Int64 = 0

    private(set) var passiveCheckpointsRun = 0

    init(logPath: String, limit: Int64 = MailKnobs.checkpointOverBytes) {
        self.logPath = logPath
        self.limit = limit
    }

    func afterPiece(on writer: any DatabaseWriter) {
        let bytes = Self.fileSize(logPath)
        standing = MailCheckpointRule.clamped(standing: standing, logBytes: bytes)
        guard MailCheckpointRule.isDue(logBytes: bytes, limit: limit, standing: standing) else { return }

        passiveCheckpointsRun += 1
        guard let counts = try? writer.writeWithoutTransaction({ try $0.checkpoint(.passive) }) else { return }
        if counts.walFrameCount == counts.checkpointedFrameCount { standing = bytes }
    }

    @discardableResult
    func truncate(on writer: any DatabaseWriter) -> Bool {
        guard (try? writer.writeWithoutTransaction({ try $0.checkpoint(.truncate) })) != nil else { return false }
        didTruncate()
        return true
    }

    func didTruncate() {
        standing = 0
    }

    private static func fileSize(_ path: String) -> Int64 {
        var info = stat()
        guard stat(path, &info) == 0 else { return 0 }
        return Int64(info.st_size)
    }
}

#endif
