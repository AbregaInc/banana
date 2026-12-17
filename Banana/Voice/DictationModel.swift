#if BANANA_FEATURE_VOICE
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
        removeObsoleteFiles(in: folder)
    }

    private func removeObsoleteFiles(in folder: URL) {
        let storage = FileManager.default
        let base = folder.resolvingSymlinksInPath().standardizedFileURL
        let basePath = base.path
        let expectedFiles = Set(files.keys.map { base.appending(path: $0).standardizedFileURL.path })
            .union([base.appending(path: ".checked").standardizedFileURL.path])
        var expectedDirs: Set<String> = [basePath]
        for key in files.keys {
            var dir = base.appending(path: key).standardizedFileURL.deletingLastPathComponent()
            while dir.path.count > basePath.count {
                expectedDirs.insert(dir.path)
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        func sweep(_ dir: URL) {
            guard let children = try? storage.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            ) else { return }
            for child in children {
                let resolved = child.resolvingSymlinksInPath().standardizedFileURL
                let path = resolved.path
                let isDirectory = (try? resolved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    if expectedDirs.contains(path) {
                        sweep(resolved)
                    } else {
                        try? storage.removeItem(at: resolved)
                    }
                } else if !expectedFiles.contains(path) {
                    try? storage.removeItem(at: resolved)
                }
            }
        }
        sweep(base)
    }
}

actor DictationModel {
    static let shared = DictationModel()
    private let slot = TranscriptionSlot()
    private var eviction: Task<Void, Never>?
    private var models: CoherePipeline.LoadedModels?

    enum Status: Equatable {
        case missing(Int64)
        case ready
    }

    func status() throws -> Status {
        let assets = try DictationAssets.load()
        let folder = PinnedModelFiles.folder(for: assets)
        if PinnedModelFiles.isChecked(assets, in: folder) {
            return .ready
        }
        let ctcBytes = ParakeetVocabularyBooster.isCachedLocally() ? 0 : ParakeetVocabularyBooster.estimatedBytes
        return .missing(assets.totalBytes + ctcBytes)
    }

    func install(report: @escaping @Sendable (Int64) -> Void) async throws {
        try await slot.perform {
            let assets = try DictationAssets.load()
            let folder = PinnedModelFiles.folder(for: assets)
            let needCtc = !ParakeetVocabularyBooster.isCachedLocally()
            let ctcBytes = needCtc ? ParakeetVocabularyBooster.estimatedBytes : 0
            let totalBytes = assets.totalBytes + ctcBytes
            try await assets.install(in: folder) { done in
                report(min(done, assets.totalBytes))
            }
            if needCtc {
                _ = await ParakeetVocabularyBooster.shared.ensureAvailable(forceRetry: true) { fraction in
                    let clamped = max(0, min(1, fraction))
                    let scaled = assets.totalBytes + Int64(Double(ctcBytes) * clamped)
                    report(min(max(0, totalBytes - 1), scaled))
                }
            }
            report(totalBytes)
        }
    }

    func remove() async throws {
        try await slot.perform {
            try await self.deleteFiles()
            await ParakeetVocabularyBooster.shared.removeCachedModelsIfUnused()
        }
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
        Task {
            await ParakeetVocabularyBooster.shared.unload()
            await SpeechVadEngine.shared.unload()
        }
    }

    func transcribe(_ url: URL, hints: [String] = []) async throws -> String {
        let samples = try AudioConverter().resampleAudioFile(url)
        return try await slot.perform { try await self.decodeSamples(samples, hints: hints) }
    }

    func transcribeSamples(_ samples: [Float], hints: [String] = []) async throws -> String {
        try await slot.perform { try await self.decodeSamples(samples, hints: hints) }
    }

    func transcribePartial(_ url: URL, hints: [String] = []) async throws -> String {
        let samples = try AudioConverter().resampleAudioFile(url)
        return try await slot.perform { try await self.decodeSamples(samples, hints: hints, partial: true) }
    }

    private func decodeSamples(_ samples: [Float], hints: [String], partial: Bool = false) async throws -> String {
        if partial && samples.count < 5_600 { return "" }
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
            loaded = try await CoherePipeline.loadModels(
                encoderDir: dir,
                decoderDir: dir,
                vocabDir: dir,
                model: .transcribe2Nano
            )
            models = loaded
        }
        try Task.checkCancellation()
        let result = try await CoherePipeline().transcribeLong(
            audio: samples,
            models: loaded,
            language: nil,
            transcriptMode: .clean,
            chunking: .pauseAligned(maxSeconds: 20),
            skipSilentWindows: true
        )
        try Task.checkCancellation()
        guard result.cappedWindows == 0 else {
            if partial { return result.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            throw PinnedModelFailure("Try a shorter recording.")
        }
        var raw = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = VoiceVocabulary.currentSnapshotTerms(hints: hints)
        if !partial,
           let tokenTimings = result.tokenTimings,
           !tokenTimings.isEmpty,
           let rescored = await ParakeetVocabularyBooster.shared.rescore(
               transcript: raw,
               tokenTimings: tokenTimings,
               audioSamples: samples,
               terms: terms,
               mode: .cohereDictation
           ),
           rescored.wasModified {
            let updated = rescored.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !updated.isEmpty { raw = updated }
        }
        return VoiceVocabulary.correct(
            raw,
            terms: terms,
            aliases: VoiceVocabulary.currentAliases(),
            shortcuts: partial ? [] : VoiceVocabulary.currentShortcuts()
        )
    }
}
#endif
