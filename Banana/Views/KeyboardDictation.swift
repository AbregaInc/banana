#if BANANA_FEATURE_VOICE
#if os(iOS)
import SwiftUI
import UIKit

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
        center.addObserver(self, selector: #selector(unload), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    @objc private func unload() {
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

    @objc private func changed(_ notification: Notification) {
        guard let input = notification.object as? (UIView & UITextInput),
              input === field,
              let all = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument),
              let fullText = input.text(in: all) else { return }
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
        guard let field, let insertion = DictationInsertion(field) else { return }
        correctionTracker.cancel()
        let contextHints = extractContextHints(from: field)
        voice.start(hints: contextHints) { [weak self, weak field] text in
            guard let self, let field, field.isFirstResponder else { throw VoiceFailure.changed }
            try insertion.apply(text, to: field)
            if let all = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument),
               let updated = field.text(in: all) {
                self.correctionTracker.recordInsertion(updated)
            }
            return nil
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
