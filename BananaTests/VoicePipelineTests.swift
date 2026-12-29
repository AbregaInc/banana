#if BANANA_FEATURE_VOICE
import AVFoundation
import Foundation
import XCTest

final class VoicePipelineTests: XCTestCase {
    func testSmoothedVadOnsetPrefillHangoverAndTrimming() {
        var vad = SmoothedVadState(
            frameSamples: 4_096,
            sampleRate: 16_000,
            prefillMs: 450,
            hangoverMs: 450,
            onsetMs: 300,
            emptyTimeout: 5
        )
        let f0 = [Float](repeating: 0.1, count: 4_096)
        let f1 = [Float](repeating: 0.2, count: 4_096)
        let f2 = [Float](repeating: 0.3, count: 4_096)
        let f3 = [Float](repeating: 0.4, count: 4_096)

        XCTAssertNil(vad.push(frame: f0, probability: 0.9, threshold: 0.5))
        XCTAssertFalse(vad.inSpeech)
        XCTAssertNil(vad.push(frame: f1, probability: 0.1, threshold: 0.5))
        XCTAssertFalse(vad.heardSpeech)

        XCTAssertNil(vad.push(frame: f1, probability: 0.8, threshold: 0.5))
        let onsetOut = vad.push(frame: f2, probability: 0.85, threshold: 0.5)
        XCTAssertNotNil(onsetOut)
        XCTAssertTrue(vad.inSpeech)
        XCTAssertTrue(vad.heardSpeech)
        XCTAssertGreaterThanOrEqual(onsetOut?.count ?? 0, 8_192)

        XCTAssertNotNil(vad.push(frame: f3, probability: 0.1, threshold: 0.5))
        XCTAssertNotNil(vad.push(frame: f3, probability: 0.1, threshold: 0.5))
        XCTAssertNil(vad.push(frame: f3, probability: 0.1, threshold: 0.5))
        XCTAssertFalse(vad.inSpeech)
        XCTAssertEqual(vad.decision(elapsedSeconds: 3.0), .finish)

        vad.reset()
        XCTAssertFalse(vad.heardSpeech)
        XCTAssertEqual(vad.decision(elapsedSeconds: 6.0), .empty)
    }

    func testVadChunkPlannerPauseCutsAndJoiner() {
        var planner = VadChunkPlanner(
            sampleRate: 16_000,
            frameSamples: 4_096,
            targetSeconds: 10,
            maxChunkSeconds: 15,
            minChunkSeconds: 4,
            lookaheadSeconds: 3,
            silenceThreshold: 0.35
        )
        var cuts: [Range<Int>] = []
        var totalSamples = 0
        for index in 0..<60 {
            totalSamples += 4_096
            let prob: Float = (index >= 38 && index <= 41) ? 0.05 : 0.9
            cuts.append(contentsOf: planner.append(frameProbability: prob, totalSamples: totalSamples))
        }
        cuts.append(contentsOf: planner.finalize(totalSamples: totalSamples))
        XCTAssertGreaterThanOrEqual(cuts.count, 2)
        XCTAssertEqual(cuts.first?.lowerBound, 0)
        XCTAssertEqual(cuts.last?.upperBound, totalSamples)
        for pair in zip(cuts, cuts.dropFirst()) {
            XCTAssertEqual(pair.0.upperBound, pair.1.lowerBound)
        }
        let valleyStart = 38 * 4_096
        let valleyEnd = 42 * 4_096
        XCTAssertTrue(cuts[0].upperBound >= valleyStart && cuts[0].upperBound <= valleyEnd)

        XCTAssertEqual(CohereChunkJoiner.join(["  Hello ", " world.  "]), "Hello world.")
        XCTAssertEqual(CohereChunkJoiner.join(["こんにちは", "世界"]), "こんにちは世界")
    }

    @MainActor
    func testDictationRecoveryStoreSavePruneBackupAndDiscard() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "recovery-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = DictationRecoveryStore(directory: root)
        let shortURL = root.appending(path: "short.wav")
        let validURL = root.appending(path: "valid.wav")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try writeSineWAV(to: shortURL, durationSeconds: 0.1)
        try writeSineWAV(to: validURL, durationSeconds: 0.8)

        XCTAssertNil(store.save(wavURL: shortURL, failureMessage: "short", hints: []))

        for idx in 0..<12 {
            let item = store.save(
                wavURL: validURL,
                startedAt: Date(timeIntervalSince1970: Double(1_000 + idx)),
                failureMessage: "err-\(idx)",
                partialTranscript: "partial \(idx)",
                hints: ["KestrelDB"]
            )
            XCTAssertNotNil(item)
        }

        XCTAssertEqual(store.failedDictations.count, DictationRecoveryStore.maxRetainedCount)
        let first = try XCTUnwrap(store.failedDictations.first)
        XCTAssertEqual(first.failureMessage, "err-11")
        let audio = store.audioURL(for: first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path))
        let backupExcluded = (try? audio.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) ?? false
        XCTAssertTrue(backupExcluded)

        let reloaded = DictationRecoveryStore(directory: root)
        XCTAssertEqual(reloaded.failedDictations.count, DictationRecoveryStore.maxRetainedCount)

        reloaded.discard(first.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.path))
        XCTAssertEqual(reloaded.failedDictations.count, DictationRecoveryStore.maxRetainedCount - 1)
    }

    @MainActor
    func testDictationRecoveryStoreTwoPhaseTranscribeRetainsUntilDiscard() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "recovery-two-phase-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let validURL = root.appending(path: "valid.wav")
        try writeSineWAV(to: validURL, durationSeconds: 0.8)

        let failingStore = DictationRecoveryStore(directory: root.appending(path: "fail")) { _, _ in
            throw VoiceFailure.recording
        }
        let failingItem = try XCTUnwrap(failingStore.save(wavURL: validURL, failureMessage: "initial", hints: ["KestrelDB"]))
        do {
            _ = try await failingStore.transcribe(failingItem.id)
            XCTFail("Expected transcription error")
        } catch {
            XCTAssertNotNil(failingStore.record(for: failingItem.id))
            XCTAssertTrue(FileManager.default.fileExists(atPath: failingStore.audioURL(for: failingItem).path))
        }

        let store = DictationRecoveryStore(directory: root.appending(path: "ok")) { _, hints in
            XCTAssertEqual(hints, ["KestrelDB"])
            return "  Recovered transcript  "
        }
        let item = try XCTUnwrap(store.save(wavURL: validURL, failureMessage: "network", hints: ["KestrelDB"]))
        let audio = store.audioURL(for: item)

        XCTAssertTrue(store.beginRetry(item.id))
        XCTAssertFalse(store.beginRetry(item.id))
        XCTAssertTrue(store.retryGuard.isRetrying(item.id))
        let text = try await store.transcribe(item.id)
        XCTAssertFalse(store.beginRetry(item.id))
        store.endRetry(item.id)
        XCTAssertFalse(store.retryGuard.isRetrying(item.id))
        XCTAssertEqual(text, "Recovered transcript")
        XCTAssertNotNil(store.record(for: item.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: audio.path))

        store.discard(item.id)
        XCTAssertNil(store.record(for: item.id))
        XCTAssertFalse(store.beginRetry(item.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.path))
    }

    func testDictationPanelClearsTheCaretAndKeepsControlsOnScreen() throws {
        let desktop = CGRect(x: -1280, y: 0, width: 1280, height: 900)
        let editor = try XCTUnwrap(DictationHUDPlacement.caret(
            CGRect(x: -640, y: 833, width: 0, height: 20), primaryTop: 900
        ))
        XCTAssertEqual(editor.minY, 47)
        let panel = DictationHUDPlacement.frame(visible: desktop, height: 44, caret: editor)
        XCTAssertTrue(desktop.contains(panel))
        XCTAssertFalse(panel.intersects(editor))
        XCTAssertEqual(panel.width, DictationHUDPlacement.width)
        XCTAssertEqual(panel.midX, desktop.midX)
        XCTAssertEqual(panel, DictationHUDPlacement.frame(visible: desktop, height: 28, caret: nil))
        let title = try XCTUnwrap(DictationHUDPlacement.caret(
            CGRect(x: -640, y: 30, width: 0, height: 20), primaryTop: 900
        ))
        XCTAssertTrue(panel.intersects(title))
        let alternate = DictationHUDPlacement.frame(visible: desktop, height: 44, caret: title)
        XCTAssertFalse(alternate.intersects(title))
        XCTAssertTrue(desktop.contains(alternate))
        let small = CGRect(x: 20, y: 30, width: 320, height: 180)
        XCTAssertTrue(small.contains(DictationHUDPlacement.frame(visible: small, height: 44, caret: nil)))
        XCTAssertNil(DictationHUDPlacement.caret(.zero, primaryTop: 900))
    }

    @MainActor
    func testShortcutSetupRetriesVerifiedFilesLocallyAndWaitsForANewShortcut() async throws {
        let lifecycle = DictationHUDLifecycle()
        var verified = false
        var steps: [String] = []
        var release: CheckedContinuation<Void, Never>?
        let environment = VoiceEnvironment(
            status: { verified ? .ready : .missing(100) },
            install: { report in
                steps.append("download")
                verified = true
                report(100)
            },
            prepare: { _ in XCTFail() },
            requestPermission: { XCTFail(); return false },
            canRecord: { XCTFail(); return false },
            record: { _ in XCTFail(); return "" },
            optimize: {
                steps.append("optimize")
                if steps.count == 2 { throw CancellationError() }
                await withCheckedContinuation { release = $0 }
            }
        )
        lifecycle.prepareOfflineModel(bytes: 100, using: environment)
        try await waitUntil {
            lifecycle.phase == .failed("Dictation setup was interrupted. Try again.", retry: .downloadModel(100))
        }
        lifecycle.prepareOfflineModel(bytes: 100, using: environment)
        try await waitUntil { release != nil && lifecycle.phase == .downloading(100, 100) }
        XCTAssertFalse(lifecycle.beginCaptureWarmUp())
        release?.resume()
        try await waitUntil { lifecycle.phase == .ready }
        XCTAssertEqual(steps, ["download", "optimize", "optimize"])
        XCTAssertFalse(lifecycle.isDownloadingModel)
        lifecycle.dismiss()
    }

    @MainActor
    func testDictationHUDLifecycleDownloadCancellationResurfaceWarmUpReadyAndPersistentFailures() async throws {
        let lifecycle = DictationHUDLifecycle()
        lifecycle.readyDismissDelay = .milliseconds(40)
        var observedPhases: [DictationHUDPhase] = []
        lifecycle.onPhaseChange = { observedPhases.append($0) }

        XCTAssertTrue(lifecycle.beginCaptureWarmUp())
        XCTAssertEqual(lifecycle.phase, .preparing)
        XCTAssertFalse(lifecycle.hasPendingDismissTimer)

        @MainActor
        final class DownloadState {
            var started = false
            var cancelled = false
        }
        let downloadState = DownloadState()
        lifecycle.startModelDownload(bytes: 1_000) { report in
            downloadState.started = true
            report(400)
            try await withTaskCancellationHandler {
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(10))
                }
                throw CancellationError()
            } onCancel: {
                Task { @MainActor in downloadState.cancelled = true }
            }
        }
        try await waitUntil { downloadState.started && lifecycle.phase == .downloading(400, 1_000) }
        XCTAssertTrue(lifecycle.isDownloadingModel)

        XCTAssertFalse(lifecycle.beginCaptureWarmUp())
        XCTAssertEqual(lifecycle.phase, .downloading(400, 1_000))

        lifecycle.handleMissingModel(bytes: 1_000)
        XCTAssertEqual(lifecycle.phase, .downloading(400, 1_000))

        lifecycle.dismiss()
        XCTAssertEqual(lifecycle.phase, .hidden)
        XCTAssertFalse(lifecycle.isDownloadingModel)
        try await waitUntil { downloadState.cancelled }

        observedPhases.removeAll()
        lifecycle.startModelDownload(bytes: 500) { report in
            report(250)
            report(500)
        }
        try await waitUntil { observedPhases.contains(.ready) }
        try await waitUntil { lifecycle.phase == .hidden }

        lifecycle.startModelDownload(bytes: 500) { _ in
            throw VoiceFailure.recording
        }
        try await waitUntil {
            lifecycle.phase == .failed(VoiceFailure.recording.localizedDescription, retry: .downloadModel(500))
        }
        XCTAssertFalse(lifecycle.hasPendingDismissTimer)

        lifecycle.startModelDownload(bytes: 700) { _ in throw CancellationError() }
        try await waitUntil { !lifecycle.isDownloadingModel }
        guard case .failed(_, .downloadModel(700)) = lifecycle.phase else {
            return XCTFail("Interrupted download must offer retry")
        }

        let recoveryID = UUID()
        lifecycle.showRecoverableFailure(message: "Transcription failed", recoveryID: recoveryID)
        XCTAssertEqual(lifecycle.phase, .failed("Transcription failed", retry: .recovery(recoveryID)))
        XCTAssertFalse(lifecycle.hasPendingDismissTimer)
        XCTAssertEqual(DictationHUDRetryAction.recovery(recoveryID).subtitle, "Saved in Settings")
        XCTAssertNil(DictationHUDRetryAction.downloadModel(500).subtitle)
    }

    func testDictationRecoveryRetryGuardPreventsConcurrentDoubleTap() {
        var guardState = DictationRecoveryRetryGuard()
        let first = UUID()
        let second = UUID()

        XCTAssertFalse(guardState.isRetrying(first))
        XCTAssertTrue(guardState.begin(first))
        XCTAssertTrue(guardState.isRetrying(first))
        XCTAssertFalse(guardState.begin(first))

        XCTAssertTrue(guardState.begin(second))
        XCTAssertTrue(guardState.isRetrying(second))

        guardState.finish(first)
        XCTAssertFalse(guardState.isRetrying(first))
        XCTAssertTrue(guardState.isRetrying(second))
        XCTAssertTrue(guardState.begin(first))
    }

    func testVocabularyDraftsRequireAnActionableChange() {
        XCTAssertFalse(VoiceVocabulary.canAddAlias(observed: "North  end", target: "north end "))
        XCTAssertFalse(VoiceVocabulary.canAddAlias(observed: "  x ", target: "Work"))
        XCTAssertTrue(VoiceVocabulary.canAddAlias(observed: "nor hadad", target: "Noor Haddad"))
        XCTAssertFalse(VoiceVocabulary.canAddShortcut(phrase: " x ", expansion: "Work"))
        XCTAssertFalse(VoiceVocabulary.canAddShortcut(phrase: "My link", expansion: "  \n"))
        XCTAssertTrue(VoiceVocabulary.canAddShortcut(phrase: "My link", expansion: "https://plan.example/"))
    }

    func testVocabularyURLProtectionAliasesAndShortcuts() throws {
        let aliases = [
            VocabularyAlias(observed: "nor hadad", target: "Noor Haddad"),
            VocabularyAlias(observed: "kess tral", target: "KestrelDB"),
        ]
        let shortcuts = [
            SpokenShortcut(phrase: "studio link", expansion: "https://plan.example/studio"),
        ]
        let input = "Email noor@kestreldeb.io and open https://kestreldeb.io with nor hadad on studio link."
        let out = VoiceVocabulary.correct(
            input,
            terms: ["KestrelDB", "Noor Haddad"],
            aliases: aliases,
            shortcuts: shortcuts
        )
        XCTAssertTrue(out.contains("noor@kestreldeb.io"))
        XCTAssertTrue(out.contains("https://kestreldeb.io"))
        XCTAssertTrue(out.contains("Noor Haddad"))
        XCTAssertTrue(out.contains("https://plan.example/studio"))

        #if BANANA_MODULE_NOTES || BANANA_MODULE_PODCASTS
        let words = [
            TranscriptWord(text: "Mail", start: 0.0, end: 0.2, speaker: 0),
            TranscriptWord(text: "noor@kestreldeb.io", start: 0.2, end: 0.6, speaker: 0),
            TranscriptWord(text: "for", start: 0.6, end: 0.8, speaker: 0),
            TranscriptWord(text: "nor", start: 0.8, end: 1.0, speaker: 0),
            TranscriptWord(text: "hadad.", start: 1.0, end: 1.3, speaker: 0),
        ]
        let correctedWords = VoiceVocabulary.correct(words: words, terms: ["KestrelDB"], aliases: aliases)
        XCTAssertEqual(correctedWords[1].text, "noor@kestreldeb.io")
        XCTAssertEqual(correctedWords[3].text, "Noor")
        XCTAssertEqual(correctedWords[4].text, "Haddad.")
        #endif
    }

    func testDictionaryCorrectionDetector() {
        let known: Set<String> = ["trello"]
        let suggestion = DictionaryCorrectionDetector.suggestion(
            insertedText: "Review kestrel deb before noon",
            editedText: "Review KestrelDB before noon",
            knownTerms: known,
            isRecognizedWord: { $0 == "review" || $0 == "before" || $0 == "noon" }
        )
        XCTAssertEqual(suggestion, DictionarySuggestion(observed: "kestrel deb", target: "KestrelDB"))

        XCTAssertNil(DictionaryCorrectionDetector.suggestion(
            insertedText: "Put it over their",
            editedText: "Put it over there",
            knownTerms: known,
            isRecognizedWord: { $0 == "there" || $0 == "over" }
        ))
        XCTAssertNil(DictionaryCorrectionDetector.suggestion(
            insertedText: "Check trello today",
            editedText: "Check Trello today",
            knownTerms: known,
            isRecognizedWord: { _ in false }
        ))
    }

    #if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
    func testSpeakerAttributionOverlapFallbackAndDualChannelMerge() {
        let fragmentedTurns = [
            SpeakerTurn(speaker: 0, start: 0.0, end: 1.0),
            SpeakerTurn(speaker: 1, start: 1.0, end: 2.3),
            SpeakerTurn(speaker: 0, start: 2.3, end: 4.0),
        ]
        let words = [
            TranscriptWord(text: "overlap", start: 0.2, end: 3.9, speaker: nil),
            TranscriptWord(text: "near", start: 5.1, end: 5.4, speaker: nil),
            TranscriptWord(text: "far", start: 9.0, end: 9.5, speaker: nil),
        ]
        let labeled = SpeakerAttribution.labelWordsByOverlap(words, with: fragmentedTurns)
        XCTAssertEqual(labeled[0].speaker, 0)
        XCTAssertEqual(labeled[1].speaker, 0)
        XCTAssertNil(labeled[2].speaker)

        let micWords = [
            TranscriptWord(text: "Hey", start: 0.5, end: 0.7, speaker: nil),
            TranscriptWord(text: "Noor", start: 0.7, end: 0.9, speaker: nil),
            TranscriptWord(text: "please", start: 2.0, end: 2.2, speaker: nil),
            TranscriptWord(text: "share", start: 2.2, end: 2.4, speaker: nil),
            TranscriptWord(text: "slides", start: 2.4, end: 2.7, speaker: nil),
        ]
        let sysWords = [
            TranscriptWord(text: "Please", start: 2.1, end: 2.3, speaker: nil),
            TranscriptWord(text: "share", start: 2.3, end: 2.5, speaker: nil),
            TranscriptWord(text: "slides", start: 2.5, end: 2.75, speaker: nil),
            TranscriptWord(text: "now", start: 2.75, end: 3.0, speaker: nil),
        ]
        let remoteTurns = [
            SpeakerTurn(speaker: 7, start: 2.0, end: 3.1),
        ]
        let merged = SpeakerAttribution.mergeDualChannel(
            micWords: micWords,
            micDiarization: nil,
            systemWords: sysWords,
            systemDiarization: remoteTurns
        )
        XCTAssertEqual(merged.speakerNames[0], "You")
        XCTAssertEqual(merged.words.map(\.text), ["Hey", "Noor", "Please", "share", "slides", "now"])
        XCTAssertEqual(merged.words[0].speaker, 0)
        XCTAssertEqual(merged.words[2].speaker, 1)
    }
    #endif

    func testMeetingDetectionPromptAndAutoStopPolicies() {
        let zoomSignals = MeetingSignals(
            attributedInputProcesses: [
                AttributedAudioProcess(pid: 42, bundleID: "us.zoom.xos", appName: "zoom.us", isRunningInput: true, isRunningOutput: true),
            ],
            selfBundleID: "org.example.banana"
        )
        XCTAssertEqual(MeetingDetector.evaluate(zoomSignals)?.appName, "Zoom")

        let whatsappIdle = MeetingSignals(
            attributedInputProcesses: [],
            runningApps: [RunningAppInfo(bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp", isActive: true)]
        )
        XCTAssertNil(MeetingDetector.evaluate(whatsappIdle))

        let browserNoCall = MeetingSignals(
            attributedInputProcesses: [
                AttributedAudioProcess(pid: 88, bundleID: "com.google.Chrome", appName: "Chrome", isRunningInput: true, isRunningOutput: false),
            ],
            activeBrowserURL: URL(string: "https://example.com")
        )
        XCTAssertNil(MeetingDetector.evaluate(browserNoCall))

        let browserMeet = MeetingSignals(
            attributedInputProcesses: [
                AttributedAudioProcess(pid: 88, bundleID: "com.google.Chrome", appName: "Chrome", isRunningInput: true, isRunningOutput: false),
            ],
            activeBrowserURL: URL(string: "https://meet.google.com/abc-defg-hij")
        )
        XCTAssertEqual(MeetingDetector.evaluate(browserMeet)?.appName, "Chrome")

        var machine = MeetingPromptStateMachine(requiredConsecutivePolls: 2, dismissalCooldownSeconds: 600)
        let det = MeetingDetector.evaluate(zoomSignals)
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(machine.evaluate(detection: det, enabled: true, isRecording: false, now: t0), .none)
        XCTAssertEqual(machine.evaluate(detection: det, enabled: true, isRecording: false, now: t0.addingTimeInterval(3)), .show(det!))
        machine.dismiss(at: t0.addingTimeInterval(5))
        XCTAssertEqual(machine.evaluate(detection: det, enabled: true, isRecording: false, now: t0.addingTimeInterval(10)), .none)

        var manualAutoStop = MeetingAutoStopState()
        XCTAssertEqual(manualAutoStop.evaluate(origin: .manual, callProcessActive: false, audioActive: false, now: t0.addingTimeInterval(120)), .none)

        var detectedAutoStop = MeetingAutoStopState()
        XCTAssertEqual(detectedAutoStop.evaluate(origin: .detectedPrompt, callProcessActive: false, audioActive: false, now: t0), .none)
        XCTAssertEqual(detectedAutoStop.evaluate(origin: .detectedPrompt, callProcessActive: false, audioActive: false, now: t0.addingTimeInterval(50)), .promptStop(countdownSeconds: 30))

        XCTAssertTrue(MeetingLidStopPolicy.shouldStop(lidClosed: true, hasActiveExternalDisplay: false))
        XCTAssertFalse(MeetingLidStopPolicy.shouldStop(lidClosed: true, hasActiveExternalDisplay: true))

        var clamshell = MeetingClamshellMicWarningState()
        XCTAssertTrue(clamshell.update(lidClosed: true, effectiveInputIsBuiltIn: true))
        XCTAssertFalse(clamshell.update(lidClosed: true, effectiveInputIsBuiltIn: true))

        let policy = TapRebuildPolicy.default
        XCTAssertEqual(policy.nextDelay(afterFailures: 0), 2.0)
        XCTAssertEqual(policy.nextDelay(afterFailures: 2), nil)
        XCTAssertTrue(policy.shouldDelayRecovery(lastRouteChange: t0, now: t0.addingTimeInterval(1.0)))
    }

    func testHotKeyMachinePasteStateDuckingAndSpacing() {
        var modMachine = DictationHotKeyMachine(isModifierOnly: true, holdThresholdSeconds: 0.35, doubleTapWindowSeconds: 0.35)
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(modMachine.handle(.keyDown(t0)), .startRecording(handsFree: false))
        XCTAssertEqual(modMachine.handle(.keyUp(t0.addingTimeInterval(0.6))), .stopAndCommit)

        XCTAssertEqual(modMachine.handle(.keyDown(t0.addingTimeInterval(2.0))), .startRecording(handsFree: false))
        XCTAssertEqual(modMachine.handle(.keyUp(t0.addingTimeInterval(2.1))), .none)
        XCTAssertEqual(modMachine.handle(.keyDown(t0.addingTimeInterval(2.2))), .lockHandsFree)
        XCTAssertEqual(modMachine.handle(.keyUp(t0.addingTimeInterval(2.3))), .none)
        XCTAssertEqual(modMachine.handle(.keyDown(t0.addingTimeInterval(5.0))), .stopAndCommit)

        XCTAssertEqual(modMachine.handle(.keyDown(t0.addingTimeInterval(6.0))), .startRecording(handsFree: false))
        XCTAssertEqual(modMachine.handle(.otherKeyPressed), .cancel)

        var keyedMachine = DictationHotKeyMachine(isModifierOnly: false)
        XCTAssertEqual(keyedMachine.handle(.keyDown(t0)), .startRecording(handsFree: true))
        XCTAssertEqual(keyedMachine.handle(.keyUp(t0.addingTimeInterval(0.1))), .none)
        XCTAssertEqual(keyedMachine.handle(.escapePressed), .cancel)

        var paste = PasteTransactionState(ownedChangeCount: 10, stagedAt: t0)
        paste.recordTextReceipt(at: t0.addingTimeInterval(0.01))
        XCTAssertEqual(paste.receiptCount, 0)
        paste.markChordSent(at: t0.addingTimeInterval(0.02))
        paste.recordTextReceipt(at: t0.addingTimeInterval(0.05))
        XCTAssertEqual(paste.receiptCount, 1)
        XCTAssertEqual(paste.evaluate(now: t0.addingTimeInterval(0.1), currentChangeCount: 10), .wait)
        XCTAssertEqual(paste.evaluate(now: t0.addingTimeInterval(0.35), currentChangeCount: 10), .restore)
        XCTAssertEqual(paste.evaluate(now: t0.addingTimeInterval(0.35), currentChangeCount: 11), .abandonRestore)

        let fakeAudio = FakeDuckClient()
        let duck = AudioDuckingController(client: fakeAudio)
        duck.beginDucking(enabled: true)
        XCTAssertTrue(fakeAudio.muted)
        duck.restore()
        XCTAssertFalse(fakeAudio.muted)

        duck.beginDucking(enabled: true)
        fakeAudio.muted = false
        duck.restore()
        XCTAssertFalse(fakeAudio.muted)

        XCTAssertEqual(DictationBoundarySpacing.format(insertion: "world", precedingCharacter: "o", followingCharacter: nil), " world")
        XCTAssertEqual(DictationBoundarySpacing.format(insertion: "KestrelDB", precedingCharacter: "(", followingCharacter: ")"), "KestrelDB")
        XCTAssertEqual(DictationBoundarySpacing.format(insertion: "東京", precedingCharacter: "今", followingCharacter: "へ"), "東京")

        let devices = [
            AudioInputDeviceInfo(id: 1, uid: "bt", name: "Headset", transport: .bluetooth, isDefault: true),
            AudioInputDeviceInfo(id: 2, uid: "usb", name: "Desk Mic", transport: .usb, isDefault: false),
            AudioInputDeviceInfo(id: 3, uid: "mac", name: "Built-in", transport: .builtIn, isDefault: false),
        ]
        XCTAssertEqual(AudioInputSelectionPolicy.resolvePreferredDeviceID(devices: devices, preferredUID: nil, avoidBluetooth: true, lidClosed: false), 2)
        XCTAssertNil(AudioInputSelectionPolicy.resolvePreferredDeviceID(devices: [devices[0], devices[2]], preferredUID: nil, avoidBluetooth: true, lidClosed: true))
    }

    func testDeliveryTargetAssessmentClassifiesRolesAndSettableFlag() {
        for writable in [true, false] {
            XCTAssertEqual(DeliveryTargetAssessment.classify(role: "AXSecureTextField", valueSettable: writable), .protected)
        }
        XCTAssertEqual(
            DeliveryTargetAssessment.classify(role: "AXTextField", valueSettable: false),
            .editable(role: "AXTextField")
        )
        XCTAssertEqual(
            DeliveryTargetAssessment.classify(role: "AXButton", valueSettable: true),
            .editable(role: "AXButton")
        )
        let nonEditable = DeliveryTargetAssessment.classify(role: "AXButton", valueSettable: false)
        XCTAssertEqual(nonEditable, .notEditable(role: "AXButton"))
        XCTAssertTrue(nonEditable.isCertainlyNotEditable)

        let unknownGroup = DeliveryTargetAssessment.classify(role: "AXGroup", valueSettable: false)
        XCTAssertEqual(unknownGroup, .unknown(reason: "role_AXGroup"))
        XCTAssertFalse(unknownGroup.isCertainlyNotEditable)

        let webArea = DeliveryTargetAssessment.classify(role: "AXWebArea", valueSettable: false)
        XCTAssertEqual(webArea, .unknown(reason: "role_AXWebArea"))
        XCTAssertFalse(webArea.isCertainlyNotEditable)
    }

    func testPasteVerificationPolicyConservativeVerdicts() {
        let beforeText = PasteVerificationSnapshot(
            role: "AXTextArea",
            value: "hello",
            characterCount: 5,
            caretLocation: 5,
            caretLength: 0
        )
        let afterInserted = PasteVerificationSnapshot(
            role: "AXTextArea",
            value: "hello world",
            characterCount: 11,
            caretLocation: 11,
            caretLength: 0
        )
        let afterCaretMoved = PasteVerificationSnapshot(
            role: "AXTextArea",
            value: nil,
            characterCount: nil,
            caretLocation: 11,
            caretLength: 0
        )
        let afterCountChanged = PasteVerificationSnapshot(
            role: "AXTextArea",
            value: nil,
            characterCount: 11,
            caretLocation: 5,
            caretLength: 0
        )
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: beforeText, after: afterInserted, insertion: " world"), .confirmed)
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: beforeText, after: afterCaretMoved, insertion: " world"), .unverified)
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: beforeText, after: afterCountChanged, insertion: " world"), .unverified)
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: beforeText, after: beforeText, insertion: " world"), .notLanded)

        let noCaretBefore = PasteVerificationSnapshot(
            role: "AXTextField",
            value: "same",
            characterCount: 4,
            caretLocation: nil,
            caretLength: nil
        )
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: noCaretBefore, after: noCaretBefore, insertion: "X"), .unverified)

        let webBefore = PasteVerificationSnapshot(
            role: "AXWebArea",
            value: "page",
            characterCount: 4,
            caretLocation: 1,
            caretLength: 0
        )
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: webBefore, after: webBefore, insertion: "X"), .notLanded)
        let moved = PasteVerificationSnapshot(role: "AXWebArea", value: "page", characterCount: 4, caretLocation: 2, caretLength: 0)
        let edited = PasteVerificationSnapshot(role: "AXWebArea", value: "pXage", characterCount: 5, caretLocation: 2, caretLength: 0)
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: webBefore, after: moved, insertion: "X"), .unverified)
        XCTAssertEqual(PasteVerificationPolicy.evaluate(before: webBefore, after: edited, insertion: "X"), .confirmed)
    }

    func testPasteVerificationRequiresTheIntendedEditRatherThanCursorMovement() {
        func field(_ text: String?, _ position: Int, _ length: Int = 0, count: Int? = nil) -> PasteVerificationSnapshot {
            PasteVerificationSnapshot(role: "AXTextArea", value: text, characterCount: count ?? text?.utf16.count,
                                      caretLocation: position, caretLength: length)
        }
        func result(_ old: PasteVerificationSnapshot, _ new: PasteVerificationSnapshot?, _ text: String) -> PasteVerificationVerdict {
            PasteVerificationPolicy.evaluate(before: old, after: new, insertion: text)
        }
        let old = field("hello", 5)
        XCTAssertEqual(result(old, field("hello", 0), " world"), .unverified)
        XCTAssertEqual(result(old, field("hello", 0, count: 11), " world"), .unverified)
        XCTAssertEqual(result(old, field("hello there", 11), " world"), .unverified)
        XCTAssertEqual(result(old, field("hello w", 7), " world"), .unverified)
        XCTAssertEqual(result(old, field(" worldhello", 6), " world"), .unverified)
        XCTAssertEqual(result(old, nil, " world"), .unverified)
        XCTAssertEqual(result(field("🌿 fold", 3, 4), field("🌿 note", 7), "note"), .confirmed)
        XCTAssertEqual(result(field("🌿 fold", 1), field("🌿 note", 7), "note"), .unverified)
        XCTAssertEqual(result(field("abc", 1, 1), field("abc", 2), "b"), .confirmed)
        XCTAssertEqual(result(field("abc", 1, 1), field("abc", 2), "d"), .unverified)
        XCTAssertEqual(result(field("abc", 1, .max), field("abc", 2), "d"), .unverified)
        XCTAssertEqual(result(field(nil, 2, count: 3), field(nil, 4, count: 5), "hi"), .consistentSizeAndSelection)
        XCTAssertEqual(result(field(nil, 2, count: 3), field(nil, 0, count: 5), "hi"), .unverified)
        XCTAssertEqual(result(field(nil, 2, count: .max), field(nil, 4, count: 5), "hi"), .unverified)
        let large = PasteVerificationPolicy.maxReadableCharacters + 1
        let whole = field(nil, 0, large, count: large)
        XCTAssertEqual(result(whole, field("dog", 3), "cat"), .unverified)
        XCTAssertEqual(result(whole, field("cat", 3), "cat"), .consistentSizeAndSelection)
        let middle = field(nil, 2, large - 3, count: large)
        XCTAssertEqual(result(middle, field("🌿ok!", 4), "ok"), .consistentSizeAndSelection)
        XCTAssertEqual(result(middle, field("🌿no!", 4), "ok"), .unverified)
        XCTAssertEqual(result(middle, field("ok🌿!", 4), "ok"), .unverified)
        XCTAssertEqual(result(middle, field("🌿ok", 4, count: 5), "ok"), .unverified)
    }

    func testAudioEngineRetirementDrainWaitsForScheduledReleases() async {
        let drain = AudioEngineRetirementDrain(label: "test.audio.engine.retirement")
        weak var weakEngine: NSObject?
        do {
            let engine = NSObject()
            weakEngine = engine
            drain.schedule(AudioEngineRetirementToken(engine))
        }
        await drain.waitForScheduledReleases()
        XCTAssertNil(weakEngine)

        weak var directWeak: NSObject?
        do {
            let second = NSObject()
            directWeak = second
            await drain.releaseAndWait(AudioEngineRetirementToken(second))
        }
        XCTAssertNil(directWeak)
    }

    func testAudioCaptureReadinessGateHandlesPreSignaledLiveTimeoutCancelAndStale() async {
        let gate = AudioCaptureReadinessGate()

        gate.arm(sessionID: 1, attemptID: 1)
        gate.signalFirstPCM(sessionID: 1, attemptID: 1)
        let preSignaled = await gate.wait(sessionID: 1, attemptID: 1, timeout: .milliseconds(200))
        XCTAssertEqual(preSignaled, .ready)

        gate.arm(sessionID: 2, attemptID: 1)
        let liveSignaler = Task {
            try? await Task.sleep(for: .milliseconds(10))
            gate.signalFirstPCM(sessionID: 2, attemptID: 1)
        }
        let liveReady = await gate.wait(sessionID: 2, attemptID: 1, timeout: .milliseconds(500))
        await liveSignaler.value
        XCTAssertEqual(liveReady, .ready)

        gate.arm(sessionID: 3, attemptID: 1)
        let timedOut = await gate.wait(sessionID: 3, attemptID: 1, timeout: .milliseconds(25))
        XCTAssertEqual(timedOut, .timedOut)

        gate.arm(sessionID: 4, attemptID: 1)
        gate.cancelActive()
        let cancelled = await gate.wait(sessionID: 4, attemptID: 1, timeout: .milliseconds(200))
        XCTAssertEqual(cancelled, .cancelled)

        gate.arm(sessionID: 5, attemptID: 1)
        gate.arm(sessionID: 6, attemptID: 1)
        let stale = await gate.wait(sessionID: 5, attemptID: 1, timeout: .milliseconds(200))
        XCTAssertEqual(stale, .staleSession)
    }

    func testMeetingEchoAlignmentEstimatesPositiveNegativeAndRejectsUncorrelatedLag() {
        let count = 48_000
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var farEnd = [Float](repeating: 0, count: count)
        for index in 0..<count {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let uniform = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: state >> 32))) / Float(Int32.max)
            farEnd[index] = uniform * 0.4
        }

        let positiveLag = 3_200
        var micDelayed = [Float](repeating: 0, count: count)
        for index in positiveLag..<count {
            micDelayed[index] = farEnd[index - positiveLag] * 0.75
        }
        let positiveEstimate = MeetingEchoAlignment.estimateLag(mic: micDelayed, farEnd: farEnd, sampleRate: 16_000)
        XCTAssertEqual(positiveEstimate?.lagSamples, positiveLag)
        XCTAssertGreaterThan(positiveEstimate?.confidence ?? 0, MeetingEchoAlignment.minimumConfidence)

        let alignedPositive = MeetingEchoAlignment.alignedFarEnd(farEnd: farEnd, count: count, lagSamples: positiveLag)
        XCTAssertEqual(Array(alignedPositive[0..<positiveLag]), [Float](repeating: 0, count: positiveLag))
        XCTAssertEqual(Array(alignedPositive[positiveLag..<(positiveLag + 32)]), Array(farEnd[0..<32]))

        let negativeLag = -1_600
        let absNegative = -negativeLag
        var micLeading = [Float](repeating: 0, count: count)
        for index in 0..<(count - absNegative) {
            micLeading[index] = farEnd[index + absNegative] * 0.7
        }
        let negativeEstimate = MeetingEchoAlignment.estimateLag(mic: micLeading, farEnd: farEnd, sampleRate: 16_000)
        XCTAssertEqual(negativeEstimate?.lagSamples, negativeLag)

        let alignedNegative = MeetingEchoAlignment.alignedFarEnd(farEnd: farEnd, count: count, lagSamples: negativeLag)
        XCTAssertEqual(Array(alignedNegative[0..<32]), Array(farEnd[absNegative..<(absNegative + 32)]))

        var secondState: UInt64 = 0x0F0E_0D0C_0B0A_0908
        var uncorrelated = [Float](repeating: 0, count: count)
        for index in 0..<count {
            secondState = secondState &* 2862933555777941757 &+ 3037000493
            let uniform = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: secondState >> 32))) / Float(Int32.max)
            uncorrelated[index] = uniform * 0.4
        }
        XCTAssertNil(MeetingEchoAlignment.estimateLag(mic: uncorrelated, farEnd: farEnd, sampleRate: 16_000))
    }

    func testMeetingAECOutputRouteClassifierDetectsClosedHeadphonesAndInstability() {
        let builtInHeadphones = MeetingOutputRouteSnapshot(
            deviceExists: true,
            deviceUID: "BuiltInSpeakerDevice",
            isBuiltIn: true,
            isHeadphonesDataSource: true,
            terminalTypes: []
        )
        let usbHeadphones = MeetingOutputRouteSnapshot(
            deviceExists: true,
            deviceUID: "USB-C-DAC",
            isBuiltIn: false,
            isHeadphonesDataSource: false,
            terminalTypes: [MeetingAECOutputRouteClassifier.headphonesTerminalType]
        )
        let builtInSpeakers = MeetingOutputRouteSnapshot(
            deviceExists: true,
            deviceUID: "BuiltInSpeakerDevice",
            isBuiltIn: true,
            isHeadphonesDataSource: false,
            terminalTypes: [0x0301]
        )
        let missingDevice = MeetingOutputRouteSnapshot(
            deviceExists: false,
            deviceUID: nil,
            isBuiltIn: false,
            isHeadphonesDataSource: false,
            terminalTypes: []
        )

        XCTAssertEqual(
            MeetingAECOutputRouteClassifier.classify(first: builtInHeadphones, second: builtInHeadphones),
            .physicallyClosed
        )
        XCTAssertEqual(
            MeetingAECOutputRouteClassifier.classify(first: usbHeadphones, second: usbHeadphones),
            .physicallyClosed
        )
        XCTAssertEqual(
            MeetingAECOutputRouteClassifier.classify(first: builtInSpeakers, second: builtInSpeakers),
            .supportedSpeaker
        )
        XCTAssertEqual(
            MeetingAECOutputRouteClassifier.classify(first: builtInHeadphones, second: builtInSpeakers),
            .ambiguous
        )
        XCTAssertEqual(
            MeetingAECOutputRouteClassifier.classify(first: builtInHeadphones, second: builtInHeadphones, routeStable: false),
            .ambiguous
        )
        XCTAssertEqual(
            MeetingAECOutputRouteClassifier.classify(first: missingDevice, second: missingDevice),
            .ambiguous
        )
    }

    #if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
    func testSpeakerAttributionAppliesCalendarAttendeeNamesOnlyForOneOnOne() {
        let oneOnOneWords = [
            TranscriptWord(text: "Hi", start: 0.0, end: 0.3, speaker: 0),
            TranscriptWord(text: "Hello", start: 0.5, end: 0.9, speaker: 1),
        ]
        let named = SpeakerAttribution.applyCalendarAttendeeNames(
            speakerNames: [0: "You"],
            words: oneOnOneWords,
            attendees: ["Sam Taylor", "Noor Haddad"],
            currentUserNames: ["Sam Taylor"]
        )
        XCTAssertEqual(named, [0: "You", 1: "Noor Haddad"])

        let twoRemoteWords = [
            TranscriptWord(text: "Hi", start: 0.0, end: 0.3, speaker: 0),
            TranscriptWord(text: "One", start: 0.4, end: 0.7, speaker: 1),
            TranscriptWord(text: "Two", start: 0.8, end: 1.1, speaker: 2),
        ]
        let multiSpeakerUnchanged = SpeakerAttribution.applyCalendarAttendeeNames(
            speakerNames: [0: "You"],
            words: twoRemoteWords,
            attendees: ["Sam Taylor", "Noor Haddad"],
            currentUserNames: ["Sam Taylor"]
        )
        XCTAssertEqual(multiSpeakerUnchanged, [0: "You"])

        let multiAttendeeUnchanged = SpeakerAttribution.applyCalendarAttendeeNames(
            speakerNames: [0: "You"],
            words: oneOnOneWords,
            attendees: ["Sam Taylor", "Noor Haddad", "Alex Rivera"],
            currentUserNames: ["Sam Taylor"]
        )
        XCTAssertEqual(multiAttendeeUnchanged, [0: "You"])
    }
    #endif

    func testVoiceVocabularyPreventsSelfExpansionAndRespectsHyphenBoundaries() {
        let overlappingAliases = [
            VocabularyAlias(observed: "fluid app", target: "Fluid Voice"),
            VocabularyAlias(observed: "voice", target: "Dictation"),
        ]
        XCTAssertEqual(
            VoiceVocabulary.correct("run fluid app and voice", terms: [], aliases: overlappingAliases, shortcuts: []),
            "run Fluid Voice and Dictation"
        )

        let selfExpanding = [VocabularyAlias(observed: "fluid", target: "Fluid Voice")]
        let once = VoiceVocabulary.correct("fluid check", terms: [], aliases: selfExpanding, shortcuts: [])
        XCTAssertEqual(once, "Fluid Voice check")
        let twice = VoiceVocabulary.correct(once, terms: [], aliases: selfExpanding, shortcuts: [])
        XCTAssertEqual(twice, "Fluid Voice check")

        let hyphenAliases = [VocabularyAlias(observed: "api", target: "Banana API")]
        XCTAssertEqual(
            VoiceVocabulary.correct("API-v2 call", terms: [], aliases: hyphenAliases, shortcuts: []),
            "API-v2 call"
        )
        XCTAssertEqual(
            VoiceVocabulary.correct("v2-api call", terms: [], aliases: hyphenAliases, shortcuts: []),
            "v2-api call"
        )
        XCTAssertEqual(
            VoiceVocabulary.correct("call api - tomorrow", terms: [], aliases: hyphenAliases, shortcuts: []),
            "call Banana API - tomorrow"
        )

        let shortcuts = [
            SpokenShortcut(phrase: "meet note", expansion: "Meeting note template"),
            SpokenShortcut(phrase: "note", expansion: "Banana Note"),
        ]
        XCTAssertEqual(
            VoiceVocabulary.correct("draft meet note and note", terms: [], aliases: [], shortcuts: shortcuts),
            "draft Meeting note template and Banana Note"
        )
    }

    private func writeSineWAV(to url: URL, durationSeconds: TimeInterval) throws {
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

private final class FakeDuckClient: AudioDuckingDeviceClient {
    var muted = false
    var vol: Float = 0.8

    func isAudioPlayingOrActive() -> Bool { true }
    func defaultOutputDeviceID() -> UInt32? { 1 }
    func muteElements(for deviceID: UInt32) -> [UInt32] { [0] }
    func isMuted(deviceID: UInt32, element: UInt32) -> Bool? { muted }
    func setMuted(_ muted: Bool, deviceID: UInt32, element: UInt32) -> Bool { self.muted = muted; return true }
    func volumeElements(for deviceID: UInt32) -> [UInt32] { [0] }
    func volume(deviceID: UInt32, element: UInt32) -> Float? { vol }
    func setVolume(_ volume: Float, deviceID: UInt32, element: UInt32) -> Bool { self.vol = volume; return true }
}
#endif
