#if BANANA_MODULE_NOTES
import Foundation
import Accelerate
@preconcurrency import AVFoundation
#if os(macOS) && BANANA_FEATURE_VOICE
import AudioToolbox
import CoreAudio
#endif

struct VoiceCaptureResult {
    let reportedDuration: TimeInterval
    let playableDuration: TimeInterval
    let fileBytes: Int
    let audioFrames: AVAudioFramePosition

    static let empty = VoiceCaptureResult(
        reportedDuration: 0,
        playableDuration: 0,
        fileBytes: 0,
        audioFrames: 0)

    var containsPlayableAudio: Bool {
        audioFrames > 0 && playableDuration > 0.05 && fileBytes > 0
    }

    var diagnosticAttributes: [String: String] {
        [
            "reported_duration_ms": String(Int(reportedDuration * 1_000)),
            "playable_duration_ms": String(Int(playableDuration * 1_000)),
            "file_bytes": String(fileBytes),
            "audio_frames": String(audioFrames),
        ]
    }

    static func inspect(url: URL, reportedDuration: TimeInterval) -> VoiceCaptureResult {
        let bytes = (try? FileManager.default.attributesOfItem(
            atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate > 0 else {
            return VoiceCaptureResult(
                reportedDuration: reportedDuration,
                playableDuration: 0,
                fileBytes: bytes,
                audioFrames: 0)
        }
        return VoiceCaptureResult(
            reportedDuration: reportedDuration,
            playableDuration: Double(file.length) / file.processingFormat.sampleRate,
            fileBytes: bytes,
            audioFrames: file.length)
    }
}

@MainActor
final class VoiceMemoRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var level: Float = 0
    @Published private(set) var elapsed: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private var meter: Timer?
    private var startedAt: Date?
    private var diagnosticSpan: DiagnosticSpan?
    #if os(macOS) && BANANA_FEATURE_VOICE
    private var dualEngine: AVAudioEngine?
    private var dualMicFile: AVAudioFile?
    private var dualWriterQueue: DispatchQueue?
    private var dualSystemRecorder: CoreAudioSystemAudioRecorder?
    private var dualMicURL: URL?
    private var dualSysURL: URL?
    private var dualM4AURL: URL?
    private var dualMeterBox: DualMeterBox?
    #endif

    override init() {
        super.init()
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            MainActor.assumeIsolated {
                guard self.isRecording else { return }
                PlaybackDiagnostics.shared.log("voice note: interrupted — finishing capture")
                if VoiceNoteStore.shared.isRecording {
                    VoiceNoteStore.shared.finishCapture(interrupted: true)
                } else {
                    _ = self.stop()
                }
            }
        }
        #endif
    }

    static var audioDir: URL {
        let dir = AppSupport.directory
            .appending(path: "VoiceNotes", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @discardableResult
    func start(parent: DiagnosticTraceContext? = nil) -> String? {
        guard !isRecording else { return nil }
        let diagnostic = DiagnosticJournal.shared.startSpan(
            "voiceNote.audioRecord",
            parent: parent,
            attributes: Self.audioRouteAttributes())
        diagnosticSpan = diagnostic
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio,
                                    options: [.allowBluetoothHFP, .defaultToSpeaker, .duckOthers])
            try session.setActive(true)
        } catch {
            PlaybackDiagnostics.shared.log("voice note: session setup FAILED", "\(error)")
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "audio_session_setup_failed",
                attributes: ["error": error.localizedDescription])
            diagnosticSpan = nil
            return nil
        }
        DiagnosticJournal.shared.checkpoint(
            diagnostic,
            "audio_session_active",
            attributes: Self.audioRouteAttributes())
        #endif

        let filename = "\(UUID().uuidString).m4a"
        let url = Self.audioDir.appending(path: filename)
        return startMonoRecorder(url: url, filename: filename, diagnostic: diagnostic)
    }

    #if os(macOS) && BANANA_FEATURE_VOICE
    @discardableResult
    func startMeetingCapture(
        parent: DiagnosticTraceContext? = nil,
        captureSystemAudio: Bool = true,
        preferredInputDeviceID: UInt32? = nil
    ) -> String? {
        guard !isRecording else { return nil }
        let stem = UUID().uuidString
        let filename = "\(stem).m4a"
        let m4aURL = Self.audioDir.appending(path: filename)
        let micURL = Self.audioDir.appending(path: "\(stem)-mic.caf")
        let sysURL = Self.audioDir.appending(path: "\(stem)-sys.caf")

        let diagnostic = DiagnosticJournal.shared.startSpan(
            "voiceNote.audioRecord",
            parent: parent,
            attributes: ["dual_stream": captureSystemAudio ? "true" : "false"])
        diagnosticSpan = diagnostic

        do {
            try? FileManager.default.removeItem(at: micURL)
            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            if let preferredInputDeviceID,
               preferredInputDeviceID != AudioDeviceID(kAudioObjectUnknown),
               let audioUnit = inputNode.audioUnit {
                var deviceID = AudioDeviceID(preferredInputDeviceID)
                AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &deviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
            }

            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0,
                  let targetFormat = AVAudioFormat(
                      commonFormat: .pcmFormatFloat32,
                      sampleRate: 16_000,
                      channels: 1,
                      interleaved: false
                  ),
                  let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                throw VoiceFailure.recording
            }

            let micFile = try AVAudioFile(
                forWriting: micURL,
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

            let queue = DispatchQueue(label: "com.boris.banana.voicemeeting.micwriter")
            let meterBox = DualMeterBox()
            nonisolated(unsafe) let tapConverter = converter
            nonisolated(unsafe) let tapMicFile = micFile

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
                let ratio = 16_000.0 / buffer.format.sampleRate
                let estimated = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 64))
                guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimated) else {
                    return
                }
                var error: NSError?
                final class SupplyState: @unchecked Sendable { var supplied = false }
                let state = SupplyState()
                tapConverter.convert(to: outputBuffer, error: &error) { _, status in
                    if state.supplied {
                        status.pointee = .noDataNow
                        return nil
                    }
                    state.supplied = true
                    status.pointee = .haveData
                    return buffer
                }
                guard error == nil, outputBuffer.frameLength > 0,
                      let channelData = outputBuffer.floatChannelData?[0] else {
                    return
                }
                var rms: Float = 0
                vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(outputBuffer.frameLength))
                let db = rms > 1e-7 ? 20 * log10f(rms) : -90
                meterBox.update(powerDB: db)
                queue.async {
                    try? tapMicFile.write(from: outputBuffer)
                }
            }

            engine.prepare()
            try engine.start()

            var systemRecorder: CoreAudioSystemAudioRecorder?
            if captureSystemAudio {
                let candidate = CoreAudioSystemAudioRecorder()
                if candidate.start(writingTo: sysURL) {
                    systemRecorder = candidate
                }
            }

            dualEngine = engine
            dualMicFile = micFile
            dualWriterQueue = queue
            dualSystemRecorder = systemRecorder
            dualMicURL = micURL
            dualSysURL = systemRecorder != nil ? sysURL : nil
            dualM4AURL = m4aURL
            dualMeterBox = meterBox
            startedAt = Date()
            elapsed = 0
            isRecording = true
            startMeter()
            PlaybackDiagnostics.shared.log("voice note: dual meeting recording", filename)
            return filename
        } catch {
            try? FileManager.default.removeItem(at: micURL)
            try? FileManager.default.removeItem(at: sysURL)
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "dual_recorder_init_failed",
                attributes: ["error": error.localizedDescription])
            diagnosticSpan = nil
            return startMonoRecorder(url: m4aURL, filename: filename, diagnostic: nil)
        }
    }
    #endif

    private func startMonoRecorder(url: URL, filename: String, diagnostic: DiagnosticSpan?) -> String? {
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            r.delegate = self
            guard r.record() else {
                PlaybackDiagnostics.shared.log("voice note: record() returned false")
                try? FileManager.default.removeItem(at: url)
                Self.restorePlaybackSessionAfterFailedStart()
                if let diagnostic {
                    DiagnosticJournal.shared.finish(
                        diagnostic,
                        status: .failed,
                        reason: "record_returned_false",
                        attributes: Self.audioRouteAttributes())
                }
                diagnosticSpan = nil
                return nil
            }
            recorder = r
            startedAt = Date()
            elapsed = 0
            isRecording = true
            startMeter()
            PlaybackDiagnostics.shared.log("voice note: recording", filename)
            return filename
        } catch {
            PlaybackDiagnostics.shared.log("voice note: recorder init FAILED", "\(error)")
            try? FileManager.default.removeItem(at: url)
            Self.restorePlaybackSessionAfterFailedStart()
            if let diagnostic {
                DiagnosticJournal.shared.finish(
                    diagnostic,
                    status: .failed,
                    reason: "recorder_initialization_failed",
                    attributes: ["error": error.localizedDescription])
            }
            diagnosticSpan = nil
            return nil
        }
    }

    @discardableResult
    func stop() -> VoiceCaptureResult {
        #if os(macOS) && BANANA_FEATURE_VOICE
        if let engine = dualEngine, let m4aURL = dualM4AURL, let micURL = dualMicURL {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            dualWriterQueue?.sync {}
            dualMicFile = nil
            dualEngine = nil
            dualWriterQueue = nil

            let writtenSysURL = dualSystemRecorder?.stop()
            dualSystemRecorder = nil
            if writtenSysURL == nil, let expectedSys = dualSysURL {
                try? FileManager.default.removeItem(at: expectedSys)
            }
            dualSysURL = nil
            dualMicURL = nil
            dualM4AURL = nil
            dualMeterBox = nil
            meter?.invalidate(); meter = nil
            isRecording = false
            level = 0

            let reportedDuration = startedAt.map { Date().timeIntervalSince($0) } ?? 0
            startedAt = nil
            try? MeetingNeuralAEC.writeMixedM4A(fromMonoCAF: micURL, to: m4aURL)

            let result = VoiceCaptureResult.inspect(url: m4aURL, reportedDuration: reportedDuration)
            PlaybackDiagnostics.shared.log(
                "voice note: dual stopped",
                "reported=\(Int(reportedDuration))s playable=\(String(format: "%.2f", result.playableDuration))s frames=\(result.audioFrames) sys=\(writtenSysURL != nil)")
            if let diagnosticSpan {
                DiagnosticJournal.shared.finish(
                    diagnosticSpan,
                    status: result.containsPlayableAudio ? .succeeded : .failed,
                    reason: result.containsPlayableAudio ? "audio_validated" : "audio_validation_failed",
                    attributes: result.diagnosticAttributes)
            }
            diagnosticSpan = nil
            return result
        }
        #endif
        guard isRecording, let recorder else { return .empty }
        let reportedDuration = recorder.currentTime
        let url = recorder.url
        recorder.stop()
        self.recorder = nil
        meter?.invalidate(); meter = nil
        isRecording = false
        level = 0

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        #endif
        let result = VoiceCaptureResult.inspect(
            url: url,
            reportedDuration: reportedDuration)
        PlaybackDiagnostics.shared.log(
            "voice note: stopped",
            "reported=\(Int(reportedDuration))s playable=\(String(format: "%.2f", result.playableDuration))s frames=\(result.audioFrames)")
        if let diagnosticSpan {
            DiagnosticJournal.shared.finish(
                diagnosticSpan,
                status: result.containsPlayableAudio ? .succeeded : .failed,
                reason: result.containsPlayableAudio ? "audio_validated" : "audio_validation_failed",
                attributes: result.diagnosticAttributes.merging(
                    Self.audioRouteAttributes()) { _, route in route })
        }
        diagnosticSpan = nil
        return result
    }

    func discard() {
        #if os(macOS) && BANANA_FEATURE_VOICE
        if let engine = dualEngine {
            let micURL = dualMicURL
            let expectedSysURL = dualSysURL
            let m4aURL = dualM4AURL
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            dualWriterQueue?.sync {}
            dualMicFile = nil
            dualEngine = nil
            dualWriterQueue = nil

            let writtenSysURL = dualSystemRecorder?.stop()
            dualSystemRecorder = nil
            dualSysURL = nil
            dualMicURL = nil
            dualM4AURL = nil
            dualMeterBox = nil
            meter?.invalidate(); meter = nil
            isRecording = false
            level = 0
            elapsed = 0
            startedAt = nil

            if let micURL { try? FileManager.default.removeItem(at: micURL) }
            if let expectedSysURL { try? FileManager.default.removeItem(at: expectedSysURL) }
            if let writtenSysURL { try? FileManager.default.removeItem(at: writtenSysURL) }
            if let m4aURL { try? FileManager.default.removeItem(at: m4aURL) }
            PlaybackDiagnostics.shared.log("voice note: dual discarded")
            if let diagnosticSpan {
                DiagnosticJournal.shared.finish(
                    diagnosticSpan,
                    status: .cancelled,
                    reason: "capture_cancelled")
            }
            diagnosticSpan = nil
            return
        }
        #endif
        guard isRecording, let recorder else { return }
        let url = recorder.url
        recorder.stop()
        self.recorder = nil
        meter?.invalidate(); meter = nil
        isRecording = false
        level = 0
        elapsed = 0
        startedAt = nil
        try? FileManager.default.removeItem(at: url)

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        #endif
        PlaybackDiagnostics.shared.log("voice note: discarded")
        if let diagnosticSpan {
            DiagnosticJournal.shared.finish(
                diagnosticSpan,
                status: .cancelled,
                reason: "capture_cancelled",
                attributes: Self.audioRouteAttributes())
        }
        diagnosticSpan = nil
    }

    private func startMeter() {
        meter = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                #if os(macOS) && BANANA_FEATURE_VOICE
                if let dualMeterBox = self.dualMeterBox {
                    let db = dualMeterBox.currentDB()
                    self.level = max(0, min(1, pow(10, db / 40)))
                    if let s = self.startedAt { self.elapsed = Date().timeIntervalSince(s) }
                    return
                }
                #endif
                guard let r = self.recorder else { return }
                r.updateMeters()
                let db = r.averagePower(forChannel: 0)
                self.level = max(0, min(1, pow(10, db / 40)))
                if let s = self.startedAt { self.elapsed = Date().timeIntervalSince(s) }
            }
        }
    }

    private static func audioRouteAttributes() -> [String: String] {
        #if os(iOS)
        let route = AVAudioSession.sharedInstance().currentRoute
        return [
            "audio_inputs": route.inputs.map(\.portType.rawValue).joined(separator: ","),
            "audio_outputs": route.outputs.map(\.portType.rawValue).joined(separator: ","),
        ]
        #else
        return [:]
        #endif
    }

    private static func restorePlaybackSessionAfterFailedStart() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        #endif
    }
}

#if os(macOS) && BANANA_FEATURE_VOICE
private final class DualMeterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var db: Float = -90

    func update(powerDB: Float) {
        lock.lock()
        db = powerDB
        lock.unlock()
    }

    func currentDB() -> Float {
        lock.lock()
        let copy = db
        lock.unlock()
        return copy
    }
}
#endif

extension VoiceMemoRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(
        _ recorder: AVAudioRecorder,
        successfully flag: Bool
    ) {
        Task { @MainActor in
            guard let diagnosticSpan else { return }
            DiagnosticJournal.shared.checkpoint(
                diagnosticSpan,
                flag ? "recorder_delegate_finished" : "recorder_delegate_failed")
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(
        _ recorder: AVAudioRecorder,
        error: Error?
    ) {
        Task { @MainActor in
            guard let diagnosticSpan else { return }
            DiagnosticJournal.shared.checkpoint(
                diagnosticSpan,
                "recorder_encode_error",
                attributes: ["error": error?.localizedDescription ?? "unknown"])
        }
    }
}
#endif
