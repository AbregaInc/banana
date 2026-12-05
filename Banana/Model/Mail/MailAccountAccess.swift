#if !BANANA_PUBLIC
import Foundation

@MainActor
protocol MailAccountAccess: AnyObject {
    var connectedAccountIDs: [String] { get }
    func mailGrant(accountID: String) -> MailGrant
    func mailAccessToken(accountID: String) async throws -> MailAccessToken
    func dropMailAccessToken(accountID: String)
    func requestMailAccess(accountID: String) async -> MailAccessOutcome
    func cancelMailTokenRequests()
}

enum MailGrant: Equatable, Sendable {
    case none
    case granted
    case rejected(reason: MailGrantRejection)
}

enum MailGrantRejection: String, Codable, Sendable {
    case invalidGrant, clientRejected, emptyCredential
}

extension MailGrantRejection {
    init(oauthSummary: String?) {
        let code = oauthSummary?
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces) }
        switch code {
        case "invalid_client", "unauthorized_client":
            self = .clientRejected
        default:
            self = .invalidGrant
        }
    }
}

struct MailAccessToken: Equatable, Sendable {
    var value: String
    var scopes: Set<String>?
}

enum MailAccessError: Error, Equatable {
    case unknownAccount
    case notGranted
    case rejected
    case notConfigured
    case transport
    case credentialStorage
}

enum MailAccessOutcome: Equatable, Sendable {
    case granted
    case declined
    case cancelled
    case differentAccount
    case noWindow
    case failed(MailAccessError)
}

enum MailScopes {
    static let gmailModify = "https://www.googleapis.com/auth/gmail.modify"
    static let senderPhotos = ["https://www.googleapis.com/auth/contacts.readonly",
                               "https://www.googleapis.com/auth/contacts.other.readonly"]

    static func parse(_ scopeField: String?) -> Set<String>? {
        guard let scopeField else { return nil }
        let scopes = scopeField.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return scopes.isEmpty ? nil : Set(scopes)
    }
}

#endif
