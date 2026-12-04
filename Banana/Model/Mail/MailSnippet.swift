#if !BANANA_PUBLIC
import Foundation
import SwiftSoup

enum MailSnippet {
    static func display(_ value: String) -> String {
        guard value.contains("&") else { return value }
        return MailHeaderText.display((try? Entities.unescape(string: value, strict: true)) ?? value)
    }
}
#endif
