import AppKit
import AVFoundation
import Carbon.HIToolbox
import DTLNAec256
import DTLNAecCoreML
import FluidAudio
import Foundation

@main
enum VoiceMacVerify {
    static func main() async {
        do {
            try await run()
            print("VOICE_MAC_VERIFY_OK")
        } catch {
            fputs("VOICE_MAC_VERIFY_FAILED: \(error)\n", stderr)
            Foundation.exit(1)
        }
    }

    static func run() async throws {
        try await verifyDeliveryTarget()
        if CommandLine.arguments.contains("--delivery-only") {
            try await verifyRealAppKitLazyPasteboard()
            return
        }
        try await verifyRealSileroVad()
        try await verifyRealDtlnaecEchoAttenuation()
        try await verifyRealAppKitLazyPasteboard()
        try await verifyReadOnlySystemProbes()
    }

    static func verifyRealSileroVad() async throws {
        let vadDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("FluidAudio", isDirectory: true)
        guard let vadManager = await SpeechVadEngine.shared.ensureAvailable(forceRetry: false) else {
            throw VerifyFailure("VadManager failed to initialize")
        }
        guard SpeechVadEngine.isCachedLocally(in: vadDir) else {
            throw VerifyFailure("Silero VAD model cache missing after download")
        }

        let tmpWAV = FileManager.default.temporaryDirectory.appending(path: "verify-vad-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: tmpWAV) }
        try runProcess("/usr/bin/say", arguments: [
            "-o", tmpWAV.path,
            "--data-format=LEI16@16000",
            "Check my meeting note for Noor Haddad and KestrelDB tomorrow."
        ])

        let speech = try AudioConverter().resampleAudioFile(tmpWAV)
        let silence = [Float](repeating: 0, count: 24_000)
        let padded = silence + speech + silence

        var state = await vadManager.makeStreamState()
        var smoothed = SmoothedVadState(
            frameSamples: VadManager.chunkSize,
            sampleRate: 16_000,
            prefillMs: 450,
            hangoverMs: 450,
            onsetMs: 60,
            emptyTimeout: 12
        )
        var maxProb: Float = 0
        var idx = 0
        while idx + VadManager.chunkSize <= padded.count {
            let frame = Array(padded[idx..<(idx + VadManager.chunkSize)])
            idx += VadManager.chunkSize
            let res = try await vadManager.processStreamingChunk(frame, state: state)
            state = res.state
            if res.probability > maxProb { maxProb = res.probability }
            _ = smoothed.push(frame: frame, probability: res.probability, threshold: 0.5)
        }

        let trimmed = smoothed.trimmedAudio
        guard smoothed.heardSpeech, !trimmed.isEmpty, trimmed.count < padded.count, maxProb >= 0.5 else {
            throw VerifyFailure("Silero VAD assertion failed: heard=\(smoothed.heardSpeech) trimmed=\(trimmed.count) total=\(padded.count) maxProb=\(maxProb)")
        }
        print(String(format: "SILERO_VAD_OK maxProb=%.3f padded=%d trimmed=%d reduction=%.1f%%",
                     maxProb, padded.count, trimmed.count,
                     100.0 * Double(padded.count - trimmed.count) / Double(padded.count)))
    }

    static func verifyRealDtlnaecEchoAttenuation() async throws {
        let rate = 16_000
        let totalSeconds = 4
        let totalSamples = rate * totalSeconds
        var farEnd = [Float](repeating: 0, count: totalSamples)
        var nearEndSpeech = [Float](repeating: 0, count: totalSamples)

        for i in 0..<totalSamples {
            let t = Double(i) / Double(rate)
            if t >= 0.3 && t < 3.6 {
                let env = Float(0.5 + 0.5 * sin(2 * .pi * 3.0 * t))
                farEnd[i] = env * (0.28 * sin(Float(2 * .pi * 320.0 * t)) + 0.14 * sin(Float(2 * .pi * 640.0 * t)))
            }
            if t >= 2.2 && t < 3.4 {
                nearEndSpeech[i] = 0.25 * sin(Float(2 * .pi * 480.0 * t))
            }
        }

        let delaySamples = 320
        var echoOnlyMic = [Float](repeating: 0, count: totalSamples)
        for i in delaySamples..<totalSamples {
            echoOnlyMic[i] = farEnd[i - delaySamples] * 0.45 + nearEndSpeech[i]
        }

        let cleaned = try await MeetingNeuralAEC.processBuffers(mic: echoOnlyMic, farEnd: farEnd)
        guard cleaned.count >= Int(Double(rate) * 3.4) else {
            throw VerifyFailure("DTLN output truncated: \(cleaned.count)")
        }

        let echoWindow = Int(Double(rate) * 0.8)..<Int(Double(rate) * 1.9)
        let beforeRMS = rms(Array(echoOnlyMic[echoWindow]))
        let afterRMS = rms(Array(cleaned[echoWindow]))
        let attenuationDB = 20.0 * log10(Double(max(beforeRMS, 1e-7)) / Double(max(afterRMS, 1e-7)))

        let nearWindow = Int(Double(rate) * 2.4)..<Int(Double(rate) * 3.2)
        let nearOutRMS = rms(Array(cleaned[nearWindow]))

        guard attenuationDB >= 6.0, nearOutRMS > 0.02 else {
            throw VerifyFailure("DTLN-AEC failed: attenuationDB=\(attenuationDB) nearOutRMS=\(nearOutRMS)")
        }

        var broadbandFarEnd = [Float](repeating: 0, count: totalSamples)
        let pitches: [Double] = [180.0, 260.0, 145.0, 310.0, 205.0, 240.0, 165.0, 290.0]
        var prngState: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<totalSamples {
            let t = Double(i) / Double(rate)
            prngState = prngState &* 6364136223846793005 &+ 1442695040888963407
            let breath = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: prngState >> 32))) / Float(Int32.max)
            if t >= 0.3 && t < 3.6 {
                let syllableIndex = Int((t - 0.3) / 0.35) % pitches.count
                let f0 = pitches[syllableIndex]
                let localT = (t - 0.3).truncatingRemainder(dividingBy: 0.35)
                let env = Float(min(1.0, localT / 0.03) * min(1.0, max(0.0, (0.33 - localT) / 0.04)))
                let voice = 0.24 * sin(Float(2 * .pi * f0 * t))
                    + 0.14 * sin(Float(2 * .pi * (2 * f0) * t))
                    + 0.07 * sin(Float(2 * .pi * (3 * f0) * t))
                broadbandFarEnd[i] = env * (voice + 0.015 * breath)
            }
        }
        let delaySamples200 = 3_200
        var echo200Mic = [Float](repeating: 0, count: totalSamples)
        for i in delaySamples200..<totalSamples {
            echo200Mic[i] = broadbandFarEnd[i - delaySamples200] * 0.45 + nearEndSpeech[i]
        }
        let estimatedLag = MeetingEchoAlignment.estimateLag(mic: echo200Mic, farEnd: broadbandFarEnd, sampleRate: Double(rate))
        guard estimatedLag?.lagSamples == delaySamples200 else {
            throw VerifyFailure("GCC-PHAT lag mismatch: expected=\(delaySamples200) actual=\(String(describing: estimatedLag))")
        }
        let cleaned200 = try await MeetingNeuralAEC.processBuffers(mic: echo200Mic, farEnd: broadbandFarEnd)
        let beforeRMS200 = rms(Array(echo200Mic[echoWindow]))
        let afterRMS200 = rms(Array(cleaned200[echoWindow]))
        let attenuationDB200 = 20.0 * log10(Double(max(beforeRMS200, 1e-7)) / Double(max(afterRMS200, 1e-7)))
        let nearOutRMS200 = rms(Array(cleaned200[nearWindow]))
        guard attenuationDB200 >= 6.0, nearOutRMS200 > 0.02 else {
            throw VerifyFailure("DTLN-AEC 200ms aligned failed: attenuationDB200=\(attenuationDB200) nearOutRMS200=\(nearOutRMS200)")
        }

        print(String(format: "DTLN_AEC_OK attenuationDB=%.2f beforeRMS=%.4f afterRMS=%.4f nearOutRMS=%.4f attenuationDB200=%.2f nearOutRMS200=%.4f",
                     attenuationDB, beforeRMS, afterRMS, nearOutRMS, attenuationDB200, nearOutRMS200))
    }

    @MainActor
    static func verifyDeliveryTarget() async throws {
        typealias Controller = MacPasteTransactionController
        let pid = ProcessInfo.processInfo.processIdentifier
        let original = AXUIElementCreateApplication(pid)
        let other = AXUIElementCreateSystemWide()
        func probe(
            element: AXUIElement? = nil, process: pid_t? = nil, value: String = "Café", location: Int? = 0,
            length: Int = 0, role: String = "AXTextArea",
            assessment: DeliveryTargetAssessment = .editable(role: "AXTextArea")
        ) -> Controller.FocusedTargetProbe {
            let target = element ?? original
            let snapshot = Controller.FocusedTargetSnapshot(
                pid: process ?? pid, element: target, value: value, precedingCharacter: nil, followingCharacter: nil
            )
            let verification = PasteVerificationSnapshot(role: role, value: value, characterCount: value.utf16.count,
                                                          caretLocation: location, caretLength: length)
            return Controller.FocusedTargetProbe(assessment: assessment, snapshot: snapshot,
                                                 verificationBefore: verification, element: target, pid: process ?? pid, role: role)
        }
        let before = probe()
        let blocked = [
            probe(element: other), probe(process: pid + 1), probe(process: 0), probe(value: "Other"),
            probe(value: "Cafe\u{301}"), probe(location: 1), probe(assessment: .protected)
        ]
        let secure = probe(assessment: .protected)
        let ambiguous = [
            secure, probe(location: nil), probe(location: -1), probe(location: 3, length: 2),
            probe(location: Int.max, length: 1), probe(assessment: .unknown(reason: "process_changed")),
            probe(location: nil, role: "AXCustom", assessment: .editable(role: "AXCustom"))
        ]
        guard !before.allowsDictation(secureInput: true),
              !ambiguous.contains(where: { $0.allowsDictation(secureInput: false) || $0.matches($0) }),
              probe(assessment: .unknown(reason: "accessibility_not_trusted")).allowsDictation(secureInput: false),
              probe(value: "🎤", location: 2).allowsDictation(secureInput: false) else {
            throw VerifyFailure("Protected or ambiguous destinations were permitted")
        }
        guard before.matches(probe()), !blocked.contains(where: before.matches), !secure.matches(secure) else {
            throw VerifyFailure("Destination identity failed")
        }
        let originalText = probe(value: "hello", location: 5).verificationBefore
        let receipt = PasteOutcome.restored(receiptCount: 1, changeCount: 1)
        for wrong in [probe(value: "hello", location: 0), probe(value: "hello there", location: 11)] {
            let verdict = PasteVerificationPolicy.evaluate(before: originalText, after: wrong.verificationBefore, insertion: " world")
            guard verdict == .unverified, !receipt.delivered(verdict),
                  !PasteOutcome.abandonedConflict(receiptCount: 1).delivered(verdict) else {
                throw VerifyFailure("Clipboard access with a conflicting edit consumed the retry")
            }
        }
        let edited = probe(value: "hello world", location: 11)
        guard receipt.delivered(PasteVerificationPolicy.evaluate(
            before: originalText, after: edited.verificationBefore, insertion: " world"
        )) else { throw VerifyFailure("A verified edit was lost") }
        let web = "AXWebArea"
        let custom = DeliveryTargetAssessment.classify(role: web, valueSettable: true)
        let customBefore = probe(value: "hello", location: 5, role: web, assessment: custom)
        let refusedEdit = probe(value: "hello", location: 0, role: web, assessment: custom)
        let customVerdict = PasteVerificationPolicy.evaluate(before: customBefore.verificationBefore,
                                                             after: refusedEdit.verificationBefore, insertion: " world")
        guard customBefore.allowsDictation(secureInput: false), customVerdict == .unverified,
              !receipt.delivered(customVerdict) else { throw VerifyFailure("Editable custom roles bypassed verification") }
        let largeSelection = PasteVerificationPolicy.maxReadableCharacters + 1
        let whole = PasteVerificationSnapshot(role: web, value: nil, characterCount: largeSelection,
                                              caretLocation: 0, caretLength: largeSelection)
        let changed = probe(value: "dog", location: 3, role: web, assessment: custom)
        let correct = probe(value: "cat", location: 3, role: web, assessment: custom)
        guard !receipt.delivered(PasteVerificationPolicy.evaluate(before: whole, after: changed.verificationBefore, insertion: "cat")),
              receipt.delivered(PasteVerificationPolicy.evaluate(before: whole, after: correct.verificationBefore, insertion: "cat"))
        else { throw VerifyFailure("Newly readable text was ignored") }
        print("CHECKED_INSERTION_OK contradicted=4 delivered=2")
        let pasteboard = NSPasteboard(name: .init("banana.voice.target.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("Previous", forType: .string)
        let prior = pasteboard.changeCount
        var attempts = 0
        let controller = Controller(pasteboard: pasteboard) {
            attempts += 1
            _ = pasteboard.string(forType: .string)
            return true
        }
        for current in blocked {
            let outcome = await controller.paste("Should not appear") { before.matches(current) }
            guard outcome == .changedTarget, attempts == 0, pasteboard.changeCount == prior else {
                throw VerifyFailure("Blocked destination touched the clipboard")
            }
        }
        let cancelled = Task {
            await controller.paste("Cancelled") {
                try? await Task.sleep(for: .seconds(1))
                return true
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        guard await cancelled.value == .changedTarget, attempts == 0, pasteboard.changeCount == prior else {
            throw VerifyFailure("Cancelled paste was delivered")
        }
        let conflict = await controller.paste("Should not replace the copy") {
            pasteboard.clearContents()
            pasteboard.setString("New copy", forType: .string)
            return true
        }
        guard conflict == .changedTarget, attempts == 0, pasteboard.string(forType: .string) == "New copy" else {
            throw VerifyFailure("Clipboard changed during authorization")
        }
        let failed = Controller(pasteboard: pasteboard) {
            pasteboard.clearContents()
            pasteboard.setString("Another copy", forType: .string)
            return false
        }
        let failedOutcome = await failed.paste("Not delivered") { true }
        guard failedOutcome == .changedTarget, pasteboard.string(forType: .string) == "Another copy",
              !PasteOutcome.abandonedConflict(receiptCount: 1).delivered(.consistentSizeAndSelection),
              !PasteOutcome.abandonedConflict(receiptCount: 0).delivered(.confirmed),
              !PasteOutcome.restored(receiptCount: 0, changeCount: 1).delivered(.confirmed),
              !PasteOutcome.restored(receiptCount: 0, changeCount: 1).delivered(.consistentSizeAndSelection),
              !PasteOutcome.restored(receiptCount: 1, changeCount: 1).delivered(.notLanded),
              PasteOutcome.restored(receiptCount: 1, changeCount: 1).delivered(.consistentSizeAndSelection),
              PasteOutcome.abandonedConflict(receiptCount: 1).delivered(.confirmed) else {
            throw VerifyFailure("Unconfirmed delivery consumed a retry or overwrote the clipboard")
        }
        var destination = before
        let normal = Task { await controller.paste("Normal", quietPeriod: 0.15, maxWait: 1) { true } }
        let limit = ContinuousClock.now.advanced(by: .seconds(1))
        while attempts == 0 && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        let queued = Task { await controller.paste("Wrong destination") { before.matches(destination) } }
        try await Task.sleep(for: .milliseconds(20))
        destination = probe(element: other)
        let delivered = await normal.value
        let refused = await queued.value
        guard case .restored = delivered, refused == .changedTarget, attempts == 1,
              pasteboard.string(forType: .string) == "Another copy" else {
            throw VerifyFailure("A queued paste used an earlier permission")
        }
        for tag in ["ConcealedType", "TransientType", "AutoGeneratedType"] {
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            let marker = NSPasteboard.PasteboardType("org.nspasteboard." + tag)
            item.setData(Data(), forType: marker)
            item.setString("Protected", forType: .string)
            guard pasteboard.writeObjects([item]) else { throw VerifyFailure("Protected fixture failed") }
            let count = pasteboard.changeCount
            guard await controller.paste("Refused") == .changedTarget, pasteboard.changeCount == count,
                  pasteboard.types?.contains(marker) == true, pasteboard.string(forType: .string) == "Protected",
                  attempts == 1 else { throw VerifyFailure("Protected clipboard was replaced") }
        }
        pasteboard.clearContents()
        let payload = Data(repeating: 1, count: Controller.maxSnapshotBytes / 2 + 1)
        let pair = ["a", "b"].map { identifier in
            let item = NSPasteboardItem()
            item.setData(payload, forType: .init("example.plan." + identifier))
            return item
        }
        guard pasteboard.writeObjects(pair) else { throw VerifyFailure("Large fixture failed") }
        let count = pasteboard.changeCount
        guard await controller.paste("Refused") == .changedTarget, pasteboard.changeCount == count,
              attempts == 1 else { throw VerifyFailure("Large clipboard was replaced") }
        print("TARGET_CHECK_OK rejected=\(blocked.count) cancellation=true conflict=true queued=true")
    }

    @MainActor
    static func verifyRealAppKitLazyPasteboard() async throws {
        let pboardName = NSPasteboard.Name("banana.voice.verify.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: pboardName)
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("prior-user-clipboard", forType: .string)

        let concealmentOnlyController = MacPasteTransactionController(pasteboard: pasteboard) {
            let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
            let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
            let autoGen = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
            _ = pasteboard.data(forType: transient)
            _ = pasteboard.data(forType: concealed)
            _ = pasteboard.data(forType: autoGen)
            return true
        }

        let concealmentOutcome = await concealmentOnlyController.paste(
            "Dictated KestrelDB note",
            quietPeriod: 0.1,
            maxWait: 0.3
        )
        guard case .restored(let concealmentReceipts, _) = concealmentOutcome,
              concealmentReceipts == 0,
              pasteboard.string(forType: .string) == "prior-user-clipboard" else {
            throw VerifyFailure("Expected .restored(receipts: 0), got \(concealmentOutcome)")
        }

        let capturedText = LockedBox<String?>(nil)
        let controller = MacPasteTransactionController(pasteboard: pasteboard) {
            let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
            _ = pasteboard.data(forType: transient)
            let first = pasteboard.string(forType: .string)
            let second = pasteboard.string(forType: .string)
            if first == second {
                capturedText.set(first)
            }
            return true
        }

        let startedAt = Date()
        let outcome = await controller.paste("Dictated KestrelDB note", quietPeriod: 0.1, maxWait: 1.2)
        let elapsed = Date().timeIntervalSince(startedAt)
        guard case .restored(let textReceipts, _) = outcome,
              textReceipts == 1,
              elapsed < 0.8 else {
            throw VerifyFailure("Expected .restored(receipts: 1) before maxWait, got \(outcome) in \(elapsed)s")
        }
        guard capturedText.value == "Dictated KestrelDB note" else {
            throw VerifyFailure("Lazy promised string mismatch: \(String(describing: capturedText.value))")
        }
        guard pasteboard.string(forType: .string) == "prior-user-clipboard" else {
            throw VerifyFailure("Original clipboard not restored")
        }

        let conflictController = MacPasteTransactionController(pasteboard: pasteboard) {
            pasteboard.clearContents()
            pasteboard.setString("newer-user-copy", forType: .string)
            return true
        }
        let conflictOutcome = await conflictController.paste("Dictated text", quietPeriod: 0.1, maxWait: 0.5)
        guard conflictOutcome == .abandonedConflict(receiptCount: 0),
              !conflictOutcome.delivered(.confirmed),
              pasteboard.string(forType: .string) == "newer-user-copy" else {
            throw VerifyFailure("Conflict guard failed: outcome=\(conflictOutcome) text=\(pasteboard.string(forType: .string) ?? "nil")")
        }

        print("LAZY_PASTEBOARD_OK concealmentReceipts=\(concealmentReceipts) textReceipts=\(textReceipts) conflictProtected=true")
    }

    @MainActor
    static func verifyReadOnlySystemProbes() async throws {
        AccessibilityMessagingTimeout.configure()
        let fallbackCode = PasteKeyCodeResolver.resolve(layoutData: nil, keyboardType: 0)
        guard fallbackCode == CGKeyCode(kVK_ANSI_V) else {
            throw VerifyFailure("PasteKeyCodeResolver fallback mismatch: \(fallbackCode)")
        }
        let activePasteCode = PasteKeyCodeResolver.current()
        let route = MacAudioDeviceManager.currentOutputRouteSnapshot()
        let closedHeadphones = MeetingAECOutputRouteClassifier.classify(first: route, second: route) == .physicallyClosed
        let inputs = AudioProcessAttributionCollector().activeInputProcesses()
        let devices = MacAudioDeviceManager.inputDevices()
        let lidClosed = ClamshellInspector.isLidClosed()
        let externalDisplay = ClamshellInspector.hasActiveExternalDisplay()
        let secureInput = IsSecureEventInputEnabled()
        print("SYSTEM_PROBES_OK activeAudioInputs=\(inputs.count) audioDevices=\(devices.count) lidClosed=\(String(describing: lidClosed)) externalDisplay=\(String(describing: externalDisplay)) secureInput=\(secureInput) pasteKeyCode=\(activePasteCode) outputRouteExists=\(route.deviceExists) closedHeadphones=\(closedHeadphones)")
    }

    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSq = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return sqrt(sumSq / Float(samples.count))
    }

    private static func runProcess(_ path: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw VerifyFailure("Process \(path) exited \(process.terminationStatus)")
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ initial: Value) {
        self.stored = initial
    }

    func set(_ newValue: Value) {
        lock.lock()
        stored = newValue
        lock.unlock()
    }

    var value: Value {
        lock.lock()
        let v = stored
        lock.unlock()
        return v
    }
}

private struct VerifyFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
