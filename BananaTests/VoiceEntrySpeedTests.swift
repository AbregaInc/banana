#if BANANA_FEATURE_VOICE
import CoreML
import FluidAudio
import XCTest

private final class EngineProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var loadsValue = 0
    private var callsValue: [(count: Int, skipSilent: Bool, silent: Bool)] = []

    var loads: Int { lock.withLock { loadsValue } }
    var calls: [(count: Int, skipSilent: Bool, silent: Bool)] { lock.withLock { callsValue } }

    func engine() -> DictationEngine {
        DictationEngine { [self] in
            lock.withLock { loadsValue += 1 }
            return DictationRecognizer { samples, skipSilent in
                let silent = samples.allSatisfy { $0 == 0 }
                self.lock.withLock { self.callsValue.append((samples.count, skipSilent, silent)) }
                return DictationRecognition(text: "words \(samples.count)", tokenTimings: nil, cappedWindows: 0)
            }
        }
    }
}

private final class DecoderProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var finalsValue: [[Float]] = []
    private var partialsValue: [[Float]] = []

    var finals: [[Float]] { lock.withLock { finalsValue } }
    var partials: [[Float]] { lock.withLock { partialsValue } }

    func decoder(delay: Duration = .zero) -> DictationDecoder {
        DictationDecoder(
            final: { [self] samples, _ in
                try Task.checkCancellation()
                lock.withLock { finalsValue.append(samples) }
                if delay > .zero { try await Task.sleep(for: delay) }
                return DictationOutcome(text: "final \(samples.count)")
            },
            partial: { [self] samples, _ in
                try Task.checkCancellation()
                lock.withLock { partialsValue.append(samples) }
                return "partial \(samples.count)"
            }
        )
    }
}

@MainActor
private final class EventLog {
    var events: [String] = []
}

final class VoiceEntrySpeedTests: XCTestCase {
    private static let speech = [Float](repeating: 0.2, count: 16_000)

    func testDictationLoadsTheFluidAudioFastPathVariant() throws {
        let fastPath = DictationModelConfiguration.fastPath
        XCTAssertEqual(fastPath.encoderComputeUnits, CoherePipeline.defaultEncoderComputeUnits)
        XCTAssertEqual(fastPath.decoderComputeUnits, CoherePipeline.defaultDecoderComputeUnits)
        XCTAssertEqual(fastPath.encoderComputeUnits, .cpuAndNeuralEngine)
        let assets = try DictationAssets.load(bundle: Bundle(for: Self.self))
        XCTAssertTrue(assets.files.keys.contains { $0.hasPrefix("\(fastPath.variant)/cohere_encoder") })
        XCTAssertTrue(assets.files.keys.contains { $0.hasPrefix("\(fastPath.variant)/cohere_decoder") })
    }

    func testModelLoadsOnceAndWarmsUpBeforeTheFirstSession() async throws {
        let probe = EngineProbe()
        let model = DictationModel(
            engine: probe.engine(),
            idleUnload: .seconds(60),
            prepareCompanions: { _ in },
            unloadCompanions: {}
        )
        try await model.prepare()
        XCTAssertEqual(probe.loads, 1)
        XCTAssertEqual(probe.calls.count, 1)
        XCTAssertEqual(probe.calls.first?.skipSilent, false)
        XCTAssertEqual(probe.calls.first?.silent, true)

        for _ in 0..<3 {
            let outcome = try await model.transcribeDetailed(Self.speech)
            XCTAssertEqual(outcome.text, "words 16000")
            XCTAssertEqual(outcome.stages.loadMs, 0)
        }
        let loads = await model.loadCount
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(probe.loads, 1)
        XCTAssertEqual(probe.calls.count, 4)
        XCTAssertTrue(probe.calls.dropFirst().allSatisfy { $0.skipSilent && !$0.silent })
    }

    func testModelStaysResidentBetweenSessionsAndUnloadsOnlyWhenIdle() async throws {
        XCTAssertGreaterThanOrEqual(DictationResidency.idleUnload, .seconds(600))
        let probe = EngineProbe()
        let model = DictationModel(
            engine: probe.engine(),
            idleUnload: .milliseconds(150),
            prepareCompanions: { _ in },
            unloadCompanions: {}
        )
        _ = try await model.transcribeDetailed(Self.speech)
        try await Task.sleep(for: .milliseconds(60))
        _ = try await model.transcribeDetailed(Self.speech)
        try await Task.sleep(for: .milliseconds(60))
        let stillLoaded = await model.isLoaded
        XCTAssertTrue(stillLoaded)
        XCTAssertEqual(probe.loads, 1)

        try await Task.sleep(for: .milliseconds(400))
        let unloaded = await model.isLoaded
        XCTAssertFalse(unloaded)
        let outcome = try await model.transcribeDetailed(Self.speech)
        XCTAssertEqual(probe.loads, 2)
        XCTAssertGreaterThanOrEqual(outcome.stages.loadMs, 0)
    }

    func testPrepareLoadsCompanionsAlongsideTheModel() async throws {
        let probe = EngineProbe()
        let companions = EngineProbe()
        let model = DictationModel(
            engine: probe.engine(),
            idleUnload: .seconds(60),
            prepareCompanions: { hints in
                XCTAssertEqual(hints, ["Noor Haddad"])
                _ = try? await companions.engine().load()
            },
            unloadCompanions: {}
        )
        try await model.prepare(hints: ["Noor Haddad"])
        XCTAssertEqual(probe.loads, 1)
        XCTAssertEqual(companions.loads, 1)
    }

    @MainActor
    func testSettledSpeechIsDecodedOnceAndReusedAtStop() async throws {
        let probe = DecoderProbe()
        var shown: [String] = []
        let live = LiveDictation(hints: [], decoder: probe.decoder()) { shown.append($0) }
        let settled = Self.speech
        live.observe(seconds: 2, chunks: [], settledSpeech: settled, liveSamples: { nil })
        live.observe(seconds: 2, chunks: [], settledSpeech: settled, liveSamples: { nil })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(shown, ["final 16000"])

        let result = try await live.finalText(samples: settled, chunkedRemaining: nil, stoppedAt: .now)
        XCTAssertEqual(result?.text, "final 16000")
        XCTAssertEqual(result?.report.source, .reused)
        XCTAssertEqual(probe.finals.count, 1)
        XCTAssertEqual(live.speculationsStarted, 1)
        XCTAssertTrue(probe.partials.isEmpty)
    }

    @MainActor
    func testStopWaitsForAnInFlightSpeculationOfTheSameAudioInsteadOfQueueingAnother() async throws {
        let probe = DecoderProbe()
        let live = LiveDictation(hints: [], decoder: probe.decoder(delay: .milliseconds(200))) { _ in }
        live.observe(seconds: 3, chunks: [], settledSpeech: Self.speech, liveSamples: { nil })
        let result = try await live.finalText(samples: Self.speech, chunkedRemaining: nil, stoppedAt: .now)
        XCTAssertEqual(result?.report.source, .reused)
        XCTAssertEqual(probe.finals.count, 1)
    }

    @MainActor
    func testSpeechAfterThePauseIsDecodedAgain() async throws {
        let probe = DecoderProbe()
        let live = LiveDictation(hints: [], decoder: probe.decoder()) { _ in }
        live.observe(seconds: 2, chunks: [], settledSpeech: Self.speech, liveSamples: { nil })
        let longer = Self.speech + Self.speech
        live.observe(seconds: 4, chunks: [], settledSpeech: longer, liveSamples: { nil })
        let result = try await live.finalText(samples: longer + [0.1], chunkedRemaining: nil, stoppedAt: .now)
        XCTAssertEqual(result?.report.source, .decoded)
        XCTAssertEqual(result?.text, "final 32001")
        XCTAssertEqual(probe.finals.filter { $0.count == 32_001 }.count, 1)
        XCTAssertEqual(live.speculationsStarted, 2)
    }

    @MainActor
    func testPartialsRunOncePerSecondWhileSpeakingAndPauseWhenSpeechSettles() async throws {
        let probe = DecoderProbe()
        var shown: [String] = []
        let live = LiveDictation(hints: [], decoder: probe.decoder()) { shown.append($0) }
        let samples = Self.speech
        live.observe(seconds: 0, chunks: [], settledSpeech: nil, liveSamples: { samples })
        live.observe(seconds: 1, chunks: [], settledSpeech: nil, liveSamples: { samples })
        live.observe(seconds: 1, chunks: [], settledSpeech: nil, liveSamples: { samples })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(probe.partials.count, 1)
        XCTAssertEqual(shown, ["partial 16000"])

        live.observe(seconds: 2, chunks: [], speechPaused: true, settledSpeech: nil, liveSamples: { samples })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(probe.partials.count, 1, "a pause holds the partial so the final decode can start")

        live.observe(seconds: 2, chunks: [], speechPaused: true, settledSpeech: samples, liveSamples: { samples })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(probe.partials.count, 1)
        XCTAssertEqual(probe.finals.count, 1)

        live.observe(seconds: 3, chunks: [], settledSpeech: nil, liveSamples: { samples })
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(probe.partials.count, 2)
    }

    @MainActor
    func testLongDictationKeepsDecodingSettledChunksInOrder() async throws {
        let probe = DecoderProbe()
        let live = LiveDictation(hints: [], decoder: probe.decoder()) { _ in }
        live.observe(seconds: 25, chunks: [Self.speech], settledSpeech: nil, liveSamples: { nil })
        let result = try await live.finalText(samples: Self.speech, chunkedRemaining: [0.1, 0.2], stoppedAt: .now)
        XCTAssertEqual(result?.report.source, .chunked)
        XCTAssertEqual(result?.text, "final 16000 final 2")
    }

    func testVadTrailingTailIsIndependentOfTheTurnHangover() {
        let frame = 4_096
        var vad = SmoothedVadState(
            frameSamples: frame,
            sampleRate: 16_000,
            prefillMs: 0,
            hangoverMs: 1_650,
            tailMs: 450,
            onsetMs: 60
        )
        XCTAssertEqual(vad.tailFrames, 2)
        XCTAssertEqual(vad.hangoverFrames, 7)
        let voiced = [Float](repeating: 0.3, count: frame)
        let quiet = [Float](repeating: 0.01, count: frame)

        _ = vad.push(frame: voiced, probability: 0.9)
        _ = vad.push(frame: voiced, probability: 0.9)
        XCTAssertFalse(vad.settled)
        XCTAssertFalse(vad.pausing)
        _ = vad.push(frame: quiet, probability: 0.1)
        XCTAssertFalse(vad.settled)
        XCTAssertTrue(vad.pausing)
        _ = vad.push(frame: quiet, probability: 0.1)
        XCTAssertTrue(vad.settled)
        let afterTail = vad.trimmedAudio
        XCTAssertEqual(afterTail.count, frame * 4)

        for _ in 0..<3 { _ = vad.push(frame: quiet, probability: 0.1) }
        XCTAssertTrue(vad.inSpeech)
        XCTAssertEqual(vad.trimmedAudio, afterTail)
        XCTAssertEqual(vad.decision(elapsedSeconds: 2), .listen)

        _ = vad.push(frame: voiced, probability: 0.9)
        XCTAssertFalse(vad.settled)
        XCTAssertEqual(vad.trimmedAudio.count, frame * 8)

        for _ in 0..<8 { _ = vad.push(frame: quiet, probability: 0.1) }
        XCTAssertFalse(vad.inSpeech)
        XCTAssertTrue(vad.settled)
        XCTAssertEqual(vad.trimmedAudio.count, frame * 10)
        XCTAssertEqual(vad.decision(elapsedSeconds: 5), .finish)
    }

    func testFinalTailAfterSettledSpeechLeavesTheDecodedAudioUnchanged() {
        var vad = SmoothedVadState(frameSamples: 4_096, sampleRate: 16_000, prefillMs: 450, hangoverMs: 450, onsetMs: 60)
        let voiced = [Float](repeating: 0.3, count: 4_096)
        let quiet = [Float](repeating: 0.01, count: 4_096)
        _ = vad.push(frame: quiet, probability: 0.1)
        _ = vad.push(frame: voiced, probability: 0.9)
        for _ in 0..<4 { _ = vad.push(frame: quiet, probability: 0.1) }
        XCTAssertTrue(vad.settled)
        let settled = vad.trimmedAudio

        vad.pushFinalTail([Float](repeating: 0.01, count: 300), probability: nil)
        XCTAssertEqual(vad.trimmedAudio, settled)
        vad.pushFinalTail([Float](repeating: 0.01, count: 2_000), probability: 0.1)
        XCTAssertEqual(vad.trimmedAudio, settled)

        var speaking = SmoothedVadState(frameSamples: 4_096, sampleRate: 16_000, prefillMs: 450, hangoverMs: 450, onsetMs: 60)
        _ = speaking.push(frame: voiced, probability: 0.9)
        let before = speaking.trimmedAudio.count
        speaking.pushFinalTail([Float](repeating: 0.3, count: 300), probability: nil)
        XCTAssertEqual(speaking.trimmedAudio.count, before + 300)
    }

    @MainActor
    func testMicrophoneIsRequestedWhileTheModelDownloadsAndListeningStartsOnceReady() async throws {
        let log = EventLog()
        var finishDownload: CheckedContinuation<Void, Never>?
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { log.events.append("status"); return .missing(1_000) },
            install: { report in
                log.events.append("download.start")
                await withCheckedContinuation { finishDownload = $0 }
                report(1_000)
                log.events.append("download.end")
            },
            prepare: { hints in log.events.append("prepare \(hints.contains("Noor Haddad"))") },
            requestPermission: { log.events.append("permission"); return true },
            canRecord: { true },
            record: { _ in log.events.append("record"); return "Hello Noor" }
        )
        var delivered: [String] = []
        session.start(hints: ["Noor Haddad"]) { text in
            delivered.append(text)
            return nil
        }
        try await waitUntil { session.phase == .offer(1_000) }
        session.install(bytes: 1_000)
        try await waitUntil { finishDownload != nil && log.events.contains("permission") }
        XCTAssertFalse(log.events.contains("download.end"))
        XCTAssertFalse(log.events.contains("record"))
        finishDownload?.resume()
        try await waitUntil { session.phase == .idle && !delivered.isEmpty }
        XCTAssertEqual(delivered, ["Hello Noor"])
        let order = log.events
        let downloadEnd = try XCTUnwrap(order.firstIndex(of: "download.end"))
        let prepared = try XCTUnwrap(order.firstIndex(of: "prepare true"))
        let firstPermission = try XCTUnwrap(order.firstIndex(of: "permission"))
        let recorded = try XCTUnwrap(order.firstIndex(of: "record"))
        XCTAssertLessThan(firstPermission, downloadEnd)
        XCTAssertLessThan(downloadEnd, prepared)
        XCTAssertLessThan(prepared, recorded)
    }

    @MainActor
    func testRefusedMicrophoneDuringDownloadEndsDeniedWithoutRecording() async throws {
        let log = EventLog()
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .missing(10) },
            install: { report in report(10) },
            prepare: { _ in log.events.append("prepare") },
            requestPermission: { false },
            canRecord: { true },
            record: { _ in log.events.append("record"); return "" }
        )
        session.start { _ in nil }
        try await waitUntil { session.phase == .offer(10) }
        session.install(bytes: 10)
        try await waitUntil { session.phase == .denied }
        XCTAssertEqual(log.events, ["prepare"])
    }

    @MainActor
    func testDownloadFromSettingsPreparesWithoutAskingForTheMicrophone() async throws {
        let log = EventLog()
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .missing(10) },
            install: { report in report(10) },
            prepare: { _ in log.events.append("prepare") },
            requestPermission: { log.events.append("permission"); return true },
            canRecord: { true },
            record: { _ in log.events.append("record"); return "" }
        )
        session.install(bytes: 10)
        try await waitUntil { session.phase == .installed }
        XCTAssertEqual(log.events, ["prepare"])
    }

    @MainActor
    func testDownloadFinishingInTheBackgroundWaitsReadyInsteadOfRecording() async throws {
        let log = EventLog()
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .missing(10) },
            install: { report in report(10) },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { false },
            record: { _ in log.events.append("record"); return "" }
        )
        session.start { _ in nil }
        try await waitUntil { session.phase == .offer(10) }
        session.install(bytes: 10)
        try await waitUntil { session.phase == .installed }
        XCTAssertTrue(log.events.isEmpty)
    }

    @MainActor
    func testTappingTheMicLoadsTheInstalledModelWhileRecording() async throws {
        let log = EventLog()
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in XCTFail("no download") },
            prepare: { _ in log.events.append("prepare") },
            requestPermission: { log.events.append("permission"); return true },
            canRecord: { true },
            record: { _ in
                log.events.append("record")
                return "Fine"
            }
        )
        var delivered: [String] = []
        session.start { text in
            delivered.append(text)
            return nil
        }
        try await waitUntil { delivered == ["Fine"] && log.events.contains("prepare") }
        XCTAssertTrue(log.events.contains("permission"))
        XCTAssertTrue(log.events.contains("record"))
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
#endif
