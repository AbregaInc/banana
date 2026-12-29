#if BANANA_FEATURE_VOICE
import CoreML
import FluidAudio
import XCTest

private final class EngineProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var loadsValue = 0
    private var reports: [String] = []
    func report(_ outcome: String, _ duration: Int) {
        lock.withLock { reports.append(duration < 0 ? "invalid" : outcome) }
    }
    var outcomes: [String] { lock.withLock { reports } }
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
            reportLoad: { outcome, ms, _, _ in probe.report(outcome, ms) },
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
        XCTAssertEqual(probe.outcomes, ["success"])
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

    func testPrewarmRespectsPermissionResourcesAndCooldown() {
        let now = ContinuousClock.now
        func allowed(_ active: Bool = true, authorized: Bool = true, lowPower: Bool = false,
                     thermal: ProcessInfo.ThermalState = .nominal, memory: Double? = 2048,
                     pressure: ContinuousClock.Instant? = nil, attempt: ContinuousClock.Instant? = nil,
                     busy: Bool = false) -> Bool {
            DictationResidency.canPrewarm(active: active, authorized: authorized, lowPower: lowPower,
                                         thermal: thermal, availableMB: memory, lastPressure: pressure,
                                         lastAttempt: attempt, busy: busy, now: now)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(false))
        XCTAssertFalse(allowed(authorized: false))
        XCTAssertFalse(allowed(lowPower: true))
        XCTAssertFalse(allowed(thermal: .serious))
        XCTAssertFalse(allowed(memory: nil))
        XCTAssertFalse(allowed(memory: 512))
        XCTAssertFalse(allowed(memory: 2047))
        XCTAssertTrue(allowed(memory: 2048))
        XCTAssertFalse(allowed(busy: true))
        XCTAssertFalse(allowed(attempt: now))
        XCTAssertFalse(allowed(attempt: now.advanced(by: .seconds(-59))))
        XCTAssertTrue(allowed(attempt: now.advanced(by: .seconds(-60))))
        XCTAssertFalse(allowed(pressure: now))
        XCTAssertTrue(allowed(pressure: now.advanced(by: .seconds(-600))))
    }

    func testInstallProgressCombinesBothTransfersAndWaitsForVerification() {
        var progress = DictationInstallProgress(modelBytes: 100, vocabularyBytes: 50)
        XCTAssertNil(progress.update(vocabulary: .nan))
        XCTAssertNil(progress.update(model: -2))
        XCTAssertEqual(progress.update(vocabulary: 0.5), 25)
        XCTAssertEqual(progress.update(model: 80), 105)
        XCTAssertNil(progress.update(vocabulary: 0.4))
        XCTAssertNil(progress.update(model: 75))
        XCTAssertEqual(progress.update(vocabulary: 1.4), 130)
        XCTAssertEqual(progress.update(model: 100), 149)
        XCTAssertNil(progress.update(model: 100))
        var cached = DictationInstallProgress(modelBytes: 100, vocabularyBytes: 0)
        XCTAssertEqual(cached.update(model: 150), 99)
    }

    func testPreparationIdentityTracksModelPrecisionAndSystem() {
        let first = DictationResidency.specialization(revision: "one", variant: "q8", system: "system")
        XCTAssertEqual(first, DictationResidency.specialization(revision: "one", variant: "q8", system: "system"))
        XCTAssertNotEqual(first, DictationResidency.specialization(revision: "two", variant: "q8", system: "system"))
        XCTAssertNotEqual(first, DictationResidency.specialization(revision: "one", variant: "fp16", system: "system"))
        XCTAssertNotEqual(first, DictationResidency.specialization(revision: "one", variant: "q8", system: "update"))
    }

    func testForegroundOptimizationSkipsMissingCurrentAndUnverifiedModelsAndPrimesFirstUse() async throws {
        let probe = EngineProbe()
        let model = DictationModel(engine: probe.engine(), prepareCompanions: { _ in XCTFail() }, unloadCompanions: {})
        try await model.prepareUpgradeIfNeeded(expected: nil, completed: nil) { XCTFail(); return true }
        try await model.prepareUpgradeIfNeeded(expected: "current", completed: "current") { XCTFail(); return true }
        try await model.prepareUpgradeIfNeeded(expected: "current", completed: nil) { false }
        XCTAssertEqual(probe.loads, 0)
        try await model.prepareUpgradeIfNeeded(expected: "current", completed: "earlier") { true }
        XCTAssertEqual(probe.loads, 1)
        XCTAssertEqual(probe.calls.map(\.silent), [true])
        let first = try await model.transcribeDetailed(Self.speech)
        XCTAssertEqual(first.stages.loadMs, 0)
        XCTAssertEqual(probe.loads, 1)
        XCTAssertEqual(probe.calls.map(\.silent), [true, false])
    }

    func testManualOptimizationSharesTheRecognizerWithFirstUseWithoutPreparingCompanions() async throws {
        let probe = EngineProbe()
        let model = DictationModel(engine: probe.engine(), prepareCompanions: { _ in XCTFail() }, unloadCompanions: {})
        async let request: Void = model.prepareInstalledRecognizer()
        async let idle: Void = model.prewarmIfInstalled { true }
        _ = try await (request, idle)
        let first = try await model.transcribeDetailed(Self.speech)
        XCTAssertEqual(first.stages.loadMs, 0)
        XCTAssertEqual(probe.loads, 1)
        XCTAssertEqual(probe.calls.map(\.silent), [true, false])
    }

    func testPrewarmIsLocalOnlyAndSharedWithDemand() async throws {
        let probe = EngineProbe()
        let model = DictationModel(engine: probe.engine(), prepareCompanions: { _ in XCTFail() }, unloadCompanions: {})
        try await model.prewarmIfInstalled { false }
        XCTAssertEqual(probe.loads, 0)
        async let a: Void = model.prewarmIfInstalled { true }
        async let b: Void = model.prewarmIfInstalled { true }
        _ = try await (a, b)
        let decoded = try await model.transcribeDetailed(Self.speech)
        XCTAssertEqual(decoded.text, "words 16000")
        XCTAssertEqual(decoded.stages.loadMs, 0)
        XCTAssertEqual(probe.loads, 1)
        XCTAssertEqual(probe.calls.map(\.silent), [true, false])
    }

    func testCancelledPrewarmCannotRepublishAReleasedModel() async throws {
        let probe = EngineProbe()
        let base = probe.engine()
        let entered = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let engine = DictationEngine {
            let recognizer = try await base.load()
            entered.continuation.yield(())
            for await _ in resume.stream { break }
            return recognizer
        }
        let model = DictationModel(engine: engine, prepareCompanions: { _ in }, unloadCompanions: {})
        let background = Task { try await model.prewarmIfInstalled { true } }
        for await _ in entered.stream { break }
        background.cancel()
        await model.unload()
        resume.continuation.finish()
        do {
            try await background.value
            XCTFail("Cancelled warmup must not leave a recognizer resident")
        } catch is CancellationError {}
        let loaded = await model.isLoaded
        XCTAssertFalse(loaded)
        let recovered = try await model.transcribeDetailed(Self.speech)
        XCTAssertEqual(recovered.text, "words 16000")
        XCTAssertEqual(probe.loads, 2)
    }

    func testUnloadDuringEngineLoadOrWarmupCannotRestoreResidency() async throws {
        for source in [PerformanceTelemetry.Source.demand, .prepare, .prewarm] {
            for pauseInWarmup in [false, true] {
                let probe = EngineProbe()
                let base = probe.engine()
                let entered = AsyncStream<Void>.makeStream()
                let resume = AsyncStream<Void>.makeStream()
                let suspend: @Sendable () async -> Void = {
                    entered.continuation.yield(())
                    for await _ in resume.stream { break }
                }
                let engine = DictationEngine {
                    let recognizer = try await base.load()
                    if !pauseInWarmup { await suspend() }
                    return DictationRecognizer { samples, skipSilent in
                        if pauseInWarmup && !skipSilent { await suspend() }
                        return try await recognizer.recognize(samples, skipSilent)
                    }
                }
                let model = DictationModel(
                    engine: engine,
                    reportLoad: { state, elapsed, _, _ in probe.report(state, elapsed) },
                    prepareCompanions: { _ in },
                    unloadCompanions: {}
                )
                let loading = Task {
                    if source == .demand { return try await model.transcribeDetailed(Self.speech).text }
                    if source == .prepare { try await model.prepare() }
                    else { try await model.prewarmIfInstalled { true } }
                    return ""
                }
                for await _ in entered.stream { break }
                await model.unload()
                resume.continuation.finish()
                do {
                    let text = try await loading.value
                    XCTAssertEqual(source, .demand)
                    XCTAssertEqual(text, "words 16000")
                } catch is CancellationError {
                    XCTAssertNotEqual(source, .demand)
                }
                let resident = await model.isLoaded
                XCTAssertFalse(resident)
                XCTAssertEqual(probe.outcomes, [source == .demand ? "success" : "cancelled"])
                let recovered = try await model.transcribeDetailed(Self.speech)
                XCTAssertEqual(recovered.text, "words 16000")
                XCTAssertEqual(probe.loads, 2)
                let restored = await model.isLoaded
                XCTAssertTrue(restored)
            }
        }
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
    func testStopDuringWarmUpDeliversTheOpeningAndClosingSamplesOnce() async throws {
        let log = EventLog()
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let opening = [Float](repeating: 0.25, count: 4_096)
        let closing = [Float](repeating: -0.25, count: 4_096)
        let engine = DictationEngine {
            DictationRecognizer { samples, skipSilent in
                if !skipSilent {
                    await MainActor.run { log.events.append("warming") }
                    for await _ in release.stream { break }
                } else {
                    XCTAssertEqual(samples, opening + closing)
                    await MainActor.run { log.events.append("decoded") }
                }
                return DictationRecognition(text: skipSilent ? "First and last" : "", tokenTimings: nil, cappedWindows: 0)
            }
        }
        let model = DictationModel(engine: engine, prepareCompanions: { _ in }, unloadCompanions: {})
        let preparation = Task { try await model.prepare() }
        try await waitUntil { log.events == ["warming"] }
        let decoder = DictationDecoder(
            final: { samples, _ in
                await MainActor.run { log.events.append("stopped") }
                return try await model.transcribeDetailed(samples)
            },
            partial: { _, _ in XCTFail(); return "" }
        )
        let live = LiveDictation(hints: [], decoder: decoder) { _ in XCTFail() }
        let result = Task { try await live.finalText(samples: opening + closing, chunkedRemaining: nil, stoppedAt: .now) }
        try await waitUntil { log.events.contains("stopped") }
        XCTAssertEqual(log.events, ["warming", "stopped"])
        release.continuation.finish()
        try await preparation.value
        let decoded = try await result.value
        XCTAssertEqual(decoded?.text, "First and last")
        XCTAssertEqual(log.events, ["warming", "stopped", "decoded"])
        let loads = await model.loadCount
        XCTAssertEqual(loads, 1)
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
        let report = try XCTUnwrap(result?.report)
        XCTAssertEqual(report.source, .reused)
        XCTAssertGreaterThanOrEqual(report.finalWaitMs, 180)
        XCTAssertEqual(report.captureFinishMs + report.finalWaitMs, report.stopToTextMs)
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
    func testFirstUseCapturesAfterVerificationWhileTheRecognizerIsStillWarming() async throws {
        let log = EventLog()
        var finishDownload: CheckedContinuation<Void, Never>?
        var finishWarmUp: CheckedContinuation<Void, Never>?
        var finishSpeaking: CheckedContinuation<Void, Never>?
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { log.events.append("status"); return .missing(1_000) },
            install: { report in
                log.events.append("download.start")
                await withCheckedContinuation { finishDownload = $0 }
                report(1_000)
                log.events.append("download.end")
            },
            prepare: { hints in
                log.events.append("prepare \(hints.contains("Noor Haddad"))")
                await withCheckedContinuation { finishWarmUp = $0 }
                log.events.append("prepared")
            },
            requestPermission: { log.events.append("permission"); return true },
            canRecord: { true },
            record: { _ in
                log.events.append("record")
                await withCheckedContinuation { finishSpeaking = $0 }
                return "Hello Noor"
            }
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
        try await waitUntil { finishSpeaking != nil && finishWarmUp != nil }
        XCTAssertEqual(session.phase, .listening(0))
        XCTAssertFalse(log.events.contains("prepared"))
        XCTAssertTrue(delivered.isEmpty)
        finishWarmUp?.resume()
        try await waitUntil { log.events.contains("prepared") }
        finishSpeaking?.resume()
        try await waitUntil { session.phase == .idle && !delivered.isEmpty }
        XCTAssertEqual(delivered, ["Hello Noor"])
        let order = log.events
        let downloadEnd = try XCTUnwrap(order.firstIndex(of: "download.end"))
        let prepared = try XCTUnwrap(order.firstIndex(of: "prepare true"))
        let firstPermission = try XCTUnwrap(order.firstIndex(of: "permission"))
        let recorded = try XCTUnwrap(order.firstIndex(of: "record"))
        XCTAssertLessThan(firstPermission, downloadEnd)
        XCTAssertLessThan(downloadEnd, prepared)
        XCTAssertLessThan(downloadEnd, recorded)
        XCTAssertLessThan(recorded, try XCTUnwrap(order.firstIndex(of: "prepared")))
        XCTAssertEqual(order.filter { $0 == "permission" }.count, 1)
    }

    @MainActor
    func testCancellingDuringFirstWarmUpNeverInsertsOrReopensTheMicrophone() async throws {
        var finishWarmUp: CheckedContinuation<Void, Never>?
        var finishSpeaking: CheckedContinuation<Void, Never>?
        var recordings = 0
        var delivered = 0
        var ended = false
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .missing(10) },
            install: { report in report(10) },
            prepare: { _ in
                await withCheckedContinuation { finishWarmUp = $0 }
                ended = true
            },
            requestPermission: { true },
            canRecord: { true },
            record: { _ in
                recordings += 1
                await withCheckedContinuation { finishSpeaking = $0 }
                return "Keep this out"
            }
        )
        session.start { _ in delivered += 1; return nil }
        try await waitUntil { session.phase == .offer(10) }
        session.install(bytes: 10)
        try await waitUntil { finishWarmUp != nil && finishSpeaking != nil }
        XCTAssertEqual(session.phase, .listening(0))
        session.cancel()
        XCTAssertEqual(session.phase, .idle)
        finishSpeaking?.resume()
        finishWarmUp?.resume()
        try await waitUntil { ended }
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(recordings, 1)
        XCTAssertEqual(delivered, 0)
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
    func testCancelledInstallCannotReportIntoANewerDownload() async throws {
        let session = VoiceSession()
        var progress: [@Sendable (Int64) -> Void] = []
        var continuations: [CheckedContinuation<Void, Never>] = []
        session.environment = VoiceEnvironment(
            status: { .missing(100) },
            install: { report in
                progress.append(report)
                await withCheckedContinuation { continuations.append($0) }
            },
            prepare: { _ in },
            requestPermission: { true },
            canRecord: { false }
        )
        session.install(bytes: 100)
        try await waitUntil { continuations.count == 1 }
        session.cancel()
        session.install(bytes: 100)
        try await waitUntil { continuations.count == 2 }
        progress[0](99)
        progress[1](23)
        continuations[0].resume()
        try await waitUntil { session.phase == .downloading(23, 100) }
        continuations[1].resume()
        try await waitUntil { session.phase == .installed }
        session.cancel()
    }

    @MainActor
    func testInterruptedPreparationCanRetryWithoutClaimingReadiness() async throws {
        let log = EventLog()
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .missing(10) },
            install: { report in report(10) },
            prepare: { _ in
                log.events.append("prepare")
                if log.events.count == 1 { throw CancellationError() }
            },
            requestPermission: { XCTFail(); return false },
            canRecord: { true },
            record: { _ in XCTFail(); return "" }
        )
        session.install(bytes: 10)
        try await waitUntil { session.phase == .failed("Dictation setup was interrupted. Try again.") }
        session.install(bytes: 10)
        try await waitUntil { session.phase == .installed }
        XCTAssertEqual(log.events, ["prepare", "prepare"])
    }

    @MainActor
    func testFailedPreparationNeverClaimsReadyOrRecords() async throws {
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .missing(10) },
            install: { report in report(10) },
            prepare: { [weak session] _ in
                XCTAssertEqual(session?.phase, .optimizing)
                throw PinnedModelFailure("Preparation failed")
            },
            requestPermission: { XCTFail(); return false },
            canRecord: { true },
            record: { _ in XCTFail(); return "" }
        )
        session.install(bytes: 10)
        try await waitUntil { session.phase == .failed("Preparation failed") }
    }

    @MainActor
    func testOptimizingAnExistingDownloadDoesNotTouchTheMicrophoneOrFetchAnything() async throws {
        var finish: CheckedContinuation<Void, Never>?
        let session = VoiceSession()
        var ready = true
        var attempts = 0
        session.environment = VoiceEnvironment(
            status: { ready ? .ready : .missing(10) },
            install: { _ in XCTFail() },
            prepare: { _ in XCTFail() },
            requestPermission: { XCTFail(); return false },
            canRecord: { XCTFail(); return false },
            record: { _ in XCTFail(); return "" },
            optimize: {
                attempts += 1
                await withCheckedContinuation { finish = $0 }
            }
        )
        session.optimizeInstalledModel()
        try await waitUntil { finish != nil }
        XCTAssertEqual(session.phase, .optimizing)
        finish?.resume()
        try await waitUntil { session.phase == .installed }
        session.cancel()
        ready = false
        session.optimizeInstalledModel()
        try await waitUntil { session.phase == .failed("Download dictation first.") }
        XCTAssertEqual(attempts, 1)
        session.cancel()
    }

    @MainActor
    func testSettingsRetryOptimizesVerifiedFilesAfterAnInterruptedDownloadSetup() async throws {
        let session = VoiceSession()
        var verified = false
        var downloads = 0
        var optimizations = 0
        session.environment = VoiceEnvironment(
            status: { verified ? .ready : .missing(100) },
            install: { report in
                downloads += 1
                verified = true
                report(100)
            },
            prepare: { _ in throw CancellationError() },
            requestPermission: { XCTFail(); return false },
            canRecord: { XCTFail(); return false },
            record: { _ in XCTFail(); return "" },
            optimize: {
                optimizations += 1
                if optimizations == 1 { throw CancellationError() }
            }
        )
        let interrupted = VoiceSession.Phase.failed("Dictation setup was interrupted. Try again.")
        session.install(bytes: 100)
        try await waitUntil { session.phase == interrupted }
        session.install(bytes: 100)
        try await waitUntil { session.phase == interrupted }
        session.optimizeInstalledModel()
        try await waitUntil { session.phase == .installed }
        XCTAssertEqual(downloads, 1)
        XCTAssertEqual(optimizations, 2)
        session.cancel()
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
        var warmUp: CheckedContinuation<Void, Never>?
        var speaking: CheckedContinuation<Void, Never>?
        let session = VoiceSession()
        session.environment = VoiceEnvironment(
            status: { .ready },
            install: { _ in XCTFail("no download") },
            prepare: { _ in
                await withCheckedContinuation { warmUp = $0 }
                log.events.append("prepared")
            },
            requestPermission: { log.events.append("permission"); return true },
            canRecord: { true },
            record: { _ in
                log.events.append("record")
                await withCheckedContinuation { speaking = $0 }
                return "Fine"
            }
        )
        var delivered: [String] = []
        session.start { text in
            delivered.append(text)
            return nil
        }
        try await waitUntil { warmUp != nil && speaking != nil }
        XCTAssertEqual(log.events, ["permission", "record"])
        XCTAssertEqual(session.phase, .listening(0))
        session.finish()
        session.finish()
        XCTAssertEqual(session.phase, .stopping)
        XCTAssertTrue(delivered.isEmpty)
        warmUp?.resume()
        try await waitUntil { log.events.contains("prepared") }
        speaking?.resume()
        try await waitUntil { session.phase == .idle }
        XCTAssertEqual(delivered, ["Fine"])
        XCTAssertEqual(log.events, ["permission", "record", "prepared"])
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
