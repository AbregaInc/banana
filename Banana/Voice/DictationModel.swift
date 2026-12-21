#if BANANA_FEATURE_VOICE
import CoreML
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
        let basePath = base.decodedPathWithoutTrailingSlashes
        let expectedFiles = Set(files.keys.map { base.appending(path: $0).standardizedFileURL.decodedPathWithoutTrailingSlashes })
            .union([base.appending(path: ".checked").standardizedFileURL.decodedPathWithoutTrailingSlashes])
        var expectedDirs: Set<String> = [basePath]
        for key in files.keys {
            var dir = base.appending(path: key).standardizedFileURL.deletingLastPathComponent()
            while dir.decodedPathWithoutTrailingSlashes.count > basePath.count {
                expectedDirs.insert(dir.decodedPathWithoutTrailingSlashes)
                let parent = dir.deletingLastPathComponent()
                if parent.decodedPathWithoutTrailingSlashes == dir.decodedPathWithoutTrailingSlashes { break }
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
                let path = resolved.decodedPathWithoutTrailingSlashes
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

struct DictationModelConfiguration: Equatable, Sendable {
    let variant: String
    let encoderComputeUnits: MLComputeUnits
    let decoderComputeUnits: MLComputeUnits

    static let fastPath = DictationModelConfiguration(
        variant: "q8",
        encoderComputeUnits: .cpuAndNeuralEngine,
        decoderComputeUnits: .cpuAndNeuralEngine
    )
}

enum DictationResidency {
    static let idleUnload: Duration = .seconds(600)
}

struct DictationRecognition: Sendable {
    var text: String
    var tokenTimings: [TokenTiming]?
    var cappedWindows: Int
}

struct DictationRecognizer: Sendable {
    var recognize: @Sendable (_ samples: [Float], _ skipSilentWindows: Bool) async throws -> DictationRecognition
}

struct DictationEngine: Sendable {
    var load: @Sendable () async throws -> DictationRecognizer

    static let cohereNano = DictationEngine {
        let assets = try DictationAssets.load()
        let folder = PinnedModelFiles.folder(for: assets)
        guard PinnedModelFiles.isChecked(assets, in: folder) else {
            throw PinnedModelFailure("Download dictation first.")
        }
        let configuration = DictationModelConfiguration.fastPath
        let dir = folder.appending(path: configuration.variant)
        let models = try await CoherePipeline.loadModels(
            encoderDir: dir,
            decoderDir: dir,
            vocabDir: dir,
            model: .transcribe2Nano,
            encoderComputeUnits: configuration.encoderComputeUnits,
            decoderComputeUnits: configuration.decoderComputeUnits
        )
        return DictationRecognizer { samples, skipSilentWindows in
            let result = try await CoherePipeline().transcribeLong(
                audio: samples,
                models: models,
                language: nil,
                transcriptMode: .clean,
                chunking: .pauseAligned(maxSeconds: 20),
                skipSilentWindows: skipSilentWindows
            )
            return DictationRecognition(
                text: result.text,
                tokenTimings: result.tokenTimings,
                cappedWindows: result.cappedWindows
            )
        }
    }
}

struct DictationStages: Equatable, Sendable {
    var loadMs = 0
    var recognizeMs = 0
    var refineMs = 0
}

struct DictationOutcome: Equatable, Sendable {
    var text: String
    var stages = DictationStages()
}

actor DictationModel {
    static let shared = DictationModel()
    static let warmUpSamples = [Float](repeating: 0, count: 16_000)

    private let slot = TranscriptionSlot()
    private let engine: DictationEngine
    private let idleUnload: Duration
    private let unloadCompanions: @Sendable () async -> Void
    private let prepareCompanions: @Sendable (_ hints: [String]) async -> Void
    private var eviction: Task<Void, Never>?
    private var recognizer: DictationRecognizer?
    private(set) var loadCount = 0
    private var loadMs = 0

    init(
        engine: DictationEngine = .cohereNano,
        idleUnload: Duration = DictationResidency.idleUnload,
        prepareCompanions: @escaping @Sendable (_ hints: [String]) async -> Void = { hints in
            async let vad: Void = SpeechVadEngine.shared.prepareIfCached()
            async let booster: Void = ParakeetVocabularyBooster.shared.prepare(
                terms: VoiceVocabulary.currentSnapshotTerms(hints: hints),
                mode: .cohereDictation
            )
            _ = await (vad, booster)
        },
        unloadCompanions: @escaping @Sendable () async -> Void = {
            await ParakeetVocabularyBooster.shared.unload()
            await SpeechVadEngine.shared.unload()
        }
    ) {
        self.engine = engine
        self.idleUnload = idleUnload
        self.prepareCompanions = prepareCompanions
        self.unloadCompanions = unloadCompanions
    }

    enum Status: Equatable {
        case missing(Int64)
        case ready
    }

    var isLoaded: Bool { recognizer != nil }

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
        if FileManager.default.fileExists(atPath: folder.decodedPathWithoutTrailingSlashes) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    func unload() {
        eviction?.cancel()
        eviction = nil
        recognizer = nil
        let companions = unloadCompanions
        Task { await companions() }
    }

    func prepare(hints: [String] = []) async throws {
        let companions = prepareCompanions
        async let prepared: Void = companions(hints)
        try await slot.perform { _ = try await self.loadedRecognizer() }
        await prepared
    }

    func transcribe(_ url: URL, hints: [String] = []) async throws -> String {
        let samples = try AudioConverter().resampleAudioFile(url)
        return try await slot.perform { try await self.decodeSamples(samples, hints: hints) }.text
    }

    func transcribeSamples(_ samples: [Float], hints: [String] = []) async throws -> String {
        try await transcribeDetailed(samples, hints: hints).text
    }

    func transcribeDetailed(_ samples: [Float], hints: [String] = []) async throws -> DictationOutcome {
        try await slot.perform { try await self.decodeSamples(samples, hints: hints) }
    }

    func transcribePartial(_ samples: [Float], hints: [String] = []) async throws -> String {
        try await slot.perform { try await self.decodeSamples(samples, hints: hints, partial: true) }.text
    }

    private func loadedRecognizer() async throws -> DictationRecognizer {
        keepResident()
        if let recognizer { return recognizer }
        let started = ContinuousClock.now
        let loaded = try await engine.load()
        _ = try await loaded.recognize(Self.warmUpSamples, false)
        recognizer = loaded
        loadCount += 1
        loadMs = Self.milliseconds(since: started)
        return loaded
    }

    private func keepResident() {
        eviction?.cancel()
        let idle = idleUnload
        eviction = Task { [weak self] in
            try? await Task.sleep(for: idle)
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds) * 1_000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
    }

    private func decodeSamples(_ samples: [Float], hints: [String], partial: Bool = false) async throws -> DictationOutcome {
        if partial && samples.count < 5_600 { return DictationOutcome(text: "") }
        guard !CoherePipeline.isEffectivelySilent(samples[...]) else { return DictationOutcome(text: "") }
        loadMs = 0
        let recognizer = try await loadedRecognizer()
        var stages = DictationStages(loadMs: loadMs)
        try Task.checkCancellation()
        let recognizeStarted = ContinuousClock.now
        let result = try await recognizer.recognize(samples, true)
        stages.recognizeMs = Self.milliseconds(since: recognizeStarted)
        try Task.checkCancellation()
        guard result.cappedWindows == 0 else {
            if partial { return DictationOutcome(text: result.text.trimmingCharacters(in: .whitespacesAndNewlines), stages: stages) }
            throw PinnedModelFailure("Try a shorter recording.")
        }
        let refineStarted = ContinuousClock.now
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
        let text = VoiceVocabulary.correct(
            raw,
            terms: terms,
            aliases: VoiceVocabulary.currentAliases(),
            shortcuts: partial ? [] : VoiceVocabulary.currentShortcuts()
        )
        stages.refineMs = Self.milliseconds(since: refineStarted)
        return DictationOutcome(text: text, stages: stages)
    }
}
#endif
