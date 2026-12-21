#if !BANANA_PUBLIC
import Foundation

struct MailClaims: OptionSet, Sendable {
    let rawValue: Int
    static let starred = Self(rawValue: 1 << 0)
    static let draft = Self(rawValue: 1 << 1)
    static let bananaLabel = Self(rawValue: 1 << 2)
    static let unfinishedSend = Self(rawValue: 1 << 3)
    static let pendingChange = Self(rawValue: 1 << 4)
    static let question = Self(rawValue: 1 << 5)
    static let keptAfterRemoval = Self(rawValue: 1 << 6)
}

#endif
