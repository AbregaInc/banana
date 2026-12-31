#if !BANANA_PUBLIC
import Darwin
import Foundation
import GRDB
import MailTantivy
import UniformTypeIdentifiers

actor MailRankedIndex {
    static let commitBatch = 1_024
    private static let queryChunk = 256
    private static let recentCommitWindow = 8

    private final class ReaderState: @unchecked Sendable {
        private let lock = NSLock()
        private var engine: TantivyIndex?
        private var revision: UInt64 = 0
        private var commitGeneration: UInt64 = 0
        private var recentCommits: [(generation: UInt64, ids: Set<Int64>)] = []

        var isReady: Bool {
            lock.withLock { engine != nil }
        }

        func snapshot() -> (engine: TantivyIndex, revision: UInt64, commitGeneration: UInt64)? {
            lock.withLock {
                guard let engine else { return nil }
                return (engine, revision, commitGeneration)
            }
        }

        func publish(_ engine: TantivyIndex?) {
            lock.withLock {
                self.engine = engine
                revision &+= 1
                commitGeneration &+= 1
                recentCommits.removeAll(keepingCapacity: true)
            }
        }

        func recordCommit(_ ids: [Int64]) {
            guard !ids.isEmpty else { return }
            lock.withLock {
                commitGeneration &+= 1
                recentCommits.append((commitGeneration, Set(ids)))
                if recentCommits.count > MailRankedIndex.recentCommitWindow {
                    recentCommits.removeFirst(recentCommits.count - MailRankedIndex.recentCommitWindow)
                }
            }
        }

        func committedSince(_ generation: UInt64) -> Set<Int64>? {
            lock.withLock {
                if commitGeneration == generation { return [] }
                let delta = commitGeneration &- generation
                guard delta <= UInt64(recentCommits.count) else { return nil }
                var combined = Set<Int64>()
                for entry in recentCommits where entry.generation > generation {
                    combined.formUnion(entry.ids)
                }
                return combined
            }
        }

        func isCurrent(_ ticket: UInt64) -> Bool {
            lock.withLock { engine != nil && revision == ticket }
        }
    }

    private let stores: MailStores
    private let writer: MailWriter
    private let pause: @Sendable (TimeInterval) -> TimeInterval?
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let writeQueue = DispatchQueue(label: "mail.ranked.writer", qos: .utility)
    private let readerState = ReaderState()
    private var engine: TantivyIndex?
    private var lease: FileHandle?
    private var working = false
    private var releaseWhenIdle = false
    private var activeEpoch: String?
    private var indexedState: [Int64: IndexedFingerprint] = [:]
    private var indexedStateLoaded = false
    private static let buildCommitInterval = 4_096
    var ready: Bool { readerState.isReady }

    struct IndexedFingerprint: Equatable, Sendable {
        let headers: UInt64
        let body: UInt64
        let files: UInt64
        let attachments: UInt64

        static func of(_ doc: Document) -> IndexedFingerprint {
            let headerText = doc.subject + "\0" + doc.sender + "\0" + doc.recipients + "\0" + doc.snippet + "\0" + String(doc.account)
            return IndexedFingerprint(
                headers: Self.hash(headerText),
                body: Self.hash(doc.body),
                files: Self.hash(doc.files.joined(separator: "\0")),
                attachments: Self.hash(doc.attachments)
            )
        }

        func needsDelete(replacing previous: IndexedFingerprint) -> Bool {
            (previous.headers != 0 && previous.headers != headers)
                || (previous.body != 0 && previous.body != body)
                || (previous.files != 0 && previous.files != files)
                || (previous.attachments != 0 && previous.attachments != attachments)
        }

        static func hash(_ text: String) -> UInt64 {
            guard !text.isEmpty else { return 0 }
            var value: UInt64 = 14_695_981_039_346_656_037
            for byte in text.utf8 {
                value ^= UInt64(byte)
                value &*= 1_099_511_628_211
            }
            return value == 0 ? 1 : value
        }
    }

    private static let stateMagic: UInt32 = 0x4D52_5331

    private static func loadIndexedState(from url: URL, epoch: String) -> [Int64: IndexedFingerprint]? {
        guard let data = try? Data(contentsOf: url), data.count >= 16 else { return nil }
        let expectedEpoch = IndexedFingerprint.hash(epoch)
        return data.withUnsafeBytes { raw -> [Int64: IndexedFingerprint]? in
            guard raw.count >= 16 else { return nil }
            let magic = raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            let count = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
            let storedEpoch = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
            guard magic == stateMagic, storedEpoch == expectedEpoch, raw.count == 16 + count * 40 else { return nil }
            var result: [Int64: IndexedFingerprint] = [:]
            result.reserveCapacity(count)
            var offset = 16
            for _ in 0..<count {
                let id = raw.loadUnaligned(fromByteOffset: offset, as: Int64.self)
                let headers = raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)
                let body = raw.loadUnaligned(fromByteOffset: offset + 16, as: UInt64.self)
                let files = raw.loadUnaligned(fromByteOffset: offset + 24, as: UInt64.self)
                let attachments = raw.loadUnaligned(fromByteOffset: offset + 32, as: UInt64.self)
                result[id] = IndexedFingerprint(headers: headers, body: body, files: files, attachments: attachments)
                offset += 40
            }
            return result
        }
    }

    private static func saveIndexedState(_ state: [Int64: IndexedFingerprint], to url: URL, epoch: String) {
        var data = Data(count: 16 + state.count * 40)
        let epochHash = IndexedFingerprint.hash(epoch)
        data.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: stateMagic, toByteOffset: 0, as: UInt32.self)
            raw.storeBytes(of: UInt32(state.count), toByteOffset: 4, as: UInt32.self)
            raw.storeBytes(of: epochHash, toByteOffset: 8, as: UInt64.self)
            var offset = 16
            for (id, fp) in state {
                raw.storeBytes(of: id, toByteOffset: offset, as: Int64.self)
                raw.storeBytes(of: fp.headers, toByteOffset: offset + 8, as: UInt64.self)
                raw.storeBytes(of: fp.body, toByteOffset: offset + 16, as: UInt64.self)
                raw.storeBytes(of: fp.files, toByteOffset: offset + 24, as: UInt64.self)
                raw.storeBytes(of: fp.attachments, toByteOffset: offset + 32, as: UInt64.self)
                offset += 40
            }
        }
        try? data.write(to: url, options: .atomic)
    }

    func releaseForBackground() {
        if working {
            releaseWhenIdle = true
            return
        }
        engine = nil
        readerState.publish(nil)
        lease = nil
    }
    private static let fields = ["subject", "sender", "recipients", "snippet", "body", "filename", "attachments"]
    init(_ stores: MailStores, writer: MailWriter? = nil,
         pace: @escaping @Sendable () -> MailWorkPace = { .full },
         pause: (@Sendable (TimeInterval) -> TimeInterval?)? = nil,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.stores = stores
        self.writer = writer ?? MailWriter(stores: stores, sink: nil)
        self.pause = pause ?? { work in pace().pause(afterWorking: work) }
        self.sleep = sleep
    }

    struct Document: Sendable {
        let id, account, date: Int64
        let subject, sender, recipients, snippet, body: String
        let files: [String]
        var attachments = ""

        var native: TantivyDocumentFields {
            var fields = [
                DocumentField(name: "id", value: .u64(UInt64(id))),
                DocumentField(name: "account", value: .u64(UInt64(account))),
            ]
            for (name, value) in zip(
                MailRankedIndex.fields, [subject, sender, recipients, snippet, body, files.joined(separator: " "), attachments])
            {
                fields.append(DocumentField(name: name, value: .text(value)))
            }
            return TantivyDocumentFields(fields: fields)
        }
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }
    static func words(_ text: String) -> [String] {
        folded(text).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    private static func open(_ path: URL) throws -> TantivyIndex {
        let schema = TantivySchemaBuilder()
        for field in ["id", "account"] {
            schema.addU64Field(
                name: field,
                options: NumericFieldOptions(indexed: true, stored: false, fast: field == "id", fieldnorms: false))
        }
        for field in fields {
            schema.addTextField(
                name: field,
                options: TextFieldOptions(
                    tokenizer: ["sender", "recipients", "filename"].contains(field) ? .default : .enStem,
                    record: .withFreqs, stored: false, fast: false, fieldnorms: field != "attachments"))
        }
        return try TantivyIndex.newWithSchema(path: path.path(percentEncoded: false), schemaBuilder: schema)
    }

    private func lock(_ directory: URL) throws {
        guard lease == nil else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = Darwin.open(directory.appending(path: "owner.lock").path(percentEncoded: false), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EWOULDBLOCK) }
        lease = handle
    }

    private static func documents(_ db: Database, where condition: String, _ arguments: StatementArguments) throws
        -> [Document]
    {
        try Row.fetchAll(
            db,
            sql: """
                SELECT m.msg_pk,m.account_pk,coalesce(m.internal_date,0),h.subject,h.sender,h.recipients,h.snippet,
                  CASE WHEN m.fts_state=2 THEN p.text END,
                  (SELECT json_group_object(x.part_id,x.filename) FROM blobs.attachment x WHERE x.account=a.email AND x.gmail_id=m.gmail_id
                   AND x.inline=0 AND length(x.filename)>0),c.structure,at.text
                FROM idx.message m JOIN idx.account a ON a.account_pk=m.account_pk
                JOIN idx.mail_header_search h ON h.rowid=m.msg_pk
                LEFT JOIN blobs.content c ON c.account=a.email AND c.gmail_id=m.gmail_id
                LEFT JOIN blobs.prepared p ON p.account=a.email AND p.gmail_id=m.gmail_id
                LEFT JOIN blobs.attachment_text at ON at.account=a.email AND at.gmail_id=m.gmail_id
                WHERE \(condition)
                """, arguments: arguments
        ).map { row in
            let blob: Data? = row[7]
            let text = blob.flatMap { try? MailBlobCodec.decode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
            struct FileList: Decodable {
                struct File: Decodable {
                    let partID, name: String
                    let isInline: Bool
                }
                let attachments: [File]
            }
            let structure: Data? = row[9]
            let original = structure.flatMap {
                try? JSONDecoder().decode(FileList.self, from: MailBlobCodec.decode($0))
            }
            let names: String = row[8]
            var parts = try JSONDecoder().decode([String: String].self, from: Data(names.utf8))
            for file in original?.attachments ?? [] {
                parts[file.partID] = file.isInline || file.name.isEmpty ? nil : file.name
            }
            let attached: Data? = row[10]
            var document = Document(
                id: row[0], account: row[1], date: row[2], subject: row[3] ?? "", sender: row[4] ?? "",
                recipients: row[5] ?? "", snippet: row[6] ?? "", body: String(text.prefix(16_000)),
                files: Array(Set(parts.values)).sorted())
            document.attachments = attached.flatMap { try? MailBlobCodec.decode($0) }
                .map { String(String(decoding: $0, as: UTF8.self).prefix(MailCloudText.charactersMost)) } ?? ""
            return document
        }
    }

    private static func hints(_ docs: [Document], in db: Database) throws {
        let insert = try db.cachedStatement(
            sql: "INSERT INTO ranked_hint(msg,kind,term,account,date) VALUES(?,?,?,?,?)")
        for doc in docs {
            for (kind, terms) in [(0, Set(words(doc.sender))), (1, Set(doc.files.map(folded)))] {
                for term in terms { try insert.execute(arguments: [doc.id, kind, term, doc.account, doc.date]) }
            }
        }
    }

    private func rest(after start: ContinuousClock.Instant) async throws -> Bool {
        let elapsed = start.duration(to: .now).components
        let seconds = max(0, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        guard let wait = pause(seconds) else { return false }
        if wait > 0 { try await sleep(wait) }
        return true
    }

    private func onWriteQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            writeQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private var rankedDirectory: URL {
        stores.directories.cache.appending(path: "RankedMail.noindex", directoryHint: .isDirectory)
    }

    private var indexedStateURL: URL {
        rankedDirectory.appending(path: "indexed-state.bin")
    }

    private var buildProgressURL: URL {
        rankedDirectory.appending(path: "progress")
    }

    private static func loadBuildCursor(from url: URL, epoch: String) -> Int64? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", maxSplits: 1)
        guard lines.count == 2, String(lines[0]) == epoch, let cursor = Int64(lines[1]), cursor >= 0 else { return nil }
        return cursor
    }

    private static func saveBuildCursor(_ cursor: Int64, epoch: String, to url: URL) {
        try? Data("\(epoch)\n\(cursor)".utf8).write(to: url, options: .atomic)
    }

    private func openOrBuild() async throws -> Bool {
        let directory = rankedDirectory
        try lock(directory)
        let path = directory.appending(path: "v3", directoryHint: .isDirectory)
        let retired = ["v1", "v2"].map { directory.appending(path: $0, directoryHint: .isDirectory) }
        let marker = directory.appending(path: "complete")
        let progressFile = buildProgressURL
        let stateFile = indexedStateURL
        let epoch = try await stores.searchReader.read { db in
            guard
                let value = try String.fetchOne(
                    db,
                    sql:
                        "SELECT idx.ranked_epoch.id || blobs.ranked_epoch.id FROM idx.ranked_epoch,blobs.ranked_epoch")
            else { throw CocoaError(.fileReadCorruptFile) }
            return "3:" + value
        }
        activeEpoch = epoch
        let fm = FileManager.default
        if (try? String(contentsOf: marker, encoding: .utf8)) == epoch,
            fm.fileExists(atPath: path.appending(path: "meta.json").path(percentEncoded: false)),
            let existing = try? await onWriteQueue({ try Self.open(path) })
        {
            if let loaded = Self.loadIndexedState(from: stateFile, epoch: epoch) {
                indexedState = loaded
                indexedStateLoaded = true
            } else {
                indexedState = [:]
                indexedStateLoaded = false
            }
            engine = existing
            readerState.publish(existing)
            return true
        }
        guard pause(0) != nil else { return false }
        if fm.fileExists(atPath: marker.path(percentEncoded: false)) { try fm.removeItem(at: marker) }
        for old in retired where fm.fileExists(atPath: old.path(percentEncoded: false)) { try fm.removeItem(at: old) }

        let index: TantivyIndex
        var cursor: Int64
        if let savedCursor = Self.loadBuildCursor(from: progressFile, epoch: epoch),
           fm.fileExists(atPath: path.appending(path: "meta.json").path(percentEncoded: false)),
           let resumed = try? await onWriteQueue({ try Self.open(path) })
        {
            index = resumed
            cursor = savedCursor
            indexedState = Self.loadIndexedState(from: stateFile, epoch: epoch) ?? [:]
            indexedStateLoaded = true
        } else {
            if fm.fileExists(atPath: progressFile.path(percentEncoded: false)) { try? fm.removeItem(at: progressFile) }
            if fm.fileExists(atPath: stateFile.path(percentEncoded: false)) { try? fm.removeItem(at: stateFile) }
            if fm.fileExists(atPath: path.path(percentEncoded: false)) { try fm.removeItem(at: path) }
            index = try await onWriteQueue { try Self.open(path) }
            try await writer.maintainSearchIndex {
                try $0.execute(sql: "DELETE FROM ranked_dirty; DELETE FROM ranked_hint")
            }
            try await stores.blobs.write { try $0.execute(sql: "DELETE FROM ranked_blob_dirty") }
            cursor = 0
            indexedState = [:]
            indexedStateLoaded = true
        }

        var uncommitted = 0
        while true {
            try Task.checkCancellation()
            guard pause(0) != nil else {
                if uncommitted > 0 {
                    try await onWriteQueue { try index.commit() }
                    Self.saveBuildCursor(cursor, epoch: epoch, to: progressFile)
                    Self.saveIndexedState(indexedState, to: stateFile, epoch: epoch)
                }
                return false
            }
            let start = ContinuousClock.now
            let after = cursor
            let batch = try await stores.searchReader.read {
                try Self.documents($0, where: "m.msg_pk>? ORDER BY m.msg_pk LIMIT 256", [after])
            }
            guard let last = batch.last else { break }
            try await onWriteQueue { try index.indexDocs(docs: batch.map(\.native)) }
            try await writer.maintainSearchIndex { try Self.hints(batch, in: $0) }
            for doc in batch {
                indexedState[doc.id] = IndexedFingerprint.of(doc)
            }
            cursor = last.id
            uncommitted += batch.count
            if uncommitted >= Self.buildCommitInterval {
                try await onWriteQueue { try index.commit() }
                Self.saveBuildCursor(cursor, epoch: epoch, to: progressFile)
                Self.saveIndexedState(indexedState, to: stateFile, epoch: epoch)
                uncommitted = 0
            }
            guard try await rest(after: start) else {
                if uncommitted > 0 {
                    try await onWriteQueue { try index.commit() }
                    Self.saveBuildCursor(cursor, epoch: epoch, to: progressFile)
                    Self.saveIndexedState(indexedState, to: stateFile, epoch: epoch)
                }
                return false
            }
        }
        try await onWriteQueue { try index.commit() }
        try? fm.removeItem(at: progressFile)
        Self.saveIndexedState(indexedState, to: stateFile, epoch: epoch)
        try Data(epoch.utf8).write(to: marker, options: .atomic)
        engine = index
        readerState.publish(index)
        return true
    }

    private struct Change: Sendable {
        let msg: Int64?
        let account, gmailID: String?
        let version: Data
    }

    private enum BatchOutcome { case more, done, paused }

    private func updateBatch(_ index: TantivyIndex) async throws -> BatchOutcome {
        guard pause(0) != nil else { return .paused }
        let start = ContinuousClock.now
        let changes = try await stores.searchReader.read { db in
            let headers = try Row.fetchAll(db, sql: "SELECT msg,version FROM idx.ranked_dirty LIMIT ?", arguments: [Self.commitBatch]).map {
                Change(msg: $0[0], account: nil, gmailID: nil, version: $0[1])
            }
            let remaining = max(0, Self.commitBatch - headers.count)
            let blobs: [Change] = remaining == 0 ? [] : try Row.fetchAll(
                db,
                sql: """
                    SELECT m.msg_pk,b.account,b.gmail_id,b.version FROM
                    (SELECT * FROM blobs.ranked_blob_dirty LIMIT ?) b
                    LEFT JOIN idx.account a ON a.email=b.account
                    LEFT JOIN idx.message m ON m.account_pk=a.account_pk AND m.gmail_id=b.gmail_id
                    """, arguments: [remaining]
            ).map { Change(msg: $0[0], account: $0[1], gmailID: $0[2], version: $0[3]) }
            return headers + blobs
        }
        guard !changes.isEmpty else { return .done }
        let ids = Set(changes.compactMap(\.msg)).sorted()
        var docs: [Document] = []
        var mutatedIndex = false
        var nextStateUpdates: [(Int64, IndexedFingerprint?)] = []
        if !ids.isEmpty {
            let stateLoaded = indexedStateLoaded
            for offset in stride(from: 0, to: ids.count, by: Self.queryChunk) {
                try Task.checkCancellation()
                let chunk = Array(ids[offset..<min(offset + Self.queryChunk, ids.count)])
                let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
                let fetched = try await stores.searchReader.read {
                    try Self.documents($0, where: "m.msg_pk IN (\(placeholders))", StatementArguments(chunk))
                }
                let byID = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
                var deleteCheckIDs: [Int64] = []
                var deleteDirectIDs: [Int64] = []
                var toIndex: [Document] = []
                for id in chunk {
                    if let doc = byID[id] {
                        let next = IndexedFingerprint.of(doc)
                        if let previous = indexedState[id] {
                            if previous == next { continue }
                            if next.needsDelete(replacing: previous) {
                                deleteDirectIDs.append(id)
                            }
                            toIndex.append(doc)
                            nextStateUpdates.append((id, next))
                        } else {
                            if !stateLoaded {
                                deleteCheckIDs.append(id)
                            }
                            toIndex.append(doc)
                            nextStateUpdates.append((id, next))
                        }
                    } else {
                        if indexedState[id] != nil {
                            deleteDirectIDs.append(id)
                            nextStateUpdates.append((id, nil))
                        } else if !stateLoaded {
                            deleteCheckIDs.append(id)
                        }
                    }
                }
                if !deleteDirectIDs.isEmpty || !deleteCheckIDs.isEmpty || !toIndex.isEmpty {
                    mutatedIndex = true
                    try await onWriteQueue {
                        for id in deleteDirectIDs {
                            let field = DocumentField(name: "id", value: .u64(UInt64(id)))
                            try index.deleteDoc(id: field)
                        }
                        for id in deleteCheckIDs {
                            let field = DocumentField(name: "id", value: .u64(UInt64(id)))
                            if try index.docExists(id: field) { try index.deleteDoc(id: field) }
                        }
                        if !toIndex.isEmpty {
                            try index.indexDocs(docs: toIndex.map(\.native))
                        }
                    }
                }
                if !fetched.isEmpty {
                    docs.append(contentsOf: fetched)
                }
            }
            if mutatedIndex {
                try await onWriteQueue { try index.commit() }
                for (id, fp) in nextStateUpdates {
                    indexedState[id] = fp
                }
                if let epoch = activeEpoch {
                    Self.saveIndexedState(indexedState, to: indexedStateURL, epoch: epoch)
                }
                readerState.recordCommit(ids)
            }
            try await writer.maintainSearchIndex { [docs] db in
                for offset in stride(from: 0, to: ids.count, by: Self.queryChunk) {
                    let chunk = Array(ids[offset..<min(offset + Self.queryChunk, ids.count)])
                    let placeholders = chunk.map { _ in "?" }.joined(separator: ",")
                    try db.execute(
                        sql: "DELETE FROM ranked_hint WHERE msg IN (\(placeholders))", arguments: StatementArguments(chunk))
                }
                try Self.hints(docs, in: db)
                for change in changes where change.account == nil {
                    try db.execute(
                        sql: "DELETE FROM ranked_dirty WHERE msg=? AND version=?",
                        arguments: [change.msg, change.version])
                }
            }
        }
        if changes.contains(where: { $0.account != nil }) {
            try await stores.blobs.write { db in
                for change in changes where change.account != nil {
                    try db.execute(
                        sql: "DELETE FROM ranked_blob_dirty WHERE account=? AND gmail_id=? AND version=?",
                        arguments: [change.account, change.gmailID, change.version])
                }
            }
        }
        guard try await rest(after: start) else { return .paused }
        return .more
    }

    @discardableResult
    func synchronize() async throws -> Bool {
        guard !working else { return ready }
        working = true
        defer {
            working = false
            if releaseWhenIdle {
                releaseWhenIdle = false
                engine = nil
                readerState.publish(nil)
                lease = nil
            }
        }
        do {
            if engine == nil {
                guard try await openOrBuild() else { return false }
            }
            guard let engine else { return false }
            while true {
                switch try await updateBatch(engine) {
                case .more:
                    try Task.checkCancellation()
                case .done:
                    return true
                case .paused:
                    return false
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            engine = nil
            readerState.publish(nil)
            throw error
        }
    }

    private static func hasDirty(_ db: Database) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql:
                "SELECT EXISTS(SELECT 1 FROM idx.ranked_dirty) OR EXISTS(SELECT 1 FROM blobs.ranked_blob_dirty)"
        ) == true
    }

    static func dirtyQueryStatements(_ ids: [Int64]) -> [(sql: String, arguments: StatementArguments)] {
        guard !ids.isEmpty else { return [] }
        let placeholders = ids.map { _ in "?" }.joined(separator: ",")
        let args = StatementArguments(ids)
        return [
            ("SELECT msg FROM idx.ranked_dirty WHERE msg IN (\(placeholders))", args),
            (
                """
                SELECT m.msg_pk FROM idx.message m
                CROSS JOIN idx.account a ON a.account_pk=m.account_pk
                CROSS JOIN blobs.ranked_blob_dirty b ON b.account=a.email AND b.gmail_id=m.gmail_id
                WHERE m.msg_pk IN (\(placeholders))
                """, args
            ),
        ]
    }

    static func dirtyMessageIDs(_ ids: [Int64], in db: Database) throws -> Set<Int64> {
        guard !ids.isEmpty else { return [] }
        var dirty = Set<Int64>()
        for offset in stride(from: 0, to: ids.count, by: Self.queryChunk) {
            let chunk = Array(ids[offset..<min(offset + Self.queryChunk, ids.count)])
            for statement in dirtyQueryStatements(chunk) {
                dirty.formUnion(try Int64.fetchAll(db, sql: statement.sql, arguments: statement.arguments))
            }
        }
        return dirty
    }

    struct Page: Sendable {
        var ids: [Int64] = []
        var rows: [IndexRow] = []
        var offset = 0
        var needsSync = false
        var remaining: Int { ids.count - offset }
    }

    nonisolated func top(_ text: String, allowed: Set<String>) async throws -> [IndexRow]? {
        guard let result = try await page(text, allowed: allowed, before: nil, limit: 50), !result.needsSync else {
            return nil
        }
        return result.rows
    }

    nonisolated func page(_ text: String, allowed grants: Set<String>, before: MailOrderKey?, limit: Int) async throws -> Page? {
        try await rankedPage(text, allowed: grants, before: before, limit: limit, additionalCandidates: 0)
    }

    private nonisolated func rankedPage(
        _ text: String, allowed grants: Set<String>, before: MailOrderKey?, limit: Int, additionalCandidates: Int
    ) async throws -> Page? {
        let allowed = Set(grants.map { $0.lowercased() })
        let tokens = Self.words(text)
        guard !allowed.isEmpty, !tokens.isEmpty else { return Page() }
        guard let snapshot = readerState.snapshot() else { return nil }
        let engine = snapshot.engine
        let marks = allowed.map { _ in "?" }.joined(separator: ",")
        let scoped = try await stores.searchReader.read { db -> (ids: [Int64], all: Bool) in
            let rows = try Row.fetchAll(db, sql: "SELECT account_pk,email FROM idx.account")
            let ids: [Int64] = rows.compactMap { allowed.contains($0[1] as String) ? $0[0] : nil }
            return (ids, ids.count == rows.count)
        }
        let accounts = scoped.ids
        guard !accounts.isEmpty else { return Page() }
        try Task.checkCancellation()
        let basic = tokens.joined(separator: " ")
        let together = tokens.joined(separator: " AND ")
        var clauses = ["(\(basic))", "(\(together))"]
        if tokens.count <= 2 {
            for field in ["subject", "sender", "snippet"] {
                clauses.append("(" + tokens.map { field + ":" + $0 }.joined(separator: " AND ") + ")")
            }
        }
        let access = accounts.map { "account:\($0)" }.joined(separator: " OR ")
        let expression = (scoped.all ? "" : "(\(access))^0 AND ") + "(" + clauses.joined(separator: " OR ") + ")"
        let query = TantivySearchQuery(
            queryStr: expression, defaultFields: Self.fields.filter { $0 != "attachments" }, fuzzyFields: [], topDocLimit: UInt32(200 + additionalCandidates), topDocOffset: 0)
        func matches(_ query: TantivySearchQuery) throws -> [Int64] {
            try engine.searchDocIds(query: query, idField: "id")
                .sorted { $0.score == $1.score ? $0.docId < $1.docId : $0.score > $1.score }
                .map { Int64($0.docId) }
        }
        let candidates = try matches(query)
        let fileSlots = tokens.last.flatMap { UTType(filenameExtension: $0) }?.isDeclared == true ? 3 : 1
        var fileMatches: [Int64] = []
        if tokens.count > 1 {
            let filename = tokens.map { "filename:" + $0 }.joined(separator: " AND ")
            let fileQuery = TantivySearchQuery(
                queryStr: (scoped.all ? "" : "(\(access))^0 AND ") + "(" + filename + ")",
                defaultFields: ["filename"], fuzzyFields: [], topDocLimit: UInt32(50 + additionalCandidates), topDocOffset: 0)
            fileMatches = try matches(fileQuery)
        }
        let fileIDs = fileMatches
        let attachQuery = TantivySearchQuery(
            queryStr: (scoped.all ? "" : "(\(access))^0 AND ") + "(" + tokens.map { "attachments:" + $0 }.joined(separator: " AND ") + ")",
            defaultFields: ["attachments"], fuzzyFields: [], topDocLimit: UInt32(50 + additionalCandidates), topDocOffset: 0)
        let attachIDs = try matches(attachQuery)
        try Task.checkCancellation()
        let readerState = self.readerState
        let page: Page? = try await stores.searchReader.read { db in
            let needsSync = try Self.hasDirty(db)
            let sender = tokens.count == 1
            let term = sender ? tokens[0] : Self.folded(text.trimmingCharacters(in: .whitespacesAndNewlines))
            var hints: [(Int64, Int64)] = []
            for account in accounts {
                hints += try Row.fetchAll(
                    db,
                    sql:
                        "SELECT h.msg,h.date FROM idx.ranked_hint h CROSS JOIN idx.message m ON m.msg_pk=h.msg CROSS JOIN idx.thread t ON t.thread_pk=m.thread_pk WHERE h.kind=? AND h.term=? AND h.account=? AND t.last_date>0 ORDER BY h.date DESC,h.msg DESC LIMIT 40",
                    arguments: [sender ? 0 : 1, term, account]
                ).map { ($0[0], $0[1]) }
            }
            let hintIDs = hints.sorted { ($0.1, $0.0) > ($1.1, $1.0) }.map(\.0)
            let ids = Array(Set(candidates + hintIDs + fileIDs + attachIDs))
            guard !ids.isEmpty else { return Page(needsSync: needsSync) }
            var dirty = needsSync ? try Self.dirtyMessageIDs(ids, in: db) : Set<Int64>()
            guard let committed = readerState.committedSince(snapshot.commitGeneration) else { return nil }
            dirty.formUnion(committed)
            let cleanIDs = dirty.isEmpty ? ids : ids.filter { !dirty.contains($0) }
            guard !cleanIDs.isEmpty else { return Page(needsSync: needsSync) }
            var args = StatementArguments(cleanIDs)
            args += StatementArguments(allowed.sorted())
            let membership = try Row.fetchAll(
                db,
                sql: """
                    SELECT m.msg_pk,t.thread_pk FROM idx.message m CROSS JOIN idx.thread t ON t.thread_pk=m.thread_pk
                    CROSS JOIN idx.account a ON a.account_pk=t.account_pk
                    WHERE m.msg_pk IN (\(cleanIDs.map { _ in "?" }.joined(separator:","))) AND a.email IN (\(marks)) AND t.last_date>0
                    """, arguments: args)
            var byMessage: [Int64: Int64] = [:]
            for row in membership { byMessage[row[0]] = row[1] }
            var seen = Set<Int64>()
            var result: [Int64] = []
            func append(_ keys: [Int64], count: Int) {
                var added = 0
                for id in keys {
                    guard let thread = byMessage[id], seen.insert(thread).inserted else { continue }
                    result.append(thread)
                    added += 1
                    if added == count || result.count == MailTuning.listStep { break }
                }
            }
            if sender {
                append(candidates, count: 1)
                append(hintIDs, count: 3)
            } else {
                append(hintIDs, count: 1)
                append(candidates, count: 1)
                append(fileIDs, count: fileSlots)
            }
            append(attachIDs, count: 1)
            if result.count < MailTuning.listStep { append(candidates, count: MailTuning.listStep) }
            let offset: Int
            if let before {
                offset =
                    before.group == -1
                    ? result.indices.first { -Int64($0) < before.sortKey } ?? result.count : result.count
            } else {
                offset = 0
            }
            let visible = Array(result.dropFirst(offset).prefix(limit))
            guard !visible.isEmpty else { return Page(ids: result, rows: [], offset: offset, needsSync: needsSync) }
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT t.thread_pk,a.email,t.gmail_id,t.last_date,t.tie,t.unread_count>0,t.message_count,t.flags,t.subject,t.snippet,
                           t.people,t.people_total,t.labels,t.wake_at,t.returned_at,t.waiting_until,t.pending,t.last_date,
                           t.recipients,t.recipients_total,t.arrival_seq
                    FROM idx.thread t JOIN idx.account a ON a.account_pk=t.account_pk
                    WHERE t.thread_pk IN (\(visible.map { _ in "?" }.joined(separator:",")))
                    """, arguments: StatementArguments(visible))
            var hydrated = try rows.map(MailIndexReader.decode)
            for index in hydrated.indices {
                let shown = Set(Self.words(hydrated[index].subject + " " + hydrated[index].snippet))
                guard !tokens.allSatisfy(shown.contains),
                      let message = attachIDs.first(where: { byMessage[$0] == hydrated[index].threadPK }),
                      let blob = try Data.fetchOne(db, sql: """
                          SELECT at.text FROM idx.message m JOIN idx.account a ON a.account_pk=m.account_pk
                          JOIN blobs.attachment_text at ON at.account=a.email AND at.gmail_id=m.gmail_id WHERE m.msg_pk=?
                          """, arguments: [message]),
                      let excerpt = MailCloudText.excerpt(String(decoding: try MailBlobCodec.decode(blob), as: UTF8.self), words: tokens)
                else { continue }
                hydrated[index].snippet = excerpt
            }
            let byThread = Dictionary(uniqueKeysWithValues: hydrated.map { ($0.threadPK, $0) })
            return Page(ids: result, rows: visible.compactMap { byThread[$0] }, offset: offset, needsSync: needsSync)
        }
        guard readerState.isCurrent(snapshot.revision) else { return nil }
        if additionalCandidates == 0, page?.needsSync == true, page?.ids.isEmpty == true,
           candidates.count == 200 || fileIDs.count == 50 || attachIDs.count == 50 {
            return try await rankedPage(text, allowed: grants, before: before, limit: limit, additionalCandidates: Self.commitBatch)
        }
        return page
    }
}
#endif
