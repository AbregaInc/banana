#if !BANANA_PUBLIC
import Foundation

enum MailID {
    static let listCount = "mail.list.count"
    static let syncProgress = "mail.sync.progress"
    static let syncFraction = "mail.sync.fraction"
    static let list = "mail.list"
    static let listStatus = "mail.list.status"
    static let listRetry = "mail.list.retry"
    static let searchOffline = "mail.search.offline"

    static func row(_ key: String) -> String {
        list + ".row." + key
    }
}

#endif
