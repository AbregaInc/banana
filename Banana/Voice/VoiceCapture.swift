#if os(iOS)
import AVFoundation

enum VoiceFailure: LocalizedError {
    case permission, recording, empty, interrupted, busy, changed, answer

    var errorDescription: String? {
        switch self {
        case .permission: "Allow microphone access in Settings."
        case .recording: "Couldn’t record audio."
        case .empty: "No speech detected."
        case .interrupted: "Recording interrupted."
        case .busy: "The microphone is in use."
        case .changed: "The text or selection changed."
        case .answer: "No spoken reply."
        }
    }
}

struct TurnDetector {
    private var firstSound: TimeInterval?
    private var lastSound: TimeInterval?
    private var heardSpeech = false

    enum Decision { case listen, finish, empty }

    mutating func update(seconds: TimeInterval, power: Float) -> Decision {
        if power >= -42 {
            if firstSound == nil { firstSound = seconds }
            if let firstSound, seconds - firstSound >= 0.15 { heardSpeech = true }
            lastSound = seconds
        } else if let lastSound, seconds - lastSound > 0.2 {
            firstSound = nil
        }
        if heardSpeech, let lastSound, seconds - lastSound >= 1.2 { return .finish }
        return !heardSpeech && seconds >= 12 ? .empty : .listen
    }
}

actor VoiceCapture {
    private var recorder: AVAudioRecorder?
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var detector = TurnDetector()

    func start() throws {
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        previous = (session.category, session.mode, session.categoryOptions)
        let url = FileManager.default.temporaryDirectory.appending(path: "dictation-\(UUID()).wav")
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .defaultToSpeaker])
            try session.setActive(true)
            try Task.checkCancellation()
            let input = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16
            ])
            input.isMeteringEnabled = true
            guard input.record() else { throw VoiceFailure.recording }
            recorder = input
            detector = TurnDetector()
        } catch {
            cancel()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func reading(conversation: Bool) throws -> (seconds: Int, decision: TurnDetector.Decision) {
        guard let recorder, recorder.isRecording else { throw VoiceFailure.interrupted }
        let time = recorder.currentTime
        recorder.updateMeters()
        let decision = conversation ? detector.update(seconds: time, power: recorder.averagePower(forChannel: 0)) : .listen
        return (Int(time), time >= 300 ? .finish : decision)
    }

    func finish() throws -> URL {
        guard let recorder, recorder.isRecording else { throw VoiceFailure.interrupted }
        recorder.stop()
        self.recorder = nil
        restore()
        return recorder.url
    }

    func cancel() {
        if let recorder {
            recorder.stop()
            try? FileManager.default.removeItem(at: recorder.url)
            self.recorder = nil
        }
        restore()
    }

    private func restore() {
        guard let (category, mode, options) = previous else { return }
        previous = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(category, mode: mode, options: options)
    }
}
#endif
