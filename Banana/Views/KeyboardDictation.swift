#if BANANA_FEATURE_VOICE
#if os(iOS)
import SwiftUI
import UIKit
import AVFAudio

@MainActor
final class KeyboardDictation: NSObject {
    static let shared = KeyboardDictation()
    private weak var field: (UIView & UITextInput)?
    private var controls: UIView?
    private var originalAccessory: UIView?
    private let voice = VoiceSession()
    private let correctionTracker = InAppDictationCorrectionTracker()
    private var observing = false
    private var prewarm: Task<Void, Never>?
    private var lastPressure: ContinuousClock.Instant?
    private var lastAttempt: ContinuousClock.Instant?

    func observe() {
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        for event in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            center.addObserver(self, selector: #selector(began), name: event, object: nil)
        }
        for event in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            center.addObserver(self, selector: #selector(ended), name: event, object: nil)
        }
        for event in [UITextField.textDidChangeNotification, UITextView.textDidChangeNotification] {
            center.addObserver(self, selector: #selector(changed), name: event, object: nil)
        }
        center.addObserver(self, selector: #selector(refresh), name: UIResponder.keyboardDidShowNotification, object: nil)
        center.addObserver(self, selector: #selector(cancelPrewarm), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(unload), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    private func prepareDictationUpgrade() {
        #if !targetEnvironment(simulator) && !STRESS_DEVICE_AUDIT
        guard prewarm == nil, !VoiceSession.inUse,
              lastAttempt.map({ $0.duration(to: .now) >= .seconds(60) }) ?? true else { return }
        prewarm = Task(priority: .utility) {
            defer { prewarm = nil }
            do {
                try await Task.sleep(for: .seconds(1))
                guard field?.isFirstResponder == true, !VoiceSession.inUse, !Task.isCancelled,
                      DictationResidency.canPrewarm(
                        active: UIApplication.shared.applicationState == .active,
                        authorized: AVAudioApplication.shared.recordPermission == .granted,
                        lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                        thermal: ProcessInfo.processInfo.thermalState,
                        availableMB: MemoryLog.availableMB(), lastPressure: lastPressure) else { return }
                lastAttempt = .now
                try await DictationModel.shared.prepareUpgradeIfNeeded()
            } catch {}
        }
        #endif
    }

    @objc private func cancelPrewarm() {
        prewarm?.cancel()
        correctionTracker.cancel()
    }

    @objc private func unload() {
        lastPressure = .now
        cancelPrewarm()
        Task { await DictationModel.shared.unload() }
    }

    @objc private func began(_ notification: Notification) {
        guard let input = notification.object as? (UIView & UITextInput), input !== field else { return }
        detach()
        guard DictationInsertion.accepts(input) else { return }
        if let accessory = input.inputAccessoryView {
            guard accessory.bounds.height == 0, accessory.intrinsicContentSize.height <= 0 else { return }
            originalAccessory = accessory
        }
        field = input
        prepareDictationUpgrade()
        let bar = UIHostingConfiguration {
            VoiceControls(voice: self.voice, start: self.dictate, dismissKeyboard: {
                self.field?.resignFirstResponder()
            })
            .padding(.horizontal, 12)
            .background(.regularMaterial)
        }.margins(.all, 0).makeContentView()
        bar.frame = CGRect(x: 0, y: 0, width: input.window?.bounds.width ?? 320, height: 48)
        bar.autoresizingMask = [.flexibleWidth]
        controls = bar
        setAccessory(bar, for: input)
        input.reloadInputViews()
    }

    @objc private func refresh() {
        guard let field, field.isFirstResponder, let controls, controls.window == nil,
              field.inputAccessoryView !== controls, (field.inputAccessoryView?.bounds.height ?? 0) == 0 else { return }
        setAccessory(controls, for: field)
        field.reloadInputViews()
    }

    private func canTrack(_ input: UIView & UITextInput) -> Bool {
        DictationInsertion.canTrack(input, current: field, active: UIApplication.shared.applicationState == .active)
    }

    @objc private func changed(_ notification: Notification) {
        guard let input = notification.object as? (UIView & UITextInput), input === field,
              correctionTracker.isTracking else { return }
        guard canTrack(input),
              let all = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument),
              let fullText = input.text(in: all) else {
            correctionTracker.cancel()
            return
        }
        correctionTracker.textDidChange(to: fullText)
    }

    @objc private func ended(_ notification: Notification) {
        if notification.object as? UIView === field { detach() }
    }

    private func detach() {
        correctionTracker.cancel()
        voice.cancel()
        if let field, field.inputAccessoryView === controls {
            setAccessory(originalAccessory, for: field)
        }
        field = nil
        controls = nil
        originalAccessory = nil
    }

    private func setAccessory(_ bar: UIView?, for input: UIView) {
        if let text = input as? UITextView { text.inputAccessoryView = bar }
        if let text = input as? UITextField { text.inputAccessoryView = bar }
    }

    private func dictate() {
        guard let field, canTrack(field), let insertion = DictationInsertion(field) else { return }
        correctionTracker.cancel()
        let contextHints = extractContextHints(from: field)
        voice.startInserting(hints: contextHints) { [weak self, weak field] text, placement in
            guard let self, let field, field === self.field, field.isFirstResponder,
                  UIApplication.shared.applicationState == .active else { throw VoiceFailure.interrupted }
            let target = placement == .original ? insertion : try insertion.atCursor(in: field)
            let updated = try target.apply(text, to: field)
            guard self.canTrack(field) else { return }
            self.correctionTracker.recordInsertion(updated)
        }
    }

    private func extractContextHints(from field: UITextInput) -> [String] {
        let anchor = field.selectedTextRange?.end ?? field.endOfDocument
        let tailStart = field.position(from: anchor, offset: -2_000) ?? field.beginningOfDocument
        if let range = field.textRange(from: tailStart, to: anchor),
           let text = field.text(in: range),
           !text.isEmpty {
            return VoiceVocabulary.extractContextHints(from: text)
        }
        let headEnd = field.position(from: field.beginningOfDocument, offset: 2_000) ?? field.endOfDocument
        guard let fallbackRange = field.textRange(from: field.beginningOfDocument, to: headEnd),
              let fallbackText = field.text(in: fallbackRange),
              !fallbackText.isEmpty else {
            return []
        }
        return VoiceVocabulary.extractContextHints(from: fallbackText)
    }
}
#endif
#endif
