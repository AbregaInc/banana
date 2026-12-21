import Foundation

struct VoiceNoteHandoff: Sendable {
    static let type = "voiceNote"
    static let acknowledgement = "voiceNoteAck"
    static let idKey = "id"

    struct Item {
        let id: String
        let audio: URL
        let meta: [String: Any]
    }

    enum Delivery: Equatable {
        case stored
        case duplicate
        case arriving
        case failed
    }

    static let abandoned: TimeInterval = 24 * 60 * 60

    let folder: URL

    func audio(_ id: String) -> URL { folder.appending(path: id).appendingPathExtension("m4a") }
    func metaFile(_ id: String) -> URL { folder.appending(path: id).appendingPathExtension("json") }

    static func id(in meta: [String: Any]) -> String? {
        (meta[idKey] as? String).flatMap(UUID.init(uuidString:))?.uuidString
    }

    func newRecording() -> (id: String, audio: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString
        return (id, audio(id))
    }

    func save(_ meta: [String: Any], for id: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let portable = Self.portable(meta)
        guard JSONSerialization.isValidJSONObject(portable) else { throw CocoaError(.propertyListWriteInvalid) }
        let data = try JSONSerialization.data(withJSONObject: portable)
        try data.write(to: metaFile(id), options: .atomic)
    }

    @discardableResult
    func take(_ file: URL, meta: [String: Any]) throws -> String {
        let id = Self.id(in: meta) ?? UUID().uuidString
        var stored = meta
        stored[Self.idKey] = id
        try save(stored, for: id)
        let manager = FileManager.default
        guard !manager.fileExists(atPath: audio(id).path(percentEncoded: false)) else { return id }
        do {
            try manager.moveItem(at: file, to: audio(id))
        } catch {
            try? manager.removeItem(at: metaFile(id))
            throw error
        }
        return id
    }

    func items() -> [Item] {
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let ids = Set(names.filter { ["m4a", "json"].contains($0.pathExtension) }.map { $0.deletingPathExtension().lastPathComponent })
        return ids.map { id in
            let meta = (try? Data(contentsOf: metaFile(id)))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return Item(id: id, audio: audio(id), meta: meta)
        }
        .sorted { (($0.meta["recordedAt"] as? Double) ?? 0, $0.id) < (($1.meta["recordedAt"] as? Double) ?? 0, $1.id) }
    }

    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: audio(id))
        try? FileManager.default.removeItem(at: metaFile(id))
    }

    func deliver(_ item: Item, into directory: URL, known: (UUID) -> Bool, store: (UUID, URL) -> Bool,
                 now: Date = Date()) -> Delivery {
        let manager = FileManager.default
        let destination = directory.appending(path: item.id).appendingPathExtension("m4a")
        guard let uuid = UUID(uuidString: item.id) else { return .failed }
        if known(uuid) {
            remove(item.id)
            return .duplicate
        }
        if manager.fileExists(atPath: item.audio.path(percentEncoded: false)) {
            do {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                if manager.fileExists(atPath: destination.path(percentEncoded: false)) { try manager.removeItem(at: destination) }
                try manager.moveItem(at: item.audio, to: destination)
            } catch {
                return .failed
            }
        } else if !manager.fileExists(atPath: destination.path(percentEncoded: false)) {
            let written = (try? metaFile(item.id).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let written, now.timeIntervalSince(written) > Self.abandoned { remove(item.id) }
            return .arriving
        }
        guard store(uuid, destination) else {
            try? manager.moveItem(at: destination, to: item.audio)
            return .failed
        }
        try? manager.removeItem(at: metaFile(item.id))
        return .stored
    }

    static func portable(_ meta: [String: Any]) -> [String: Any] {
        meta.compactMapValues { value -> Any? in
            switch value {
            case let value as String: value
            case let value as NSNumber: value.doubleValue.isFinite ? value : nil
            default: nil
            }
        }
    }
}
