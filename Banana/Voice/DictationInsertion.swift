#if BANANA_FEATURE_VOICE
#if os(iOS)
import UIKit

@MainActor
struct DictationInsertion: Equatable {
    private let editor: ObjectIdentifier
    let original: String
    let selected: NSRange

    static func accepts(_ input: UIView & UITextInput) -> Bool {
        guard input.isSecureTextEntry != true, input.textContentType != .oneTimeCode,
              input.textContentType != .password, input.textContentType != .newPassword,
              input.textContentType != .username, input.textContentType != .creditCardNumber,
              input.textContentType != .creditCardSecurityCode, input.textContentType != .emailAddress,
              input.textContentType != .URL, input.textContentType != .telephoneNumber else { return false }
        switch input.keyboardType ?? .default {
        case .default, .webSearch, .twitter: break
        default: return false
        }
        if let field = input as? UITextField { return field.isEnabled }
        if let view = input as? UITextView { return view.isEditable }
        return false
    }

    static func canTrack(_ input: UIView & UITextInput, current: UIView?, active: Bool) -> Bool {
        active && input === current && input.isFirstResponder && accepts(input) && input.markedTextRange == nil
    }

    init?(_ input: UIView & UITextInput) {
        guard Self.accepts(input), input.markedTextRange == nil, let selection = input.selectedTextRange,
              let all = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument),
              let original = input.text(in: all) else { return nil }
        self.editor = ObjectIdentifier(input)
        self.original = original
        selected = NSRange(location: input.offset(from: input.beginningOfDocument, to: selection.start),
                           length: input.offset(from: selection.start, to: selection.end))
    }

    func atCursor(in input: UIView & UITextInput) throws -> Self {
        guard ObjectIdentifier(input) == editor, Self.accepts(input) else { throw VoiceFailure.interrupted }
        guard let current = Self(input), current.selected.length == 0 else { throw VoiceFailure.changed }
        return current
    }

    @discardableResult
    func apply(_ text: String, to input: UIView & UITextInput) throws -> String {
        guard ObjectIdentifier(input) == editor, Self.accepts(input) else { throw VoiceFailure.interrupted }
        guard let current = Self(input), current.selected == selected, current.original.utf16.elementsEqual(original.utf16),
              let range = Range(selected, in: original) else { throw VoiceFailure.changed }
        let before = original[..<range.lowerBound].last
        let after = original[range.upperBound...].first
        guard let formatted = DictationBoundarySpacing.format(
            insertion: text,
            precedingCharacter: before,
            followingCharacter: after
        ) else { throw VoiceFailure.empty }
        let expected = original.replacingCharacters(in: range, with: formatted)
        input.insertText(formatted)
        guard let updated = Self(input) else { throw VoiceSession.UnverifiedEdit() }
        if updated.original.utf16.elementsEqual(original.utf16) {
            guard updated.selected != selected else { throw VoiceSession.RejectedEdit() }
            guard updated.selected == NSRange(location: selected.location + formatted.utf16.count, length: 0) else {
                throw VoiceSession.UnverifiedEdit()
            }
        }
        guard updated.original.utf16.elementsEqual(expected.utf16) else { throw VoiceSession.UnverifiedEdit() }
        return updated.original
    }
}
#endif
#endif
