import Foundation

@MainActor protocol RecordAdapter: AnyObject {
    var types: [String] { get }
    func snapshot(_ type: String) -> [String: any Encodable & Sendable]
    func seedClock(_ type: String, id: String) -> Date?
    func apply(_ type: String, records: [(id: String, fields: [String: JSONValue])]) -> [String: Bool]
    func remove(_ type: String, ids: [String])
    func blobFile(_ type: String, id: String, field: String) -> URL?
    func blobFile(_ type: String, id: String, field: String, sha: String) -> URL?
    func storeBlob(_ type: String, id: String, field: String, file: URL)
    func installBlob(_ type: String, id: String, field: String, file: URL) async throws

    func defaultEncoding(_ type: String) -> [String: JSONValue]?
    func seedRank(_ type: String, id: String) -> Int
    func items(_ type: String, ids: Set<String>) -> [String: any Encodable & Sendable]
    func refused(type: String, id: String, reason: String)
    func keptOwn(_ type: String) -> Set<String>
    func pullCompleted(_ type: String)
    func joinAccount(_ type: String, records: [AccountRecord], deletedHere: Set<String>) -> Set<String>
}

extension RecordAdapter {
    func storeBlob(_ type: String, id: String, field: String, file: URL) {}
    func installBlob(_ type: String, id: String, field: String, file: URL) async throws {
        storeBlob(type, id: id, field: field, file: file)
    }
    func blobFile(_ type: String, id: String, field: String, sha: String) -> URL? { blobFile(type, id: id, field: field) }
    func defaultEncoding(_ type: String) -> [String: JSONValue]? { nil }
    func keptOwn(_ type: String) -> Set<String> { [] }
    func seedRank(_ type: String, id: String) -> Int { 0 }
    func items(_ type: String, ids: Set<String>) -> [String: any Encodable & Sendable] {
        snapshot(type).filter { ids.contains($0.key) }
    }
    func refused(type: String, id: String, reason: String) {}
    func pullCompleted(_ type: String) {}
    func joinAccount(_ type: String, records: [AccountRecord], deletedHere: Set<String>) -> Set<String> { [] }
}
