#if os(iOS)
import AVFoundation
import CryptoKit
import FluidAudio
import Speech
import UIKit
import XCTest

final class VoiceBenchmarkTests: XCTestCase {
    private func corpus() throws -> (URL, [URL]) {
        guard let directory = ProcessInfo.processInfo.environment["BANANA_VOICE_CORPUS"] else {
            throw XCTSkip("Set BANANA_VOICE_CORPUS to run the offline recognition comparison")
        }
        let root = URL(filePath: directory)
        let clips = try FileManager.default.contentsOfDirectory(at: root.appending(path: "clips"),
                                                               includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.path < $1.path }
        XCTAssertFalse(clips.isEmpty)
        return (root, clips)
    }

    func testCompareLocalRecognition() async throws {
        let (root, clips) = try corpus()
        let nano = root.appending(path: "nano")
        let models = try await CoherePipeline.loadModels(encoderDir: nano, decoderDir: nano, vocabDir: nano,
                                                        model: .transcribe2Nano)
        let manager = AsrManager()
        try await manager.loadModels(AsrModels.loadLocal(from: root.appending(path: "v3")))
        for file in clips {
            let samples = try AudioConverter().resampleAudioFile(file)
            let name = file.deletingPathExtension().lastPathComponent
            for mode in CohereAsrConfig.TranscriptMode.allCases {
                let start = ContinuousClock.now
                let result = try await CoherePipeline().transcribeLong(audio: samples, models: models,
                                                                       language: nil, transcriptMode: mode,
                                                                       chunking: .pauseAligned(maxSeconds: 20),
                                                                       skipSilentWindows: true)
                print("VOICE \(name) \(mode.rawValue) \(start.duration(to: .now)) |\(result.text)")
                XCTAssertEqual(result.cappedWindows, 0)
            }
            var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let start = ContinuousClock.now
            let result = try await manager.transcribe(samples, decoderState: &state)
            print("VOICE \(name) v3 \(start.duration(to: .now)) |\(result.text)")
        }
    }

    func testLegacyAppleRecognition() async throws {
        let (_, clips) = try corpus()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition else {
            throw XCTSkip("Apple local recognition unsupported")
        }
        for file in clips {
            let request = SFSpeechURLRecognitionRequest(url: file)
            request.shouldReportPartialResults = false
            request.requiresOnDeviceRecognition = true
            request.taskHint = .dictation
            let started = ContinuousClock.now
            let stream = AsyncThrowingStream<String, Error> { continuation in
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let error { continuation.finish(throwing: error) }
                    else if let result, result.isFinal {
                        continuation.yield(result.bestTranscription.formattedString)
                        continuation.finish()
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            for try await words in stream {
                let clip = file.deletingPathExtension().lastPathComponent
                print("VOICE \(clip) legacy \(started.duration(to: .now)) |\(words)")
            }
        }
    }

    func testAppleRecognition() async throws {
        let (_, clips) = try corpus()
        let locale = Locale(identifier: "en-US")
        let speech = try await compare("speech", clips: clips, module: {
            SpeechTranscriber(locale: locale, preset: .transcription)
        }, text: { String($0.text.characters) })
        let dictation = try await compare("dictation", clips: clips, module: {
            DictationTranscriber(locale: locale, preset: .shortDictation)
        }, text: { String($0.text.characters) })
        if !speech && !dictation { throw XCTSkip("No local Apple transcriber supports audio on this runtime") }
    }

    private func compare<M: SpeechModule>(_ name: String, clips: [URL], module: () -> M,
                                          text: @escaping @Sendable (M.Result) -> String) async throws -> Bool {
        let probe = module()
        let status = await AssetInventory.status(forModules: [probe])
        print("VOICE \(name) status \(status)")
        #if targetEnvironment(simulator)
        if status == .supported, ProcessInfo.processInfo.environment["BANANA_VOICE_APPLE_DOWNLOAD"] == "1" {
            do {
                try await AssetInventory.assetInstallationRequest(supporting: [probe])?.downloadAndInstall()
            } catch {
                print("VOICE \(name) unavailable \(error)")
            }
        }
        #endif
        guard await AssetInventory.status(forModules: [probe]) == .installed else { return false }
        let formats = await module().availableCompatibleAudioFormats
        print("VOICE \(name) formats \(formats)")
        guard !formats.isEmpty else { return false }
        for file in clips {
            let transcriber = module()
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let collector = Task {
                var transcript = ""
                for try await part in transcriber.results where part.isFinal { transcript += text(part) }
                return transcript
            }
            defer { collector.cancel() }
            let audio = try AVAudioFile(forReading: file)
            let started = ContinuousClock.now
            let last: CMTime?
            if #available(iOS 27, *) {
                let converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat,
                                                           frameCapacity: AVAudioFrameCount(audio.length)))
                try audio.read(into: buffer)
                let inputs = try converter.convert(buffer, at: nil) + converter.flush()
                let stream = AsyncStream<AnalyzerInput> { output in
                    for input in inputs { output.yield(input) }
                    output.finish()
                }
                last = try await analyzer.analyzeSequence(stream)
            } else {
                last = try await analyzer.analyzeSequence(from: audio)
            }
            if let end = last {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let words = try await collector.value
            let clip = file.deletingPathExtension().lastPathComponent
            print("VOICE \(clip) \(name) \(started.duration(to: .now)) |\(words)")
        }
        return true
    }
}

final class VoiceTests: XCTestCase {
    func testVoicePin() throws {
        let assets = try DictationAssets.load(bundle: Bundle(for: Self.self))
        XCTAssertEqual(assets.files.count, 11)
        XCTAssertEqual(assets.revision.count, 40)
        XCTAssertEqual(assets.totalBytes, 529794507)
        XCTAssertTrue(assets.files.values.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 })
    }

    func testVerifiedDownloadRepairsCorruptionAndReopensOffline() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data("hello".utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let assets = DictationAssets(repo: "org/model", revision: "pin",
                                      files: ["q8/test": .init(bytes: 5, sha256: hash)])
        let tmp = folder.appending(path: "file")
        do {
            try await assets.install(in: folder, report: { _ in }) { url, _ in
                XCTAssertEqual(url.absoluteString, "https://huggingface.co/org/model/resolve/pin/q8/test")
                try Data("wrong".utf8).write(to: tmp)
                return (tmp, 200)
            }
            XCTFail("Bad digest was accepted")
        } catch is PinnedModelFailure {}
        XCTAssertFalse(PinnedModelFiles.isChecked(assets, in: folder))
        try await assets.install(in: folder, report: { _ in }) { _, _ in
            try data.write(to: tmp)
            return (tmp, 200)
        }
        XCTAssertTrue(PinnedModelFiles.isChecked(assets, in: folder))
        try await assets.install(in: folder, report: { _ in }) { _, _ in
            XCTFail("A verified model must work offline")
            throw URLError(.notConnectedToInternet)
        }
    }

    func testInterruptedInstallResumesOnlyMissingFilesAndCleansTemporaryData() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let payloads = ["a": Data([1]), "b": Data([2, 3])]
        let assets = DictationAssets(repo: "org/model", revision: "revision", files: payloads.mapValues {
            .init(bytes: Int64($0.count), sha256: SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined())
        })
        let tmp = folder.appending(path: "transfer")
        do {
            try await assets.install(in: folder, report: { _ in }) { url, _ in
                try payloads[url.lastPathComponent]?.write(to: tmp)
                return (tmp, url.lastPathComponent == "a" ? 200 : 503)
            }
            XCTFail("Server errors must fail installation")
        } catch is PinnedModelFailure {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path))
        XCTAssertFalse(PinnedModelFiles.isChecked(assets, in: folder))
        XCTAssertEqual(LocalModelDownloadPolicy.completedBytes(assets, in: folder), 1)
        try await assets.install(in: folder, report: { _ in }) { url, _ in
            XCTAssertEqual(url.lastPathComponent, "b")
            try payloads[url.lastPathComponent]?.write(to: tmp)
            return (tmp, 200)
        }
        XCTAssertTrue(PinnedModelFiles.isChecked(assets, in: folder))
    }

    func testTurnRequiresSpeechThenSustainedSilence() {
        var detector = TurnDetector()
        XCTAssertEqual(detector.update(seconds: 0.1, power: -26), .listen)
        XCTAssertEqual(detector.update(seconds: 1.6, power: -70), .listen)
        XCTAssertEqual(detector.update(seconds: 12.1, power: -70), .empty)
        detector = TurnDetector()
        for time in [0.1, 0.2, 0.3] {
            XCTAssertEqual(detector.update(seconds: time, power: -30), .listen)
        }
        XCTAssertEqual(detector.update(seconds: 1.3, power: -60), .listen)
        XCTAssertEqual(detector.update(seconds: 1.4, power: -28), .listen)
        XCTAssertEqual(detector.update(seconds: 2.7, power: -60), .finish)
    }

    @MainActor
    func testReplacesSelectionUsingNativeEditAndKeepsSurroundingText() throws {
        let view = UITextView()
        view.text = "Meet 👋 later."
        view.selectedRange = NSRange(location: 5, length: 2)
        try XCTUnwrap(DictationInsertion(view)).apply(" Noor ", to: view)
        XCTAssertEqual(view.text, "Meet Noor later.")
        view.text = "Hello,world!"
        view.selectedRange = NSRange(location: 6, length: 0)
        try XCTUnwrap(DictationInsertion(view)).apply("dear", to: view)
        XCTAssertEqual(view.text, "Hello, dear world!")
        view.text = "今天。"
        view.selectedRange = NSRange(location: 2, length: 0)
        try XCTUnwrap(DictationInsertion(view)).apply("见面", to: view)
        XCTAssertEqual(view.text, "今天见面。")
    }

    @MainActor
    func testNoInsertionIntoChangedOrSensitiveFields() throws {
        let field = UITextField()
        field.text = "Draft"
        let insertion = try XCTUnwrap(DictationInsertion(field))
        field.text = "New draft"
        XCTAssertThrowsError(try insertion.apply("Test", to: field))
        XCTAssertEqual(field.text, "New draft")
        field.isSecureTextEntry = true
        XCTAssertNil(DictationInsertion(field))
        field.isSecureTextEntry = false
        for type: UITextContentType in [.oneTimeCode, .password, .creditCardNumber, .emailAddress, .username] {
            field.textContentType = type
            XCTAssertNil(DictationInsertion(field))
        }
        field.textContentType = nil
        field.keyboardType = .decimalPad
        XCTAssertNil(DictationInsertion(field))
        let view = UITextView()
        view.text = "Draft"
        view.selectedRange = NSRange(location: 1, length: 1)
        let target = try XCTUnwrap(DictationInsertion(view))
        XCTAssertThrowsError(try target.apply("  ", to: view))
        view.selectedRange = NSRange(location: 3, length: 0)
        XCTAssertThrowsError(try target.apply("Test", to: view))
        XCTAssertEqual(view.text, "Draft")
    }
}
#endif
