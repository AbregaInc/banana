import CryptoKit
import Foundation

struct PreparedItem: Encodable, Sendable {
    let make: @Sendable () throws -> JSONValue

    init(_ make: @escaping @Sendable () throws -> JSONValue) { self.make = make }

    init(fields: [String: JSONValue]) { make = { .object(fields) } }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(try make())
    }
}

struct Carried<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

enum SyncShape: Sendable {
    case fields, wrapped

    static let wrappedKey = "v"

    func encode<T: Encodable>(_ value: T) throws -> JSONValue {
        let json = try CanonicalJSON.value(of: value)
        switch self {
        case .wrapped:
            return .object([Self.wrappedKey: json])
        case .fields:
            guard case .object = json else { throw CanonicalJSON.NotAnObject() }
            return json
        }
    }

    func decode<T: Decodable>(_ type: T.Type, from fields: [String: JSONValue]) throws -> T {
        switch self {
        case .wrapped:
            guard let value = fields[Self.wrappedKey], !value.isNull else { throw SyncShapeError.missingValue }
            return try CanonicalJSON.decode(type, from: value)
        case .fields:
            return try CanonicalJSON.decode(type, from: fields.filter { !$0.value.isNull })
        }
    }
}

enum SyncShapeError: Error { case missingValue, wrongID }

enum SyncApplied: Sendable, Equatable {
    case taken
    case notYet
    case keptOwn
}

@MainActor
struct SyncBinding {
    let type: String
    var snapshot: @MainActor () -> [String: any Encodable & Sendable]
    var items: (@MainActor (Set<String>) -> [String: any Encodable & Sendable])?
    var apply: @MainActor ([(id: String, fields: [String: JSONValue])]) -> [String: SyncApplied]
    var remove: @MainActor ([String]) -> Void
    var seedClock: @MainActor (String) -> Date? = { _ in nil }
    var seedRank: @MainActor (String) -> Int = { _ in 0 }
    var defaultEncoding: (@MainActor () -> [String: JSONValue]?)?
    var blobFile: @MainActor (_ id: String, _ field: String) -> URL? = { _, _ in nil }
    var storeBlob: @MainActor (_ id: String, _ field: String, _ file: URL) -> Void = { _, _, _ in }
    var pullCompleted: @MainActor () -> Void = {}
    var joinAccount: @MainActor (_ records: [AccountRecord], _ deletedHere: Set<String>) -> Set<String> = { _, _ in [] }

    init(type: String,
         snapshot: @escaping @MainActor () -> [String: any Encodable & Sendable],
         items: (@MainActor (Set<String>) -> [String: any Encodable & Sendable])? = nil,
         apply: @escaping @MainActor ([(id: String, fields: [String: JSONValue])]) -> [String: SyncApplied],
         remove: @escaping @MainActor ([String]) -> Void) {
        self.type = type
        self.snapshot = snapshot
        self.items = items
        self.apply = apply
        self.remove = remove
    }
}

@MainActor
final class BoundAdapter: RecordAdapter {
    let name: String
    private let bindings: [String: SyncBinding]
    let types: [String]
    private var kept: [String: Set<String>] = [:]

    init(_ name: String, _ bindings: [SyncBinding]) {
        self.name = name
        types = bindings.map(\.type)
        self.bindings = Dictionary(bindings.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func snapshot(_ type: String) -> [String: any Encodable & Sendable] { bindings[type]?.snapshot() ?? [:] }

    func items(_ type: String, ids: Set<String>) -> [String: any Encodable & Sendable] {
        guard let binding = bindings[type] else { return [:] }
        if let items = binding.items { return items(ids) }
        return binding.snapshot().filter { ids.contains($0.key) }
    }

    func seedClock(_ type: String, id: String) -> Date? { bindings[type]?.seedClock(id) }
    func seedRank(_ type: String, id: String) -> Int { bindings[type]?.seedRank(id) ?? 0 }
    func defaultEncoding(_ type: String) -> [String: JSONValue]? { bindings[type]?.defaultEncoding?() }

    func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool] {
        guard let binding = bindings[type] else { return [:] }
        let results = binding.apply(records)
        let keptOwn = Set(results.filter { $0.value == .keptOwn }.keys)
        kept[type] = keptOwn.isEmpty ? nil : keptOwn
        return results.mapValues { $0 != .notYet }
    }

    func keptOwn(_ type: String) -> Set<String> { kept.removeValue(forKey: type) ?? [] }

    func pullCompleted(_ type: String) { bindings[type]?.pullCompleted() }

    func joinAccount(_ type: String, records: [AccountRecord], deletedHere: Set<String>) -> Set<String> {
        bindings[type]?.joinAccount(records, deletedHere) ?? []
    }

    func remove(_ type: String, ids: [String]) {
        guard !ids.isEmpty else { return }
        bindings[type]?.remove(ids)
    }

    func blobFile(_ type: String, id: String, field: String) -> URL? { bindings[type]?.blobFile(id, field) }
    func storeBlob(_ type: String, id: String, field: String, file: URL) { bindings[type]?.storeBlob(id, field, file) }
}

enum BlobFiles {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: (size: Int64, modified: Date, sha: String)] = [:]

    static func reference(_ url: URL, ext: String? = nil) -> BlobReference? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, size > 0 else { return nil }
        let modified = values.contentModificationDate ?? .distantPast
        let path = url.standardizedFileURL.path(percentEncoded: false)
        lock.lock()
        let known = cache[path]
        lock.unlock()
        if let known, known.size == Int64(size), known.modified == modified {
            return BlobReference(sha256: known.sha, size: known.size, ext: ext ?? url.pathExtension.nilIfEmpty)
        }
        guard let sha = sha256(of: url) else { return nil }
        lock.lock()
        cache[path] = (Int64(size), modified, sha)
        lock.unlock()
        return BlobReference(sha256: sha, size: Int64(size), ext: ext ?? url.pathExtension.nilIfEmpty)
    }

    static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

enum SettingsAdoption {
    static func takes(_ incoming: Date, over own: Date, fromAccount: Bool) -> Bool {
        SyncStamp.isLater(incoming, than: own) || (fromAccount && own == .distantPast)
    }

    static func dates(answerSignedIn signedIn: Bool, over own: Date) -> Bool {
        signedIn || own != .distantPast
    }
}

enum SyncStamp {
    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func isLater(_ date: Date, than other: Date) -> Bool { ms(date) > ms(other) }
}

enum SyncKeys {
    static let keyField = "key"
    static let longest = 200

    static func recordID(_ key: String, hashed: Bool) -> String? {
        guard !key.isEmpty else { return nil }
        guard hashed || key.count > longest else { return key }
        return "h:" + String(BlobFiles.sha256(of: Data(key.utf8)).prefix(40))
    }
}

extension SyncBinding {
    static func keyed<Value: Codable>(
        _ type: String, shape: SyncShape = .wrapped,
        hashKey: @escaping @Sendable (String) -> Bool = { _ in false },
        entries: @escaping @MainActor () -> [String: Value],
        set: @escaping @MainActor ([String: Value?]) -> Void,
        seedClock: (@MainActor (String) -> Date?)? = nil
    ) -> SyncBinding {
        var keys: [String: String] = [:]
        func current() -> [String: (key: String, value: Value)] {
            var byID: [String: (key: String, value: Value)] = [:]
            for (key, value) in entries() {
                guard let id = SyncKeys.recordID(key, hashed: hashKey(key)) else { continue }
                byID[id] = (key, value)
                keys[id] = key
            }
            return byID
        }
        var binding = SyncBinding(
            type: type,
            snapshot: {
                current().mapValues { entry -> any Encodable & Sendable in
                    let carried = Carried(entry.value)
                    let key = entry.key
                    let named = SyncKeys.recordID(key, hashed: hashKey(key)) != key
                    return PreparedItem {
                        guard named, case .object(var fields) = try shape.encode(carried.value) else {
                            return try shape.encode(carried.value)
                        }
                        fields[SyncKeys.keyField] = .string(key)
                        return .object(fields)
                    }
                }
            },
            apply: { records in
                var changes: [String: Value?] = [:]
                var results: [String: SyncApplied] = [:]
                for record in records {
                    results[record.id] = .taken
                    let key = record.fields[SyncKeys.keyField]?.stringValue ?? record.id
                    var fields = record.fields
                    fields[SyncKeys.keyField] = nil
                    guard !key.isEmpty, let value = try? shape.decode(Value.self, from: fields) else { continue }
                    changes[key] = .some(value)
                }
                if !changes.isEmpty { set(changes) }
                return results
            },
            remove: { ids in
                let here = current()
                let gone = ids.compactMap { here[$0]?.key }
                if !gone.isEmpty { set(Dictionary(gone.map { ($0, Value?.none) }, uniquingKeysWith: { first, _ in first })) }
            })
        if let seedClock {
            binding.seedClock = { id in keys[id].flatMap(seedClock) ?? seedClock(id) }
        }
        binding.defaultEncoding = { nil }
        return binding
    }

    static func single<Value: Codable>(
        _ type: String, id: String, shape: SyncShape,
        value: @escaping @MainActor () -> Value?,
        apply: @escaping @MainActor (_ value: Value, _ fields: [String: JSONValue]) -> SyncApplied,
        defaultValue: (@MainActor () -> Value)? = nil,
        seedClock: (@MainActor () -> Date?)? = nil
    ) -> SyncBinding {
        var binding = SyncBinding(
            type: type,
            snapshot: {
                guard let current = value() else { return [:] }
                let carried = Carried(current)
                return [id: PreparedItem { try shape.encode(carried.value) }]
            },
            apply: { records in
                var results: [String: SyncApplied] = [:]
                for record in records {
                    guard record.id == id, let decoded = try? shape.decode(Value.self, from: record.fields) else {
                        results[record.id] = .taken
                        continue
                    }
                    results[record.id] = apply(decoded, record.fields)
                }
                return results
            },
            remove: { _ in })
        if let defaultValue {
            binding.defaultEncoding = {
                (try? shape.encode(defaultValue()))?.objectValue
            }
        }
        if let seedClock { binding.seedClock = { $0 == id ? seedClock() : nil } }
        return binding
    }

    static func stamped<Value: Codable>(
        _ type: String, id: String, shape: SyncShape = .wrapped,
        value: @escaping @MainActor () -> Value?,
        stamp: @escaping @MainActor (Value) -> Date,
        ownStamp: @escaping @MainActor () -> Date?,
        adopt: @escaping @MainActor (Value) -> Void
    ) -> SyncBinding {
        .single(type, id: id, shape: shape, value: value,
                apply: { incoming, _ in
                    if let own = ownStamp(), SyncStamp.isLater(own, than: stamp(incoming)) { return .keptOwn }
                    adopt(incoming)
                    return .taken
                },
                seedClock: ownStamp)
    }
}
