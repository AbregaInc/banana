#if BANANA_FEATURE_VOICE
#if os(macOS)
import AVFoundation
import AppKit
import ApplicationServices
import Combine

@MainActor
final class SystemDictationController: ObservableObject {
    static let shared = SystemDictationController()
    static let enabledDefaultsKey = "systemDictationEnabled"
    static let duckAudioDefaultsKey = "dictationDuckAudio"

    enum HUDPhase: Equatable {
        case hidden
        case listening(seconds: Int, handsFree: Bool)
        case transcribing
        case offerModel(Int64)
        case downloading(Int64, Int64)
        case needsMicrophone
        case needsAccessibility(copiedToClipboard: Bool)
        case failed(String, UUID?)
        case vocabularySuggestion(DictionarySuggestion)
    }

    @Published private(set) var hudPhase: HUDPhase = .hidden
    @Published private(set) var partialTranscript = ""
    @Published private(set) var healthWarning: String?
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var tapActive = false

    private let hud = MacDictationHUD()
    private let duckingController = AudioDuckingController(client: CoreAudioDuckingClient.shared)
    private let correctionWatcher = SystemDictationCorrectionWatcher()
    private var hotKeyController: MacGlobalHotKeyController?
    private var sessionTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?
    private var sleepObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private var finishRequested = false
    private var activeHandsFree = false
    private var isDownloadingModel = false
    private var partialRunning = false

    private init() {
        accessibilityGranted = AXIsProcessTrusted()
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
        hudDismissTask?.cancel()
        hudDismissTask = nil
        hudPhase = .hidden
        partialTranscript = ""
        healthWarning = nil
        hud.hide()
    }

    func downloadModelFromHUD(bytes: Int64) {
        guard !isDownloadingModel else { return }
        isDownloadingModel = true
        hudDismissTask?.cancel()
        hudPhase = .downloading(0, bytes)
        hud.show(controller: self)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isDownloadingModel = false }
            do {
                try await DictationModel.shared.install { [weak self] progress in
                    let clamped = min(progress, bytes)
                    Task { @MainActor in
                        guard let self, case .downloading = self.hudPhase else { return }
                        self.hudPhase = .downloading(clamped, bytes)
                    }
                }
                self.dismissHUD()
            } catch {
                self.showTransientPhase(.failed(error.localizedDescription, nil), dismissAfterSeconds: 4)
            }
        }
    }

    func retryRecoveryFromHUD(_ id: UUID) {
        hudDismissTask?.cancel()
        hudPhase = .transcribing
        hud.show(controller: self)
        sessionTask?.cancel()
        sessionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let targetProbe = await MacPasteTransactionController.probeFocusedTargetAsync()
            guard !Task.isCancelled else { return }
            do {
                let text = try await DictationRecoveryStore.shared.retry(id)
                guard !Task.isCancelled else { return }
                await self.deliverText(text, targetProbe: targetProbe)
            } catch {
                guard !Task.isCancelled else { return }
                self.showTransientPhase(.failed(error.localizedDescription, id), dismissAfterSeconds: 5)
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
                hudPhase = .listening(seconds: seconds, handsFree: true)
                hud.repositionIfVisible()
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
        correctionWatcher.cancel()
        hudDismissTask?.cancel()
        hudDismissTask = nil
        finishRequested = false
        activeHandsFree = handsFree
        partialTranscript = ""
        healthWarning = nil

        sessionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.sessionTask = nil
                self.duckingController.restore()
            }
            await self.runCapturePipeline()
        }
    }

    private func runCapturePipeline() async {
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

            if case .missing(let bytes) = try await DictationModel.shared.status() {
                hotKeyController?.resetSessionState()
                showTransientPhase(.offerModel(bytes), dismissAfterSeconds: 8)
                return
            }

            guard await AVAudioApplication.requestRecordPermission() else {
                hotKeyController?.resetSessionState()
                showTransientPhase(.needsMicrophone, dismissAfterSeconds: 6)
                return
            }

            let targetProbe = await MacPasteTransactionController.probeFocusedTargetAsync()
            let hints = VoiceVocabulary.shared.effectiveTerms(
                hints: targetProbe.snapshot.map { VoiceVocabulary.extractContextHints(from: $0.value) } ?? []
            )

            playCue(named: "Tink")
            duckingController.beginDucking(enabled: duckAudioEnabled)

            VoiceSession.systemCaptureActive = true
            partialRunning = false
            defer {
                VoiceSession.systemCaptureActive = false
                partialRunning = false
            }

            let preferredMic = MacAudioDeviceManager.preferredInputDeviceIDForCapture()
            let capture = VoiceCapture()
            try await capture.start(conversation: false, preferredInputDeviceID: preferredMic)
            try Task.checkCancellation()

            hudPhase = .listening(seconds: 0, handsFree: activeHandsFree)
            hud.show(controller: self)

            let startedAt = Date()
            var lastPartialSeconds = 0
            var partialTask: Task<Void, Never>?
            var chunkTask: Task<[String], Error>?

            let finish: VoiceCaptureFinish
            do {
                while !finishRequested {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .milliseconds(100))
                    let (seconds, decision, warning) = try await capture.reading(conversation: false)
                    try Task.checkCancellation()

                    if case .listening(let prevSec, let prevHF) = hudPhase,
                       prevSec != seconds || prevHF != activeHandsFree {
                        hudPhase = .listening(seconds: seconds, handsFree: activeHandsFree)
                        hud.repositionIfVisible()
                    }
                    if healthWarning != warning {
                        healthWarning = warning
                        hud.repositionIfVisible()
                    }

                    let settled = await capture.drainSettledChunks()
                    for chunk in settled {
                        let prev = chunkTask
                        chunkTask = Task {
                            var out = try await prev?.value ?? []
                            let part = try await DictationModel.shared.transcribeSamples(chunk, hints: hints)
                            if !part.isEmpty { out.append(part) }
                            return out
                        }
                    }

                    if seconds >= 1 && seconds - lastPartialSeconds >= 1 && !partialRunning && chunkTask == nil {
                        lastPartialSeconds = seconds
                        partialRunning = true
                        partialTask = Task { [weak self] in
                            defer {
                                Task { @MainActor [weak self] in
                                    self?.partialRunning = false
                                }
                            }
                            guard let snap = try? await capture.snapshotWAV() else { return }
                            defer { try? FileManager.default.removeItem(at: snap) }
                            if let partial = try? await DictationModel.shared.transcribePartial(snap, hints: hints),
                               !partial.isEmpty,
                               !Task.isCancelled {
                                await MainActor.run { [weak self] in
                                    guard let self, case .listening = self.hudPhase else { return }
                                    self.partialTranscript = partial
                                    self.hud.repositionIfVisible()
                                }
                            }
                        }
                    }

                    if decision == .finish { break }
                }

                partialTask?.cancel()
                partialTask = nil
                try Task.checkCancellation()

                duckingController.restore()
                playCue(named: "Pop")
                hudPhase = .transcribing
                hud.repositionIfVisible()

                finish = try await capture.finishDetailed()
            } catch {
                partialTask?.cancel()
                chunkTask?.cancel()
                await capture.cancel()
                throw error
            }
            defer { try? FileManager.default.removeItem(at: finish.wavURL) }

            do {
                let rawTranscript: String
                if chunkTask != nil || finish.chunkedRemainingSamples != nil {
                    var parts = try await chunkTask?.value ?? []
                    if let rem = finish.chunkedRemainingSamples, !rem.isEmpty {
                        let tail = try await DictationModel.shared.transcribeSamples(rem, hints: hints)
                        if !tail.isEmpty { parts.append(tail) }
                    }
                    rawTranscript = CohereChunkJoiner.join(parts)
                } else if let samples = finish.samples {
                    let fromSamples = try await DictationModel.shared.transcribeSamples(samples, hints: hints)
                    if !fromSamples.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        rawTranscript = fromSamples
                    } else {
                        rawTranscript = try await DictationModel.shared.transcribe(finish.wavURL, hints: hints)
                    }
                } else {
                    rawTranscript = try await DictationModel.shared.transcribe(finish.wavURL, hints: hints)
                }

                try Task.checkCancellation()
                let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    dismissHUD()
                    return
                }
                await deliverText(trimmed, targetProbe: targetProbe)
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
                    showTransientPhase(.failed(error.localizedDescription, saved?.id), dismissAfterSeconds: 6)
                } else {
                    dismissHUD()
                }
            }
        } catch is CancellationError {
            dismissHUD()
        } catch {
            hotKeyController?.resetSessionState()
            showTransientPhase(.failed(error.localizedDescription, nil), dismissAfterSeconds: 4)
        }
    }

    private func deliverText(
        _ rawText: String,
        targetProbe: MacPasteTransactionController.FocusedTargetProbe
    ) async {
        let initialSnapshot = targetProbe.snapshot
        let formatted = DictationBoundarySpacing.format(
            insertion: rawText,
            precedingCharacter: initialSnapshot?.precedingCharacter,
            followingCharacter: initialSnapshot?.followingCharacter
        ) ?? rawText

        refreshAccessibilityStatus()
        guard accessibilityGranted else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(formatted, forType: .string)
            showTransientPhase(.needsAccessibility(copiedToClipboard: true), dismissAfterSeconds: 6)
            return
        }

        let liveProbe = await MacPasteTransactionController.probeFocusedTargetAsync()
        if liveProbe.assessment.isCertainlyNotEditable {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(formatted, forType: .string)
            showTransientPhase(.failed("No text field focused \u{00B7} Copied", nil), dismissAfterSeconds: 5)
            return
        }

        let deliveryText: String
        if let liveSnapshot = liveProbe.snapshot {
            deliveryText = DictationBoundarySpacing.format(
                insertion: rawText,
                precedingCharacter: liveSnapshot.precedingCharacter,
                followingCharacter: liveSnapshot.followingCharacter
            ) ?? rawText
        } else {
            deliveryText = formatted
        }

        let outcome = await MacPasteTransactionController.shared.paste(deliveryText)
        switch outcome {
        case .restored, .abandonedConflict:
            if let element = liveProbe.element,
               let role = liveProbe.role,
               let before = liveProbe.verificationBefore {
                let verdict = await MacPasteTransactionController.verifyPasteAsync(
                    element: element,
                    role: role,
                    before: before
                )
                if verdict == .notLanded {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(deliveryText, forType: .string)
                    showTransientPhase(.failed("Couldn't insert \u{00B7} Copied", nil), dismissAfterSeconds: 6)
                    return
                }
            }
            dismissHUD()
            if let element = liveProbe.element ?? initialSnapshot?.element,
               liveProbe.pid > 0,
               let updatedBaseline = await SystemDictationCorrectionWatcher.readValueAsync(from: element) {
                correctionWatcher.watch(
                    targetPID: liveProbe.pid,
                    element: element,
                    baselineValue: updatedBaseline
                ) { [weak self] suggestion in
                    self?.showTransientPhase(.vocabularySuggestion(suggestion), dismissAfterSeconds: 7)
                }
            }
        case .failedChord:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(deliveryText, forType: .string)
            showTransientPhase(.failed("Copied to clipboard", nil), dismissAfterSeconds: 4)
        }
    }

    private func cancelActiveCapture(hideHUD: Bool) {
        sessionTask?.cancel()
        sessionTask = nil
        finishRequested = false
        duckingController.restore()
        if hideHUD {
            dismissHUD()
        }
    }

    private func showTransientPhase(_ phase: HUDPhase, dismissAfterSeconds: Int) {
        hudDismissTask?.cancel()
        hudPhase = phase
        hud.show(controller: self)
        hudDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(dismissAfterSeconds))
            guard !Task.isCancelled else { return }
            self?.dismissHUD()
        }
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
