import Foundation
@preconcurrency import AVFoundation

struct NoteRecordingResult: Equatable, Sendable {
    let reportedDuration: TimeInterval
    let playableDuration: TimeInterval
    let fileBytes: Int
    let audioFrames: AVAudioFramePosition

    static let empty = NoteRecordingResult(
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

    static func inspect(url: URL, reportedDuration: TimeInterval) -> NoteRecordingResult {
        let bytes = (try? FileManager.default.attributesOfItem(
            atPath: url.path(percentEncoded: false))[.size] as? Int) ?? 0
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate > 0 else {
            return NoteRecordingResult(
                reportedDuration: reportedDuration,
                playableDuration: 0,
                fileBytes: bytes,
                audioFrames: 0)
        }
        return NoteRecordingResult(
            reportedDuration: reportedDuration,
            playableDuration: Double(file.length) / file.processingFormat.sampleRate,
            fileBytes: bytes,
            audioFrames: file.length)
    }
}

enum NoteRecordingAudio {
    static var aacRecorderSettings: [String: Any] {
        [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
    }

    static func audioRouteAttributes() -> [String: String] {
        #if os(iOS) || os(watchOS)
        let route = AVAudioSession.sharedInstance().currentRoute
        return [
            "audio_inputs": route.inputs.map(\.portType.rawValue).joined(separator: ","),
            "audio_outputs": route.outputs.map(\.portType.rawValue).joined(separator: ","),
        ]
        #else
        return [:]
        #endif
    }
}

@MainActor
final class NoteRecorderDiagnosticDelegate: NSObject, AVAudioRecorderDelegate {
    private let activeSpan: @MainActor () -> DiagnosticSpan?
    private let journal: DiagnosticJournal

    init(
        journal: DiagnosticJournal = .shared,
        activeSpan: @escaping @MainActor () -> DiagnosticSpan?
    ) {
        self.journal = journal
        self.activeSpan = activeSpan
        super.init()
    }

    nonisolated func audioRecorderDidFinishRecording(
        _ recorder: AVAudioRecorder,
        successfully flag: Bool
    ) {
        Task { @MainActor in
            guard let diagnosticSpan = self.activeSpan() else { return }
            self.journal.checkpoint(
                diagnosticSpan,
                flag ? "recorder_delegate_finished" : "recorder_delegate_failed")
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(
        _ recorder: AVAudioRecorder,
        error: Error?
    ) {
        let message = error?.localizedDescription ?? "unknown"
        Task { @MainActor in
            guard let diagnosticSpan = self.activeSpan() else { return }
            self.journal.checkpoint(
                diagnosticSpan,
                "recorder_encode_error",
                attributes: ["error": message])
        }
    }
}
