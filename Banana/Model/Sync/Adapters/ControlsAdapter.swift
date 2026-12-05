import Foundation

enum ControlsAdapter {
    static func personalType(_ kind: ControlKind) -> String? {
        LegacyInventory.controlKinds[kind.rawValue].flatMap { LegacyInventory.isHealth($0) ? nil : $0 }
    }

    @MainActor
    static func ownReport(_ kind: ControlKind, id: String) -> String? {
        guard let type = personalType(kind), !LegacyCloud.isApplyingFromCloud(type: type, id: id) else { return nil }
        return type
    }

    @MainActor
    static func legacyApplied(_ kind: ControlKind, id: String, deleted: Bool) {
        guard let type = LegacyInventory.controlKinds[kind.rawValue] else { return }
        if deleted {
            guard kind != .listenRoute else { return }
            MoveOver.deleted(type: type, ids: [id])
        } else {
            MoveOver.changed(type: type, ids: [id])
        }
    }

    struct Codec: Sendable {
        let fields: @Sendable (Data) throws -> JSONValue
        let data: @Sendable ([String: JSONValue]) throws -> Data

        static func model<T: Codable>(_ type: T.Type, shape: SyncShape = .fields) -> Codec {
            Codec(
                fields: { data in try shape.encode(try JSONDecoder().decode(T.self, from: data)) },
                data: { fields in try JSONEncoder().encode(try shape.decode(T.self, from: fields)) })
        }
    }

    @MainActor
    static func binding(_ type: String, kind: ControlKind, source: CloudControlSource, codec: Codec,
                        editedAt: @escaping @MainActor (ControlKind, String) -> Date?) -> SyncBinding {
        weak var weakSource = source
        func prepared(_ data: Data) -> any Encodable & Sendable {
            PreparedItem { try codec.fields(data) }
        }
        func all() -> [String: Data] {
            guard let source = weakSource else { return [:] }
            let items = source.cloudItems(kind)
            if !items.isEmpty { return items }
            var one: [String: Data] = [:]
            for id in source.cloudItemIDs(kind) { one[id] = source.cloudItem(kind, id: id) }
            return one
        }
        var binding = SyncBinding(
            type: type,
            snapshot: { all().mapValues(prepared) },
            items: { ids in
                guard let source = weakSource else { return [:] }
                var found: [String: any Encodable & Sendable] = [:]
                for id in ids {
                    if let data = source.cloudItem(kind, id: id) { found[id] = prepared(data) }
                }
                return found
            },
            apply: { records in
                ControlChangeReporter.fromSpace {
                    var results: [String: SyncApplied] = [:]
                    for record in records {
                        guard let source = weakSource else { results[record.id] = .notYet; continue }
                        guard let data = try? codec.data(record.fields) else { results[record.id] = .taken; continue }
                        results[record.id] = source.applyCloud(kind, id: record.id, item: data) ? .taken : .notYet
                    }
                    return results
                }
            },
            remove: { ids in
                guard let source = weakSource else { return }
                ControlChangeReporter.fromSpace {
                    for id in ids { _ = source.applyCloud(kind, id: id, item: nil) }
                }
            })
        binding.seedClock = { editedAt(kind, $0) }
        return binding
    }
}

extension ControlChangeReporter {
    static func connectToSpace() {
        changed = { kind, id in
            if let type = ControlsAdapter.ownReport(kind, id: id) { MoveOver.changed(type: type, ids: [id]) }
        }
        deleted = { kind, id in
            if kind != .listenRoute, let type = ControlsAdapter.ownReport(kind, id: id) { MoveOver.deleted(type: type, ids: [id]) }
        }
        offered = { kind, id in
            if let type = ControlsAdapter.ownReport(kind, id: id) { MoveOver.offered(type: type, ids: [id]) }
        }
    }
}
