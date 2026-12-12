#if os(iOS)
import Foundation
import FluidAudio

struct DictationAssets: Decodable, PinnedModelManifest {
    let repo: String
    let revision: String
    let files: [String: PinnedModelFiles.Manifest.File]

    static func load(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "dictation-model", withExtension: "json") else {
            throw PinnedModelFailure("Missing dictation model information.")
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func install(in folder: URL, report: @escaping @Sendable (Int64) -> Void,
                 fetch: PinnedModelFiles.FileDownloader = PinnedModelFiles.downloadFile) async throws {
        let storage = FileManager.default
        var destination = folder
        try storage.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try destination.setResourceValues(values)
        if PinnedModelFiles.isChecked(self, in: folder) { return }
        try await PinnedModelFiles.downloadMissing(self, in: folder, fetch: fetch, report: report)
        try await PinnedModelFiles.verify(self, in: folder)
        try Task.checkCancellation()
        try PinnedModelFiles.stamp(self, in: folder)
    }
}

actor DictationModel {
    static let shared = DictationModel()
    private let slot = TranscriptionSlot()
    private var models: CoherePipeline.LoadedModels?
    private var eviction: Task<Void, Never>?

    enum Status: Equatable {
        case missing(Int64)
        case ready
    }

    func status() throws -> Status {
        let assets = try DictationAssets.load()
        let folder = PinnedModelFiles.folder(for: assets)
        return PinnedModelFiles.isChecked(assets, in: folder) ? .ready : .missing(assets.totalBytes)
    }

    func install(report: @escaping @Sendable (Int64) -> Void) async throws {
        try await slot.perform {
            let assets = try DictationAssets.load()
            try await assets.install(in: PinnedModelFiles.folder(for: assets), report: report)
        }
    }

    func remove() async throws {
        try await slot.perform { try await self.deleteFiles() }
    }

    private func deleteFiles() throws {
        unload()
        let folder = PinnedModelFiles.folder(for: try DictationAssets.load())
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    func unload() {
        eviction?.cancel()
        eviction = nil
        models = nil
    }

    func transcribe(_ url: URL) async throws -> String {
        try await slot.perform { try await self.decode(url) }
    }

    private func decode(_ url: URL) async throws -> String {
        let samples = try AudioConverter().resampleAudioFile(url)
        guard !CoherePipeline.isEffectivelySilent(samples[...]) else { return "" }
        eviction?.cancel()
        defer {
            eviction = Task {
                try? await Task.sleep(for: .seconds(90))
                if !Task.isCancelled { unload() }
            }
        }
        let loaded: CoherePipeline.LoadedModels
        if let models {
            loaded = models
        } else {
            let assets = try DictationAssets.load()
            let folder = PinnedModelFiles.folder(for: assets)
            guard PinnedModelFiles.isChecked(assets, in: folder) else {
                throw PinnedModelFailure("Download dictation first.")
            }
            let dir = folder.appending(path: "q8")
            loaded = try await CoherePipeline.loadModels(encoderDir: dir, decoderDir: dir, vocabDir: dir,
                                                         model: .transcribe2Nano)
            models = loaded
        }
        try Task.checkCancellation()
        let result = try await CoherePipeline().transcribeLong(
            audio: samples, models: loaded, language: nil, transcriptMode: .clean,
            chunking: .pauseAligned(maxSeconds: 20), skipSilentWindows: true)
        try Task.checkCancellation()
        guard result.cappedWindows == 0 else { throw PinnedModelFailure("Try a shorter recording.") }
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
#endif
