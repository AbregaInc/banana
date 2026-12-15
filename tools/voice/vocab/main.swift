import AVFoundation
import FluidAudio
import Foundation

struct CorpusFile: Decodable {
    struct Term: Decodable {
        let term: String
        let category: String
    }

    let targets: [Term]
    let distractors: [Term]
}

struct Observation: Encodable {
    let model: String
    let vocabSize: Int
    let clip: String
    let text: String
    let decodeSeconds: Double
    let loadSeconds: Double
    let peakBytes: Int64
    let ctcAppliedCount: Int
}

struct DecodedClip {
    let clip: String
    let text: String
    let tokenTimings: [TokenTiming]
    let samples: [Float]
    let asrSeconds: Double
}

func vocabTerms(from corpus: CorpusFile, size: Int) -> [String] {
    let targets = corpus.targets.map(\.term)
    if size <= targets.count { return targets }
    let needed = size - targets.count
    return targets + corpus.distractors.prefix(needed).map(\.term)
}

func fallbackTokenTimings(for text: String, duration: Double) -> [TokenTiming] {
    let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return [] }
    let totalDuration = max(duration, Double(words.count) * 0.25)
    let step = totalDuration / Double(words.count)
    return words.enumerated().map { idx, word in
        TokenTiming(
            token: " " + word,
            tokenId: -1,
            startTime: Double(idx) * step,
            endTime: Double(idx + 1) * step,
            confidence: 0.5
        )
    }
}

func buildSessions(
    termsList: [(Int, [String])],
    ctcModels: CtcModels,
    config: VocabularyRescorer.Config?,
    thresholds: VocabularyBoostingSession.Thresholds
) async throws -> [Int: VocabularyBoostingSession] {
    var out: [Int: VocabularyBoostingSession] = [:]
    for (size, terms) in termsList {
        let context = CustomVocabularyContext(terms: terms.map { CustomVocabularyTerm(text: $0) })
        out[size] = try await VocabularyBoostingSession(
            vocabulary: context,
            ctcModels: ctcModels,
            config: config,
            thresholds: thresholds
        )
    }
    return out
}

func peakRSSBytes() -> Int64 {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Int64(usage.ru_maxrss)
}

func runCtcVariant(
    modelName: String,
    clip: DecodedClip,
    terms: [String],
    session: VocabularyBoostingSession,
    loadSeconds: Double,
    output: FileHandle
) async throws {
    let t0 = ProcessInfo.processInfo.systemUptime
    var text = clip.text
    var applied = 0
    if !clip.tokenTimings.isEmpty,
       session.hasCTCRescoringCandidates(text: clip.text, tokenTimings: clip.tokenTimings),
       let rescored = await session.rescore(
           text: clip.text,
           tokenTimings: clip.tokenTimings,
           audioSamples: clip.samples
       ),
       rescored.wasModified {
        text = rescored.text
        applied = rescored.replacements.filter(\.shouldReplace).count
    }
    text = VoiceVocabulary.correct(text, terms: terms)
    let postSeconds = ProcessInfo.processInfo.systemUptime - t0
    let row = Observation(
        model: modelName,
        vocabSize: terms.count,
        clip: clip.clip,
        text: text,
        decodeSeconds: clip.asrSeconds + postSeconds,
        loadSeconds: loadSeconds,
        peakBytes: peakRSSBytes(),
        ctcAppliedCount: applied
    )
    try output.write(contentsOf: JSONEncoder().encode(row) + [10])
}

func run() async throws {
    let args = CommandLine.arguments
    guard args.count >= 8 else {
        throw NSError(domain: "VoiceVocab", code: 1, userInfo: [NSLocalizedDescriptionKey: "usage: VoiceVocab <suite> <modelDir> <ctcDir> <corpusJson> <sizesCsv> <outputJsonl> <wav...>"])
    }
    let suite = args[1]
    let modelDir = URL(filePath: args[2])
    let ctcDir = URL(filePath: args[3])
    let corpusData = try Data(contentsOf: URL(filePath: args[4]))
    let corpus = try JSONDecoder().decode(CorpusFile.self, from: corpusData)
    let sizes = args[5].split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    let outputURL = URL(filePath: args[6])
    FileManager.default.createFile(atPath: outputURL.path, contents: nil)
    let output = try FileHandle(forWritingTo: outputURL)
    defer { try? output.close() }
    let wavURLs = args.dropFirst(7).map { URL(filePath: $0) }
    let termsBySize = sizes.map { ($0, vocabTerms(from: corpus, size: $0)) }
    let defaultV = sizes.first ?? corpus.targets.count

    let tLoad = ProcessInfo.processInfo.systemUptime
    let converter = AudioConverter()
    let ctcModels = try await CtcModels.downloadAndLoad(to: ctcDir, variant: .ctc110m)

    if suite == "parakeet-suite" {
        let manager = AsrManager(config: .default)
        try await manager.loadModels(AsrModels.loadLocal(from: modelDir))
        let dictationSessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: nil,
            thresholds: VocabularyBoostingSession.Thresholds(cbw: 0, minSimilarity: 0.70)
        )
        let c05s68Sessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: nil,
            thresholds: VocabularyBoostingSession.Thresholds(cbw: 0.5, minSimilarity: 0.68)
        )
        let c10s65Sessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: nil,
            thresholds: VocabularyBoostingSession.Thresholds(cbw: 1.0, minSimilarity: 0.65)
        )
        let c15s65Sessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: nil,
            thresholds: VocabularyBoostingSession.Thresholds(cbw: 1.5, minSimilarity: 0.65)
        )
        let c20s65Sessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: nil,
            thresholds: VocabularyBoostingSession.Thresholds(cbw: 2.0, minSimilarity: 0.65)
        )
        let defaultSessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: nil,
            thresholds: .default
        )
        let loadSeconds = ProcessInfo.processInfo.systemUptime - tLoad

        var clips: [DecodedClip] = []
        for wav in wavURLs {
            let t0 = ProcessInfo.processInfo.systemUptime
            let samples = try converter.resampleAudioFile(wav)
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let res = try await manager.transcribe(wav, decoderState: &state)
            let asrSeconds = ProcessInfo.processInfo.systemUptime - t0
            let trimmed = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let timings = res.tokenTimings ?? fallbackTokenTimings(for: trimmed, duration: res.duration)
            let clipName = wav.deletingPathExtension().lastPathComponent
            clips.append(DecodedClip(clip: clipName, text: trimmed, tokenTimings: timings, samples: samples, asrSeconds: asrSeconds))
            let row = Observation(
                model: "parakeet-base",
                vocabSize: defaultV,
                clip: clipName,
                text: trimmed,
                decodeSeconds: asrSeconds,
                loadSeconds: loadSeconds,
                peakBytes: peakRSSBytes(),
                ctcAppliedCount: 0
            )
            try output.write(contentsOf: JSONEncoder().encode(row) + [10])
        }

        for (size, terms) in termsBySize {
            for clip in clips {
                let p0 = ProcessInfo.processInfo.systemUptime
                let corrected = VoiceVocabulary.correct(clip.text, terms: terms)
                let postSeconds = ProcessInfo.processInfo.systemUptime - p0
                let row = Observation(
                    model: "parakeet-post",
                    vocabSize: size,
                    clip: clip.clip,
                    text: corrected,
                    decodeSeconds: clip.asrSeconds + postSeconds,
                    loadSeconds: loadSeconds,
                    peakBytes: peakRSSBytes(),
                    ctcAppliedCount: 0
                )
                try output.write(contentsOf: JSONEncoder().encode(row) + [10])
            }
            if let dictation = dictationSessions[size] {
                for clip in clips {
                    try await runCtcVariant(
                        modelName: "parakeet-ctc-dictation",
                        clip: clip,
                        terms: terms,
                        session: dictation,
                        loadSeconds: loadSeconds,
                        output: output
                    )
                }
            }
            let parakeetVariants: [(String, [Int: VocabularyBoostingSession])] = [
                ("parakeet-ctc-c05-s68", c05s68Sessions),
                ("parakeet-ctc-c10-s65", c10s65Sessions),
                ("parakeet-ctc-meeting", c15s65Sessions),
                ("parakeet-ctc-c20-s65", c20s65Sessions),
                ("parakeet-ctc-default", defaultSessions),
            ]
            for (name, map) in parakeetVariants {
                if let session = map[size] {
                    for clip in clips {
                        try await runCtcVariant(
                            modelName: name,
                            clip: clip,
                            terms: terms,
                            session: session,
                            loadSeconds: loadSeconds,
                            output: output
                        )
                    }
                }
            }
        }
    } else if suite == "cohere-suite" {
        let models = try await CoherePipeline.loadModels(
            encoderDir: modelDir,
            decoderDir: modelDir,
            vocabDir: modelDir,
            model: .transcribe2Nano
        )
        let pipeline = CoherePipeline()
        let cohereSessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: VocabularyBoostingSession.itnDefaultConfig,
            thresholds: .default
        )
        let cohereBalancedSessions = try await buildSessions(
            termsList: termsBySize,
            ctcModels: ctcModels,
            config: VocabularyBoostingSession.itnDefaultConfig,
            thresholds: VocabularyBoostingSession.Thresholds(cbw: 1.0, minSimilarity: 0.65)
        )
        let loadSeconds = ProcessInfo.processInfo.systemUptime - tLoad

        var clips: [DecodedClip] = []
        for wav in wavURLs {
            let t0 = ProcessInfo.processInfo.systemUptime
            let samples = try converter.resampleAudioFile(wav)
            let res = try await pipeline.transcribeLong(
                audio: samples,
                models: models,
                language: nil,
                transcriptMode: .clean,
                chunking: .pauseAligned(maxSeconds: 20),
                skipSilentWindows: true
            )
            let asrSeconds = ProcessInfo.processInfo.systemUptime - t0
            let trimmed = res.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTimings = res.tokenTimings ?? []
            let timings = rawTimings.isEmpty ? fallbackTokenTimings(for: trimmed, duration: Double(samples.count) / 16_000.0) : rawTimings
            let clipName = wav.deletingPathExtension().lastPathComponent
            clips.append(DecodedClip(clip: clipName, text: trimmed, tokenTimings: timings, samples: samples, asrSeconds: asrSeconds))
            let row = Observation(
                model: "cohere-nano-base",
                vocabSize: defaultV,
                clip: clipName,
                text: trimmed,
                decodeSeconds: asrSeconds,
                loadSeconds: loadSeconds,
                peakBytes: peakRSSBytes(),
                ctcAppliedCount: 0
            )
            try output.write(contentsOf: JSONEncoder().encode(row) + [10])
        }

        for (size, terms) in termsBySize {
            for clip in clips {
                let p0 = ProcessInfo.processInfo.systemUptime
                let corrected = VoiceVocabulary.correct(clip.text, terms: terms)
                let postSeconds = ProcessInfo.processInfo.systemUptime - p0
                let row = Observation(
                    model: "cohere-nano-post",
                    vocabSize: size,
                    clip: clip.clip,
                    text: corrected,
                    decodeSeconds: clip.asrSeconds + postSeconds,
                    loadSeconds: loadSeconds,
                    peakBytes: peakRSSBytes(),
                    ctcAppliedCount: 0
                )
                try output.write(contentsOf: JSONEncoder().encode(row) + [10])
            }
            if let session = cohereSessions[size] {
                for clip in clips {
                    try await runCtcVariant(
                        modelName: "cohere-nano-ctc",
                        clip: clip,
                        terms: terms,
                        session: session,
                        loadSeconds: loadSeconds,
                        output: output
                    )
                }
            }
            if let balanced = cohereBalancedSessions[size] {
                for clip in clips {
                    try await runCtcVariant(
                        modelName: "cohere-nano-ctc-c10-s65",
                        clip: clip,
                        terms: terms,
                        session: balanced,
                        loadSeconds: loadSeconds,
                        output: output
                    )
                }
            }
        }
    } else {
        throw NSError(domain: "VoiceVocab", code: 2, userInfo: [NSLocalizedDescriptionKey: "unknown suite \(suite)"])
    }
}

do {
    let group = DispatchGroup()
    group.enter()
    nonisolated(unsafe) var failure: Error?
    Task {
        do { try await run() } catch { failure = error }
        group.leave()
    }
    group.wait()
    if let failure { throw failure }
} catch {
    fputs("VoiceVocab error: \(error)\n", stderr)
    exit(1)
}
