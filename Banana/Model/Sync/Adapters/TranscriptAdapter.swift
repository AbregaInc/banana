#if BANANA_MODULE_PODCASTS
import Foundation

@MainActor
protocol TranscriptSyncSource: AnyObject {
    var syncTranscripts: [String: Transcript.Source] { get }
    func syncTranscriptFile(_ episodeID: String) -> URL
    var syncBlobDirectory: URL { get }
    func storeSyncedTranscript(_ episodeID: String, packed file: URL)
}

enum TranscriptAdapter {
    static let type = "podcast.transcript"
    static let bodyField = "body"

    private struct Fields: Codable {
        var source: Transcript.Source
    }

    @MainActor
    static func adapter(_ source: TranscriptSyncSource) -> BoundAdapter {
        BoundAdapter("transcripts", [binding(source)])
    }

    @MainActor
    static func binding(_ source: TranscriptSyncSource) -> SyncBinding {
        weak var weakSource = source
        func items(_ ids: [String]) -> [String: any Encodable & Sendable] {
            guard let source = weakSource else { return [:] }
            let index = source.syncTranscripts
            let blobs = source.syncBlobDirectory
            var found: [String: any Encodable & Sendable] = [:]
            for id in ids {
                guard let kind = index[id] else { continue }
                let file = source.syncTranscriptFile(id)
                found[id] = PreparedItem {
                    var fields: [String: JSONValue] = ["source": .string(kind.rawValue)]
                    if let packed = packed(file, episodeID: id, in: blobs),
                       let reference = BlobFiles.reference(packed, ext: "lzfse") {
                        fields[bodyField] = reference.value
                    }
                    return .object(fields)
                }
            }
            return found
        }
        var binding = SyncBinding(
            type: type,
            snapshot: { items(Array((weakSource?.syncTranscripts ?? [:]).keys)) },
            items: { ids in items(Array(ids)) },
            apply: { records in
                var results: [String: SyncApplied] = [:]
                let index = weakSource?.syncTranscripts ?? [:]
                for record in records {
                    guard let incoming = try? SyncShape.fields.decode(Fields.self, from: record.fields) else {
                        results[record.id] = .taken
                        continue
                    }
                    if let own = index[record.id], own.qualityRank > incoming.source.qualityRank {
                        results[record.id] = .keptOwn
                    } else {
                        results[record.id] = .taken
                    }
                }
                return results
            },
            remove: { _ in })
        binding.blobFile = { id, field in
            guard field == bodyField, let source = weakSource, source.syncTranscripts[id] != nil else { return nil }
            return packedIfMade(source.syncTranscriptFile(id), episodeID: id, in: source.syncBlobDirectory)
        }
        binding.storeBlob = { id, field, file in
            guard field == bodyField else { return }
            weakSource?.storeSyncedTranscript(id, packed: file)
        }
        return binding
    }

    nonisolated static func packed(_ json: URL, episodeID: String, in directory: URL) -> URL? {
        if let made = packedIfMade(json, episodeID: episodeID, in: directory) { return made }
        let out = packedURL(episodeID, in: directory)
        guard let data = try? Data(contentsOf: json),
              let compressed = try? (data as NSData).compressed(using: .lzfse) as Data else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? compressed.write(to: out, options: .atomic)) != nil else { return nil }
        return out
    }

    nonisolated static func packedIfMade(_ json: URL, episodeID: String, in directory: URL) -> URL? {
        guard let modified = (try? json.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        else { return nil }
        let out = packedURL(episodeID, in: directory)
        guard let made = (try? out.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              made >= modified else { return nil }
        return out
    }

    nonisolated static func packedURL(_ episodeID: String, in directory: URL) -> URL {
        directory.appendingPathComponent(BlobFiles.sha256(of: Data(episodeID.utf8))).appendingPathExtension("lzfse")
    }

    nonisolated static func unpack(_ file: URL) -> Transcript? {
        guard let compressed = try? Data(contentsOf: file),
              let data = try? (compressed as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }
}
#endif
