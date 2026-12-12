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
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VoiceFailure.empty }
        let before = original[..<range.lowerBound].last
        let after = original[range.upperBound...].first
        let prefix = Self.space(between: before, and: trimmed.first)
        let suffix = Self.space(between: trimmed.last, and: after)
        input.insertText(prefix + trimmed + suffix)
    }

    private static func space(between left: Character?, and right: Character?) -> String {
        guard let left, let right, !left.isWhitespace, !right.isWhitespace,
              !"([{«“‘/@".contains(left), !".,!?;:)]}»”’/".contains(right),
              !left.isIdeographic, !right.isIdeographic else { return "" }
        return " "
    }
}

private extension Character {
    var isIdeographic: Bool {
        unicodeScalars.contains { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) ||
            (0x3000...0x303F).contains($0.value) || (0xFF01...0xFF60).contains($0.value) }
    }
}
#endif
