#if os(iOS)
import AVFoundation
import Combine
import UIKit

@MainActor
final class VoiceSession: ObservableObject {
    enum Phase: Equatable {
        case idle, preparing, offer(Int64), downloading(Int64, Int64), installed
        case listening(Int), transcribing, waiting, speaking, denied, failed(String)
    }

    typealias Delivery = @MainActor (String) async throws -> String?
    @Published private(set) var phase: Phase = .idle
    private var conversation = false
    private static weak var owner: VoiceSession?
    static var prepareAudio: @MainActor () throws -> Void = {}
    private static var recording = false
    static var inUse: Bool { owner != nil || recording }

    private var task: Task<Void, Never>?
    private var speech: SpokenReply?
    private var observers = Set<AnyCancellable>()
    private var finishRequested = false

    #if DEBUG && targetEnvironment(simulator)
    private let fixture = ProcessInfo.processInfo.environment["BANANA_TEST_DICTATION"]
    #endif

    init() {
        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didEnterBackgroundNotification)
            .merge(with: center.publisher(for: AVAudioSession.mediaServicesWereResetNotification),
                   center.publisher(for: AVAudioSession.interruptionNotification).filter {
                       $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                   },
                   center.publisher(for: AVAudioSession.routeChangeNotification).filter {
                       $0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                   })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, Self.owner === self else { return }
                self.cancel()
                self.phase = .failed(VoiceFailure.interrupted.localizedDescription)
            }.store(in: &observers)
    }

    func cancel() {
        task?.cancel()
        task = nil
        speech?.stop()
        speech = nil
        phase = .idle
        release()
    }

    private func release() {
        if Self.owner === self { Self.owner = nil }
    }

    func start(conversation: Bool = false, deliver: @escaping Delivery) {
        cancel()
        self.conversation = conversation
        run {
            #if DEBUG && targetEnvironment(simulator)
            if self.fixture == "missing" {
                self.phase = .offer(try DictationAssets.load().totalBytes)
                return
            }
            let needsModel = self.fixture == nil
            #else
            let needsModel = true
            #endif
            if needsModel, case .missing(let bytes) = try await DictationModel.shared.status() {
                try Task.checkCancellation()
                self.phase = .offer(bytes)
                return
            }
            try await self.listen(deliver)
        }
    }

    func install(bytes: Int64) {
        run { [self] in
            self.phase = .downloading(0, bytes)
            try await DictationModel.shared.install { [weak self] progress in
                Task { @MainActor in
                    guard let self, case .downloading(let previous, _) = self.phase, previous < progress else { return }
                    self.phase = .downloading(progress, bytes)
                }
            }
            try Task.checkCancellation()
            self.phase = .installed
        }
    }

    func finish() { finishRequested = true }

    func interruptReply() { speech?.stop() }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        task?.cancel()
        phase = .preparing
        task = Task {
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                guard !Task.isCancelled else { return }
                release()
                phase = (error as? VoiceFailure) == .permission ? .denied : .failed(error.localizedDescription)
            }
        }
    }

    private func listen(_ delivery: Delivery) async throws {
        try Task.checkCancellation()
        guard !Self.inUse else { throw VoiceFailure.busy }
        Self.owner = self
        defer { if !Task.isCancelled { release() } }
        repeat {
            finishRequested = false
            phase = .preparing
            let text = try await record()
            try Task.checkCancellation()
            guard !text.isEmpty else { throw VoiceFailure.empty }
            phase = .waiting
            let reply = try await delivery(text)
            try Task.checkCancellation()
            guard conversation, let reply, !reply.isEmpty else { break }
            phase = .speaking
            let speaker = SpokenReply()
            speech = speaker
            try await speaker.say(reply)
            try Task.checkCancellation()
            speech = nil
        } while conversation
        phase = .idle
    }

    private func record() async throws -> String {
        #if DEBUG && targetEnvironment(simulator)
        let audio = ProcessInfo.processInfo.environment["BANANA_TEST_AUDIO"].flatMap { Data(base64Encoded: $0) }
        if fixture == "denied" { throw VoiceFailure.permission }
        if audio != nil || fixture != nil {
            phase = .listening(0)
            while !finishRequested { try await Task.sleep(for: .milliseconds(50)) }
            phase = .transcribing
            if let fixture { return fixture }
            if let audio {
                let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
                defer { try? FileManager.default.removeItem(at: url) }
                try audio.write(to: url)
                return try await DictationModel.shared.transcribe(url)
            }
        }
        #endif
        guard await AVAudioApplication.requestRecordPermission() else { throw VoiceFailure.permission }
        try Task.checkCancellation()
        guard UIApplication.shared.applicationState == .active else { throw VoiceFailure.interrupted }
        let url = try await captureUtterance()
        defer { try? FileManager.default.removeItem(at: url) }
        return try await DictationModel.shared.transcribe(url)
    }

    private func captureUtterance() async throws -> URL {
        let capture = VoiceCapture()
        Self.recording = true
        defer { Self.recording = false }
        try Self.prepareAudio()
        do {
            try await capture.start()
            try Task.checkCancellation()
            phase = .listening(0)
            while !finishRequested {
                try await Task.sleep(for: .milliseconds(100))
                let (seconds, decision) = try await capture.reading(conversation: conversation)
                try Task.checkCancellation()
                if phase != .listening(seconds) { phase = .listening(seconds) }
                if decision == .empty { throw VoiceFailure.empty }
                if decision == .finish { break }
            }
            try Task.checkCancellation()
            phase = .transcribing
            return try await capture.finish()
        } catch {
            await capture.cancel()
            throw error
        }
    }
}

@MainActor
private final class SpokenReply: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var completion: CheckedContinuation<Void, Error>?

    func say(_ text: String) async throws {
        synthesizer.usesApplicationAudioSession = false
        synthesizer.delegate = self
        try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            let utterance = AVSpeechUtterance(string: text)
            #if DEBUG && targetEnvironment(simulator)
            let environment = ProcessInfo.processInfo.environment
            if environment["BANANA_TEST_DICTATION"] != nil || environment["BANANA_TEST_AUDIO"] != nil { utterance.volume = 0 }
            #endif
            synthesizer.speak(utterance)
        }
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        finish()
    }

    private func finish() {
        completion?.resume()
        completion = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.completion?.resume(throwing: VoiceFailure.interrupted)
            self.completion = nil
        }
    }
}
#endif
