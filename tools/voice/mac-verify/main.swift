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
    static func verifyRealAppKitLazyPasteboard() async throws {
        let pboardName = NSPasteboard.Name("banana.voice.verify.\(UUID().uuidString)")
        let pasteboard = NSPasteboard(name: pboardName)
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
        guard case .restored(let concealmentReceipts) = concealmentOutcome,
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
        guard case .restored(let textReceipts) = outcome,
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
        guard conflictOutcome == .abandonedConflict,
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
