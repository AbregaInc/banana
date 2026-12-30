import AVFoundation
import Foundation
import XCTest

final class VoiceCaptureAndProgressTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "voice-capture-progress-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func writePCM(to url: URL, durationSeconds: TimeInterval, sampleRate: Double = 16_000) throws {
        let format = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false))
        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, frameCount)))
        buffer.frameLength = frameCount
        if let channel = buffer.floatChannelData?[0] {
            for i in 0..<Int(frameCount) {
                channel[i] = sin(2.0 * .pi * 440.0 * Float(i) / Float(sampleRate)) * 0.25
            }
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false)
        if frameCount > 0 {
            try file.write(from: buffer)
        }
    }

    func testNoteRecordingResultEmptyAndPlayableThresholds() {
        XCTAssertEqual(NoteRecordingResult.empty.reportedDuration, 0)
        XCTAssertEqual(NoteRecordingResult.empty.playableDuration, 0)
        XCTAssertEqual(NoteRecordingResult.empty.fileBytes, 0)
        XCTAssertEqual(NoteRecordingResult.empty.audioFrames, 0)
        XCTAssertFalse(NoteRecordingResult.empty.containsPlayableAudio)

        let boundary = NoteRecordingResult(
            reportedDuration: 0.05,
            playableDuration: 0.05,
            fileBytes: 512,
            audioFrames: 800)
        XCTAssertFalse(boundary.containsPlayableAudio)

        let zeroBytes = NoteRecordingResult(
            reportedDuration: 1.0,
            playableDuration: 1.0,
            fileBytes: 0,
            audioFrames: 16_000)
        XCTAssertFalse(zeroBytes.containsPlayableAudio)

        let zeroFrames = NoteRecordingResult(
            reportedDuration: 1.0,
            playableDuration: 1.0,
            fileBytes: 1_024,
            audioFrames: 0)
        XCTAssertFalse(zeroFrames.containsPlayableAudio)

        let valid = NoteRecordingResult(
            reportedDuration: 1.25,
            playableDuration: 1.1,
            fileBytes: 2_048,
            audioFrames: 17_600)
        XCTAssertTrue(valid.containsPlayableAudio)
        XCTAssertEqual(valid.diagnosticAttributes, [
            "reported_duration_ms": "1250",
            "playable_duration_ms": "1100",
            "file_bytes": "2048",
            "audio_frames": "17600",
        ])
    }

    func testNoteRecordingResultInspectsAudioMissingAndCorruptFiles() throws {
        let missingURL = root.appending(path: "missing.wav")
        let missing = NoteRecordingResult.inspect(url: missingURL, reportedDuration: 2.5)
        XCTAssertEqual(missing.reportedDuration, 2.5)
        XCTAssertEqual(missing.playableDuration, 0)
        XCTAssertEqual(missing.fileBytes, 0)
        XCTAssertEqual(missing.audioFrames, 0)
        XCTAssertFalse(missing.containsPlayableAudio)

        let corruptURL = root.appending(path: "corrupt.m4a")
        try Data("not audio".utf8).write(to: corruptURL)
        let corrupt = NoteRecordingResult.inspect(url: corruptURL, reportedDuration: 1.5)
        XCTAssertEqual(corrupt.reportedDuration, 1.5)
        XCTAssertEqual(corrupt.playableDuration, 0)
        XCTAssertEqual(corrupt.fileBytes, 9)
        XCTAssertEqual(corrupt.audioFrames, 0)
        XCTAssertFalse(corrupt.containsPlayableAudio)

        let shortURL = root.appending(path: "short.wav")
        try writePCM(to: shortURL, durationSeconds: 0.02)
        let shortResult = NoteRecordingResult.inspect(url: shortURL, reportedDuration: 0.02)
        XCTAssertGreaterThan(shortResult.fileBytes, 0)
        XCTAssertGreaterThan(shortResult.audioFrames, 0)
        XCTAssertFalse(shortResult.containsPlayableAudio)

        let validURL = root.appending(path: "valid.wav")
        try writePCM(to: validURL, durationSeconds: 0.5)
        let validResult = NoteRecordingResult.inspect(url: validURL, reportedDuration: 0.52)
        XCTAssertEqual(validResult.reportedDuration, 0.52)
        XCTAssertEqual(validResult.playableDuration, 0.5, accuracy: 0.01)
        XCTAssertGreaterThan(validResult.fileBytes, 0)
        XCTAssertEqual(validResult.audioFrames, 8_000)
        XCTAssertTrue(validResult.containsPlayableAudio)
        XCTAssertEqual(validResult.diagnosticAttributes["reported_duration_ms"], "520")
        XCTAssertEqual(validResult.diagnosticAttributes["playable_duration_ms"], "500")
        XCTAssertEqual(validResult.diagnosticAttributes["file_bytes"], String(validResult.fileBytes))
        XCTAssertEqual(validResult.diagnosticAttributes["audio_frames"], "8000")
    }

    func testNoteRecordingAudioAACSettingsAndRouteAttributes() {
        let settings = NoteRecordingAudio.aacRecorderSettings
        XCTAssertEqual(settings.count, 4)
        XCTAssertEqual(settings[AVFormatIDKey] as? Int, Int(kAudioFormatMPEG4AAC))
        XCTAssertEqual(settings[AVSampleRateKey] as? Int, 44_100)
        XCTAssertEqual(settings[AVNumberOfChannelsKey] as? Int, 1)
        XCTAssertEqual(settings[AVEncoderAudioQualityKey] as? Int, AVAudioQuality.high.rawValue)

        let route = NoteRecordingAudio.audioRouteAttributes()
        #if os(iOS) || os(watchOS)
        XCTAssertNotNil(route["audio_inputs"])
        XCTAssertNotNil(route["audio_outputs"])
        #else
        XCTAssertTrue(route.isEmpty)
        #endif
    }

    @MainActor
    private func waitForCheckpointCount(
        in journal: DiagnosticJournal,
        count: Int
    ) async -> [DiagnosticEvent] {
        for _ in 0..<50 {
            let checkpoints = journal.readEvents().filter { $0.kind == .checkpoint }
            if checkpoints.count >= count { return checkpoints }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return journal.readEvents().filter { $0.kind == .checkpoint }
    }

    @MainActor
    func testNoteRecorderDiagnosticDelegateDeliversCheckpoints() async throws {
        let journal = DiagnosticJournal(directory: root.appending(path: "diag", directoryHint: .isDirectory))
        var activeSpan: DiagnosticSpan? = journal.startSpan("voiceNote.audioRecord")
        let delegate = NoteRecorderDiagnosticDelegate(journal: journal) { activeSpan }
        let recorder = try AVAudioRecorder(
            url: root.appending(path: "capture.m4a"),
            settings: NoteRecordingAudio.aacRecorderSettings)

        delegate.audioRecorderDidFinishRecording(recorder, successfully: true)
        var checkpoints = await waitForCheckpointCount(in: journal, count: 1)
        XCTAssertEqual(checkpoints.last?.name, "recorder_delegate_finished")

        delegate.audioRecorderDidFinishRecording(recorder, successfully: false)
        checkpoints = await waitForCheckpointCount(in: journal, count: 2)
        XCTAssertEqual(checkpoints.last?.name, "recorder_delegate_failed")

        let encodeError = NSError(
            domain: "VoiceCaptureTests",
            code: 42,
            userInfo: [NSLocalizedDescriptionKey: "encoder stalled"])
        delegate.audioRecorderEncodeErrorDidOccur(recorder, error: encodeError)
        checkpoints = await waitForCheckpointCount(in: journal, count: 3)
        XCTAssertEqual(checkpoints.last?.name, "recorder_encode_error")
        XCTAssertEqual(checkpoints.last?.attributes["error"], "encoder stalled")

        delegate.audioRecorderEncodeErrorDidOccur(recorder, error: nil)
        checkpoints = await waitForCheckpointCount(in: journal, count: 4)
        XCTAssertEqual(checkpoints.last?.name, "recorder_encode_error")
        XCTAssertEqual(checkpoints.last?.attributes["error"], "unknown")

        activeSpan = nil
        delegate.audioRecorderDidFinishRecording(recorder, successfully: true)
        try? await Task.sleep(for: .milliseconds(50))
        let finalCheckpoints = journal.readEvents().filter { $0.kind == .checkpoint }
        XCTAssertEqual(finalCheckpoints.count, 4)
    }

    func testListenProgressMessageRoundTripAndValidation() throws {
        let timestamp = Date(timeIntervalSince1970: 1_770_000_123.5)
        let original = ListenProgressMessage(
            episodeID: "ep-42",
            position: 615.25,
            duration: 1_800.0,
            completed: true,
            at: timestamp)

        let payload = original.userInfo
        XCTAssertEqual(Set(payload.keys), ["type", "episodeID", "position", "duration", "completed", "at"])
        XCTAssertEqual(payload["type"] as? String, "listenProgress")
        XCTAssertEqual(payload["episodeID"] as? String, "ep-42")
        XCTAssertEqual(payload["position"] as? Double, 615.25)
        XCTAssertEqual(payload["duration"] as? Double, 1_800.0)
        XCTAssertEqual(payload["completed"] as? Bool, true)
        XCTAssertEqual(payload["at"] as? TimeInterval, 1_770_000_123.5)

        let decoded = try XCTUnwrap(ListenProgressMessage(userInfo: payload))
        XCTAssertEqual(decoded, original)

        let minimal = try XCTUnwrap(ListenProgressMessage(userInfo: [
            "type": "listenProgress",
            "episodeID": "ep-minimal",
        ]))
        XCTAssertEqual(minimal.episodeID, "ep-minimal")
        XCTAssertEqual(minimal.position, 0)
        XCTAssertEqual(minimal.duration, 0)
        XCTAssertFalse(minimal.completed)
        XCTAssertEqual(minimal.at, Date(timeIntervalSince1970: 0))

        XCTAssertNil(ListenProgressMessage(userInfo: ["type": "other", "episodeID": "ep-1"]))
        XCTAssertNil(ListenProgressMessage(userInfo: ["type": "listenProgress"]))
        XCTAssertNil(ListenProgressMessage(userInfo: ["episodeID": "ep-1"]))
    }
}
