#if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
import Foundation
import AVFoundation
import Speech
#if canImport(FluidAudio)
import FluidAudio
#endif

enum LocalTranscriptionEngine: String, CaseIterable, Identifiable {
    case apple
    case parakeet

    static let defaultsKey = "localTranscriptionEngine"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: return "Apple (built in)"
        case .parakeet: return "Parakeet (local)"
        }
    }

    static var selected: Self {
        get { Self(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .apple }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

enum TranscriptionService {

    struct FeedTranscript: Sendable {
        var words: [TranscriptWord]
        var speakerNames: [Int: String]
    }

    static func feedTranscript(from source: EpisodeTranscriptSource) async -> FeedTranscript? {
        guard let data = await FeedTranscriptParser.fetch(source.url) else { return nil }
        let type = (source.type ?? source.url.pathExtension).lowercased()
        if type.contains("json") || data.first(where: { !$0.isASCIIWhitespace }) == UInt8(ascii: "{") {
            return parsePodcastingJSON(data)
        }
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let cues = FeedTranscriptParser.parseTimedText(text)
        guard !cues.isEmpty else { return nil }

        var names: [String: Int] = [:]
        var displayNames: [Int: String] = [:]
        let words = cues.flatMap { cue -> [TranscriptWord] in
            let speaker = cue.speaker.map { name -> Int in
                if let existing = names[name] { return existing }
                let index = names.count
                names[name] = index
                displayNames[index] = name
                return index
            }
            return FeedTranscriptParser.interpolateWords(in: (cue.start, cue.end, cue.text), speaker: speaker)
        }
        return FeedTranscript(words: words, speakerNames: displayNames)
    }

    static func parseTimedText(_ raw: String) -> [(start: TimeInterval, end: TimeInterval, text: String)] {
        FeedTranscriptParser.parseTimedText(raw).map { ($0.start, $0.end, $0.text) }
    }

    private struct PodcastingJSONTranscript: Decodable {
        struct Segment: Decodable {
            var speaker: String?
            var startTime: TimeInterval
            var endTime: TimeInterval?
            var body: String
        }
        var segments: [Segment]
    }

    private static func parsePodcastingJSON(_ data: Data) -> FeedTranscript? {
        guard let document = try? JSONDecoder().decode(PodcastingJSONTranscript.self, from: data),
              !document.segments.isEmpty else { return nil }
        var names: [String: Int] = [:]
        var displayNames: [Int: String] = [:]
        var words: [TranscriptWord] = []

        for (index, segment) in document.segments.enumerated() {
            let body = segment.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty, segment.startTime >= 0 else { continue }
            let nextStart = document.segments.indices.contains(index + 1)
                ? document.segments[index + 1].startTime : nil
            let estimated = segment.startTime + max(1, Double(body.count) / 14)
            let end = max(segment.startTime, segment.endTime ?? nextStart ?? estimated)
            let speaker = segment.speaker.flatMap { raw -> Int? in
                let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                if let existing = names[name] { return existing }
                let value = names.count
                names[name] = value
                displayNames[value] = name
                return value
            }
            words.append(contentsOf: FeedTranscriptParser.interpolateWords(
                in: (segment.startTime, end, body), speaker: speaker))
        }
        guard !words.isEmpty else { return nil }
        return FeedTranscript(words: words, speakerNames: displayNames)
    }

    static var onDeviceAvailable: Bool { if #available(iOS 26, *) { return true } else { return false } }

    enum Stage: Sendable {
        case installingModel
        case transcribing(Double)
    }

    static var parakeetAvailable: Bool {
        #if canImport(FluidAudio)
        return true
        #else
        return false
        #endif
    }

    static func transcribeParakeet(
        fileURL: URL,
        vocabularyTerms: [String] = [],
        stage: (@Sendable (Stage) -> Void)? = nil
    ) async throws -> [TranscriptWord] {
        #if canImport(FluidAudio)
        stage?(.installingModel)
        let words = try await ParakeetTranscriber.slot.perform {
            try await ParakeetTranscriber.shared.transcribe(fileURL, vocabularyTerms: vocabularyTerms) { progress in
                stage?(.transcribing(progress))
            }
        }
        stage?(.transcribing(1))
        return words
        #else
        throw CocoaError(.featureUnsupported)
        #endif
    }

    @available(iOS 26, *)
    static func supportedLocale() async -> Locale {
        let current = Locale.current
        let supported = await SpeechTranscriber.supportedLocales
        if let exact = supported.first(where: { $0.identifier(.bcp47) == current.identifier(.bcp47) }) {
            return exact
        }
        if let language = current.language.languageCode?.identifier,
           let sameLanguage = supported.first(where: { $0.language.languageCode?.identifier == language }) {
            return sameLanguage
        }
        return supported.first ?? current
    }

    @available(iOS 26, *)
    static func reserveLocale(_ locale: Locale) async {
        let reserved = await AssetInventory.reservedLocales
        if reserved.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) { return }

        if reserved.count >= AssetInventory.maximumReservedLocales, let oldest = reserved.first {
            _ = await AssetInventory.release(reservedLocale: oldest)
        }
        _ = try? await AssetInventory.reserve(locale: locale)
    }

    static func duration(of fileURL: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: fileURL),
              file.processingFormat.sampleRate > 0 else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    @available(iOS 26, *)
    static func transcribeSegment(fileURL: URL, startSeconds: Double, seconds: Double,
                                  priority: TaskPriority? = .userInitiated,
                                  retention: SpeechAnalyzer.Options.ModelRetention = .processLifetime,
                                  contextualStrings: [String] = [],
                                  stage: (@Sendable (Stage) -> Void)? = nil,
                                  checkpoint: (@Sendable ([TranscriptWord]) -> Void)? = nil) async throws -> [TranscriptWord] {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("seg-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: tmp) }

        try AudioSegmentWriter.write(from: fileURL, startSeconds: startSeconds, seconds: seconds, to: tmp)
        @Sendable func rebase(_ words: [TranscriptWord]) -> [TranscriptWord] {
            words.map {
                TranscriptWord(text: $0.text, start: $0.start + startSeconds,
                               end: $0.end + startSeconds, speaker: $0.speaker)
            }
        }
        let words = try await transcribeOnDevice(fileURL: tmp, priority: priority, retention: retention,
                                                 contextualStrings: contextualStrings,
                                                 stage: stage) { partial in
            checkpoint?(rebase(partial))
        }
        return rebase(words)
    }

    @available(iOS 26, *)
    static func transcribeOnDevice(fileURL: URL,
                                   priority: TaskPriority? = .userInitiated,
                                   retention: SpeechAnalyzer.Options.ModelRetention = .processLifetime,
                                   contextualStrings: [String] = [],
                                   stage: (@Sendable (Stage) -> Void)? = nil,
                                   checkpoint: (@Sendable ([TranscriptWord]) -> Void)? = nil) async throws -> [TranscriptWord] {
        let audioFile = try AVAudioFile(forReading: fileURL)
        let sampleRate = audioFile.processingFormat.sampleRate
        let totalSeconds = sampleRate > 0 ? Double(audioFile.length) / sampleRate : 0

        let locale = await supportedLocale()

        let transcriber = SpeechTranscriber(locale: locale,
                                            transcriptionOptions: [],
                                            reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])

        stage?(.installingModel)
        await reserveLocale(locale)

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        let options: SpeechAnalyzer.Options? = priority.map {
            .init(priority: $0, modelRetention: retention)
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: options)
        if !contextualStrings.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = Array(contextualStrings.prefix(90))
            try? await analyzer.setContext(context)
        }
        let started = Date()
        stage?(.transcribing(0))

        let collector = Task { () -> [TranscriptWord] in
            var words: [TranscriptWord] = []
            var lastPercent = -1
            var lastCheckpoint = Date()
            var checkpointedCount = 0
            for try await result in transcriber.results {
                try Task.checkCancellation()
                let attributed = result.text
                for run in attributed.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let token = String(attributed[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !token.isEmpty else { continue }
                    words.append(TranscriptWord(text: token, start: range.start.seconds, end: range.end.seconds, speaker: nil))

                    if let stage, totalSeconds > 0 {
                        let fraction = min(1, range.end.seconds / totalSeconds)
                        let permille = Int(fraction * 1000)
                        if permille > lastPercent {
                            lastPercent = permille
                            stage(.transcribing(fraction))
                        }
                    }
                }
                if let checkpoint, Date().timeIntervalSince(lastCheckpoint) > 20 {
                    lastCheckpoint = Date()
                    if checkpointedCount < words.count {
                        checkpoint(Array(words[checkpointedCount...]))
                        checkpointedCount = words.count
                    }
                }
            }
            return words
        }

        defer { collector.cancel() }
        let words = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await collector.value
        } onCancel: {
            collector.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        try Task.checkCancellation()

        let elapsed = Date().timeIntervalSince(started)
        if elapsed > 0, totalSeconds > 0 {
            Log.wake.notice("""
                transcribe: \(Int(totalSeconds))s audio in \(Int(elapsed))s \
                (\(String(format: "%.1f", totalSeconds / elapsed))× realtime, \(words.count) words)
                """)
        }
        return words
    }
}

#if canImport(FluidAudio)
private actor ParakeetTranscriber {
    static let shared = ParakeetTranscriber()
    static let slot = TranscriptionSlot()
    private var manager: AsrManager?

    func transcribe(
        _ fileURL: URL,
        vocabularyTerms: [String] = [],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [TranscriptWord] {
        try Task.checkCancellation()
        let manager = try await loadedManager()
        try Task.checkCancellation()
        #if BANANA_FEATURE_VOICE
        if !vocabularyTerms.isEmpty {
            _ = await ParakeetVocabularyBooster.shared.ensureAvailable()
        }
        #endif
        try Task.checkCancellation()
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        progress(0)
        let progressTask = Task {
            let stream = await manager.transcriptionProgressStream
            do {
                for try await fraction in stream where !Task.isCancelled {
                    progress(fraction)
                }
            } catch { }
        }
        defer { progressTask.cancel() }
        let result = try await manager.transcribe(fileURL, decoderState: &state)
        try Task.checkCancellation()
        var timings = buildWordTimings(from: result.tokenTimings ?? [])
        #if BANANA_FEATURE_VOICE
        if !vocabularyTerms.isEmpty,
           !timings.isEmpty,
           let tokenTimings = result.tokenTimings,
           let rescored = await ParakeetVocabularyBooster.shared.rescore(
               transcript: result.text,
               tokenTimings: tokenTimings,
               fileURL: fileURL,
               terms: vocabularyTerms,
               mode: .meeting
           ),
           rescored.wasModified {
            timings = ParakeetVocabularyBooster.applyReplacements(rescored.replacements, to: timings)
        }
        #endif
        if !timings.isEmpty {
            return timings.map {
                TranscriptWord(text: $0.word, start: $0.startTime, end: $0.endTime, speaker: nil)
            }
        }

        let tokens = result.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let step = result.duration / Double(max(1, tokens.count))
        return tokens.enumerated().map {
            TranscriptWord(text: $0.element, start: Double($0.offset) * step,
                           end: Double($0.offset + 1) * step, speaker: nil)
        }
    }

    private func loadedManager() async throws -> AsrManager {
        if let manager { return manager }
        let models = try await AsrModels.downloadAndLoad(version: .v3)
        try Task.checkCancellation()
        let loaded = AsrManager(config: .default)
        try await loaded.loadModels(models)
        manager = loaded
        return loaded
    }
}
#endif

private extension UInt8 {
    var isASCIIWhitespace: Bool { self == 0x20 || self == 0x09 || self == 0x0A || self == 0x0D }
}
#endif
