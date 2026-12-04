#if !BANANA_PUBLIC
import Foundation
import CryptoKit

struct MailJournal: Sendable {
    var line: @Sendable (_ event: MailJournalEvent, _ fields: [MailJournalField]) -> Void
    var begin: @Sendable (_ name: StaticString) -> MailSignpost

    static let silent = MailJournal(line: { _, _ in }, begin: { _ in MailSignpost(end: {}) })
}

enum MailJournalEvent: String, Sendable {
    case activate, sync, syncQuiet, quota, reconcile, outbox, send, prepare, index, store
    case search, wake, bg, ui
}

enum MailJournalField: Sendable {
    case count(StaticString, Int)
    case ms(StaticString, Double)
    case flag(StaticString, Bool)
    case account(Int)
    case id(StaticString, MailJournalID)
    case code(StaticString, any MailJournalCode)
}

protocol MailJournalCode: RawRepresentable, Sendable where RawValue == String {}

struct MailJournalID: Sendable, Equatable, CustomStringConvertible {
    let text: String

    init(salt: Data, account: String, id: String) {
        var input = salt
        input.append(contentsOf: Array("|".utf8))
        input.append(contentsOf: Array(account.utf8))
        input.append(contentsOf: Array("|".utf8))
        input.append(contentsOf: Array(id.utf8))
        let digest = SHA256.hash(data: input)
        text = String(digest.map { String(format: "%02x", $0) }.joined().prefix(10))
    }

    var description: String { text }
}

struct MailSignpost: Sendable {
    let end: @Sendable () -> Void
}

#endif
