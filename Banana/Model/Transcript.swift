#if BANANA_MODULE_PODCASTS
import Foundation
import CryptoKit

@MainActor
final class TranscriptStore: ObservableObject {
    static let shared = TranscriptStore()

    @Published private(set) var current: Transcript?

    private let dir: URL = {
        let d = AppSupport.directory
            .appending(path: "Transcripts", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func sanitized(_ episodeID: String) -> String {
        episodeID.replacingOccurrences(of: "/", with: "_")
    }
    private func url(_ episodeID: String) -> URL {
        dir.appending(path: "\(sanitized(episodeID)).json")
    }

    private lazy var knownIDs: Set<String> = {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
        return Set(names.filter { $0.hasSuffix(".json") && !$0.hasPrefix("partial-") }
            .map { String($0.dropLast(".json".count)) })
    }()

    func has(_ episodeID: String) -> Bool { knownIDs.contains(sanitized(episodeID)) }

    func transcript(for episodeID: String) -> Transcript? {
        guard let data = try? Data(contentsOf: url(episodeID)) else { return nil }
        return try? JSONDecoder().decode(Transcript.self, from: data)
    }

    func localTranscriptAsync(for episodeID: String) async -> Transcript? {
        let fileURL = url(episodeID)
        return await Task.detached(priority: .userInitiated, operation: { () -> Transcript? in
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return try? JSONDecoder().decode(Transcript.self, from: data)
        }).value
    }

    func transcriptAsync(for episodeID: String) async -> Transcript? {
        let fileURL = url(episodeID)
        let local: Transcript? = await Task.detached(priority: .userInitiated, operation: { () -> Transcript? in
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return try? JSONDecoder().decode(Transcript.self, from: data)
        }).value
        if local?.source == .feed { return local }

        if await SpaceSyncLaunch.ensureBlob(type: TranscriptAdapter.type, id: episodeID, field: TranscriptAdapter.bodyField) {
            await spaceWrites[episodeID]?.value
            if let better = await Task.detached(priority: .userInitiated, operation: { () -> Transcript? in
                guard let data = try? Data(contentsOf: fileURL) else { return nil }
                return try? JSONDecoder().decode(Transcript.self, from: data)
            }).value, better.source.qualityRank > (local?.source.qualityRank ?? 0) {
                if better.source == .feed { return better }
                return await remoteOrLocal(better, episodeID: episodeID)
            }
        }
        return await remoteOrLocal(local, episodeID: episodeID)
    }

    private func remoteOrLocal(_ local: Transcript?, episodeID: String) async -> Transcript? {
        let remote = await Task.detached(priority: .utility, operation: {
            TranscriptCloudFiles.read(episodeID: episodeID)
        }).value
        if let remote {
            if let local, remote.source.qualityRank <= local.source.qualityRank { return local }
            await persist(remote, origin: .icloud)
            return remote
        }
        return local
    }

    func save(_ transcript: Transcript) {
        if let existing = self.transcript(for: transcript.episodeID),
           existing.source.qualityRank > transcript.source.qualityRank { return }
        if let data = try? JSONEncoder().encode(transcript) {
            try? data.write(to: url(transcript.episodeID), options: .atomic)
            knownIDs.insert(sanitized(transcript.episodeID))
            noteSynced(transcript, origin: .local)
        }
        if current?.episodeID == transcript.episodeID { current = transcript }
        Task.detached(priority: .utility) { TranscriptCloudFiles.write(transcript) }
        VoiceNoteStore.shared.backfillContext(using: transcript)
    }

    @discardableResult
    func saveAsync(_ transcript: Transcript) async -> Transcript {
        if let existing = await transcriptAsync(for: transcript.episodeID),
           existing.source.qualityRank > transcript.source.qualityRank { return existing }
        await persist(transcript, origin: .local)
        return transcript
    }

    private enum Origin { case local, icloud, space }

    private func persist(_ transcript: Transcript, origin: Origin) async {
        let upload = origin == .local
        let fileURL = url(transcript.episodeID)
        let saved = await Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(transcript) else { return false }
            do {
                try data.write(to: fileURL, options: .atomic)
                return true
            } catch {
                return false
            }
        }.value
        guard saved else { return }
        knownIDs.insert(sanitized(transcript.episodeID))
        noteSynced(transcript, origin: origin)
        if current?.episodeID == transcript.episodeID { current = transcript }
        if upload {
            Task.detached(priority: .utility) { TranscriptCloudFiles.write(transcript) }
        }
        VoiceNoteStore.shared.backfillContext(using: transcript)
    }

    func delete(_ episodeID: String) {
        try? FileManager.default.removeItem(at: url(episodeID))
        knownIDs.remove(sanitized(episodeID))
        if current?.episodeID == episodeID { current = nil }
        if syncIndex?.removeValue(forKey: episodeID) != nil { saveSyncIndex() }
    }

    func clearForAccountChange() {
        for task in spaceWrites.values { task.cancel() }
        spaceWrites = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
        for name in names { try? FileManager.default.removeItem(at: dir.appending(path: name)) }
        knownIDs = []
        current = nil
        if syncIndex != nil { syncIndex = [:] }
        try? FileManager.default.removeItem(at: Self.syncIndexURL)
        try? FileManager.default.removeItem(at: Self.syncBlobDirectory)
    }

    private var syncIndex: [String: Transcript.Source]?
    private nonisolated static var syncIndexURL: URL {
        AppSupport.directory.appending(path: "transcripts-sync-index.json")
    }
    nonisolated static var syncBlobDirectory: URL {
        AppSupport.directory.appending(path: "TranscriptBlobs", directoryHint: .isDirectory)
    }
    private var spaceWrites: [String: Task<Void, Never>] = [:]

    func prepareSyncIndex() async {
        guard syncIndex == nil else { return }
        let directory = dir
        let index = await Task.detached(priority: .utility) { () -> [String: Transcript.Source] in
            if let data = try? Data(contentsOf: Self.syncIndexURL),
               let index = try? JSONDecoder().decode([String: Transcript.Source].self, from: data) {
                return index
            }
            struct Head: Decodable { var episodeID: String; var source: Transcript.Source }
            var index: [String: Transcript.Source] = [:]
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
            for name in names where name.hasSuffix(".json") && !name.hasPrefix("partial-") {
                guard let data = try? Data(contentsOf: directory.appending(path: name)),
                      let head = try? JSONDecoder().decode(Head.self, from: data) else { continue }
                index[head.episodeID] = head.source
            }
            if let data = try? JSONEncoder().encode(index) { try? data.write(to: Self.syncIndexURL, options: .atomic) }
            return index
        }.value
        guard syncIndex == nil else { return }
        syncIndex = index
        SyncReport.arrived(TranscriptAdapter.type, Array(index.keys))
    }

    private func saveSyncIndex() {
        guard let syncIndex, let data = try? JSONEncoder().encode(syncIndex) else { return }
        let url = Self.syncIndexURL
        Task.detached(priority: .utility) { try? data.write(to: url, options: .atomic) }
    }

    private func noteSynced(_ transcript: Transcript, origin: Origin) {
        if syncIndex != nil {
            syncIndex?[transcript.episodeID] = transcript.source
            saveSyncIndex()
        }
        switch origin {
        case .local: SyncReport.changed(TranscriptAdapter.type, [transcript.episodeID])
        case .icloud: LegacyCloud.applyingFromCloud { SyncReport.changed(TranscriptAdapter.type, [transcript.episodeID]) }
        case .space: break
        }
    }

    func open(_ episodeID: String) { current = transcript(for: episodeID) }
    func closeCurrent() { current = nil }
}

extension TranscriptStore: TranscriptSyncSource {
    var syncTranscripts: [String: Transcript.Source] { syncIndex ?? [:] }
    func syncTranscriptFile(_ episodeID: String) -> URL { url(episodeID) }
    var syncBlobDirectory: URL { Self.syncBlobDirectory }

    func storeSyncedTranscript(_ episodeID: String, packed file: URL) {
        let copy = FileManager.default.temporaryDirectory.appending(path: "transcript-\(UUID().uuidString).lzfse")
        guard (try? FileManager.default.copyItem(at: file, to: copy)) != nil else { return }
        let previous = spaceWrites[episodeID]
        spaceWrites[episodeID] = Task { @MainActor [weak self] in
            await previous?.value
            let transcript = await Task.detached(priority: .utility) { () -> Transcript? in
                defer { try? FileManager.default.removeItem(at: copy) }
                return TranscriptAdapter.unpack(copy)
            }.value
            guard let self, let transcript, transcript.episodeID == episodeID, let index = self.syncIndex else { return }
            if transcript.source.qualityRank > (index[episodeID]?.qualityRank ?? 0) {
                await self.persist(transcript, origin: .space)
            }
        }
    }
}

private enum TranscriptCloudFiles {
    private static var root: URL? {
        guard LegacyCloud.mayRead(.personal), let container = FileManager.default.url(
            forUbiquityContainerIdentifier: AppCloud.containerID) else { return nil }
        let directory = container
            .appending(path: "Documents", directoryHint: .isDirectory)
            .appending(path: "Transcripts", directoryHint: .isDirectory)
        if LegacyCloud.mayWrite(.personal) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    private static func url(_ episodeID: String) -> URL? {
        let digest = SHA256.hash(data: Data(episodeID.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return root?.appending(path: digest).appendingPathExtension("lzfse")
    }

    static func read(episodeID: String) -> Transcript? {
        guard let file = url(episodeID), FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        guard let compressed = try? Data(contentsOf: file),
              let data = try? (compressed as NSData).decompressed(using: .lzfse) as Data,
              let transcript = try? JSONDecoder().decode(Transcript.self, from: data),
              transcript.episodeID == episodeID else { return nil }
        return transcript
    }

    static func write(_ transcript: Transcript) {
        guard LegacyCloud.mayWrite(.personal), let file = url(transcript.episodeID) else { return }
        if let existing = read(episodeID: transcript.episodeID),
           existing.source.qualityRank > transcript.source.qualityRank { return }
        guard let json = try? JSONEncoder().encode(transcript),
              let compressed = try? (json as NSData).compressed(using: .lzfse) as Data else { return }
        do {
            try compressed.write(to: file, options: .atomic)
        } catch {
            PlaybackDiagnostics.shared.log("transcript: iCloud write failed", "\(error)")
        }
    }
}
#endif
