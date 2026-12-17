#if BANANA_FEATURE_VOICE
#if os(iOS)
import UIKit

@MainActor
struct DictationInsertion: Equatable {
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

    init?(_ input: UIView & UITextInput) {
        guard Self.accepts(input), input.markedTextRange == nil, let selection = input.selectedTextRange,
              let all = input.textRange(from: input.beginningOfDocument, to: input.endOfDocument),
              let original = input.text(in: all) else { return nil }
        self.original = original
        selected = NSRange(location: input.offset(from: input.beginningOfDocument, to: selection.start),
                           length: input.offset(from: selection.start, to: selection.end))
    }

    func apply(_ text: String, to input: UIView & UITextInput) throws {
        guard Self(input) == self, let range = Range(selected, in: original) else { throw VoiceFailure.changed }
        let before = original[..<range.lowerBound].last
        let after = original[range.upperBound...].first
        guard let formatted = DictationBoundarySpacing.format(
            insertion: text,
            precedingCharacter: before,
            followingCharacter: after
        ) else { throw VoiceFailure.empty }
        input.insertText(formatted)
    }
}
#endif
#endif
