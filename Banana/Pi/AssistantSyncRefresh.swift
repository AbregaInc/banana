import Foundation

struct AssistantDatabaseStamp: Codable, Equatable {
    struct File: Codable, Equatable {
        var name: String
        var fileNumber: UInt64
        var size: UInt64
        var modified: TimeInterval
    }

    var files: [File]

    static func read(database: URL) -> AssistantDatabaseStamp? {
        guard let main = file(at: database) else { return nil }
        let journal = file(at: URL(fileURLWithPath: database.path + "-wal"))
        return AssistantDatabaseStamp(files: [main] + (journal.map { [$0] } ?? []))
    }

    static func load(from url: URL) -> AssistantDatabaseStamp? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AssistantDatabaseStamp.self, from: data)
    }

    func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    private static func file(at url: URL) -> File? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return File(
            name: url.lastPathComponent,
            fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
            size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
            modified: (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        )
    }
}

enum AssistantSyncRefresh: Equatable {
    case skip
    case export

    static func decide(liveHost: Bool, pendingCloudChanges: Bool, database: AssistantDatabaseStamp?,
                       exported: AssistantDatabaseStamp?) -> AssistantSyncRefresh {
        if liveHost || pendingCloudChanges { return .export }
        guard let database else { return .skip }
        return database == exported ? .skip : .export
    }
}
