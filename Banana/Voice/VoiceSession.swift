#if BANANA_FEATURE_VOICE
import AVFoundation
import Combine
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
final class VoiceSession: ObservableObject {
    enum Phase: Equatable {
        case idle, preparing, offer(Int64), downloading(Int64, Int64), installed
        case listening(Int), transcribing, waiting, speaking, denied, failed(String)
    }

    typealias Delivery = @MainActor (String) async throws -> String?
    typealias StreamDelivery = @MainActor (_ question: String, _ pushDelta: @escaping @MainActor (String) -> Void) async throws -> String?

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var partialTranscript = ""
    @Published private(set) var healthWarning: String?
    @Published private(set) var lastRecoveryID: UUID?

    private var conversation = false
    private var activeHints: [String] = []
    private var activeDelivery: StreamDelivery?
    private static weak var owner: VoiceSession?
    static var prepareAudio: @MainActor () throws -> Void = {}
    private static var recording = false
    static var systemCaptureActive = false
    static var inUse: Bool { owner != nil || recording || systemCaptureActive }

    private var task: Task<Void, Never>?
    private var activePartialTask: Task<Void, Never>?
    private var speech: StreamingSpeaker?
    private var onInterrupt: (@MainActor () -> Void)?
    private var observers = Set<AnyCancellable>()
    private var finishRequested = false
    private var testAudioQueueIndex = 0

    #if DEBUG
    private let fixture = ProcessInfo.processInfo.environment["BANANA_TEST_DICTATION"]
    #endif

    init() {
        let center = NotificationCenter.default
        #if os(iOS)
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
        #elseif os(macOS)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, Self.owner === self else { return }
                self.cancel()
                self.phase = .failed(VoiceFailure.interrupted.localizedDescription)
            }.store(in: &observers)
        #endif
    }

    func cancel() {
        task?.cancel()
        task = nil
        speech?.stop()
        speech = nil
        onInterrupt = nil
        partialTranscript = ""
        healthWarning = nil
        phase = .idle
        release()
    }

    private func release() {
        if Self.owner === self { Self.owner = nil }
    }

    func start(conversation: Bool = false, hints: [String] = [], deliver: @escaping Delivery) {
        start(conversation: conversation, hints: hints, onInterrupt: nil) { question, _ in
            try await deliver(question)
        }
    }

    func start(
        conversation: Bool = false,
        hints: [String] = [],
        onInterrupt: (@MainActor () -> Void)? = nil,
        deliverStream: @escaping StreamDelivery
    ) {
        cancel()
        self.conversation = conversation
        self.onInterrupt = onInterrupt
        let effectiveHints = VoiceVocabulary.shared.effectiveTerms(hints: hints)
        self.activeHints = effectiveHints
        self.activeDelivery = deliverStream
        self.lastRecoveryID = nil
        self.healthWarning = nil
        testAudioQueueIndex = 0
        #if !BANANA_PUBLIC
        Task(priority: .utility) {
            await PersonalVocabularyRefresher.shared.refreshIfNeeded()
        }
        #endif
        run {
            #if DEBUG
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
            if needsModel, !ParakeetVocabularyBooster.isCachedLocally() {
                Task(priority: .utility) {
                    await ParakeetVocabularyBooster.shared.prefetchInBackground()
                }
            }
            if needsModel {
                Task(priority: .utility) {
                    await SpeechVadEngine.shared.prefetchInBackground()
                }
            }
            try await self.listen(hints: effectiveHints, delivery: deliverStream)
        }
    }

    func install(bytes: Int64) {
        run { [self] in
            self.phase = .downloading(0, bytes)
            try await DictationModel.shared.install { [weak self] progress in
                let clamped = min(progress, bytes)
                Task { @MainActor in
                    guard let self, case .downloading(let previous, _) = self.phase, previous < clamped else { return }
                    self.phase = .downloading(clamped, bytes)
                }
            }
            try Task.checkCancellation()
            self.phase = .installed
        }
    }

    func finish() { finishRequested = true }

    func retryLastFailure() {
        guard let recoveryID = lastRecoveryID,
              let deliver = activeDelivery else { return }
        run {
            try Task.checkCancellation()
            self.phase = .transcribing
            self.healthWarning = nil
            do {
                let text = try await DictationRecoveryStore.shared.retry(recoveryID)
                try Task.checkCancellation()
                self.lastRecoveryID = nil
                self.phase = .waiting
                _ = try await deliver(text) { _ in }
                try Task.checkCancellation()
                self.phase = .idle
            } catch {
                guard !Task.isCancelled else { throw error }
                throw error
            }
        }
    }

    func interruptReply() {
        onInterrupt?()
        speech?.stop()
    }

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
                partialTranscript = ""
                healthWarning = nil
                phase = (error as? VoiceFailure) == .permission ? .denied : .failed(error.localizedDescription)
            }
        }
    }

    private func listen(hints: [String], delivery: StreamDelivery) async throws {
        try Task.checkCancellation()
        guard !Self.inUse else { throw VoiceFailure.busy }
        Self.owner = self
        defer { if !Task.isCancelled { release() } }
        repeat {
            finishRequested = false
            partialTranscript = ""
            phase = .preparing
            let text = try await record(hints: hints)
            try Task.checkCancellation()
            partialTranscript = ""
            guard !text.isEmpty else { throw VoiceFailure.empty }
            phase = .waiting

            let speaker = StreamingSpeaker()
            speech = speaker
            var chunker = SpokenChunker()
            var streamedAnySentence = false

            let finalReply: String? = try await delivery(text) { [weak self] delta in
                guard let self else { return }
                let ready = chunker.push(delta)
                guard !ready.isEmpty, self.conversation else { return }
                if self.phase != .speaking { self.phase = .speaking }
                streamedAnySentence = true
                for sentence in ready { speaker.enqueue(sentence) }
            }
            try Task.checkCancellation()
            guard conversation else { break }

            let tail = chunker.flush()
            if !tail.isEmpty {
                if phase != .speaking { phase = .speaking }
                streamedAnySentence = true
                for sentence in tail { speaker.enqueue(sentence) }
            } else if !streamedAnySentence, let finalReply, !finalReply.isEmpty {
                if phase != .speaking { phase = .speaking }
                streamedAnySentence = true
                speaker.enqueue(finalReply)
            }

            if streamedAnySentence {
                do {
                    try await speaker.finishStream()
                } catch VoiceFailure.interrupted {
                    guard !Task.isCancelled else { throw CancellationError() }
                }
            }
            try Task.checkCancellation()
            speech = nil
        } while conversation
        phase = .idle
    }

    #if DEBUG
    private func nextQueuedTestAudioData() -> Data? {
        guard let raw = ProcessInfo.processInfo.environment["BANANA_TEST_AUDIO_QUEUE"],
              let jsonData = raw.data(using: .utf8),
              let items = try? JSONDecoder().decode([String].self, from: jsonData),
              testAudioQueueIndex < items.count else { return nil }
        let entry = items[testAudioQueueIndex]
        testAudioQueueIndex += 1
        if FileManager.default.fileExists(atPath: entry), let fileData = try? Data(contentsOf: URL(fileURLWithPath: entry)) {
            return fileData
        }
        return Data(base64Encoded: entry)
    }
    #endif

    private func record(hints: [String]) async throws -> String {
        #if DEBUG
        let queued = nextQueuedTestAudioData()
        let singleAudio = ProcessInfo.processInfo.environment["BANANA_TEST_AUDIO"].flatMap { Data(base64Encoded: $0) }
        let audio = queued ?? singleAudio
        if fixture == "denied" { throw VoiceFailure.permission }
        if audio != nil || fixture != nil {
            phase = .listening(0)
            while !finishRequested { try await Task.sleep(for: .milliseconds(50)) }
            phase = .transcribing
            if let fixture { return VoiceVocabulary.correct(fixture, terms: hints) }
            if let audio {
                let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
                defer { try? FileManager.default.removeItem(at: url) }
                try audio.write(to: url)
                return try await DictationModel.shared.transcribe(url, hints: hints)
            }
        }
        #endif
        guard await AVAudioApplication.requestRecordPermission() else { throw VoiceFailure.permission }
        try Task.checkCancellation()
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active else { throw VoiceFailure.interrupted }
        #endif
        let sessionStartedAt = Date()
        let outcome = try await captureUtterance(hints: hints)
        defer { try? FileManager.default.removeItem(at: outcome.wavURL) }
        if let decoded = outcome.decodedText {
            return decoded
        }
        do {
            if let samples = outcome.samples {
                let decoded = try await DictationModel.shared.transcribeSamples(samples, hints: hints)
                if !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return decoded
                }
            }
            return try await DictationModel.shared.transcribe(outcome.wavURL, hints: hints)
        } catch {
            if !Task.isCancelled {
                if let saved = DictationRecoveryStore.shared.save(
                    wavURL: outcome.wavURL,
                    startedAt: sessionStartedAt,
                    durationSeconds: outcome.durationSeconds,
                    failureMessage: error.localizedDescription,
                    partialTranscript: partialTranscript,
                    hints: hints
                ) {
                    lastRecoveryID = saved.id
                }
            }
            throw error
        }
    }

    private struct UtteranceOutcome {
        let wavURL: URL
        let durationSeconds: TimeInterval
        let samples: [Float]?
        let decodedText: String?
    }

    private func captureUtterance(hints: [String]) async throws -> UtteranceOutcome {
        let capture = VoiceCapture()
        Self.recording = true
        defer {
            Self.recording = false
            activePartialTask?.cancel()
            activePartialTask = nil
            healthWarning = nil
        }
        try Self.prepareAudio()
        let sessionStartedAt = Date()
        var chunkTask: Task<[String], Error>?

        do {
            try await capture.start(conversation: conversation)
            try Task.checkCancellation()
            phase = .listening(0)
            var lastPartialSeconds = 0
            while !finishRequested {
                try await Task.sleep(for: .milliseconds(100))
                let (seconds, decision, warning) = try await capture.reading(conversation: conversation)
                try Task.checkCancellation()
                if phase != .listening(seconds) { phase = .listening(seconds) }
                if healthWarning != warning { healthWarning = warning }

                let settled = await capture.drainSettledChunks()
                for chunk in settled {
                    let previous = chunkTask
                    chunkTask = Task {
                        var accumulated = try await previous?.value ?? []
                        let part = try await DictationModel.shared.transcribeSamples(chunk, hints: hints)
                        if !part.isEmpty { accumulated.append(part) }
                        return accumulated
                    }
                }

                if seconds >= 1 && seconds - lastPartialSeconds >= 1 && activePartialTask == nil && chunkTask == nil {
                    lastPartialSeconds = seconds
                    activePartialTask = Task { [weak self] in
                        defer {
                            Task { @MainActor [weak self] in
                                self?.activePartialTask = nil
                            }
                        }
                        guard let snap = try? await capture.snapshotWAV() else { return }
                        defer { try? FileManager.default.removeItem(at: snap) }
                        if let partial = try? await DictationModel.shared.transcribePartial(snap, hints: hints),
                           !partial.isEmpty,
                           !Task.isCancelled {
                            await MainActor.run { [weak self] in
                                guard let self, Self.recording, case .listening = self.phase else { return }
                                self.partialTranscript = partial
                            }
                        }
                    }
                }
                if decision == .empty { throw VoiceFailure.empty }
                if decision == .finish { break }
            }
            activePartialTask?.cancel()
            activePartialTask = nil
            try Task.checkCancellation()
            phase = .transcribing
            let finish = try await capture.finishDetailed()
            if chunkTask != nil || finish.chunkedRemainingSamples != nil {
                do {
                    var decodedChunks = try await chunkTask?.value ?? []
                    if let rem = finish.chunkedRemainingSamples, !rem.isEmpty {
                        let part = try await DictationModel.shared.transcribeSamples(rem, hints: hints)
                        if !part.isEmpty { decodedChunks.append(part) }
                    }
                    let joined = CohereChunkJoiner.join(decodedChunks)
                    return UtteranceOutcome(
                        wavURL: finish.wavURL,
                        durationSeconds: finish.durationSeconds,
                        samples: finish.samples,
                        decodedText: joined
                    )
                } catch {
                    if !Task.isCancelled,
                       let saved = DictationRecoveryStore.shared.save(
                           wavURL: finish.wavURL,
                           startedAt: sessionStartedAt,
                           durationSeconds: finish.durationSeconds,
                           failureMessage: error.localizedDescription,
                           partialTranscript: partialTranscript,
                           hints: hints
                       ) {
                        lastRecoveryID = saved.id
                    }
                    try? FileManager.default.removeItem(at: finish.wavURL)
                    throw error
                }
            }
            return UtteranceOutcome(
                wavURL: finish.wavURL,
                durationSeconds: finish.durationSeconds,
                samples: finish.samples,
                decodedText: nil
            )
        } catch {
            activePartialTask?.cancel()
            activePartialTask = nil
            chunkTask?.cancel()
            await capture.cancel()
            throw error
        }
    }
}
#endif
