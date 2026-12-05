#if BANANA_MODULE_PODCASTS
import Foundation

@MainActor
protocol ListenSyncSource: AnyObject {
    var syncListens: [ListenEvent] { get }
    func syncRouteFile(_ event: ListenEvent) -> URL?
    func applySyncedListen(_ event: ListenEvent)
    func storeSyncedRoute(_ id: UUID, data: Data)
    func removeSyncedListens(_ ids: [UUID])
    func syncEditedAt(_ id: UUID) -> Date?
}

enum ListenAdapter {
    static let type = "podcast.listen"
    static let routeField = "route"

    @MainActor
    static func adapter(_ source: ListenSyncSource) -> BoundAdapter {
        BoundAdapter("listens", [binding(source)])
    }

    @MainActor
    static func binding(_ source: ListenSyncSource) -> SyncBinding {
        weak var weakSource = source
        var times: [String: Date] = [:]
        func items(_ events: [ListenEvent]) -> [String: any Encodable & Sendable] {
            guard let source = weakSource else { return [:] }
            var found: [String: any Encodable & Sendable] = [:]
            for event in events {
                let id = event.id.uuidString
                found[id] = item(event, route: source.syncRouteFile(event))
                times[id] = event.endedAt ?? event.date
            }
            return found
        }
        var binding = SyncBinding(
            type: type,
            snapshot: { items(weakSource?.syncListens ?? []) },
            items: { ids in items((weakSource?.syncListens ?? []).filter { ids.contains($0.id.uuidString) }) },
            apply: { records in
                var results: [String: SyncApplied] = [:]
                for record in records {
                    results[record.id] = .taken
                    guard let source = weakSource, let event = try? decode(record.fields),
                          event.id.uuidString == record.id else { continue }
                    source.applySyncedListen(event)
                }
                return results
            },
            remove: { ids in weakSource?.removeSyncedListens(ids.compactMap(UUID.init(uuidString:))) })
        binding.seedClock = { id in
            guard let uuid = UUID(uuidString: id), let source = weakSource else { return nil }
            if let edited = source.syncEditedAt(uuid) { return edited }
            if let time = times[id] { return time }
            return source.syncListens.first { $0.id == uuid }.map { $0.endedAt ?? $0.date }
        }
        binding.blobFile = { id, field in
            guard field == routeField, let source = weakSource,
                  let event = source.syncListens.first(where: { $0.id.uuidString == id }) else { return nil }
            return source.syncRouteFile(event)
        }
        binding.storeBlob = { id, field, file in
            guard field == routeField, let uuid = UUID(uuidString: id),
                  let data = try? Data(contentsOf: file) else { return }
            weakSource?.storeSyncedRoute(uuid, data: data)
        }
        return binding
    }

    static func item(_ event: ListenEvent, route: URL?) -> PreparedItem {
        var metadata = event
        metadata.route = []
        let carried = Carried(metadata)
        return PreparedItem {
            guard case .object(var fields) = try CanonicalJSON.value(of: carried.value) else {
                throw CanonicalJSON.NotAnObject()
            }
            fields[routeField] = nil
            if let route, let reference = BlobFiles.reference(route, ext: "route") {
                fields[routeField] = reference.value
            }
            return .object(fields)
        }
    }

    static func decode(_ fields: [String: JSONValue]) throws -> ListenEvent {
        var plain = fields
        plain[routeField] = nil
        return try SyncShape.fields.decode(ListenEvent.self, from: plain)
    }
}
#endif
