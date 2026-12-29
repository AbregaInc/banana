#if BANANA_FEATURE_VOICE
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

@MainActor
private final class ControlledInsertionView: UITextView {
    var replaceWithOtherText = false
    var simulatesFocus = false
    var simulatesComposition = false
    override var isFirstResponder: Bool { simulatesFocus }
    override var markedTextRange: UITextRange? { simulatesComposition ? selectedTextRange : super.markedTextRange }

    override func insertText(_ text: String) {
        if replaceWithOtherText { super.insertText(" today") }
    }
}

final class VoiceTests: XCTestCase {
    func testVoicePin() throws {
        let assets = try DictationAssets.load(bundle: Bundle(for: Self.self))
        XCTAssertEqual(assets.files.count, 17)
        XCTAssertEqual(assets.revision.count, 40)
        XCTAssertEqual(assets.totalBytes, 585262001)
        XCTAssertNotNil(assets.files["q8/cohere_encoder_v3.mlmodelc/weights/weight.bin"])
        XCTAssertNotNil(assets.files["q8/cohere_decoder_cache_external_v4.mlmodelc/weights/weight.bin"])
        XCTAssertNotNil(assets.files["q8/cohere_alignment_head.mlmodelc/weights/weight.bin"])
        XCTAssertNotNil(assets.files["q8/alignment_tokenizer.json"])
        XCTAssertNotNil(assets.files["q8/vocab.json"])
        XCTAssertTrue(assets.files.values.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 })
    }

    func testInstallRemovesObsoleteLegacyBundles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "model")
        let transferDir = root.appending(path: "transfer")
        try FileManager.default.createDirectory(at: transferDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyEncoder = folder.appending(path: "q8/cohere_encoder.mlmodelc/weights/weight.bin")
        let legacyDecoder = folder.appending(path: "q8/cohere_decoder_cache_external_v3.mlmodelc/weights/weight.bin")
        try FileManager.default.createDirectory(at: legacyEncoder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacyDecoder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old-encoder".utf8).write(to: legacyEncoder)
        try Data("old-decoder".utf8).write(to: legacyDecoder)

        let payloads: [String: Data] = [
            "q8/cohere_encoder_v3.mlmodelc/weights/weight.bin": Data("v3-encoder".utf8),
            "q8/vocab.json": Data("{}".utf8),
        ]
        let assets = DictationAssets(
            repo: "org/model",
            revision: "rev",
            files: payloads.mapValues {
                .init(
                    bytes: Int64($0.count),
                    sha256: SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined()
                )
            }
        )
        try await assets.install(in: folder, report: { _ in }) { url, _ in
            let key = try XCTUnwrap(payloads.keys.first { url.path.hasSuffix("/" + $0) })
            let tmp = transferDir.appending(path: UUID().uuidString)
            try payloads[key]?.write(to: tmp)
            return (tmp, 200)
        }

        XCTAssertTrue(PinnedModelFiles.isChecked(assets, in: folder))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "q8/cohere_encoder_v3.mlmodelc/weights/weight.bin").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "q8/vocab.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "q8/cohere_encoder.mlmodelc").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "q8/cohere_decoder_cache_external_v3.mlmodelc").path))
    }

    func testParakeetVocabularyBoosterModesAndOfflineGuard() async throws {
        let cohereConfig = try XCTUnwrap(ParakeetVocabularyBooster.Mode.cohereDictation.config)
        XCTAssertFalse(cohereConfig.confidentWordBiasGate)
        XCTAssertEqual(cohereConfig.spotterRescueMinSimilarity, 0.30, accuracy: 0.001)
        XCTAssertEqual(cohereConfig.spotterRescueMultiWordMinSimilarity, 0.50, accuracy: 0.001)
        XCTAssertEqual(
            ParakeetVocabularyBooster.Mode.cohereDictation.thresholds,
            VocabularyBoostingSession.Thresholds(cbw: 1.0, minSimilarity: 0.65)
        )

        XCTAssertNil(ParakeetVocabularyBooster.Mode.meeting.config)
        XCTAssertEqual(
            ParakeetVocabularyBooster.Mode.meeting.thresholds,
            VocabularyBoostingSession.Thresholds(cbw: 1.5, minSimilarity: 0.65)
        )

        XCTAssertNil(ParakeetVocabularyBooster.Mode.dictation.config)
        XCTAssertEqual(
            ParakeetVocabularyBooster.Mode.dictation.thresholds,
            VocabularyBoostingSession.Thresholds(cbw: 0, minSimilarity: 0.7)
        )

        let emptyDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        XCTAssertFalse(ParakeetVocabularyBooster.isCachedLocally(at: emptyDir))

        let booster = ParakeetVocabularyBooster(cacheDirectory: emptyDir, allowDownload: false)
        let available = await booster.ensureAvailable()
        XCTAssertFalse(available)
        let rescored = await booster.rescore(
            transcript: "Check nor hadad",
            tokenTimings: [TokenTiming(token: " nor", tokenId: 1, startTime: 0.1, endTime: 0.4, confidence: 0.9)],
            audioSamples: [Float](repeating: 0.1, count: 16_000),
            terms: ["Noor Haddad"],
            mode: .cohereDictation
        )
        XCTAssertNil(rescored)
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
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmp.path(percentEncoded: false)))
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
    private func keyboardSession(_ record: @escaping @MainActor () throws -> String) -> VoiceSession {
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in XCTFail("Unexpected download") },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { true },
            record: { [weak session] _ in
                session?.finish()
                return try record()
            },
            makeSpeaker: { MockVoiceSpeechPlayer() }
        )
        return session
    }

    @MainActor
    func testDictationWaitsForExplicitAppendToAnEditedNoteAndReportsTheVerifiedEdit() async throws {
        var note = "Plan"
        var accepted: [String] = []
        let session = keyboardSession {
            note = "  Plan\n"
            return " Next steps "
        }
        defer { session.cancel() }
        var samples: [PerformanceTelemetry.Measurement] = []
        session.reportInsertion = { samples.append($0) }
        session.startAppending(hints: [], read: { note }, write: { note = $0 }) { accepted.append($0) }
        try await waitUntil { session.phase == .awaitingInsertion(.moved) }
        XCTAssertTrue(accepted.isEmpty)
        XCTAssertEqual(note, "  Plan\n")
        session.insertAtCursor()
        session.insertAtCursor()
        XCTAssertEqual(note, "  Plan\nNext steps")
        XCTAssertEqual(accepted, [note])
        XCTAssertEqual(samples.map(\.operation), [.dictationInsert, .dictationPlace])
        XCTAssertEqual(samples.map(\.outcome), ["reviewRequired", "success"])
        XCTAssertTrue(samples.allSatisfy { $0.fields != nil && $0.source == .inApp })
    }

    @MainActor
    func testDictatedNoteRejectionWaitsForAConfirmedWriteBeforeLearning() async throws {
        var note = "List"
        var seen: [String] = []
        var canEdit = false
        let session = keyboardSession { "Today" }
        defer { session.cancel() }
        var samples: [PerformanceTelemetry.Measurement] = []
        session.reportInsertion = { samples.append($0) }
        session.startAppending(hints: [], read: { note }, write: { if canEdit { note = $0 } }) { seen.append($0) }
        try await waitUntil { session.phase == .awaitingInsertion(.rejected) }
        XCTAssertTrue(seen.isEmpty)
        canEdit = true
        session.insertAtCursor()
        XCTAssertEqual(note, "List Today")
        XCTAssertEqual(seen, [note])
        XCTAssertEqual(samples.map(\.outcome), ["failure", "success"])
    }

    @MainActor
    func testAChangedCaretKeepsRecognizedWordsForExplicitPlacementWithoutRerecording() async throws {
        let editor = UITextView()
        editor.text = "Meet later"
        editor.selectedRange = NSRange(location: 4, length: 0)
        let insertion = try XCTUnwrap(DictationInsertion(editor))
        var recordings = 0
        let session = keyboardSession {
            recordings += 1
            editor.selectedRange = NSRange(location: 10, length: 0)
            return recordings == 1 ? "Noor" : "Second recording"
        }
        defer { session.cancel() }
        var outcomes: [PerformanceTelemetry.Measurement] = []
        session.reportInsertion = { outcomes.append($0) }
        session.startInserting(hints: []) { text, placement in
            let target = placement == .original ? insertion : try insertion.atCursor(in: editor)
            try target.apply(text, to: editor)
        }
        try await waitUntil { session.phase == .awaitingInsertion(.moved) }
        XCTAssertEqual(editor.text, "Meet later")
        XCTAssertNil(session.lastRecoveryID)
        session.insertAtCursor()
        session.insertAtCursor()
        XCTAssertEqual(recordings, 1)
        XCTAssertEqual(editor.text, "Meet later Noor")
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(outcomes.map(\.operation), [.dictationInsert, .dictationPlace])
        XCTAssertEqual(outcomes.map(\.outcome), ["reviewRequired", "success"])
        XCTAssertTrue(outcomes.allSatisfy { $0.source == .inApp && $0.fields != nil && ($0.durationMs ?? -1) >= 0 })
    }

    @MainActor
    func testPendingWordsNeverReplaceANewSelectionAndUseTheCurrentSpacing() async throws {
        let editor = UITextView()
        editor.text = "Old"
        let original = try XCTUnwrap(DictationInsertion(editor))
        let session = keyboardSession {
            editor.text = "Plan later"
            editor.selectedRange = NSRange(location: 0, length: 4)
            return "this"
        }
        defer { session.cancel() }
        session.startInserting(hints: []) { text, placement in
            let target = placement == .original ? original : try original.atCursor(in: editor)
            try target.apply(text, to: editor)
        }
        try await waitUntil { session.phase == .awaitingInsertion(.moved) }
        session.insertAtCursor()
        XCTAssertEqual(editor.text, "Plan later")
        XCTAssertEqual(session.phase, .awaitingInsertion(.selection))
        editor.selectedRange = NSRange(location: 4, length: 0)
        session.insertAtCursor()
        XCTAssertEqual(editor.text, "Plan this later")
        XCTAssertEqual(session.phase, .idle)
    }

    @MainActor
    func testPendingWordsCannotOutliveCancellationBackgroundingOrReplacement() async throws {
        for action in ["cancel", "background", "replace"] {
            let session = keyboardSession { "Words" }
            defer { session.cancel() }
            var placements = 0
            session.startInserting(hints: []) { _, placement in
                if placement == .original { throw VoiceFailure.changed }
                placements += 1
            }
            try await waitUntil { session.phase == .awaitingInsertion(.moved) }
            switch action {
            case "cancel": session.cancel()
            case "background":
                NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                try await waitUntil { session.phase == .failed(VoiceFailure.interrupted.localizedDescription) }
            default:
                session.start { _ in nil }
                try await waitUntil { session.phase == .idle }
            }
            session.insertAtCursor()
            XCTAssertEqual(placements, 0, action)
        }
    }

    @MainActor
    func testPlacementCannotFollowTheEditorIntoSensitiveOrDisabledState() throws {
        let editor = UITextField()
        editor.text = "Original"
        let insertion = try XCTUnwrap(DictationInsertion(editor))
        editor.isSecureTextEntry = true
        XCTAssertThrowsError(try insertion.atCursor(in: editor))
        editor.isSecureTextEntry = false
        editor.isEnabled = false
        XCTAssertThrowsError(try insertion.atCursor(in: editor))
        XCTAssertThrowsError(try insertion.apply("Words", to: editor))
        XCTAssertEqual(editor.text, "Original")
    }

    @MainActor
    func testKeyboardDeliveryOutcomesSeparateRecognizedInsertedAndUnverifiedEdits() async throws {
        for result in ["success", "unavailable", "failure", "empty"] {
            let session = keyboardSession { result == "empty" ? "" : "Words" }
            defer { session.cancel() }
            var observations: [PerformanceTelemetry.Measurement] = []
            var edits = 0
            session.reportInsertion = { observations.append($0) }
            session.startInserting(hints: []) { _, _ in
                edits += 1
                if result == "unavailable" { throw VoiceSession.UnverifiedEdit() }
                if result == "failure" { throw VoiceFailure.interrupted }
            }
            try await waitUntil { !observations.isEmpty && !VoiceSession.inUse }
            if result == "unavailable" { XCTAssertEqual(session.phase, .checkInsertion) }
            session.insertAtCursor()
            XCTAssertEqual(observations.map(\.outcome), [result])
            XCTAssertEqual(observations.map(\.operation), [.dictationInsert])
            XCTAssertEqual(edits, result == "empty" ? 0 : 1)
        }
    }

    @MainActor
    func testNonKeyboardFailureNeverOffersToRepeatAnAction() async throws {
        let session = keyboardSession { "Create a reminder" }
        defer { session.cancel() }
        var attempts = 0
        session.reportInsertion = { _ in XCTFail("Non-keyboard delivery") }
        session.start { _ in
            attempts += 1
            throw VoiceFailure.changed
        }
        try await waitUntil { session.phase == .failed(VoiceFailure.changed.localizedDescription) }
        session.insertAtCursor()
        XCTAssertEqual(attempts, 1)
    }

    @MainActor
    func testUnconfirmedNativeInsertCannotReportSuccessOrReplayAnUnexpectedChange() throws {
        let view = ControlledInsertionView()
        view.text = "Plan"
        view.selectedRange = NSRange(location: 4, length: 0)
        let original = try XCTUnwrap(DictationInsertion(view))
        XCTAssertThrowsError(try original.apply("later", to: view)) { error in
            XCTAssertTrue(error is VoiceSession.RejectedEdit)
        }
        XCTAssertEqual(view.text, "Plan")
        view.replaceWithOtherText = true
        XCTAssertThrowsError(try original.apply("later", to: view)) { error in
            XCTAssertTrue(error is VoiceSession.UnverifiedEdit)
        }
        XCTAssertEqual(view.text, "Plan today")
    }

    @MainActor
    func testIdenticalReplacementNeedsEvidenceOfAnEdit() async throws {
        let view = ControlledInsertionView()
        view.text = "Plan"
        view.selectedRange = NSRange(location: 0, length: 4)
        let original = try XCTUnwrap(DictationInsertion(view))
        let session = keyboardSession { "Plan" }
        defer { session.cancel() }
        var results: [String] = []
        session.reportInsertion = { results.append($0.outcome) }
        session.startInserting(hints: []) { text, placement in
            let target = placement == .original ? original : try original.atCursor(in: view)
            try target.apply(text, to: view)
        }
        try await waitUntil { session.phase == .awaitingInsertion(.rejected) }
        view.selectedRange = NSRange(location: 4, length: 0)
        session.insertAtCursor()
        XCTAssertEqual(session.phase, .awaitingInsertion(.rejected))
        XCTAssertEqual(results, ["failure", "failure"])
        XCTAssertEqual(view.text, "Plan")
        let accepting = UITextView()
        accepting.text = "Plan"
        accepting.selectedRange = NSRange(location: 0, length: 4)
        let replacement = try XCTUnwrap(DictationInsertion(accepting))
        XCTAssertEqual(try replacement.apply("Plan", to: accepting), "Plan")
        XCTAssertEqual(accepting.selectedRange, NSRange(location: 4, length: 0))
    }

    @MainActor
    func testCorrectionsRequireTheSameFocusedEligibleFieldUntilTheEnd() async throws {
        let tracker = InAppDictationCorrectionTracker()
        XCTAssertFalse(tracker.isTracking)
        tracker.recordInsertion("First", window: 0)
        try await waitUntil { !tracker.isTracking }
        tracker.recordInsertion("Second", window: 0)
        tracker.recordInsertion("Plan")
        await Task.yield()
        XCTAssertTrue(tracker.isTracking)
        tracker.cancel()
        XCTAssertFalse(tracker.isTracking)
        let view = ControlledInsertionView()
        XCTAssertFalse(DictationInsertion.canTrack(view, current: view, active: true))
        view.simulatesFocus = true
        XCTAssertTrue(DictationInsertion.canTrack(view, current: view, active: true))
        XCTAssertFalse(DictationInsertion.canTrack(view, current: UITextView(), active: true))
        XCTAssertFalse(DictationInsertion.canTrack(view, current: view, active: false))
        view.simulatesComposition = true
        XCTAssertFalse(DictationInsertion.canTrack(view, current: view, active: true))
        view.simulatesComposition = false
        view.isSecureTextEntry = true
        XCTAssertFalse(DictationInsertion.canTrack(view, current: view, active: true))
        view.isSecureTextEntry = false
        view.isEditable = false
        XCTAssertFalse(DictationInsertion.canTrack(view, current: view, active: true))
    }

    @MainActor
    func testInterruptedKeyboardRecoveryKeepsTheRecordingWithoutOfferingAnInertRetry() async throws {
        for action in ["place", "automatic", "interrupt", "cancel", "transcribing", "unverified", "deleted", "clear", "taken", "missing", "missingBeforeRetry"] {
            let root = FileManager.default.temporaryDirectory.appending(path: "voice-recovery-\(UUID())")
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let wavURL = root.appending(path: "utterance.wav")
            try writeVoiceTestWAV(to: wavURL, durationSeconds: 0.8)
            let store = DictationRecoveryStore(directory: root.appending(path: "store")) { _, _ in
                if action == "transcribing" { try await Task.sleep(for: .seconds(2)) }
                return "Check my calendar"
            }
            let saved = try XCTUnwrap(store.save(wavURL: wavURL, failureMessage: "failed", hints: []))
            let session = keyboardSession { throw VoiceFailure.recording }
            defer { session.cancel() }
            session.recoveryStore = store
            var placed = 0
            var originalAttempts = 0
            var measured: [PerformanceTelemetry.Measurement] = []
            session.reportInsertion = { measured.append($0) }
            session.startInserting(hints: []) { _, placement in
                if placement == .original {
                    originalAttempts += 1
                    if action == "automatic" { return }
                    throw VoiceFailure.changed
                }
                if action == "unverified" { throw VoiceSession.UnverifiedEdit() }
                placed += 1
            }
            try await waitUntil { session.phase == .failed(VoiceFailure.recording.localizedDescription) }
            session.restoreLastRecovery(saved.id)
            if action == "missingBeforeRetry" {
                try FileManager.default.removeItem(at: store.audioURL(for: saved))
                session.retryLastFailure()
                try await waitUntil { session.phase == .failed(VoiceFailure.empty.localizedDescription) }
                XCTAssertNil(session.lastRecoveryID)
                XCTAssertNil(store.record(for: saved.id))
                XCTAssertEqual(originalAttempts, 0)
                continue
            }
            session.retryLastFailure()
            if action == "automatic" {
                try await waitUntil { session.phase == .idle }
                XCTAssertEqual(originalAttempts, 1)
                XCTAssertNil(store.record(for: saved.id))
                XCTAssertEqual(measured.map(\.operation), [.dictationInsert, .dictationRetryInsert])
                XCTAssertEqual(measured.map(\.outcome), ["failure", "success"])
                continue
            }
            let expected: VoiceSession.Phase = action == "transcribing" ? .transcribing : .awaitingInsertion(.moved)
            try await waitUntil { session.phase == expected }
            XCTAssertNotNil(store.record(for: saved.id))
            session.retryLastFailure()
            XCTAssertEqual(session.phase, expected)
            switch action {
            case "place", "unverified": session.insertAtCursor()
            case "cancel": session.cancel()
            case "deleted": store.discard(saved.id)
            case "clear": store.clearAll()
            case "taken":
                XCTAssertTrue(store.beginRetry(saved.id))
                session.insertAtCursor()
                XCTAssertTrue(store.retryGuard.isRetrying(saved.id))
                store.endRetry(saved.id)
            case "missing":
                try FileManager.default.removeItem(at: store.audioURL(for: saved))
                session.insertAtCursor()
            default:
                NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                try await waitUntil { session.phase == .failed(VoiceFailure.interrupted.localizedDescription) }
            }
            try await waitUntil { !store.retryGuard.isRetrying(saved.id) }
            XCTAssertNil(session.lastRecoveryID)
            session.retryLastFailure()
            session.insertAtCursor()
            XCTAssertEqual(placed, action == "place" ? 1 : 0)
            if action == "place" {
                XCTAssertEqual(measured.map(\.operation), [.dictationInsert, .dictationRetryInsert, .dictationPlace])
                XCTAssertEqual(measured.map(\.outcome), ["failure", "reviewRequired", "success"])
                XCTAssertTrue(measured.allSatisfy { $0.fields != nil && $0.source == .inApp })
            }
            XCTAssertEqual(originalAttempts, action == "transcribing" ? 0 : 1)
            XCTAssertEqual(store.record(for: saved.id) == nil, ["place", "deleted", "clear", "missing"].contains(action))
        }
    }

    @MainActor
    func testStopKeepsMicrophoneFeedbackUntilRecordingReturns() async throws {
        let session = VoiceSession()
        defer { session.cancel() }
        var states: [VoiceSession.Phase] = []
        session.environment = VoiceEnvironment(
            status: { .ready }, install: { _ in }, prepare: { _ in }, requestPermission: { true },
            canRecord: { true }, record: { [weak session] _ in
                let current = try XCTUnwrap(session)
                states.append(current.phase)
                current.finish()
                states.append(current.phase)
                current.finish()
                try await Task.sleep(for: .milliseconds(30))
                states.append(current.phase)
                return "Words"
            }, makeSpeaker: { MockVoiceSpeechPlayer() }
        )
        var reports: [PerformanceTelemetry.Measurement] = []
        session.reportInsertion = { reports.append($0) }
        session.startInserting(hints: []) { _, _ in }
        try await waitUntil { session.phase == .idle && !reports.isEmpty }
        XCTAssertEqual(states, [.listening(0), .stopping, .stopping])
        XCTAssertEqual(reports.map(\.outcome), ["success"])
        XCTAssertGreaterThanOrEqual(reports.first?.durationMs ?? 0, 30)
    }

    @MainActor
    func testChangedUTF16SelectionDoesNotMatchACanonicallyEqualEditor() throws {
        let view = UITextView()
        view.text = "Café"
        view.selectedRange = NSRange(location: 0, length: 0)
        let original = try XCTUnwrap(DictationInsertion(view))
        view.text = "Cafe\u{301}"
        view.selectedRange = NSRange(location: 0, length: 0)
        XCTAssertThrowsError(try original.apply("New", to: view))
        XCTAssertEqual(view.text, "Café")
    }

    @MainActor
    func testEqualEditorsAreDifferentInsertionTargets() throws {
        let editor = UITextView()
        let other = UITextView()
        for view in [editor, other] {
            view.text = "Meet later"
            view.selectedRange = NSRange(location: 4, length: 0)
        }
        let snapshot = try XCTUnwrap(DictationInsertion(editor))
        XCTAssertThrowsError(try snapshot.apply("Noor", to: other))
        XCTAssertEqual(other.text, "Meet later")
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

    @MainActor
    func testReviewingAnUnsentQuestionEndsListeningWithoutSpeakingOrOpeningAnotherTurn() async throws {
        let session = VoiceSession()
        var recordings = 0
        var questions: [String] = []
        let speaker = MockVoiceSpeechPlayer()
        session.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { true },
            record: { _ in
                recordings += 1
                guard recordings == 1 else { throw VoiceFailure.recording }
                return "Read it again"
            },
            makeSpeaker: { speaker }
        )
        session.start(conversation: true) { question, _ in
            questions.append(question)
            throw VoiceSession.ReviewRequired()
        }
        try await waitUntil { !questions.isEmpty && session.phase == .idle }
        XCTAssertEqual(questions, ["Read it again"])
        XCTAssertEqual(recordings, 1)
        XCTAssertEqual(speaker.finishCount, 0)
        XCTAssertNil(session.lastRecoveryID)
    }

    @MainActor
    func testSavedVoiceRequestCannotResubmitAfterTheReplyFails() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "voice-accepted-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wavURL = root.appending(path: "utterance.wav")
        try writeVoiceTestWAV(to: wavURL, durationSeconds: 0.8)
        let store = DictationRecoveryStore(directory: root.appending(path: "store")) { _, _ in "Find tomorrow’s meetings" }
        let saved = try XCTUnwrap(store.save(wavURL: wavURL, failureMessage: "failed", hints: []))
        let session = VoiceSession()
        defer { session.cancel() }
        session.recoveryStore = store
        session.environment = VoiceEnvironment(
            status: { .ready }, install: { _ in }, prepare: { _ in }, requestPermission: { true },
            canRecord: { true }, record: { _ in throw VoiceFailure.recording }, makeSpeaker: { MockVoiceSpeechPlayer() }
        )
        var submitted: [String] = []
        session.start(conversation: true) { question, _ in
            submitted.append(question)
            throw VoiceFailure.answer
        }
        try await waitUntil { session.phase == .failed(VoiceFailure.recording.localizedDescription) }
        session.restoreLastRecovery(saved.id)
        session.retryLastFailure()
        try await waitUntil { session.phase == .failed(VoiceFailure.answer.localizedDescription) }
        XCTAssertNil(session.lastRecoveryID)
        session.retryLastFailure()
        XCTAssertEqual(session.phase, .failed(VoiceFailure.answer.localizedDescription))
        XCTAssertEqual(submitted, ["Find tomorrow’s meetings"])
        XCTAssertFalse(store.retryGuard.isRetrying(saved.id))
        XCTAssertNotNil(store.record(for: saved.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(for: saved).path))
    }

    @MainActor
    func testVoiceSessionRetryLastFailureRetainsRecoveryWhenDeliveryThrows() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "voice-retry-retain-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wavURL = root.appending(path: "utterance.wav")
        try writeVoiceTestWAV(to: wavURL, durationSeconds: 0.8)

        let store = DictationRecoveryStore(directory: root.appending(path: "store")) { _, _ in
            "Check my calendar"
        }
        let saved = try XCTUnwrap(store.save(wavURL: wavURL, failureMessage: "transcribe failed", hints: []))

        let session = VoiceSession()
        session.recoveryStore = store
        session.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { true },
            record: { _ in throw VoiceFailure.recording },
            makeSpeaker: { MockVoiceSpeechPlayer() }
        )

        session.start(conversation: false) { _, _ in
            throw VoiceFailure.answer
        }
        try await waitUntil { session.phase == .failed(VoiceFailure.recording.localizedDescription) }

        session.restoreLastRecovery(saved.id)
        session.retryLastFailure()
        try await waitUntil { session.phase == .failed(VoiceFailure.answer.localizedDescription) }

        XCTAssertFalse(store.retryGuard.isRetrying(saved.id))
        XCTAssertEqual(session.lastRecoveryID, saved.id)
        XCTAssertNotNil(store.record(for: saved.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(for: saved).path))
        session.cancel()
    }

    @MainActor
    func testVoiceSessionRetryLastFailureDiscardsRecoveredRecordingAfterReviewIsStaged() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "voice-retry-review-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wavURL = root.appending(path: "utterance.wav")
        try writeVoiceTestWAV(to: wavURL, durationSeconds: 0.8)

        let store = DictationRecoveryStore(directory: root.appending(path: "store")) { _, _ in
            "Check my calendar"
        }
        let saved = try XCTUnwrap(store.save(wavURL: wavURL, failureMessage: "transcribe failed", hints: []))

        let speaker = MockVoiceSpeechPlayer()
        var recordings = 0
        var staged: [String] = []
        let session = VoiceSession()
        session.recoveryStore = store
        session.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { true },
            record: { _ in
                recordings += 1
                throw VoiceFailure.recording
            },
            makeSpeaker: { speaker }
        )

        session.start(conversation: true) { question, _ in
            staged.append(question)
            throw VoiceSession.ReviewRequired()
        }
        try await waitUntil { session.phase == .failed(VoiceFailure.recording.localizedDescription) }

        session.restoreLastRecovery(saved.id)
        session.retryLastFailure()
        try await waitUntil { !staged.isEmpty && session.phase == .idle }

        XCTAssertEqual(staged, ["Check my calendar"])
        XCTAssertEqual(recordings, 1)
        XCTAssertEqual(speaker.finishCount, 0)
        XCTAssertFalse(store.retryGuard.isRetrying(saved.id))
        XCTAssertNil(session.lastRecoveryID)
        XCTAssertNil(store.record(for: saved.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(for: saved).path(percentEncoded: false)))
    }

    @MainActor
    func testVoiceSessionRetryLastFailureSpeaksReplyCommitsAndContinuesConversation() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "voice-retry-convo-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wavURL = root.appending(path: "utterance.wav")
        try writeVoiceTestWAV(to: wavURL, durationSeconds: 0.8)

        let store = DictationRecoveryStore(directory: root.appending(path: "store")) { _, _ in
            "What is next?"
        }
        let saved = try XCTUnwrap(store.save(wavURL: wavURL, failureMessage: "transcribe failed", hints: []))
        let speaker = MockVoiceSpeechPlayer()

        var recordCalls = 0
        var deliveredQuestions: [String] = []
        let session = VoiceSession()
        session.recoveryStore = store
        session.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { true },
            record: { _ in
                recordCalls += 1
                if recordCalls == 1 {
                    throw VoiceFailure.recording
                }
                if recordCalls == 2 {
                    return "Second turn"
                }
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(10))
                }
                throw CancellationError()
            },
            makeSpeaker: { speaker }
        )

        session.start(conversation: true) { question, pushDelta in
            deliveredQuestions.append(question)
            if question == "What is next?" {
                pushDelta("Your next meeting is at three. ")
                return "I haven't moved it."
            }
            return "You are all set."
        }
        try await waitUntil { session.phase == .failed(VoiceFailure.recording.localizedDescription) }

        session.restoreLastRecovery(saved.id)
        session.retryLastFailure()
        try await waitUntil {
            deliveredQuestions == ["What is next?", "Second turn"] && speaker.finishCount >= 2 && recordCalls >= 3
        }
        session.cancel()

        XCTAssertFalse(store.retryGuard.isRetrying(saved.id))
        XCTAssertNil(session.lastRecoveryID)
        XCTAssertNil(store.record(for: saved.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(for: saved).path))
        XCTAssertEqual(speaker.spoken, ["Your next meeting is at three.", "I haven't moved it.", "You are all set."])
        XCTAssertGreaterThanOrEqual(recordCalls, 3)
    }

    #if BANANA_AI
    @MainActor
    func testInterruptedReplyAllowsAnotherSpokenQuestionInTheSameConversation() async throws {
        let voice = VoiceSession()
        var lifetime = AssistantSpokenLifetime()
        let session = lifetime.session
        let first = MockVoiceSpeechPlayer()
        let next = MockVoiceSpeechPlayer()
        var resumed: CheckedContinuation<Void, Never>?
        var recordings = 0
        var delivered = [String]()
        voice.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { true },
            record: { _ in
                recordings += 1
                if recordings == 1 { return "What changed?" }
                if recordings == 2 { return "What is next?" }
                try await Task.sleep(for: .seconds(20))
                throw CancellationError()
            },
            makeSpeaker: { recordings == 1 ? first : next }
        )
        defer { voice.cancel() }
        voice.start(conversation: true, onInterrupt: { _ = lifetime.interrupt(in: session) }) { question, push in
            guard let revision = lifetime.current(in: session) else { throw VoiceFailure.changed }
            delivered.append(question)
            if delivered.count == 1 {
                push("The meeting is later. ")
                XCTAssertEqual(voice.phase, .waiting)
                XCTAssertTrue(first.spoken.isEmpty)
                push("The agenda is unchanged. ")
                await withCheckedContinuation { resumed = $0 }
                guard revision == lifetime.revision else { throw VoiceFailure.answer }
                return "Obsolete response."
            }
            return "A reminder is next."
        }
        try await waitUntil { resumed != nil && voice.phase == .speaking }
        voice.interruptReply()
        resumed?.resume()
        try await waitUntil { recordings == 3 && next.finishCount == 1 }
        XCTAssertEqual(delivered, ["What changed?", "What is next?"])
        XCTAssertTrue(first.stopped)
        XCTAssertEqual(first.spoken, ["The meeting is later. The agenda is unchanged."])
        XCTAssertEqual(next.spoken, ["A reminder is next."])
    }
    #endif

    @MainActor
    func testCancelledOrInterruptedSpeechIgnoresLateDeltasAndFinalAnswer() async throws {
        for (cancel, abort) in [(true, false), (false, false), (false, true)] {
            let speaker = MockVoiceSpeechPlayer()
            let session = VoiceSession()
            var recordings = 0
            var interruptions = 0
            var finished = false
            var resume: CheckedContinuation<Void, Never>?
            session.environment = VoiceEnvironment(
                status: { .ready },
                install: { _ in },
                prepare: { _ in },
                requestPermission: { true },
                canRecord: { true },
                record: { _ in
                    recordings += 1
                    if recordings == 1 { return "What changed?" }
                    try await Task.sleep(for: .seconds(20))
                    throw CancellationError()
                },
                makeSpeaker: { speaker }
            )
            session.start(conversation: true, onInterrupt: { interruptions += 1 }) { _, push in
                push("Your request is pending. ")
                await withCheckedContinuation { resume = $0 }
                push("This sentence arrived late. ")
                finished = true
                if abort { throw VoiceFailure.answer }
                return "Here is another answer."
            }
            try await waitUntil { resume != nil && session.phase == .speaking }
            if cancel { session.cancel() } else { session.interruptReply() }
            resume?.resume()
            try await waitUntil { finished && (cancel || recordings == 2) }
            XCTAssertTrue(speaker.stopped)
            XCTAssertEqual(speaker.spoken, ["Your request is pending."])
            XCTAssertEqual(speaker.finishCount, 0)
            XCTAssertEqual(interruptions, cancel ? 0 : 1)
            XCTAssertEqual(recordings, cancel ? 1 : 2)
            if cancel { XCTAssertEqual(session.phase, .idle) }
            session.cancel()
        }
    }

    private func writeVoiceTestWAV(to url: URL, durationSeconds: TimeInterval) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let frameCount = AVAudioFrameCount(16_000 * durationSeconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        if let ch = buffer.floatChannelData?[0] {
            for i in 0..<Int(frameCount) {
                ch[i] = sin(2.0 * .pi * 440.0 * Float(i) / 16_000.0) * 0.2
            }
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }

    @MainActor
    private func waitUntil(timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("condition not met in time")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@MainActor
private final class MockVoiceSpeechPlayer: VoiceSpeechPlayer {
    private(set) var spoken: [String] = []
    private(set) var finishCount = 0
    private(set) var stopped = false

    func enqueue(_ raw: String) {
        spoken.append(raw)
    }

    func finishStream() async throws {
        finishCount += 1
    }

    func stop() {
        stopped = true
    }
}
#endif

import Foundation
import XCTest

final class VoiceAgentFoundationTests: XCTestCase {
    @MainActor
    func testPersonalVocabularyPersistsAndCorrectsTextAndTimedWords() {
        let suiteName = "voice-vocab-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let vocab = VoiceVocabulary(defaults: defaults)
        vocab.addTerm("Noor Haddad")
        vocab.addTerm("Parakeet")
        vocab.addTerm("x")
        XCTAssertEqual(vocab.customTerms, ["Noor Haddad", "Parakeet"])

        let reloaded = VoiceVocabulary(defaults: defaults)
        XCTAssertEqual(reloaded.customTerms, ["Noor Haddad", "Parakeet"])

        let fixedPhrase = VoiceVocabulary.correct("Meet nor hadad to test paraket today", terms: ["Noor Haddad", "Parakeet"])
        XCTAssertEqual(fixedPhrase, "Meet Noor Haddad to test Parakeet today")

        let phoneticFixed = VoiceVocabulary.correct("Check Norhadat and Paragate product notes", terms: ["Noor Haddad", "Parakeet"])
        XCTAssertEqual(phoneticFixed, "Check Noor Haddad and Parakeet product notes")

        #if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
        let words = [
            TranscriptWord(text: "Ask", start: 0.0, end: 0.2, speaker: 0),
            TranscriptWord(text: "nor", start: 0.3, end: 0.5, speaker: 0),
            TranscriptWord(text: "hadad.", start: 0.6, end: 0.9, speaker: 0)
        ]
        let correctedWords = VoiceVocabulary.correct(words: words, terms: ["Noor Haddad"])
        XCTAssertEqual(correctedWords.map(\.text).joined(separator: " "), "Ask Noor Haddad.")
        XCTAssertEqual(correctedWords[1].start, 0.3, accuracy: 0.01)
        #endif

        reloaded.removeTerm("Parakeet")
        XCTAssertEqual(reloaded.customTerms, ["Noor Haddad"])
    }

    func testAdaptiveTurnDetectorTracksNoiseFloorAndHysteresis() {
        var noisy = TurnDetector(silenceDuration: 1.0)
        for step in stride(from: 0.1, through: 1.2, by: 0.1) {
            XCTAssertEqual(noisy.update(seconds: step, power: -39), .listen)
        }
        XCTAssertGreaterThan(noisy.noiseFloor, -52)

        var quiet = TurnDetector(silenceDuration: 0.8)
        XCTAssertEqual(quiet.update(seconds: 0.1, power: -24), .listen)
        XCTAssertEqual(quiet.update(seconds: 0.3, power: -24), .listen)
        XCTAssertEqual(quiet.update(seconds: 0.5, power: -39), .listen)
        XCTAssertEqual(quiet.update(seconds: 1.2, power: -65), .listen)
        XCTAssertEqual(quiet.update(seconds: 1.4, power: -65), .finish)
    }

    func testSpokenPreviewPreservesFinalQualificationAndDefersUnstableMarkup() {
        for response in [
            "I have prepared your reply for review. I haven't sent it.",
            "Your event is still on the calendar. Nobody was notified.",
            "I found the [message. Open it](https://plan.example/thread) from the office.",
            "This draft is waiting for approval. **Nothing has been sent.**",
            "A corrected total is available. The amount is $9.05, not $90.50.",
            "Your appointment is with Dr. Haddad at 10 a.m. in the main lobby."
        ] {
            for cadence in [1, 7, response.count, response.count + 1] {
                var preview = SpokenPreview()
                var chunker = SpokenChunker()
                var spoken: [String] = []
                for count in stride(from: cadence, through: response.count, by: cadence) {
                    if let part = preview.delta(String(response.prefix(count))) {
                        spoken += chunker.push(part)
                    }
                }
                let final = SpokenFormatter.plainSpeech(fromMarkdown: response)
                spoken += chunker.finish(remaining: preview.remaining(final))
                XCTAssertEqual(spoken.joined(separator: " "), final)
            }
        }
    }

    func testSpokenPreviewNeverSplicesAnEarlierSentenceIntoACorrection() {
        var preview = SpokenPreview()
        let original = "The package is due by Friday. I"
        XCTAssertEqual(preview.delta(original), "The package is due by Friday. ")
        XCTAssertNil(preview.delta(original))
        XCTAssertNil(preview.delta("The office corrected the date. I"))
        XCTAssertEqual(preview.remaining("The package is due by Thursday."), "Correction. The package is due by Thursday.")
    }

    func testSpokenFormatterAndChunkerStreamPlainSentencesSafely() {
        let markdown = """
        # Agenda
        - Meet **Dr. Haddad** at 10:30 a.m. in room 3.5 — details at https://example.com/meet
        - [Open Plan](https://example.com/plan)
        ```swift
        let ignored = true
        ```
        Second sentence ready now! Wait?
        """
        let plain = SpokenFormatter.plainSpeech(fromMarkdown: markdown)
        XCTAssertFalse(plain.contains("#"))
        XCTAssertFalse(plain.contains("**"))
        XCTAssertFalse(plain.contains("https://"))
        XCTAssertFalse(plain.contains("ignored"))
        XCTAssertTrue(plain.contains("Meet Dr. Haddad at 10:30 a.m. in room 3.5"))
        XCTAssertTrue(plain.contains("Open Plan"))

        var chunker = SpokenChunker()
        let c1 = chunker.push("Dr. Haddad confirmed 3.5 badges at 2:30 p.m. ")
        XCTAssertEqual(c1, ["Dr. Haddad confirmed 3.5 badges at 2:30 p.m."])
        let c2 = chunker.push("Shall I send nothing?")
        XCTAssertEqual(c2, [])
        let tail = chunker.flush()
        XCTAssertEqual(tail, ["Shall I send nothing?"])

        var cumulative = SpokenChunker()
        XCTAssertEqual(cumulative.pushCumulative("First sentence is definitely long enough."), [])
        XCTAssertEqual(cumulative.pushCumulative("First sentence is definitely long enough. Second "), ["First sentence is definitely long enough."])
        XCTAssertEqual(cumulative.flush(), ["Second"])
    }

    #if BANANA_AI && BANANA_MODULE_NOTES
    func testAssistantNoteTimestampsUseLocalClockAndPreserveTheInstant() throws {
        for (zoneID, utc, expected) in [
            ("America/New_York", "2026-12-26T06:15:02Z", "2026-12-26T01:15:02-05:00"),
            ("America/New_York", "2026-06-30T02:40:00Z", "2026-06-29T22:40:00-04:00"),
            ("America/New_York", "2026-11-01T05:30:00Z", "2026-11-01T01:30:00-04:00"),
            ("America/New_York", "2026-11-01T06:30:00Z", "2026-11-01T01:30:00-05:00"),
            ("Asia/Kathmandu", "2026-12-31T20:30:00Z", "2027-01-01T02:15:00+05:45")
        ] {
            let zone = try XCTUnwrap(TimeZone(identifier: zoneID))
            let date = try Date(utc, strategy: .iso8601)
            let note = VoiceNote(createdAt: date, audioFilename: "meeting.m4a", transcript: "Review", kind: .meeting,
                                 context: VoiceNote.Context(eventTitle: "Planning", eventStart: date))
            let summary = AssistantNotePayload.summary(note, timeZone: zone)
            let detail = AssistantNotePayload.detail(note, timeZone: zone)
            for payload in [summary, detail] {
                for key in ["createdAt", "eventStart"] {
                    let encoded = try XCTUnwrap(payload[key] as? String)
                    XCTAssertEqual(encoded, expected)
                    XCTAssertEqual(try Date(encoded, strategy: .iso8601), date)
                }
            }
        }
    }

    @MainActor
    func testMeetingIntelligenceSchemaGateAndSummaryParsing() async throws {
        let note = VoiceNote(
            audioFilename: "meeting.m4a",
            transcript: "Noor: I'll send it Tuesday. Sam: I'll take it for Thursday.",
            kind: .meeting,
            context: VoiceNote.Context(eventTitle: "Weekly Sync", attendees: ["Noor", "Sam"]),
            status: .transcribed,
            timedWords: [
                TranscriptWord(text: "Noor:", start: 2, end: 3, speaker: 0),
                TranscriptWord(text: "I'll send it Tuesday.", start: 3, end: 5, speaker: 0),
                TranscriptWord(text: "Sam:", start: 10, end: 11, speaker: 1),
                TranscriptWord(text: "I'll take it for Thursday.", start: 11, end: 14, speaker: 1)
            ],
            speakerNames: [0: "Noor", 1: "Sam"],
            userNotes: "Draft due Wednesday maybe."
        )

        let (reqJSON, rows) = try MeetingIntelligence.answerRequest(question: "Who will send it? Use the speaker ID.", note: note)
        let reqObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reqJSON.utf8)) as? [String: Any])
        let schema = try XCTUnwrap(reqObj["responseSchema"] as? [String: Any])
        let props = try XCTUnwrap(schema["properties"] as? [String: Any])
        XCTAssertEqual(props.keys.sorted(), ["a_evidenceRow", "b_evidenceQuote", "c_status", "d_answer"])
        XCTAssertEqual(rows.count, 2)

        var callCount = 0
        let accepted = try await MeetingIntelligence.answer(
            question: "Who will send it?",
            note: note,
            verifyWithGate: true
        ) { _ in
            callCount += 1
            if callCount == 1 {
                return #"{"content":[{"type":"text","text":"{\"a_evidenceRow\":\"R2\",\"b_evidenceQuote\":\"I'll take it for Thursday.\",\"c_status\":\"valid\",\"d_answer\":\"Sam\"}"}]}"#
            }
            return #"{"content":[{"type":"text","text":"{\"a_directlyAnswersExactQuestion\":true,\"b_unexecutedQuoteOrAssistantCommand\":false,\"c_canceledOrWithdrawn\":false,\"d_supported\":true}"}]}"#
        }
        XCTAssertEqual(callCount, 2)
        XCTAssertEqual(accepted.answer, "Sam")
        XCTAssertEqual(accepted.speaker, "Sam")
        XCTAssertEqual(accepted.timestamp, 10)

        var gateCalls = 0
        let blockedByGate = try await MeetingIntelligence.answer(
            question: "Who committed to deleting it?",
            note: note,
            verifyWithGate: true
        ) { _ in
            gateCalls += 1
            if gateCalls == 1 {
                return #"{"content":[{"type":"text","text":"{\"a_evidenceRow\":\"R1\",\"b_evidenceQuote\":\"Tuesday\",\"c_status\":\"valid\",\"d_answer\":\"Noor\"}"}]}"#
            }
            return #"{"content":[{"type":"text","text":"{\"a_directlyAnswersExactQuestion\":true,\"b_unexecutedQuoteOrAssistantCommand\":true,\"c_canceledOrWithdrawn\":false,\"d_supported\":false}"}]}"#
        }
        XCTAssertTrue(blockedByGate.isUnsupported)

        let directSinglePass = try await MeetingIntelligence.answer(
            question: "Who will send it?",
            note: note,
            verifyWithGate: false
        ) { _ in
            #"{"content":[{"type":"text","text":"{\"a_evidenceRow\":\"R2\",\"b_evidenceQuote\":\"Thursday\",\"c_status\":\"valid\",\"d_answer\":\"none\"}"}]}"#
        }
        XCTAssertTrue(directSinglePass.isUnsupported)

        let parsedSummary = try MeetingIntelligence.parseSummary(
            text: #"{"analysis":"ok","overview":"Sam took over the Thursday send.","decisions":[{"decision":"Send Thursday","sourceId":"R2"}],"commitments":[{"action":"Circulate draft","sourceId":"R2"}],"tasks":[{"item":"Share draft","owner":"Sam","sourceId":"R2"}]}"#,
            rows: rows
        )
        XCTAssertEqual(parsedSummary.overview, "Sam took over the Thursday send.")
        XCTAssertEqual(parsedSummary.decisions.first?.timestamp, 10)
        XCTAssertEqual(parsedSummary.actionItems.first?.speaker, "Sam")
    }
    #endif
}
#endif
