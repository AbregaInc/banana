#if BANANA_FEATURE_VOICE
import AVFoundation
import Combine
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct VoiceEnvironment {
    static let interruptedSetup = "Dictation setup was interrupted. Try again."

    var status: @MainActor () async throws -> DictationModel.Status
    var install: @MainActor (_ report: @escaping @Sendable (Int64) -> Void) async throws -> Void
    var prepare: @MainActor (_ hints: [String]) async throws -> Void
    var requestPermission: @MainActor () async -> Bool
    var canRecord: @MainActor () -> Bool
    var record: (@MainActor (_ hints: [String]) async throws -> String)?
    var optimize: @MainActor () async throws -> Void = {
        try await DictationModel.shared.prepareInstalledRecognizer()
    }
    var makeSpeaker: @MainActor () -> any VoiceSpeechPlayer = {
        let speaker = StreamingSpeaker()
        speaker.onFirstSpeech = { elapsed in
            PerformanceTelemetry.shared.feature(.speechStart, outcome: "success", durationMs: elapsed)
        }
        return speaker
    }

    @MainActor static let live = VoiceEnvironment(
        status: { try await DictationModel.shared.status() },
        install: { report in try await DictationModel.shared.install(report: report) },
        prepare: { hints in
            await ParakeetVocabularyBooster.shared.prefetchInBackground()
            await SpeechVadEngine.shared.prefetchInBackground()
            try await DictationModel.shared.prepare(hints: hints)
        },
        requestPermission: { await AVAudioApplication.requestRecordPermission() },
        canRecord: {
            guard AVAudioApplication.shared.recordPermission == .granted else { return false }
            #if os(iOS)
            return UIApplication.shared.applicationState == .active
            #else
            return true
            #endif
        },
        record: nil
    )
}

@MainActor
final class DictationTiming {
    private let source: PerformanceTelemetry.Source
    private let start = ContinuousClock.now
    private var ready = false
    private var stop: ContinuousClock.Instant?
    private var finished = false
    var report: DictationReport?

    init(source: PerformanceTelemetry.Source) {
        self.source = source
    }

    func recording(_ outcome: String = "success") {
        guard !ready else { return }
        ready = true
        PerformanceTelemetry.shared.timed(.dictationReady, since: start, outcome: outcome, source: source)
    }

    func stopped(_ instant: ContinuousClock.Instant) {
        stop = instant
    }

    func finish(_ text: String? = nil) {
        guard !finished else { return }
        finished = true
        let failed = Task.isCancelled ? "cancelled" : "failure"
        if !ready { recording(failed) }
        guard let stop else { return }
        let outcome = text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "empty" : "success" } ?? failed
        let elapsed = LiveDictation.milliseconds(since: stop)
        let path = switchSource()
        var samples = [PerformanceTelemetry.Measurement(.dictationStop, outcome: outcome, durationMs: elapsed, source: source)]
        if let report {
            samples.append(.init(.dictationCapture, outcome: "success", durationMs: report.captureFinishMs, source: path))
            samples.append(.init(.dictationFinalWait, outcome: "success", durationMs: report.finalWaitMs, source: path))
            if report.source != .chunked {
                samples.append(.init(.dictationSlot, outcome: "success", durationMs: report.stages.slotWaitMs, source: path))
                samples.append(.init(.dictationRecognize, outcome: "success", durationMs: report.stages.recognizeMs, source: path))
                samples.append(.init(.dictationRefine, outcome: "success", durationMs: report.stages.refineMs, source: path))
            }
        }
        PerformanceTelemetry.shared.features(samples)
    }

    private func switchSource() -> PerformanceTelemetry.Source {
        switch report?.source {
        case .reused: return .reused
        case .decoded: return .decoded
        case .chunked: return .chunked
        case nil: return .unknown
        }
    }
}

@MainActor
final class VoiceSession: ObservableObject {
    struct ReviewRequired: Error {}
    struct UnverifiedEdit: Error {}
    struct RejectedEdit: Error {}
    enum Placement { case original, cursor }
    enum InsertionIssue { case moved, selection, rejected }

    enum Phase: Equatable {
        case idle, preparing, offer(Int64), downloading(Int64, Int64), optimizing, installed
        case listening(Int), stopping, transcribing, waiting, speaking, denied, failed(String)
        case awaitingInsertion(InsertionIssue), checkInsertion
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
    private var pendingInsertion: (@MainActor () throws -> Void)?
    private var recoveryObservation: AnyCancellable?
    private var insertionAttempt: (PerformanceTelemetry.Feature, ContinuousClock.Instant)?
    private var keyboardInsertion = false
    var reportInsertion: @MainActor (PerformanceTelemetry.Measurement) -> Void = {
        PerformanceTelemetry.shared.features([$0])
    }
    private var installGeneration = 0
    private var startAfterInstall = false
    private static weak var owner: VoiceSession?
    static var prepareAudio: @MainActor () throws -> Void = {}
    static var diagnostics: @MainActor (_ event: String, _ detail: String) -> Void = { _, _ in }
    var environment = VoiceEnvironment.live
    var recoveryStore: DictationRecoveryStore = .shared
    private static var recording = false
    static var systemCaptureActive = false
    static var inUse: Bool { owner != nil || recording || systemCaptureActive }

    private var task: Task<Void, Never>?
    private var speech: (any VoiceSpeechPlayer)?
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
                guard let self, Self.owner === self || self.pendingInsertion != nil else { return }
                self.cancel()
                self.phase = .failed(VoiceFailure.interrupted.localizedDescription)
            }.store(in: &observers)
        #elseif os(macOS)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                    guard let self, Self.owner === self || self.pendingInsertion != nil else { return }
                self.cancel()
                self.phase = .failed(VoiceFailure.interrupted.localizedDescription)
            }.store(in: &observers)
        #endif
    }

    private func clearInsertion() {
        guard keyboardInsertion else { return }
        keyboardInsertion = false
        recoveryObservation = nil
        pendingInsertion = nil
        activeDelivery = nil
        activeHints = []
        lastRecoveryID = nil
    }

    func cancel() {
        task?.cancel()
        task = nil
        endInsertion("cancelled")
        clearInsertion()
        startAfterInstall = false
        installGeneration &+= 1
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

    func startAppending(hints: [String], read: @escaping @MainActor () -> String,
                        write: @escaping @MainActor (String) -> Void, inserted: @escaping @MainActor (String) -> Void) {
        let original = read()
        startInserting(hints: hints) { spoken, placement in
            let current = read()
            guard placement == .cursor || original.utf16.elementsEqual(current.utf16) else { throw VoiceFailure.changed }
            let words = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { throw VoiceFailure.empty }
            let separator = current.last.map { $0.isWhitespace ? "" : " " } ?? ""
            let updated = current + separator + words
            write(updated)
            let actual = read()
            guard updated.utf16.elementsEqual(actual.utf16) else {
                if actual.utf16.elementsEqual(current.utf16) { throw RejectedEdit() }
                throw UnverifiedEdit()
            }
            inserted(updated)
        }
    }

    func startInserting(hints: [String], insert: @escaping @MainActor (String, Placement) throws -> Void) {
        start(hints: hints) { [weak self] text in
            guard let self, !Task.isCancelled else { throw CancellationError() }
            do {
                try insert(text, .original)
                try Task.checkCancellation()
                self.endInsertion("success")
                self.clearInsertion()
            } catch VoiceFailure.changed {
                try Task.checkCancellation()
                self.pendingInsertion = { try insert(text, .cursor) }
                self.endInsertion("reviewRequired")
                throw VoiceFailure.changed
            } catch is RejectedEdit {
                try Task.checkCancellation()
                self.pendingInsertion = { try insert(text, .cursor) }
                self.endInsertion("failure")
                throw RejectedEdit()
            } catch is UnverifiedEdit {
                try Task.checkCancellation()
                self.endInsertion("unavailable")
                self.clearInsertion()
                throw UnverifiedEdit()
            }
            return nil
        }
        keyboardInsertion = true
    }

    private func endInsertion(_ outcome: String) {
        guard let (operation, start) = insertionAttempt else { return }
        insertionAttempt = nil
        reportInsertion(.init(operation, outcome: outcome, durationMs: LiveDictation.milliseconds(since: start), source: .inApp))
    }

    private func observeRecovery() {
        guard keyboardInsertion, let id = lastRecoveryID else { return }
        guard recoveryStore.record(for: id) != nil else {
            clearInsertion()
            phase = .failed(VoiceFailure.empty.localizedDescription)
            return
        }
        recoveryObservation = recoveryStore.$failedDictations
            .filter { !$0.contains { $0.id == id } }
            .sink { [weak self] _ in
                guard let self, self.lastRecoveryID == id else { return }
                self.clearInsertion()
                self.phase = .idle
            }
    }

    func insertAtCursor() {
        guard case .awaitingInsertion = phase, let insert = pendingInsertion else { return }
        pendingInsertion = nil
        let started = ContinuousClock.now
        var outcome = "failure"
        var measured: Int?
        defer {
            let elapsed = measured ?? LiveDictation.milliseconds(since: started)
            reportInsertion(.init(.dictationPlace, outcome: outcome, durationMs: elapsed, source: .inApp))
        }
        let recovery = recoveryStore
        let id = lastRecoveryID
        if let id {
            guard let item = recovery.record(for: id), recovery.beginRetry(id) else {
                clearInsertion()
                phase = .failed(VoiceFailure.interrupted.localizedDescription)
                return
            }
            guard FileManager.default.fileExists(atPath: recovery.audioURL(for: item).path(percentEncoded: false)) else {
                clearInsertion()
                recovery.discard(id)
                recovery.endRetry(id)
                phase = .failed(VoiceFailure.empty.localizedDescription)
                return
            }
        }
        defer { if let id { recovery.endRetry(id) } }
        do {
            do {
                defer { measured = LiveDictation.milliseconds(since: started) }
                try insert()
            }
            guard case .awaitingInsertion = phase else {
                outcome = "cancelled"
                return
            }
            outcome = "success"
            clearInsertion()
            if let id { recovery.discard(id) }
            phase = .idle
        } catch VoiceFailure.changed {
            guard case .awaitingInsertion = phase else { return }
            pendingInsertion = insert
            phase = .awaitingInsertion(.selection)
            outcome = "reviewRequired"
        } catch is RejectedEdit {
            guard case .awaitingInsertion = phase else { return }
            pendingInsertion = insert
            phase = .awaitingInsertion(.rejected)
        } catch is UnverifiedEdit {
            guard case .awaitingInsertion = phase else { return }
            clearInsertion()
            phase = .checkInsertion
            outcome = "unavailable"
        } catch {
            guard case .awaitingInsertion = phase else { return }
            cancel()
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
            if needsModel, case .missing(let bytes) = try await self.environment.status() {
                try Task.checkCancellation()
                self.startAfterInstall = true
                self.phase = .offer(bytes)
                return
            }
            try Task.checkCancellation()
            if needsModel {
                let prepare = self.environment.prepare
                Task(priority: .userInitiated) { try? await prepare(effectiveHints) }
            }
            try await self.listen(hints: effectiveHints, delivery: deliverStream)
        }
    }

    func optimizeInstalledModel() {
        run { [self] in
            guard case .ready = try await environment.status() else {
                throw PinnedModelFailure("Download dictation first.")
            }
            try await optimizeVerifiedModel()
        }
    }

    private func optimizeVerifiedModel() async throws {
        try Task.checkCancellation()
        guard !Self.inUse else { throw VoiceFailure.busy }
        phase = .optimizing
        try await prepareInstallation(since: .now, prepare: environment.optimize)
        try Task.checkCancellation()
        phase = .installed
    }

    func install(bytes: Int64) {
        let resume = startAfterInstall ? activeDelivery : nil
        let hints = activeHints
        startAfterInstall = false
        let environment = environment
        installGeneration &+= 1
        let generation = installGeneration
        run { [self] in
            if resume == nil, case .ready = try await environment.status() {
                try await optimizeVerifiedModel()
                return
            }
            try Task.checkCancellation()
            self.phase = .downloading(0, bytes)
            let permission = resume.map { _ in Task { await environment.requestPermission() } }
            let setupStarted = ContinuousClock.now
            do {
                try await PerformanceTelemetry.shared.measure(.dictationInstall, source: .inApp) {
                    try await environment.install { [weak self] progress in
                        let clamped = min(progress, bytes)
                        Task { @MainActor in
                            guard let self, self.installGeneration == generation,
                                  case .downloading(let previous, _) = self.phase, previous < clamped else { return }
                            self.phase = .downloading(clamped, bytes)
                        }
                    }
                }
                try Task.checkCancellation()
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                PerformanceTelemetry.shared.timed(.dictationSetup, since: setupStarted,
                                                  outcome: cancelled ? "cancelled" : "failure", source: .inApp)
                throw error
            }
            self.phase = .optimizing
            async let prepared: Void = self.prepareInstallation(since: setupStarted) {
                try await environment.prepare(hints)
            }
            let allowed = await permission?.value
            try Task.checkCancellation()
            if let resume, allowed == true, environment.canRecord() {
                try await self.listen(hints: hints, delivery: resume, firstTurnAuthorized: true)
                return
            }
            try await prepared
            try Task.checkCancellation()
            if allowed == false {
                DictationTiming(source: .inApp).recording("denied")
                throw VoiceFailure.permission
            }
            self.phase = .installed
        }
    }

    private func prepareInstallation(since start: ContinuousClock.Instant, prepare: @MainActor () async throws -> Void) async throws {
        var outcome = "failure"
        defer {
            PerformanceTelemetry.shared.timed(.dictationSetup, since: start,
                                              outcome: Task.isCancelled ? "cancelled" : outcome, source: .inApp)
        }
        do {
            try Task.checkCancellation()
            try await prepare()
            outcome = "success"
        } catch is CancellationError where !Task.isCancelled {
            throw PinnedModelFailure(VoiceEnvironment.interruptedSetup)
        }
    }

    func finish() {
        guard !finishRequested else { return }
        if keyboardInsertion { insertionAttempt = (.dictationInsert, .now) }
        finishRequested = true
        if case .listening = phase { phase = .stopping }
    }

    func restoreLastRecovery(_ id: UUID) {
        lastRecoveryID = id
    }

    func retryLastFailure() {
        guard case .failed = phase, let recoveryID = lastRecoveryID else { return }
        guard let deliver = activeDelivery, recoveryStore.record(for: recoveryID) != nil else {
            clearInsertion()
            lastRecoveryID = nil
            return
        }
        guard !recoveryStore.retryGuard.isRetrying(recoveryID) else { return }
        if keyboardInsertion { insertionAttempt = (.dictationRetryInsert, .now) }
        recoveryObservation = nil
        let hints = activeHints
        run {
            try Task.checkCancellation()
            guard !Self.inUse else { throw VoiceFailure.busy }
            Self.owner = self
            defer { if !Task.isCancelled { self.release() } }
            self.phase = .transcribing
            self.healthWarning = nil
            do {
                let recovery = self.recoveryStore
                guard recovery.beginRetry(recoveryID) else { throw VoiceFailure.busy }
                defer { recovery.endRetry(recoveryID) }
                let text = try await PerformanceTelemetry.shared.measure(.dictationRecovery, source: .inApp) {
                    try await recovery.transcribe(recoveryID)
                }
                try Task.checkCancellation()
                guard recovery.record(for: recoveryID) != nil else { throw VoiceFailure.empty }
                if self.conversation { self.lastRecoveryID = nil }
                try await self.deliverAndSpeak(text, delivery: deliver) {
                    recovery.discard(recoveryID)
                    self.lastRecoveryID = nil
                }
            }
            try Task.checkCancellation()
            if self.conversation {
                try await self.listen(hints: hints, delivery: deliver)
            } else {
                self.phase = .idle
            }
        }
    }

    func interruptReply() {
        let interrupted = speech
        speech = nil
        interrupted?.stop()
        onInterrupt?()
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
                endInsertion((error as? VoiceFailure) == .empty ? "empty" : "failure")
                if error is ReviewRequired {
                    cancel()
                    return
                }
                release()
                partialTranscript = ""
                healthWarning = nil
                if let id = lastRecoveryID, recoveryStore.record(for: id) == nil {
                    clearInsertion()
                    lastRecoveryID = nil
                }
                if pendingInsertion != nil {
                    phase = .awaitingInsertion(error is RejectedEdit ? .rejected : .moved)
                } else if error is UnverifiedEdit {
                    phase = .checkInsertion
                } else {
                    phase = (error as? VoiceFailure) == .permission ? .denied : .failed(error.localizedDescription)
                }
                observeRecovery()
            }
        }
    }

    private func listen(hints: [String], delivery: StreamDelivery, firstTurnAuthorized: Bool = false) async throws {
        try Task.checkCancellation()
        guard Self.owner === self || !Self.inUse else { throw VoiceFailure.busy }
        Self.owner = self
        defer { if !Task.isCancelled { release() } }
        var authorized = firstTurnAuthorized
        repeat {
            finishRequested = false
            insertionAttempt = nil
            partialTranscript = ""
            phase = .preparing
            let text = try await record(hints: hints, authorized: authorized)
            authorized = false
            try Task.checkCancellation()
            partialTranscript = ""
            guard !text.isEmpty else { throw VoiceFailure.empty }
            try await deliverAndSpeak(text, delivery: delivery)
        } while conversation
        phase = .idle
    }

    private func deliverAndSpeak(
        _ text: String,
        delivery: StreamDelivery,
        onDelivered: (() -> Void)? = nil
    ) async throws {
        phase = .waiting

        let edit = keyboardInsertion
        let deliverySource: PerformanceTelemetry.Source? = edit ? .inApp : nil
        let speaker = environment.makeSpeaker()
        speech = speaker
        var receiving = true
        defer {
            receiving = false
            if speech === speaker { speech = nil }
        }
        var chunker = SpokenChunker()
        var streamedAnySentence = false

        let started = ContinuousClock.now
        var playbackStarted: ContinuousClock.Instant?
        var playback = "failure"
        defer {
            if let playbackStarted {
                PerformanceTelemetry.shared.timed(.speechPlayback, since: playbackStarted,
                                                  outcome: Task.isCancelled ? "cancelled" : playback)
            }
        }
        let finalReply: String?
        do {
            finalReply = try await delivery(text) { [weak self] delta in
                guard let self, receiving, !Task.isCancelled, self.speech === speaker else { return }
                let ready = chunker.push(delta)
                guard !ready.isEmpty, self.conversation else { return }
                if self.phase != .speaking { self.phase = .speaking }
                streamedAnySentence = true
                if playbackStarted == nil { playbackStarted = .now }
                for sentence in ready { speaker.enqueue(sentence) }
            }
            receiving = false
            PerformanceTelemetry.shared.timed(.voiceDelivery, since: started, outcome: Task.isCancelled ? "cancelled" : "success", source: deliverySource)
        } catch is ReviewRequired {
            receiving = false
            if !Task.isCancelled { onDelivered?() }
            PerformanceTelemetry.shared.timed(.voiceDelivery, since: started, outcome: Task.isCancelled ? "cancelled" : "reviewRequired", source: deliverySource)
            if speech === speaker { speaker.stop() }
            throw ReviewRequired()
        } catch {
            receiving = false
            if speech !== speaker, !Task.isCancelled,
               (error as? VoiceFailure) == .answer || error is CancellationError {
                playback = "interrupted"
                PerformanceTelemetry.shared.timed(.voiceDelivery, since: started, outcome: playback, source: deliverySource)
                return
            }
            if speech === speaker { speaker.stop() }
            let outcome = edit && pendingInsertion != nil ? "reviewRequired" : "failure"
            PerformanceTelemetry.shared.timed(.voiceDelivery, since: started, outcome: Task.isCancelled || error is CancellationError ? "cancelled" : outcome, source: deliverySource)
            throw error
        }
        try Task.checkCancellation()
        onDelivered?()
        guard conversation else { return }
        guard speech === speaker else {
            playback = "interrupted"
            return
        }

        let tail = chunker.finish(remaining: finalReply)
        if !tail.isEmpty {
            if phase != .speaking { phase = .speaking }
            streamedAnySentence = true
            if playbackStarted == nil { playbackStarted = .now }
            for sentence in tail { speaker.enqueue(sentence) }
        }

        if streamedAnySentence {
            do {
                try await speaker.finishStream()
                playback = speech === speaker ? "success" : "interrupted"
            } catch VoiceFailure.interrupted {
                playback = "interrupted"
                guard !Task.isCancelled else { throw CancellationError() }
            }
        }
        try Task.checkCancellation()
    }

    #if DEBUG
    private func nextQueuedTestAudioData() -> Data? {
        guard let raw = ProcessInfo.processInfo.environment["BANANA_TEST_AUDIO_QUEUE"],
              let jsonData = raw.data(using: .utf8),
              let items = try? JSONDecoder().decode([String].self, from: jsonData),
              testAudioQueueIndex < items.count else { return nil }
        let entry = items[testAudioQueueIndex]
        testAudioQueueIndex += 1
        if FileManager.default.fileExists(atPath: entry), let fileData = try? Data(contentsOf: URL(filePath: entry)) {
            return fileData
        }
        return Data(base64Encoded: entry)
    }
    #endif

    private func record(hints: [String], authorized: Bool) async throws -> String {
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
        let timing = DictationTiming(source: .inApp)
        defer { timing.finish() }
        let permitted = authorized ? true : await environment.requestPermission()
        guard permitted else {
            timing.recording("denied")
            throw VoiceFailure.permission
        }
        try Task.checkCancellation()
        guard environment.canRecord() else { throw VoiceFailure.interrupted }
        if let record = environment.record {
            timing.recording()
            phase = .listening(0)
            return try await record(hints)
        }
        let sessionStartedAt = Date()
        let outcome = try await captureUtterance(hints: hints, timing: timing)
        defer { try? FileManager.default.removeItem(at: outcome.wavURL) }
        if let decoded = outcome.decodedText {
            timing.finish(decoded)
            return decoded
        }
        do {
            let text = try await PerformanceTelemetry.shared.measure(.dictationFallback, source: .inApp) {
                try await DictationModel.shared.transcribe(outcome.wavURL, hints: hints)
            }
            timing.finish(text)
            return text
        } catch {
            if !Task.isCancelled {
                if let saved = recoveryStore.save(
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
        let decodedText: String?
    }

    private func captureUtterance(hints: [String], timing: DictationTiming) async throws -> UtteranceOutcome {
        let capture = VoiceCapture()
        let live = LiveDictation(hints: hints) { [weak self] partial in
            guard let self, Self.recording, case .listening = self.phase else { return }
            self.partialTranscript = partial
        }
        Self.recording = true
        defer {
            Self.recording = false
            live.cancel()
            healthWarning = nil
        }
        try Self.prepareAudio()
        let sessionStartedAt = Date()

        let finish: VoiceCaptureFinish
        let stoppedAt: ContinuousClock.Instant
        do {
            try await capture.start(conversation: conversation)
            timing.recording()
            try Task.checkCancellation()
            phase = .listening(0)
            while !finishRequested {
                try await Task.sleep(for: .milliseconds(100))
                let (seconds, decision, warning) = try await capture.reading(conversation: conversation)
                try Task.checkCancellation()
                if !finishRequested, phase != .listening(seconds) { phase = .listening(seconds) }
                if healthWarning != warning { healthWarning = warning }
                live.observe(
                    seconds: seconds,
                    chunks: await capture.drainSettledChunks(),
                    speechPaused: await capture.speechPaused(),
                    settledSpeech: await capture.settledSpeech(),
                    liveSamples: { await capture.liveSamples() }
                )
                if decision == .empty { throw VoiceFailure.empty }
                if decision == .finish { break }
            }
            stoppedAt = .now
            timing.stopped(stoppedAt)
            try Task.checkCancellation()
            phase = .stopping
            finish = try await capture.finishDetailed()
            if !Task.isCancelled { phase = .transcribing }
        } catch {
            live.cancel()
            await capture.cancel()
            throw error
        }
        do {
            let result = try await live.finalText(
                samples: finish.samples,
                chunkedRemaining: finish.chunkedRemainingSamples,
                stoppedAt: stoppedAt
            )
            timing.report = result?.report
            if let result { Self.diagnostics("🎙 dictation", result.report.line) }
            let decoded: String?
            if let result, result.report.source == .chunked || !result.text.isEmpty {
                decoded = result.text
            } else {
                decoded = nil
            }
            return UtteranceOutcome(wavURL: finish.wavURL, durationSeconds: finish.durationSeconds, decodedText: decoded)
        } catch {
            if !Task.isCancelled,
               let saved = recoveryStore.save(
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
}
#endif
