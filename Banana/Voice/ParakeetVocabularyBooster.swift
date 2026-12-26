#if BANANA_FEATURE_VOICE
import Foundation
import FluidAudio

actor ParakeetVocabularyBooster {
    static let shared = ParakeetVocabularyBooster()
    static let estimatedBytes: Int64 = 102_802_455

    private let cacheDirectory: URL
    private let allowDownload: Bool
    private var ctcModels: CtcModels?
    private var cachedTerms: [String] = []
    private var cachedMode: Mode?
    private var cachedSession: VocabularyBoostingSession?
    private var downloadTask: Task<CtcModels?, Never>?
    private var lastDownloadFailure: ContinuousClock.Instant?
    private var eviction: Task<Void, Never>?
    private static let retryBackoff: Duration = .seconds(600)

    enum Mode: Equatable, Sendable {
        case cohereDictation
        case dictation
        case meeting

        var config: VocabularyRescorer.Config? {
            switch self {
            case .cohereDictation:
                VocabularyBoostingSession.itnDefaultConfig
            case .dictation, .meeting:
                nil
            }
        }

        var thresholds: VocabularyBoostingSession.Thresholds {
            switch self {
            case .cohereDictation:
                VocabularyBoostingSession.Thresholds(cbw: 1.0, minSimilarity: 0.65)
            case .dictation:
                VocabularyBoostingSession.Thresholds(cbw: 0, minSimilarity: 0.7)
            case .meeting:
                VocabularyBoostingSession.Thresholds(cbw: 1.5, minSimilarity: 0.65)
            }
        }
    }

    init(cacheDirectory: URL? = nil, allowDownload: Bool = true) {
        self.cacheDirectory = cacheDirectory ?? CtcModels.defaultCacheDirectory(for: .ctc110m)
        self.allowDownload = allowDownload
    }

    nonisolated static func isCachedLocally(at directory: URL? = nil) -> Bool {
        let dir = directory ?? CtcModels.defaultCacheDirectory(for: .ctc110m)
        return CtcModels.modelsExist(at: dir)
            && FileManager.default.fileExists(atPath: dir.appending(path: "tokenizer.json").path(percentEncoded: false))
    }

    func unload() {
        eviction?.cancel()
        eviction = nil
        ctcModels = nil
        cachedTerms = []
        cachedMode = nil
        cachedSession = nil
    }

    private func scheduleEviction() {
        eviction?.cancel()
        eviction = Task { [weak self] in
            try? await Task.sleep(for: DictationResidency.idleUnload)
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    func prepare(terms: [String], mode: Mode) async {
        guard !terms.isEmpty, Self.isCachedLocally(at: cacheDirectory) else { return }
        _ = await boostingSession(for: Array(terms.prefix(250)), mode: mode)
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    @discardableResult
    func ensureAvailable(
        forceRetry: Bool = false,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async -> Bool {
        if ctcModels != nil {
            progress?(1)
            scheduleEviction()
            return true
        }
        if let existing = downloadTask {
            let loaded = await existing.value
            if let loaded {
                if ctcModels == nil { ctcModels = loaded }
                lastDownloadFailure = nil
                progress?(1)
                scheduleEviction()
                return true
            }
            return false
        }
        if Self.isCachedLocally(at: cacheDirectory),
           let loaded = try? await CtcModels.loadDirect(from: cacheDirectory, variant: .ctc110m) {
            Self.excludeFromBackup(cacheDirectory)
            ctcModels = loaded
            lastDownloadFailure = nil
            progress?(1)
            scheduleEviction()
            return true
        }
        guard allowDownload else { return false }
        if !forceRetry,
           let failedAt = lastDownloadFailure,
           failedAt.duration(to: .now) < Self.retryBackoff {
            return false
        }
        let dir = cacheDirectory
        let task = Task<CtcModels?, Never> {
            let parent = dir.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if CtcModels.modelsExist(at: dir),
               !FileManager.default.fileExists(atPath: dir.appending(path: "tokenizer.json").path(percentEncoded: false)) {
                try? FileManager.default.removeItem(at: dir)
            }
            let handler: ProgressHandler? = if let progress {
                { @Sendable item in progress(item.fractionCompleted) }
            } else {
                nil
            }
            guard let loaded = try? await CtcModels.downloadAndLoad(
                to: dir,
                variant: .ctc110m,
                progressHandler: handler
            ), FileManager.default.fileExists(atPath: dir.appending(path: "tokenizer.json").path(percentEncoded: false)) else {
                return nil
            }
            Self.excludeFromBackup(dir)
            return loaded
        }
        downloadTask = task
        let loaded = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        downloadTask = nil
        if let loaded {
            ctcModels = loaded
            lastDownloadFailure = nil
            progress?(1)
            scheduleEviction()
            return true
        }
        if !Task.isCancelled { lastDownloadFailure = .now }
        return false
    }

    func prefetchInBackground() {
        guard allowDownload,
              ctcModels == nil,
              downloadTask == nil,
              !Self.isCachedLocally(at: cacheDirectory) else {
            return
        }
        Task(priority: .utility) { [weak self] in
            _ = await self?.ensureAvailable()
        }
    }

    func removeCachedModelsIfUnused() {
        unload()
        let parakeetDir = AsrModels.defaultCacheDirectory(for: .v3)
        guard !AsrModels.modelsExist(at: parakeetDir, version: .v3) else {
            return
        }
        if FileManager.default.fileExists(atPath: cacheDirectory.path(percentEncoded: false)) {
            try? FileManager.default.removeItem(at: cacheDirectory)
        }
    }

    func rescore(
        transcript: String,
        tokenTimings: [TokenTiming],
        fileURL: URL,
        terms: [String],
        mode: Mode
    ) async -> VocabularyRescorer.RescoreOutput? {
        guard let session = await sessionWithCandidates(
            transcript: transcript,
            tokenTimings: tokenTimings,
            terms: terms,
            mode: mode
        ) else {
            return nil
        }
        guard let audioSamples = try? AudioConverter().resampleAudioFile(fileURL),
              !audioSamples.isEmpty else {
            return nil
        }
        let result = await session.rescore(
            text: transcript,
            tokenTimings: tokenTimings,
            audioSamples: audioSamples
        )
        scheduleEviction()
        return result
    }

    func rescore(
        transcript: String,
        tokenTimings: [TokenTiming],
        audioSamples: [Float],
        terms: [String],
        mode: Mode
    ) async -> VocabularyRescorer.RescoreOutput? {
        guard !audioSamples.isEmpty,
              let session = await sessionWithCandidates(
                  transcript: transcript,
                  tokenTimings: tokenTimings,
                  terms: terms,
                  mode: mode
              ) else {
            return nil
        }
        let result = await session.rescore(
            text: transcript,
            tokenTimings: tokenTimings,
            audioSamples: audioSamples
        )
        scheduleEviction()
        return result
    }

    private func sessionWithCandidates(
        transcript: String,
        tokenTimings: [TokenTiming],
        terms: [String],
        mode: Mode
    ) async -> VocabularyBoostingSession? {
        guard !terms.isEmpty, !tokenTimings.isEmpty else { return nil }
        let cappedTerms = Array(terms.prefix(250))
        guard let session = await boostingSession(for: cappedTerms, mode: mode) else {
            return nil
        }
        guard session.hasCTCRescoringCandidates(text: transcript, tokenTimings: tokenTimings) else {
            return nil
        }
        return session
    }

    private func boostingSession(for terms: [String], mode: Mode) async -> VocabularyBoostingSession? {
        if let cachedSession, cachedMode == mode, cachedTerms == terms {
            scheduleEviction()
            return cachedSession
        }
        let loadedModels: CtcModels
        if let ctcModels {
            loadedModels = ctcModels
        } else {
            guard Self.isCachedLocally(at: cacheDirectory),
                  let models = try? await CtcModels.loadDirect(from: cacheDirectory, variant: .ctc110m) else {
                return nil
            }
            Self.excludeFromBackup(cacheDirectory)
            ctcModels = models
            loadedModels = models
        }
        scheduleEviction()
        let context = CustomVocabularyContext(terms: terms.map { CustomVocabularyTerm(text: $0) })
        guard let session = try? await VocabularyBoostingSession(
            vocabulary: context,
            ctcModels: loadedModels,
            config: mode.config,
            thresholds: mode.thresholds
        ) else {
            return nil
        }
        cachedTerms = terms
        cachedMode = mode
        cachedSession = session
        return session
    }

    struct ReplacementPatch: Sendable, Equatable {
        let replacementWord: String
        let wordRange: Range<Int>
    }

    nonisolated static func applyReplacements(
        _ replacements: [VocabularyRescorer.RescoringResult],
        to timings: [WordTiming]
    ) -> [WordTiming] {
        let patches = replacements.compactMap { replacement -> ReplacementPatch? in
            guard replacement.shouldReplace,
                  let text = replacement.replacementWord,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let range = replacement.wordRange else {
                return nil
            }
            return ReplacementPatch(replacementWord: text, wordRange: range)
        }
        return applyPatches(patches, to: timings)
    }

    nonisolated static func applyPatches(
        _ patches: [ReplacementPatch],
        to timings: [WordTiming]
    ) -> [WordTiming] {
        var updated = timings
        let valid = patches
            .filter { patch in
                let text = patch.replacementWord.trimmingCharacters(in: .whitespacesAndNewlines)
                return !text.isEmpty
                    && !patch.wordRange.isEmpty
                    && patch.wordRange.lowerBound >= 0
                    && patch.wordRange.upperBound <= timings.count
            }
            .sorted { $0.wordRange.lowerBound > $1.wordRange.lowerBound }

        var lastReplacedLower = Int.max
        for item in valid {
            let range = item.wordRange
            guard range.upperBound <= lastReplacedLower else {
                continue
            }
            var tokens = item.replacementWord.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !tokens.isEmpty else { continue }
            let leading = leadingPunctuation(in: updated[range.lowerBound].word)
            let trailing = trailingPunctuation(in: updated[range.upperBound - 1].word)
            if !leading.isEmpty, leadingPunctuation(in: tokens[0]).isEmpty {
                tokens[0] = leading + tokens[0]
            }
            if !trailing.isEmpty, trailingPunctuation(in: tokens[tokens.count - 1]).isEmpty {
                tokens[tokens.count - 1] += trailing
            }
            let start = updated[range.lowerBound].startTime
            let end = max(start, updated[range.upperBound - 1].endTime)
            let step = (end - start) / Double(tokens.count)
            let newTimings = tokens.enumerated().map { index, token in
                WordTiming(
                    word: token,
                    startTime: start + Double(index) * step,
                    endTime: index + 1 == tokens.count ? end : start + Double(index + 1) * step
                )
            }
            updated.replaceSubrange(range, with: newTimings)
            lastReplacedLower = range.lowerBound
        }
        return updated
    }

    nonisolated private static func leadingPunctuation(in word: String) -> String {
        String(word.prefix { !($0.isLetter || $0.isNumber) })
    }

    nonisolated private static func trailingPunctuation(in word: String) -> String {
        String(word.reversed().prefix { !($0.isLetter || $0.isNumber) }.reversed())
    }
}
#endif
