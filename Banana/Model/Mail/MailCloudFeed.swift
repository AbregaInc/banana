#if !BANANA_PUBLIC
import Foundation

struct MailCloudFeedPage: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Sendable {
        var id: String
        var thread: String?
        var history: String
        var date: Int64?
        var labels: [String]?
        var deleted: Bool?
        var content: Bool? = nil
        var text: Bool? = nil
    }
    var epoch: String
    var cursor: String
    var more: Bool
    var complete: Bool
    var entries: [Entry]
    var head: Bool? = nil
}

enum MailCloudFeedError: Error, Equatable, Sendable {
    case unavailable
    case expired
}

enum MailCloudContent: Equatable, Sendable {
    case message(GmailMessage, text: [MailCloudText.Part]? = nil)
    case missing(String)
    case gone(String)
    case later(String)

    var id: String {
        switch self {
        case .message(let m, _): return m.id ?? ""
        case .missing(let id), .gone(let id), .later(let id): return id
        }
    }
}

protocol MailCloudFeedSource: Sendable {
    func page(account: String, after: String?, limit: Int, fresh: Bool) async throws -> MailCloudFeedPage
    func head(account: String, limit: Int) async throws -> MailCloudFeedPage
    func check(account: String, ids: [String]) async throws
    func contents(account: String, ids: [String]) async throws -> [MailCloudContent]
}

extension MailCloudFeedSource {
    func head(account: String, limit: Int) async throws -> MailCloudFeedPage { throw MailCloudFeedError.unavailable }
    func contents(account: String, ids: [String]) async throws -> [MailCloudContent] { throw MailCloudFeedError.unavailable }
}

#endif
