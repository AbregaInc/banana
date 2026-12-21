import Foundation
import AVFoundation
import WatchConnectivity

@MainActor
final class WatchVoiceRecorder: NSObject, ObservableObject {
    static let shared = WatchVoiceRecorder()

    @Published private(set) var isRecording = false

    private var recorder: AVAudioRecorder?
    private var startedAt: Date?
    private var resumeLocalAudio = false
    private var diagnosticSpan: DiagnosticSpan?

    func toggle() {
        if isRecording { stop(); return }
        if let diagnosticSpan {
            let sent = WatchPhoneRemote.shared.send(
                "phoneNoteStop",
                parent: diagnosticSpan.context)
            DiagnosticJournal.shared.finish(
                diagnosticSpan,
                status: sent ? .succeeded : .failed,
                reason: sent ? "remote_stop_sent" : "phone_unreachable_for_stop")
            self.diagnosticSpan = nil
            return
        }
        if WatchPhoneRemote.shared.isRecordingNote {
            WatchPhoneRemote.shared.send("phoneNoteStop")
            return
        }

        if WatchAudioPlayer.shared.isPlaying {
            start()
        } else if WatchPhoneRemote.shared.isActive && WatchPhoneRemote.shared.isPlaying {
            let trace = DiagnosticJournal.shared.startSpan(
                "voiceNote.remoteCommand",
                attributes: ["source": "watchOS", "destination": "iPhone"])
            diagnosticSpan = trace
            let sent = WatchPhoneRemote.shared.send(
                "phoneNoteStart",
                parent: trace.context)
            if !sent {
                DiagnosticJournal.shared.finish(
                    trace,
                    status: .failed,
                    reason: "phone_unreachable_for_start")
                diagnosticSpan = nil
            }
        } else {
            start()
        }
    }

    var anyRecording: Bool {
        isRecording || diagnosticSpan != nil || WatchPhoneRemote.shared.isRecordingNote
    }

    private var recordingID: String?

    func start() {
        guard !isRecording else { return }
        let diagnostic = DiagnosticJournal.shared.startSpan(
            "voiceNote.capture",
            attributes: ["source": "watchOS"])
        diagnosticSpan = diagnostic
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.allowBluetoothHFP, .duckOthers])
            try session.setActive(true)
        } catch {
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "audio_session_setup_failed",
                attributes: ["error": error.localizedDescription])
            diagnosticSpan = nil
            return
        }
        DiagnosticJournal.shared.checkpoint(
            diagnostic,
            "audio_session_active",
            attributes: Self.audioRouteAttributes())

        if WatchAudioPlayer.shared.isPlaying {
            resumeLocalAudio = true
            WatchAudioPlayer.shared.togglePlayPause()
        }
        WatchPhoneRemote.shared.send("noteStart", parent: diagnostic.context)

        let recording = WatchSyncManager.voiceNotes.newRecording()
        let url = recording.audio
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let r = try? AVAudioRecorder(url: url, settings: settings) else {
            if resumeLocalAudio {
                WatchAudioPlayer.shared.togglePlayPause()
                resumeLocalAudio = false
            }
            WatchPhoneRemote.shared.send("noteStop", parent: diagnostic.context)
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "recorder_initialization_failed")
            diagnosticSpan = nil
            return
        }
        r.delegate = self
        guard r.record() else {
            WatchSyncManager.voiceNotes.remove(recording.id)
            if resumeLocalAudio {
                WatchAudioPlayer.shared.togglePlayPause()
                resumeLocalAudio = false
            }
            WatchPhoneRemote.shared.send("noteStop", parent: diagnostic.context)
            DiagnosticJournal.shared.finish(
                diagnostic,
                status: .failed,
                reason: "record_returned_false",
                attributes: Self.audioRouteAttributes())
            diagnosticSpan = nil
            return
        }
        recorder = r
        recordingID = recording.id
        startedAt = Date()
        isRecording = true
    }

    func stop() {
        guard isRecording, let recorder else { return }
        let url = recorder.url
        let id = recordingID ?? url.deletingPathExtension().lastPathComponent
        recordingID = nil
        let reportedDuration = recorder.currentTime
        recorder.stop()
        self.recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        if resumeLocalAudio { WatchAudioPlayer.shared.togglePlayPause(); resumeLocalAudio = false }
        WatchPhoneRemote.shared.send("noteStop", parent: diagnosticSpan?.context)

        let fileBytes = (try? FileManager.default.attributesOfItem(
            atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0
        let audioFile = try? AVAudioFile(forReading: url)
        let audioFrames = audioFile?.length ?? 0
        let sampleRate = audioFile?.processingFormat.sampleRate ?? 0
        let playableDuration = sampleRate > 0 ? Double(audioFrames) / sampleRate : 0
        let validAudio = audioFrames > 0 && playableDuration > 0.05 && fileBytes > 0
        let tooShort = reportedDuration < 0.6 && playableDuration < 0.6
        let attributes = [
            "reported_duration_ms": String(Int(reportedDuration * 1_000)),
            "playable_duration_ms": String(Int(playableDuration * 1_000)),
            "file_bytes": String(fileBytes),
            "audio_frames": String(audioFrames),
        ]
        if let diagnosticSpan {
            DiagnosticJournal.shared.finish(
                diagnosticSpan,
                status: tooShort ? .cancelled : (validAudio ? .succeeded : .failed),
                reason: tooShort
                    ? "capture_too_short"
                    : (validAudio ? "audio_validated" : "audio_validation_failed"),
                attributes: attributes)
            if !validAudio && !tooShort {
                WatchSyncManager.shared.queueDiagnosticSnapshot(
                    reason: "voice_note_audio_validation_failed")
            }
        }
        let traceparent = diagnosticSpan?.context.traceparent
        self.diagnosticSpan = nil

        guard !tooShort else {
            WatchSyncManager.voiceNotes.remove(id)
            startedAt = nil
            return
        }

        var meta: [String: Any] = [
            "type": VoiceNoteHandoff.type,
            VoiceNoteHandoff.idKey: id,
            "recordedAt": (startedAt ?? Date()).timeIntervalSince1970,
            "reportedDuration": reportedDuration,
            "playableDuration": playableDuration,
            "fileBytes": fileBytes,
            "audioFrames": Int64(audioFrames),
            "audioValid": validAudio,
        ]
        if let traceparent { meta["traceparent"] = traceparent }
        if let episodeID = WatchAudioPlayer.shared.currentID {
            meta["episodeID"] = episodeID
            meta["episodeTitle"] = WatchAudioPlayer.shared.currentTitle ?? ""
            meta["timestamp"] = WatchAudioPlayer.shared.currentTime
        }
        WatchSyncManager.shared.sendVoiceNote(id: id, audio: url, meta: meta)
        startedAt = nil
    }

    private static func audioRouteAttributes() -> [String: String] {
        let route = AVAudioSession.sharedInstance().currentRoute
        return [
            "audio_inputs": route.inputs.map(\.portType.rawValue).joined(separator: ","),
            "audio_outputs": route.outputs.map(\.portType.rawValue).joined(separator: ","),
        ]
    }
}

extension WatchVoiceRecorder: AVAudioRecorderDelegate {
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
