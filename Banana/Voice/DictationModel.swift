#if BANANA_FEATURE_VOICE
import CoreML
import Foundation
import FluidAudio
import os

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

    static let optimizedModelKey = "dictationOptimizedModel"

    static func specialization(revision: String, variant: String, system: String) -> String {
        [revision, variant, system].joined(separator: "/")
    }

    static var installedSpecialization: String? {
        guard let assets = try? DictationAssets.load() else { return nil }
        return specialization(revision: assets.revision, variant: DictationModelConfiguration.fastPath.variant,
                              system: ProcessInfo.processInfo.operatingSystemVersionString)
    }

    static var parallelDownloads: Bool {
        #if os(iOS)
        let process = ProcessInfo.processInfo
        return canPrepare(lowPower: process.isLowPowerModeEnabled, thermal: process.thermalState,
                          availableMB: Double(os_proc_available_memory()) / 1_048_576)
        #else
        return false
        #endif
    }

    static func canPrepare(lowPower: Bool, thermal: ProcessInfo.ThermalState, availableMB: Double?) -> Bool {
        guard !lowPower, thermal == .nominal || thermal == .fair, let availableMB else { return false }
        return availableMB >= 2_048
    }

    static func canPrewarm(active: Bool, authorized: Bool, lowPower: Bool, thermal: ProcessInfo.ThermalState,
                           availableMB: Double?, lastPressure: ContinuousClock.Instant?, lastAttempt: ContinuousClock.Instant? = nil,
                           busy: Bool = false, now: ContinuousClock.Instant = .now) -> Bool {
        guard active, authorized, !busy, canPrepare(lowPower: lowPower, thermal: thermal, availableMB: availableMB) else { return false }
        if let lastAttempt, lastAttempt.duration(to: now) < .seconds(60) { return false }
        return lastPressure.map { $0.duration(to: now) >= idleUnload } ?? true
    }
}

struct DictationInstallProgress: Sendable {
    let modelBytes: Int64
    let vocabularyBytes: Int64
    private(set) var modelDone: Int64 = 0
    private(set) var vocabularyDone: Int64 = 0

    mutating func update(model: Int64? = nil, vocabulary: Double? = nil) -> Int64? {
        let previous = modelDone + vocabularyDone
        if let model { modelDone = max(modelDone, min(modelBytes, model)) }
        if let vocabulary, vocabulary.isFinite {
            let fraction = max(0, min(1, vocabulary))
            vocabularyDone = max(vocabularyDone, Int64(Double(vocabularyBytes) * fraction))
        }
        let reported = min(modelDone + vocabularyDone, max(0, modelBytes + vocabularyBytes - 1))
        return reported > previous ? reported : nil
    }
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
    var slotWaitMs = 0
}

struct DictationOutcome: Equatable, Sendable {
    var text: String
    var stages = DictationStages()
}

actor DictationModel {
    static let shared = DictationModel(reportLoad: { outcome, milliseconds, source, engineMs in
        if outcome == "success", let key = DictationResidency.installedSpecialization {
            UserDefaults.standard.set(key, forKey: DictationResidency.optimizedModelKey)
        }
        Task { @MainActor in
            VoiceSession.diagnostics("🎙 dictation startup", "\(outcome) · \(source.rawValue) · load and warmup \(milliseconds) ms · engine \(engineMs) ms")
            PerformanceTelemetry.shared.feature(.dictationLoad, outcome: outcome, durationMs: milliseconds, source: source)
        }
    })
    static let warmUpSamples = [Float](repeating: 0, count: 16_000)

    private let slot = TranscriptionSlot()
    private let engine: DictationEngine
    private let idleUnload: Duration
    private let unloadCompanions: @Sendable () async -> Void
    private let prepareCompanions: @Sendable (_ hints: [String]) async -> Void
    private var eviction: Task<Void, Never>?
    private var recognizer: DictationRecognizer?
    private var residencyGeneration: UInt64 = 0
    private(set) var loadCount = 0
    private var loadMs = 0
    private let reportLoad: @Sendable (String, Int, PerformanceTelemetry.Source, Int) -> Void

    init(
        engine: DictationEngine = .cohereNano,
        reportLoad: @escaping @Sendable (String, Int, PerformanceTelemetry.Source, Int) -> Void = { _, _, _, _ in },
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
        self.reportLoad = reportLoad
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

    func install(allowParallelDownloads: Bool = true, report: @escaping @Sendable (Int64) -> Void) async throws {
        try await slot.perform {
            let assets = try DictationAssets.load()
            let folder = PinnedModelFiles.folder(for: assets)
            let needCtc = !ParakeetVocabularyBooster.isCachedLocally()
            let ctcBytes = needCtc ? ParakeetVocabularyBooster.estimatedBytes : 0
            let progress = OSAllocatedUnfairLock(initialState: DictationInstallProgress(
                modelBytes: assets.totalBytes, vocabularyBytes: ctcBytes
            ))
            let downloadModel: @Sendable () async throws -> Void = {
                try await assets.install(in: folder) { done in
                    if let value = progress.withLock({ $0.update(model: done) }) { report(value) }
                }
            }
            let downloadVocabulary: @Sendable () async -> Void = {
                guard needCtc, !Task.isCancelled else { return }
                _ = await ParakeetVocabularyBooster.shared.ensureAvailable(forceRetry: true) { fraction in
                    if let value = progress.withLock({ $0.update(vocabulary: fraction) }) { report(value) }
                }
            }
            if needCtc && allowParallelDownloads && DictationResidency.parallelDownloads {
                async let vocabulary: Void = downloadVocabulary()
                try await downloadModel()
                await vocabulary
            } else {
                try await downloadModel()
                await downloadVocabulary()
            }
            try Task.checkCancellation()
            report(assets.totalBytes + ctcBytes)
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
        UserDefaults.standard.removeObject(forKey: DictationResidency.optimizedModelKey)
        let folder = PinnedModelFiles.folder(for: try DictationAssets.load())
        if FileManager.default.fileExists(atPath: folder.decodedPathWithoutTrailingSlashes) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    func unload() {
        residencyGeneration &+= 1
        eviction?.cancel()
        eviction = nil
        recognizer = nil
        let companions = unloadCompanions
        Task { await companions() }
    }

    func prepareUpgradeIfNeeded() async throws {
        guard recognizer == nil else { return }
        try await prepareUpgradeIfNeeded(
            expected: DictationResidency.installedSpecialization,
            completed: UserDefaults.standard.string(forKey: DictationResidency.optimizedModelKey),
            installed: { try Self.hasVerifiedFiles() }
        )
    }

    func prepareUpgradeIfNeeded(
        expected: String?, completed: String?, installed: @Sendable () throws -> Bool
    ) async throws {
        guard let expected, expected != completed else { return }
        try await prewarmIfInstalled(installed: installed)
    }

    nonisolated static func hasVerifiedFiles() throws -> Bool {
        let assets = try DictationAssets.load()
        return PinnedModelFiles.isChecked(assets, in: PinnedModelFiles.folder(for: assets))
    }

    func prewarmIfInstalled(installed: @Sendable () throws -> Bool = { try DictationModel.hasVerifiedFiles() }) async throws {
        guard recognizer == nil, !Task.isCancelled, try installed() else { return }
        let generation = residencyGeneration
        try await slot.perform { try await self.prewarmOnce(generation: generation) }
    }

    private func prewarmOnce(generation: UInt64) async throws {
        guard recognizer == nil else { return }
        try Task.checkCancellation()
        _ = try await loadedRecognizer(source: .prewarm, requestedGeneration: generation)
    }

    func prepareInstalledRecognizer() async throws {
        let generation = residencyGeneration
        try await slot.perform { _ = try await self.loadedRecognizer(source: .prepare, requestedGeneration: generation) }
    }

    func prepare(hints: [String] = []) async throws {
        let companions = prepareCompanions
        async let prepared: Void = companions(hints)
        try await prepareInstalledRecognizer()
        await prepared
    }

    func transcribe(_ url: URL, hints: [String] = []) async throws -> String {
        let samples = try AudioConverter().resampleAudioFile(url)
        return try await slot.perform { try await self.decodeSamples(samples, hints: hints) }.text
    }

    func transcribeDetailed(_ samples: [Float], hints: [String] = []) async throws -> DictationOutcome {
        let submitted = ContinuousClock.now
        return try await slot.perform {
            let wait = Self.milliseconds(since: submitted)
            var result = try await self.decodeSamples(samples, hints: hints)
            result.stages.slotWaitMs = wait
            return result
        }
    }

    func transcribePartial(_ samples: [Float], hints: [String] = []) async throws -> String {
        try await slot.perform { try await self.decodeSamples(samples, hints: hints, partial: true) }.text
    }

    private func loadedRecognizer(
        source: PerformanceTelemetry.Source = .demand,
        requestedGeneration: UInt64? = nil
    ) async throws -> DictationRecognizer {
        let generation = residencyGeneration
        if let requestedGeneration, requestedGeneration != generation { throw CancellationError() }
        keepResident()
        if let recognizer { return recognizer }
        let started = ContinuousClock.now
        var outcome = "failure"
        var engineMs = 0
        defer { reportLoad(Task.isCancelled ? "cancelled" : outcome, Self.milliseconds(since: started), source, engineMs) }
        let loaded = try await engine.load()
        engineMs = Self.milliseconds(since: started)
        if source != .demand && generation != residencyGeneration {
            outcome = "cancelled"
            throw CancellationError()
        }
        if source != .demand { try Task.checkCancellation() }
        _ = try await loaded.recognize(Self.warmUpSamples, false)
        if source != .demand { try Task.checkCancellation() }
        if source != .demand && generation != residencyGeneration {
            outcome = "cancelled"
            throw CancellationError()
        }
        outcome = "success"
        loadCount += 1
        loadMs = Self.milliseconds(since: started)
        guard generation == residencyGeneration else { return loaded }
        recognizer = loaded
        if source == .prewarm { keepResident(for: .seconds(60)) }
        return loaded
    }

    private func keepResident(for duration: Duration? = nil) {
        eviction?.cancel()
        let idle = duration.map { min($0, idleUnload) } ?? idleUnload
        eviction = Task { [weak self] in
            try? await Task.sleep(for: idle)
            await self?.unloadIfIdle()
        }
    }

    private func unloadIfIdle() {
        guard !Task.isCancelled else { return }
        unload()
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
