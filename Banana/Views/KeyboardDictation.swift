#if BANANA_FEATURE_VOICE
import SwiftUI
import AVFAudio
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

@MainActor
final class DictationPreparation: NSObject {
    static let shared = DictationPreparation()
    private var observing = false
    private var preparation: Task<Void, Never>?
    private var lastPressure: ContinuousClock.Instant?
    private var lastAttempt: ContinuousClock.Instant?
    #if os(macOS)
    private var pressure: DispatchSourceMemoryPressure?
    #endif

    func observe() {
        #if !targetEnvironment(simulator) && !STRESS_DEVICE_AUDIT
        guard !observing else { return }
        observing = true
        let center = NotificationCenter.default
        #if os(macOS)
        center.addObserver(self, selector: #selector(schedule), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(cancel), name: NSApplication.didResignActiveNotification, object: nil)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.unload() }
        source.activate()
        pressure = source
        #else
        center.addObserver(self, selector: #selector(schedule), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(cancel), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(unload), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #endif
        if active { schedule() }
        #endif
    }

    private var active: Bool {
        #if os(macOS)
        NSApp.isActive
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    private var availableMB: Double? {
        #if os(macOS)
        guard let memory = MacInferenceMemory.current(), memory.isNormalPressure, memory.headroom > memory.reserve else { return nil }
        return Double(memory.headroom - memory.reserve) / 1_048_576
        #else
        MemoryLog.availableMB()
        #endif
    }

    @objc func schedule() {
        guard observing, preparation == nil, !VoiceSession.inUse else { return }
        preparation = Task(priority: .utility) {
            defer { preparation = nil }
            do {
                try await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, DictationResidency.canPrewarm(
                        active: active, authorized: AVAudioApplication.shared.recordPermission == .granted,
                        lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                        thermal: ProcessInfo.processInfo.thermalState,
                        availableMB: availableMB, lastPressure: lastPressure, lastAttempt: lastAttempt,
                        busy: VoiceSession.inUse) else { return }
                lastAttempt = .now
                try await DictationModel.shared.prepareUpgradeIfNeeded()
            } catch {}
        }
    }

    @objc private func cancel() {
        preparation?.cancel()
    }

    @objc private func unload() {
        lastPressure = .now
        cancel()
        Task { await DictationModel.shared.unload() }
    }
}

#if os(iOS)
@MainActor
final class KeyboardDictation: NSObject {
    static let shared = KeyboardDictation()
    private weak var field: (UIView & UITextInput)?
    private var controls: UIView?
    private var originalAccessory: UIView?
    private let voice = VoiceSession()
    private let correctionTracker = InAppDictationCorrectionTracker()
    private var observing = false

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
        center.addObserver(self, selector: #selector(refresh), name: UIContentSizeCategory.didChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(cancelTracking), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(cancelTracking), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        DictationPreparation.shared.observe()
    }

    @objc private func cancelTracking() {
        correctionTracker.cancel()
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
        DictationPreparation.shared.schedule()
        let bar = UIHostingConfiguration {
            VoiceControls(voice: self.voice, start: self.dictate, dismissKeyboard: {
                self.field?.resignFirstResponder()
            })
            .padding(.horizontal, DS.Space.s)
            .background(.bar)
        }.margins(.all, 0).makeContentView()
        bar.frame = CGRect(x: 0, y: 0, width: input.window?.bounds.width ?? 320, height: accessoryHeight(for: input))
        bar.autoresizingMask = [.flexibleWidth]
        controls = bar
        setAccessory(bar, for: input)
        input.reloadInputViews()
    }

    private func accessoryHeight(for input: UIView) -> CGFloat {
        let line = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: input.traitCollection).lineHeight
        return max(DS.Row.controlTarget + DS.Space.xs, ceil(line) + DS.Space.m)
    }

    @objc private func refresh() {
        guard let field, field.isFirstResponder, let controls else { return }
        let height = accessoryHeight(for: field)
        if field.inputAccessoryView === controls {
            guard controls.frame.height != height else { return }
            controls.frame.size.height = height
            field.reloadInputViews()
            return
        }
        guard controls.window == nil, (field.inputAccessoryView?.bounds.height ?? 0) == 0 else { return }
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
