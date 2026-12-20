#if !BANANA_PUBLIC
import Foundation

enum MailTextInk: Equatable, Sendable {
    case message, quiet

    static func of(_ kind: MailTextBlock.Kind, secondary: Bool) -> MailTextInk {
        if secondary { return .quiet }
        switch kind {
        case .quote, .fineprint: return .quiet
        default: return .message
        }
    }
}
#endif
