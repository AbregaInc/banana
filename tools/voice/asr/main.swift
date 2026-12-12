import AVFoundation
import FluidAudio
import Speech

struct Decode: Encodable, Sendable {
    var text = ""
    var words: [WordTiming] = []
    var capped = 0
    var warning: String?
}

struct Observation: Encodable {
    let model: String
    let clip: String
    let load: Double
    let seconds: Double
    let peakBytes: Int64
    let result: Decode
}

func apple<M: SpeechModule>(_ file: URL, _ module: M, text: @escaping @Sendable (M.Result) -> AttributedString) async throws -> Decode {
    let status = await AssetInventory.status(forModules: [module])
    guard status == .installed, await !module.availableCompatibleAudioFormats.isEmpty else {
        throw Failure.unavailable(String(describing: status))
    }
    let analyzer = SpeechAnalyzer(modules: [module])
    let collector = Task {
        var result = Decode()
        for try await part in module.results where part.isFinal {
            let string = text(part)
            result.text += String(string.characters)
            for run in string.runs {
                guard let range = run.audioTimeRange else { continue }
                let word = String(string[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if !word.isEmpty {
                    result.words.append(.init(word: word, startTime: range.start.seconds, endTime: range.end.seconds))
                }
            }
        }
        return result
    }
    defer { collector.cancel() }
    let audio = try AVAudioFile(forReading: file)
    if let end = try await analyzer.analyzeSequence(from: audio) {
        try await analyzer.finalizeAndFinish(through: end)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return try await collector.value
}

enum Failure: Error {
    case unavailable(String)
}

func recognizer(_ id: String, directory: URL) async throws -> (URL) async throws -> Decode {
    let locale = Locale(identifier: "en-US")
    switch id {
    case "apple-speech":
        return { try await apple($0, SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                                       attributeOptions: [.audioTimeRange])) { $0.text } }
    case "apple-dictation":
        return { try await apple($0, DictationTranscriber(locale: locale, preset: .timeIndexedLongDictation)) { $0.text } }
    case "parakeet":
        let manager = AsrManager()
        try await manager.loadModels(AsrModels.loadLocal(from: directory))
        return { file in
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let result = try await manager.transcribe(file, decoderState: &state)
            return Decode(text: result.text, words: buildWordTimings(from: result.tokenTimings ?? []))
        }
    case "nano-clean", "nano-verbatim", "nano-sliding":
        let models = try await CoherePipeline.loadModels(encoderDir: directory, decoderDir: directory,
                                                         vocabDir: directory, model: .transcribe2Nano)
        return { file in
            let samples = try AudioConverter().resampleAudioFile(file)
            let result = try await CoherePipeline().transcribeLong(
                audio: samples, models: models, language: nil,
                transcriptMode: id == "nano-clean" ? .clean : .verbatim,
                chunking: id == "nano-sliding" ? .sliding : .pauseAligned(maxSeconds: 20),
                skipSilentWindows: true)
            return Decode(text: result.text, words: result.wordTimings ?? [], capped: result.cappedWindows,
                          warning: result.alignmentError)
        }
    case "diarizer":
        let manager = OfflineDiarizerManager()
        try await manager.prepareModels(directory: directory)
        return { file in
            let result = try await manager.process(file)
            return Decode(words: result.segments.map {
                WordTiming(word: $0.speakerId, startTime: Double($0.startTimeSeconds), endTime: Double($0.endTimeSeconds))
            })
        }
    default:
        throw Failure.unavailable(id)
    }
}

func run() async throws {
    let args = CommandLine.arguments
    guard args.count >= 5 else { throw Failure.unavailable("model directory output files...") }
    let start = ProcessInfo.processInfo.systemUptime
    let decode = try await recognizer(args[1], directory: URL(filePath: args[2]))
    let load = ProcessInfo.processInfo.systemUptime - start
    let output = try FileHandle(forWritingTo: URL(filePath: args[3]))
    defer { try? output.close() }
    for path in args.dropFirst(4) {
        let file = URL(filePath: path)
        let before = ProcessInfo.processInfo.systemUptime
        let result = try await decode(file)
        let elapsed = ProcessInfo.processInfo.systemUptime - before
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let row = Observation(model: args[1], clip: file.deletingPathExtension().lastPathComponent, load: load,
                              seconds: elapsed, peakBytes: Int64(usage.ru_maxrss), result: result)
        try output.write(contentsOf: JSONEncoder().encode(row) + [10])
    }
}

do {
    try await run()
} catch {
    print("Recognition failed: \(error)")
    exit(1)
}
