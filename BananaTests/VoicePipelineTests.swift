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
