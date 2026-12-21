#if BANANA_MODULE_WORKOUTS || BANANA_MODULE_FOOD
import CryptoKit
import Foundation

enum HealthFood {
    static let types = [
        "food.meal", "food.supplement", "food.dose",
        "health.workoutPlan", "health.workoutCompletion", "food.correction",
        "food.myFood", "food.mealInbox", "food.mealPhoto", "food.mealPhotoFound",
        "food.searchPick", "food.estimatorStatus", "food.photoScanReport",
        "health.snapshot", "health.workout", "health.removalRequest", "health.workoutRevert",
    ]

    struct Reports {
        var changed: @MainActor (_ type: String, _ ids: [String]) -> Void
        var deleted: @MainActor (_ type: String, _ ids: [String]) -> Void
        var offered: @MainActor (_ type: String, _ ids: [String]) -> Void

        @MainActor static let moveOver = Reports(
            changed: { MoveOver.changed(type: $0, ids: $1) },
            deleted: { MoveOver.deleted(type: $0, ids: $1) },
            offered: { MoveOver.offered(type: $0, ids: $1) })

        static func engine(_ engine: SpaceSync) -> Reports {
            Reports(changed: { engine.changed(type: $0, ids: $1) },
                    deleted: { engine.deleted(type: $0, ids: $1) },
                    offered: { engine.offered(type: $0, ids: $1) })
        }
    }

    struct EngineHooks: Sendable {
        var ensureBlob: @Sendable (_ type: String, _ id: String, _ field: String) async -> Bool
        var replay: @Sendable (_ types: [String]) async -> Void

        static let none = EngineHooks(ensureBlob: { _, _, _ in false }, replay: { _ in })

        static func engine(_ engine: SpaceSync) -> EngineHooks {
            EngineHooks(ensureBlob: { await engine.ensureBlob(type: $0, id: $1, field: $2) },
                        replay: { await engine.replay(types: $0) })
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ fields: [String: JSONValue]) -> T? {
        try? CanonicalJSON.decode(type, from: fields)
    }

    static func present(_ fields: [String: JSONValue]) -> [String: JSONValue] {
        fields.filter { !$0.value.isNull }
    }

    static func whole<T: Decodable>(_ type: T.Type, _ fields: [String: JSONValue]) -> T? {
        guard let v = fields["v"], !v.isNull else { return nil }
        return try? CanonicalJSON.decode(type, from: v)
    }

    static func ownTime(_ date: Date?) -> Date? {
        guard let date, date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }

    static let longestID = 200

    static func makeUnbackedDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = url
        try? url.setResourceValues(values)
    }

    struct Whole<V: Encodable & Sendable>: Encodable, Sendable {
        let v: V
    }

    final class BlobHashes: @unchecked Sendable {
        private struct Entry: Codable { var size: Int64; var modified: Double; var sha: String }

        private let lock = NSLock()
        private let file: URL?
        private var entries: [String: Entry]
        private var unsaved = 0

        init(file: URL?) {
            self.file = file
            entries = file.flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        }

        static let shared = BlobHashes(file: AppSupport.directory.appending(path: "sync-blob-hashes.json"))

        func reference(of url: URL, ext: String?) -> BlobReference? {
            let path = url.standardizedFileURL.decodedPathWithoutTrailingSlashes
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = (attributes[.size] as? NSNumber)?.int64Value else { return nil }
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let key = Self.key(path)
            lock.lock()
            let known = entries[key]
            lock.unlock()
            if let known, known.size == size, known.modified == modified {
                return BlobReference(sha256: known.sha, size: size, ext: ext)
            }
            guard let sha = Self.sha256(of: url) else { return nil }
            lock.lock()
            entries[key] = Entry(size: size, modified: modified, sha: sha)
            unsaved += 1
            lock.unlock()
            save(force: false)
            return BlobReference(sha256: sha, size: size, ext: ext)
        }

        func cachedReference(of url: URL, ext: String?) -> BlobReference? {
            let path = url.standardizedFileURL.decodedPathWithoutTrailingSlashes
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = (attributes[.size] as? NSNumber)?.int64Value else { return nil }
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            lock.lock()
            defer { lock.unlock() }
            guard let known = entries[Self.key(path)], known.size == size, known.modified == modified else { return nil }
            return BlobReference(sha256: known.sha, size: size, ext: ext)
        }

        func save(force: Bool = true) {
            lock.lock()
            guard let file, unsaved > 0, force || unsaved >= 16 else { lock.unlock(); return }
            unsaved = 0
            let snapshot = entries
            lock.unlock()
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
        }

        private static func key(_ path: String) -> String {
            let base = AppSupport.directory.standardizedFileURL.decodedPathWithoutTrailingSlashes
            return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
        }

        static func sha256(of url: URL) -> String? {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            do {
                while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            } catch {
                return nil
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }

        static func sha256(of data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct FileBlob: Encodable, Sendable {
        let url: URL?
        let ext: String?
        var known: BlobReference?
        var hashes: BlobHashes = .shared

        var reference: BlobReference? {
            url.flatMap { hashes.reference(of: $0, ext: ext) } ?? known
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            if let reference { try container.encode(reference.value) } else { try container.encodeNil() }
        }
    }

    @MainActor protocol BatchSource: CloudControlSource {
        func applyCloudBatch(_ kind: ControlKind, _ items: [(id: String, item: Data?)]) -> [String: Bool]
    }

    @MainActor
    final class ControlSourceAdapter: RecordAdapter {
        struct Kind {
            var type: String
            var kind: ControlKind
            var item: (Data) -> (value: any Encodable & Sendable, own: Date?)?
            var data: ([String: JSONValue]) -> Data?

            static func codable<T: Codable & Sendable>(_ t: T.Type, type: String, kind: ControlKind,
                                                       own: @escaping (T) -> Date? = { _ in nil }) -> Kind {
                Kind(type: type, kind: kind,
                     item: { data in (try? JSONDecoder().decode(T.self, from: data)).map { ($0, own($0)) } },
                     data: { fields in HealthFood.decode(T.self, fields).flatMap { try? JSONEncoder().encode($0) } })
            }
        }

        let source: any CloudControlSource
        private let kinds: [String: Kind]
        private let editedAt: (ControlKind, String) -> Date?
        private var ownTimes: [String: [String: Date]] = [:]

        init(source: any CloudControlSource, kinds: [Kind],
             editedAt: @escaping (ControlKind, String) -> Date? = { _, _ in nil }) {
            self.source = source
            self.kinds = Dictionary(kinds.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })
            self.editedAt = editedAt
        }

        var types: [String] { kinds.keys.sorted() }

        func snapshot(_ type: String) -> [String: any Encodable & Sendable] {
            guard let kind = kinds[type] else { return [:] }
            var items: [String: any Encodable & Sendable] = [:]
            var own: [String: Date] = [:]
            for (id, data) in source.cloudItems(kind.kind) where !id.isEmpty && id.count <= HealthFood.longestID {
                guard let item = kind.item(data) else { continue }
                items[id] = item.value
                if let date = HealthFood.ownTime(item.own) { own[id] = date }
            }
            ownTimes[type] = own
            return items
        }

        func items(_ type: String, ids: Set<String>) -> [String: any Encodable & Sendable] {
            guard let kind = kinds[type] else { return [:] }
            var items: [String: any Encodable & Sendable] = [:]
            for id in ids where !id.isEmpty && id.count <= HealthFood.longestID {
                guard let data = source.cloudItem(kind.kind, id: id), let item = kind.item(data) else { continue }
                items[id] = item.value
                if let date = HealthFood.ownTime(item.own) { ownTimes[type, default: [:]][id] = date }
            }
            return items
        }

        func seedClock(_ type: String, id: String) -> Date? {
            guard let kind = kinds[type] else { return nil }
            return HealthFood.ownTime(editedAt(kind.kind, id)) ?? ownTimes[type]?[id]
        }

        func defaultEncoding(_ type: String) -> [String: JSONValue]? { nil }

        func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool] {
            guard let kind = kinds[type] else { return [:] }
            var results: [String: Bool] = [:]
            var batch: [(id: String, item: Data?)] = []
            for record in records {
                guard let data = kind.data(record.fields) else {
                    results[record.id] = true
                    continue
                }
                batch.append((record.id, data))
            }
            results.merge(applyBatch(kind.kind, batch)) { _, new in new }
            return results
        }

        func remove(_ type: String, ids: [String]) {
            guard let kind = kinds[type], !ids.isEmpty else { return }
            _ = applyBatch(kind.kind, ids.map { ($0, nil) })
        }

        private func applyBatch(_ kind: ControlKind, _ batch: [(id: String, item: Data?)]) -> [String: Bool] {
            guard !batch.isEmpty else { return [:] }
            if let batched = source as? any BatchSource { return batched.applyCloudBatch(kind, batch) }
            var results: [String: Bool] = [:]
            for entry in batch { results[entry.id] = source.applyCloud(kind, id: entry.id, item: entry.item) }
            return results
        }

        func blobFile(_ type: String, id: String, field: String) -> URL? { nil }
        func storeBlob(_ type: String, id: String, field: String, file: URL) {}
    }

    @MainActor protocol KeyedValues: AnyObject {
        associatedtype Value: Codable & Sendable
        var values: [String: Value] { get }
        func adopt(_ changes: [String: Value?])
    }

    @MainActor
    final class KeyedValuesAdapter<Port: KeyedValues>: RecordAdapter {
        let type: String
        let port: Port
        private let isWhole: Bool
        private let own: (Port.Value) -> Date?

        init(type: String, port: Port, whole: Bool, own: @escaping (Port.Value) -> Date? = { _ in nil }) {
            self.type = type
            self.port = port
            isWhole = whole
            self.own = own
        }

        var types: [String] { [type] }

        private func item(_ value: Port.Value) -> any Encodable & Sendable {
            isWhole ? HealthFood.Whole(v: value) : value
        }

        func snapshot(_ type: String) -> [String: any Encodable & Sendable] {
            guard type == self.type else { return [:] }
            var items: [String: any Encodable & Sendable] = [:]
            for (key, value) in port.values where !key.isEmpty && key.count <= HealthFood.longestID { items[key] = item(value) }
            return items
        }

        func items(_ type: String, ids: Set<String>) -> [String: any Encodable & Sendable] {
            guard type == self.type else { return [:] }
            let values = port.values
            var items: [String: any Encodable & Sendable] = [:]
            for id in ids { if let value = values[id] { items[id] = item(value) } }
            return items
        }

        func seedClock(_ type: String, id: String) -> Date? {
            port.values[id].flatMap(own).flatMap(HealthFood.ownTime)
        }

        func defaultEncoding(_ type: String) -> [String: JSONValue]? { nil }

        func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool] {
            var changes: [String: Port.Value?] = [:]
            for record in records {
                let value = isWhole ? HealthFood.whole(Port.Value.self, record.fields)
                                    : HealthFood.decode(Port.Value.self, HealthFood.present(record.fields))
                if let value { changes[record.id] = .some(value) }
            }
            if !changes.isEmpty { port.adopt(changes) }
            return Dictionary(records.map { ($0.id, true) }, uniquingKeysWith: { first, _ in first })
        }

        func remove(_ type: String, ids: [String]) {
            guard !ids.isEmpty else { return }
            port.adopt(Dictionary(ids.map { ($0, Port.Value?.none) }, uniquingKeysWith: { first, _ in first }))
        }

        func blobFile(_ type: String, id: String, field: String) -> URL? { nil }
        func storeBlob(_ type: String, id: String, field: String, file: URL) {}
    }
}
#endif
