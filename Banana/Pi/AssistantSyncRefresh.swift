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
        let journal = file(at: URL(filePath: database.path(percentEncoded: false) + "-wal"))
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
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)) else { return nil }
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

enum AssistantTemporaryHostLease {
    static func run<Host: Sendable, Result>(
        liveHost: () async -> Host?,
        makeHost: () async throws -> Host,
        activate: (Host) async throws -> Void,
        deactivate: @escaping @Sendable (Host) async -> Void,
        stop: @escaping @Sendable (Host) async -> Void,
        work: (Host) async throws -> Result
    ) async throws -> Result {
        if let activeHost = await liveHost() {
            return try await work(activeHost)
        }
        let temporary = try await makeHost()
        do {
            try Task.checkCancellation()
            try await activate(temporary)
            let output = try await work(temporary)
            await tearDown(temporary, deactivate: deactivate, stop: stop)
            return output
        } catch {
            await tearDown(temporary, deactivate: deactivate, stop: stop)
            throw error
        }
    }

    private static func tearDown<Host: Sendable>(
        _ host: Host,
        deactivate: @escaping @Sendable (Host) async -> Void,
        stop: @escaping @Sendable (Host) async -> Void
    ) async {
        await Task.detached {
            await deactivate(host)
            await stop(host)
        }.value
    }
}

enum AssistantPeerSyncPass {
    static func run<Host, Outbound, Incoming>(
        withHost: @escaping ((Host) async throws -> Void) async throws -> Void,
        export: (Host) async throws -> Outbound,
        exchange: (Outbound) async throws -> [Incoming],
        importPeer: (Host, [Incoming]) async throws -> Void
    ) async throws {
        try await withHost { runtimeHost in
            let outbound = try await export(runtimeHost)
            let incoming = try await exchange(outbound)
            guard !incoming.isEmpty else { return }
            try await importPeer(runtimeHost, incoming)
        }
    }
}
