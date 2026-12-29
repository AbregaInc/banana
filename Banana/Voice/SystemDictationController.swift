#if BANANA_FEATURE_VOICE
import Foundation

enum DictationHUDRetryAction: Equatable, Sendable {
    case recovery(UUID)
    case downloadModel(Int64)

    var subtitle: String? {
        switch self {
        case .recovery: "Saved in Settings"
        case .downloadModel: nil
        }
    }
}

enum DictationHUDPhase: Equatable, Sendable {
    case hidden
    case preparing
    case listening(seconds: Int, handsFree: Bool)
    case transcribing
    case offerModel(Int64)
    case downloading(Int64, Int64)
    case ready
    case needsMicrophone
    case needsAccessibility(copiedToClipboard: Bool)
    case failed(String, retry: DictationHUDRetryAction?)
    case vocabularySuggestion(DictionarySuggestion)
}

@MainActor
final class DictationHUDLifecycle {
    private(set) var phase: DictationHUDPhase = .hidden
    private(set) var isDownloadingModel = false
    private(set) var downloadProgress: (done: Int64, total: Int64)?
    var readyDismissDelay: Duration = .seconds(2)
    var onPhaseChange: ((DictationHUDPhase) -> Void)?
    var onShowHUD: (() -> Void)?
    var onHideHUD: (() -> Void)?

    private var downloadTask: Task<Void, Never>?
    private var downloadGeneration: UInt64 = 0
    private var dismissTask: Task<Void, Never>?

    var hasPendingDismissTimer: Bool {
        dismissTask != nil
    }

    func updatePhase(_ newPhase: DictationHUDPhase) {
        phase = newPhase
        onPhaseChange?(newPhase)
    }

    func showPersistent(_ newPhase: DictationHUDPhase) {
        dismissTask?.cancel()
        dismissTask = nil
        updatePhase(newPhase)
        onShowHUD?()
    }

    func showTransient(_ newPhase: DictationHUDPhase, dismissAfter delay: Duration) {
        dismissTask?.cancel()
        dismissTask = nil
        updatePhase(newPhase)
        onShowHUD?()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        if case .downloading = phase {
            cancelActiveDownloadState()
        }
        dismissTask?.cancel()
        dismissTask = nil
        updatePhase(.hidden)
        onHideHUD?()
    }

    func cancelModelDownload() {
        let wasDownloadingPhase: Bool
        if case .downloading = phase {
            wasDownloadingPhase = true
        } else {
            wasDownloadingPhase = false
        }
        cancelActiveDownloadState()
        if wasDownloadingPhase {
            dismiss()
        }
    }

    func beginCaptureWarmUp() -> Bool {
        if isDownloadingModel {
            let progress = downloadProgress ?? (0, 1)
            showPersistent(.downloading(progress.done, progress.total))
            return false
        }
        showPersistent(.preparing)
        return true
    }

    func handleMissingModel(bytes: Int64) {
        if isDownloadingModel {
            let progress = downloadProgress ?? (0, bytes)
            showPersistent(.downloading(progress.done, progress.total))
            return
        }
        showTransient(.offerModel(bytes), dismissAfter: .seconds(8))
    }

    func prepareOfflineModel(bytes: Int64, using environment: VoiceEnvironment) {
        startModelDownload(bytes: bytes) { report in
            try await PerformanceTelemetry.shared.measure(.dictationSetup, source: .system) {
                let status = try await environment.status()
                try Task.checkCancellation()
                if case .missing = status {
                    try await PerformanceTelemetry.shared.measure(.dictationInstall, source: .system) {
                        try await environment.install(report)
                    }
                    try Task.checkCancellation()
                }
                report(bytes)
                try await environment.optimize()
            }
        }
    }

    func startModelDownload(
        bytes: Int64,
        install: @escaping @MainActor (_ report: @escaping @Sendable (Int64) -> Void) async throws -> Void
    ) {
        guard !isDownloadingModel else { return }
        isDownloadingModel = true
        downloadProgress = (0, bytes)
        downloadGeneration &+= 1
        let generation = downloadGeneration
        showPersistent(.downloading(0, bytes))
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.downloadGeneration == generation {
                    self.isDownloadingModel = false
                    self.downloadTask = nil
                    self.downloadProgress = nil
                }
            }
            do {
                try await install { [weak self] progress in
                    let clamped = min(progress, bytes)
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.downloadGeneration == generation,
                              self.isDownloadingModel else { return }
                        let nextDone = max(self.downloadProgress?.done ?? 0, clamped)
                        self.downloadProgress = (nextDone, bytes)
                        if case .downloading = self.phase {
                            self.updatePhase(.downloading(nextDone, bytes))
                        }
                    }
                }
                try Task.checkCancellation()
                guard self.downloadGeneration == generation else { return }
                self.showTransient(.ready, dismissAfter: self.readyDismissDelay)
            } catch {
                guard self.downloadGeneration == generation, !Task.isCancelled else { return }
                let message = error is CancellationError ? VoiceEnvironment.interruptedSetup : error.localizedDescription
                self.showPersistent(.failed(message, retry: .downloadModel(bytes)))
            }
        }
    }

    func showRecoverableFailure(message: String, recoveryID: UUID?) {
        if let recoveryID {
            showPersistent(.failed(message, retry: .recovery(recoveryID)))
        } else {
            showTransient(.failed(message, retry: nil), dismissAfter: .seconds(4))
        }
    }

    private func cancelActiveDownloadState() {
        downloadGeneration &+= 1
        downloadTask?.cancel()
        downloadTask = nil
        isDownloadingModel = false
        downloadProgress = nil
    }
}

#if os(macOS)
import AVFoundation
import AppKit
import ApplicationServices
import Combine

@MainActor
final class SystemDictationController: ObservableObject {
    typealias HUDPhase = DictationHUDPhase

    static let shared = SystemDictationController()
    static let enabledDefaultsKey = "systemDictationEnabled"
    static let duckAudioDefaultsKey = "dictationDuckAudio"

    @Published private(set) var hudPhase: HUDPhase = .hidden
    @Published private(set) var partialTranscript = ""
    @Published private(set) var healthWarning: String?
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var tapActive = false

    private let hud = MacDictationHUD()
    private let hudLifecycle = DictationHUDLifecycle()
    private let duckingController = AudioDuckingController(client: CoreAudioDuckingClient.shared)
    private let correctionWatcher = SystemDictationCorrectionWatcher()
    private var hotKeyController: MacGlobalHotKeyController?
    private var sessionTask: Task<Void, Never>?
    private var sessionTaskGeneration: UInt64 = 0
    private var sleepObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private var finishRequested = false
    private var activeHandsFree = false

    private init() {
        accessibilityGranted = AXIsProcessTrusted()
        hudLifecycle.onPhaseChange = { [weak self] phase in
            self?.hudPhase = phase
        }
        hudLifecycle.onShowHUD = { [weak self] in
            guard let self else { return }
            self.hud.show(controller: self)
        }
        hudLifecycle.onHideHUD = { [weak self] in
            guard let self else { return }
            self.partialTranscript = ""
            self.healthWarning = nil
            self.hud.hide()
        }
    }

    var isEnabled: Bool {
        MacVoiceCapabilities.supportsSystemWideDictation
            && UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
    }

    var shortcutPreset: DictationShortcutPreset {
        let raw = UserDefaults.standard.string(forKey: DictationShortcutPreset.defaultsKey) ?? ""
        return DictationShortcutPreset(rawValue: raw) ?? .rightOption
    }

    var duckAudioEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.duckAudioDefaultsKey) as? Bool ?? true
    }

    func startIfEnabled() {
        AccessibilityMessagingTimeout.configure()
        accessibilityGranted = AXIsProcessTrusted()
        guard MacVoiceCapabilities.supportsSystemWideDictation else { return }
        installObserversIfNeeded()
        if isEnabled {
            startHotKeyMonitoring()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard MacVoiceCapabilities.supportsSystemWideDictation else { return }
        UserDefaults.standard.set(enabled, forKey: Self.enabledDefaultsKey)
        if enabled {
            requestAccessibilityTrustIfNeeded()
            startHotKeyMonitoring()
            Task(priority: .utility) {
                await SpeechVadEngine.shared.prefetchInBackground()
                await ParakeetVocabularyBooster.shared.prefetchInBackground()
            }
        } else {
            stopMonitoringAndCancel()
        }
        objectWillChange.send()
    }

    func refreshAccessibilityStatus() {
        let granted = AXIsProcessTrusted()
        if accessibilityGranted != granted {
            accessibilityGranted = granted
        }
        if granted && isEnabled && !tapActive {
            startHotKeyMonitoring()
        }
    }

    func requestAccessibilityTrustIfNeeded() {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        accessibilityGranted = trusted
    }

    func updateShortcutPreset(_ preset: DictationShortcutPreset) {
        UserDefaults.standard.set(preset.rawValue, forKey: DictationShortcutPreset.defaultsKey)
        hotKeyController?.updatePreset(preset)
        objectWillChange.send()
    }

    func stopAndCommitFromHUD() {
        finishRequested = true
        hotKeyController?.resetSessionState()
    }

    func cancelFromHUD() {
        cancelActiveCapture(hideHUD: true)
        hotKeyController?.resetSessionState()
    }

    func dismissHUD() {
        hudLifecycle.dismiss()
    }

    func cancelModelDownloadFromHUD() {
        hudLifecycle.cancelModelDownload()
    }

    func downloadModelFromHUD(bytes: Int64) {
        hudLifecycle.prepareOfflineModel(bytes: bytes, using: .live)
    }

    func retryRecoveryFromHUD(_ id: UUID) {
        let recovery = DictationRecoveryStore.shared
        guard recovery.beginRetry(id) else {
            if recovery.record(for: id) == nil { dismissHUD() }
            return
        }
        hudLifecycle.showPersistent(.transcribing)
        sessionTask?.cancel()
        sessionTaskGeneration &+= 1
        let generation = sessionTaskGeneration
        sessionTask = Task { @MainActor [weak self] in
            defer { recovery.endRetry(id) }
            guard let self, !Task.isCancelled else { return }
            defer {
                if self.sessionTaskGeneration == generation {
                    self.sessionTask = nil
                }
            }
            let targetProbe = await MacPasteTransactionController.probeFocusedTargetAsync()
            guard !Task.isCancelled else { return }
            guard targetProbe.allowsDictation(secureInput: MacPasteTransactionController.secureInput) else {
                self.hudLifecycle.showRecoverableFailure(message: "Choose a non-private text field", recoveryID: id)
                return
            }
            do {
                let text = try await PerformanceTelemetry.shared.measure(.dictationRecovery, source: .system) {
                    try await recovery.transcribe(id)
                }
                guard !Task.isCancelled else { return }
                let delivered = try await self.deliverText(text, targetProbe: targetProbe)
                if delivered {
                    recovery.discard(id)
                } else if !Task.isCancelled {
                    self.hudLifecycle.showRecoverableFailure(message: "Couldn’t insert or copy", recoveryID: id)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.hudLifecycle.showRecoverableFailure(message: error.localizedDescription, recoveryID: id)
            }
        }
    }

    func acceptVocabularySuggestion(_ suggestion: DictionarySuggestion) {
        VoiceVocabulary.shared.addTerm(suggestion.target)
        VoiceVocabulary.shared.addAlias(observed: suggestion.observed, target: suggestion.target)
        dismissHUD()
    }

    private func startHotKeyMonitoring() {
        AccessibilityMessagingTimeout.configure()
        if hotKeyController == nil {
            hotKeyController = MacGlobalHotKeyController(preset: shortcutPreset) { [weak self] action in
                self?.handleHotKeyAction(action)
            }
        } else {
            hotKeyController?.updatePreset(shortcutPreset)
        }
        tapActive = hotKeyController?.start() ?? false
    }

    private func stopMonitoringAndCancel() {
        hudLifecycle.cancelModelDownload()
        cancelActiveCapture(hideHUD: true)
        hotKeyController?.stop()
        tapActive = false
    }

    private func handleHotKeyAction(_ action: DictationHotKeyMachine.Action) {
        switch action {
        case .startRecording(let handsFree):
            beginDictationCapture(handsFree: handsFree)
        case .lockHandsFree:
            activeHandsFree = true
            if case .listening(let seconds, _) = hudPhase {
                hudLifecycle.updatePhase(.listening(seconds: seconds, handsFree: true))
            }
        case .stopAndCommit:
            finishRequested = true
        case .cancel:
            cancelActiveCapture(hideHUD: true)
        case .none:
            break
        }
    }

    private func beginDictationCapture(handsFree: Bool) {
        guard !VoiceSession.inUse, sessionTask == nil else {
            NSSound.beep()
            hotKeyController?.resetSessionState()
            return
        }
        guard hudLifecycle.beginCaptureWarmUp() else {
            hotKeyController?.resetSessionState()
            return
        }
        correctionWatcher.cancel()
        finishRequested = false
        activeHandsFree = handsFree
        partialTranscript = ""
        healthWarning = nil

        sessionTaskGeneration &+= 1
        let generation = sessionTaskGeneration
        sessionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.sessionTaskGeneration == generation {
                    self.sessionTask = nil
                    self.duckingController.restore()
                }
            }
            await self.runCapturePipeline()
        }
    }

    private func runCapturePipeline() async {
        guard !Task.isCancelled else { return }
        let timing = DictationTiming(source: .system)
        defer { timing.finish() }
        do {
            #if !BANANA_PUBLIC
            Task(priority: .utility) {
                await PersonalVocabularyRefresher.shared.refreshIfNeeded()
            }
            #endif
            Task(priority: .utility) {
                await SpeechVadEngine.shared.prefetchInBackground()
                await ParakeetVocabularyBooster.shared.prefetchInBackground()
            }

            let status = try await DictationModel.shared.status()
            try Task.checkCancellation()
            if case .missing(let bytes) = status {
                hotKeyController?.resetSessionState()
                timing.recording("unavailable")
                hudLifecycle.handleMissingModel(bytes: bytes)
                return
            }

            let permitted = await AVAudioApplication.requestRecordPermission()
            try Task.checkCancellation()
            guard permitted else {
                hotKeyController?.resetSessionState()
                timing.recording("denied")
                showTransientPhase(.needsMicrophone, dismissAfterSeconds: 6)
                return
            }

            let targetProbe = await MacPasteTransactionController.probeFocusedTargetAsync()
            try Task.checkCancellation()
            guard targetProbe.allowsDictation(secureInput: MacPasteTransactionController.secureInput) else {
                hotKeyController?.resetSessionState()
                timing.recording("unavailable")
                showTransientPhase(.failed("Choose a non-private text field", retry: nil), dismissAfterSeconds: 5)
                return
            }
            guard !finishRequested else {
                timing.recording("cancelled")
                hudLifecycle.dismiss()
                return
            }
            hud.avoidCaret(in: targetProbe)
            let hints = VoiceVocabulary.shared.effectiveTerms(
                hints: targetProbe.snapshot.map { VoiceVocabulary.extractContextHints(from: $0.value) } ?? []
            )
            Task(priority: .userInitiated) { try? await DictationModel.shared.prepare(hints: hints) }

            playCue(named: "Tink")
            duckingController.beginDucking(enabled: duckAudioEnabled)

            VoiceSession.systemCaptureActive = true
            defer { VoiceSession.systemCaptureActive = false }

            let preferredMic = MacAudioDeviceManager.preferredInputDeviceIDForCapture()
            let capture = VoiceCapture()
            try await capture.start(conversation: false, preferredInputDeviceID: preferredMic)
            if Task.isCancelled {
                await capture.cancel()
                throw CancellationError()
            }
            timing.recording()

            hudLifecycle.showPersistent(.listening(seconds: 0, handsFree: activeHandsFree))

            let startedAt = Date()
            let live = LiveDictation(hints: hints) { [weak self] partial in
                guard let self, case .listening = self.hudPhase else { return }
                self.partialTranscript = partial
            }
            defer { live.cancel() }

            let finish: VoiceCaptureFinish
            let stoppedAt: ContinuousClock.Instant
            do {
                while !finishRequested {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(100))
                    let (seconds, decision, warning) = try await capture.reading(conversation: false)
                    try Task.checkCancellation()

                    if case .listening(let prevSec, let prevHF) = hudPhase,
                       prevSec != seconds || prevHF != activeHandsFree {
                        hudLifecycle.updatePhase(.listening(seconds: seconds, handsFree: activeHandsFree))
                    }
                    if healthWarning != warning {
                        healthWarning = warning
                    }

                    live.observe(
                        seconds: seconds,
                        chunks: await capture.drainSettledChunks(),
                        speechPaused: await capture.speechPaused(),
                        settledSpeech: await capture.settledSpeech(),
                        liveSamples: { await capture.liveSamples() }
                    )

                    if decision == .finish { break }
                }

                stoppedAt = .now
                timing.stopped(stoppedAt)
                try Task.checkCancellation()

                finish = try await capture.finishDetailed()
            } catch {
                live.cancel()
                await capture.cancel()
                throw error
            }
            defer { try? FileManager.default.removeItem(at: finish.wavURL) }
            try Task.checkCancellation()
            duckingController.restore()
            playCue(named: "Pop")
            hudLifecycle.updatePhase(.transcribing)
            hud.repositionIfVisible()

            do {
                let rawTranscript: String
                let result = try await live.finalText(
                    samples: finish.samples,
                    chunkedRemaining: finish.chunkedRemainingSamples,
                    stoppedAt: stoppedAt
                )
                timing.report = result?.report
                if let result { VoiceSession.diagnostics("🎙 system dictation", result.report.line) }
                if let result, result.report.source == .chunked || !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    rawTranscript = result.text
                } else {
                    rawTranscript = try await PerformanceTelemetry.shared.measure(.dictationFallback, source: .system) {
                        try await DictationModel.shared.transcribe(finish.wavURL, hints: hints)
                    }
                }

                try Task.checkCancellation()
                timing.finish(rawTranscript)
                let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    dismissHUD()
                    return
                }
                guard try await deliverText(trimmed, targetProbe: targetProbe) else { throw VoiceFailure.changed }
            } catch {
                if !Task.isCancelled {
                    let saved = DictationRecoveryStore.shared.save(
                        wavURL: finish.wavURL,
                        startedAt: startedAt,
                        durationSeconds: finish.durationSeconds,
                        failureMessage: error.localizedDescription,
                        partialTranscript: partialTranscript,
                        hints: hints
                    )
                    hudLifecycle.showRecoverableFailure(message: error.localizedDescription, recoveryID: saved?.id)
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            hotKeyController?.resetSessionState()
            showTransientPhase(.failed(error.localizedDescription, retry: nil), dismissAfterSeconds: 4)
        }
    }

    private struct UnverifiedPaste: LocalizedError {
        var errorDescription: String? { "Check the text before retrying." }
    }

    private func deliverText(
        _ rawText: String,
        targetProbe: MacPasteTransactionController.FocusedTargetProbe
    ) async throws -> Bool {
        guard !Task.isCancelled,
              targetProbe.allowsDictation(secureInput: MacPasteTransactionController.secureInput) else { return false }
        let initialSnapshot = targetProbe.snapshot
        let formatted = DictationBoundarySpacing.format(
            insertion: rawText,
            precedingCharacter: initialSnapshot?.precedingCharacter,
            followingCharacter: initialSnapshot?.followingCharacter
        ) ?? rawText

        refreshAccessibilityStatus()
        guard accessibilityGranted else {
            guard targetProbe.assessment == .unknown(reason: "accessibility_not_trusted") else { return false }
            NSPasteboard.general.clearContents()
            let copied = NSPasteboard.general.setString(formatted, forType: .string)
            showTransientPhase(.needsAccessibility(copiedToClipboard: copied), dismissAfterSeconds: 6)
            return copied
        }

        if targetProbe.assessment.isCertainlyNotEditable {
            let priorCopy = NSPasteboard.general.changeCount
            guard await MacPasteTransactionController.remainsFocused(targetProbe),
                  NSPasteboard.general.changeCount == priorCopy else { return false }
            NSPasteboard.general.clearContents()
            let copied = NSPasteboard.general.setString(formatted, forType: .string)
            guard copied else { return false }
            showTransientPhase(.failed("No text field focused \u{00B7} Copied", retry: nil), dismissAfterSeconds: 5)
            return copied
        }

        guard case .editable = targetProbe.assessment else { return false }
        let outcome = await MacPasteTransactionController.shared.paste(formatted) {
            await MacPasteTransactionController.remainsFocused(targetProbe)
        }
        switch outcome {
        case .changedTarget:
            return false
        case .restored, .abandonedConflict:
            guard !Task.isCancelled else { return false }
            var verdict: PasteVerificationVerdict = .unverified
            if let element = targetProbe.element,
               let role = targetProbe.role,
               let before = targetProbe.verificationBefore {
                verdict = await MacPasteTransactionController.verifyPasteAsync(
                    element: element,
                    role: role,
                    before: before,
                    insertion: formatted
                )
                guard !Task.isCancelled else { return false }
                if verdict == .unverified { throw UnverifiedPaste() }
                if verdict == .notLanded {
                    guard case .restored(_, let priorCopy) = outcome,
                          await MacPasteTransactionController.remainsFocused(targetProbe),
                          NSPasteboard.general.changeCount == priorCopy else { return false }
                    NSPasteboard.general.clearContents()
                    let copied = NSPasteboard.general.setString(formatted, forType: .string)
                    guard copied else { return false }
                    showTransientPhase(.failed("Couldn't insert \u{00B7} Copied", retry: nil), dismissAfterSeconds: 6)
                    return copied
                }
            }
            guard outcome.delivered(verdict) else { return false }
            dismissHUD()
            if let element = targetProbe.element,
               targetProbe.pid > 0,
               let updatedBaseline = await SystemDictationCorrectionWatcher.readValueAsync(from: element) {
                guard !Task.isCancelled else { return true }
                correctionWatcher.watch(
                    targetPID: targetProbe.pid,
                    element: element,
                    baselineValue: updatedBaseline
                ) { [weak self] suggestion in
                    self?.showTransientPhase(.vocabularySuggestion(suggestion), dismissAfterSeconds: 7)
                }
            }
            return true
        case .failedChord(let priorCopy):
            guard await MacPasteTransactionController.remainsFocused(targetProbe),
                  NSPasteboard.general.changeCount == priorCopy else { return false }
            NSPasteboard.general.clearContents()
            let copied = NSPasteboard.general.setString(formatted, forType: .string)
            guard copied else { return false }
            showTransientPhase(.failed("Copied to clipboard", retry: nil), dismissAfterSeconds: 4)
            return copied
        }
    }

    private func cancelActiveCapture(hideHUD: Bool) {
        sessionTaskGeneration &+= 1
        sessionTask?.cancel()
        sessionTask = nil
        finishRequested = false
        duckingController.restore()
        if hideHUD {
            dismissHUD()
        }
    }

    private func showTransientPhase(_ phase: HUDPhase, dismissAfterSeconds: Int) {
        hudLifecycle.showTransient(phase, dismissAfter: .seconds(dismissAfterSeconds))
    }

    private func playCue(named name: String) {
        guard let sound = NSSound(named: NSSound.Name(name)) else { return }
        sound.volume = 0.25
        sound.play()
    }

    private func installObserversIfNeeded() {
        if sleepObserver == nil {
            sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.cancelActiveCapture(hideHUD: true)
                    self?.hotKeyController?.resetSessionState()
                }
            }
        }
        if defaultsObserver == nil {
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.hotKeyController?.updatePreset(self.shortcutPreset)
                }
            }
        }
    }
}
#endif
#endif
