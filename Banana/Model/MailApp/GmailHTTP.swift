#if !BANANA_PUBLIC
import Foundation

final class GmailHTTP: GmailAPI, GmailDraftAPI, @unchecked Sendable {
    final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    struct Reply: Sendable {
        let data: Data
        var overnightRevision: String? = nil
    }
    typealias CloudTransport = @Sendable ([String], String, [URLQueryItem], String, Data?) async throws -> Reply
    typealias DraftTransport = @Sendable (String, Data) async throws -> Data
    typealias PartTransport = @Sendable (String, String, String, Data) async throws -> Void
    private let partTransport: PartTransport?
    private let draftTransport: DraftTransport?
    private let cloudTransport: CloudTransport?
    private let session: URLSession
    private let allowed: @Sendable () -> Bool
    private let maximumBytes: Int

    init(configuration: URLSessionConfiguration = .ephemeral, maximumBytes: Int = 40 * 1024 * 1024,
         cloudTransport: CloudTransport? = nil, draftTransport: DraftTransport? = nil, partTransport: PartTransport? = nil, networkAllowed: @escaping @Sendable () -> Bool) {
        precondition(maximumBytes > 0)
        let config = configuration.copy() as! URLSessionConfiguration
        config.urlCache = nil; config.urlCredentialStorage = nil; config.httpCookieStorage = nil
        config.httpShouldSetCookies = false; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false; config.httpMaximumConnectionsPerHost = 4
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        allowed = networkAllowed; self.maximumBytes = maximumBytes; self.cloudTransport = cloudTransport; self.draftTransport = draftTransport; self.partTransport = partTransport
    }
    deinit { session.invalidateAndCancel() }

    func profile(token: String) async throws -> GmailProfile { try await get(["profile"], token: token) }
    func sendAs(token: String) async throws -> [GmailSendAs] {
        let list: GmailSendAsList = try await get(["settings", "sendAs"], token: token)
        return list.sendAs ?? []
    }
    func labels(token: String) async throws -> [GmailLabel] {
        let list: GmailLabelList = try await get(["labels"], token: token)
        guard let labels = list.labels else { throw GmailError.malformed }
        return labels
    }
    func listMessages(token: String, labelIDs: [String], query: String?, includeSpamTrash: Bool,
                      pageToken: String?, maxResults: Int) async throws -> GmailIDPage {
        guard (1...500).contains(maxResults) else { throw GmailError.refused(.invalidArgument) }
        var queryItems = labelIDs.map { URLQueryItem(name: "labelIds", value: $0) }
        queryItems += [.init(name: "maxResults", value: String(maxResults)),
                       .init(name: "includeSpamTrash", value: String(includeSpamTrash))]
        if let query { queryItems.append(.init(name: "q", value: query)) }
        if let pageToken { queryItems.append(.init(name: "pageToken", value: pageToken)) }
        return try await get(["messages"], token: token, query: queryItems)
    }
    func history(token: String, start: String, pageToken: String?, maxResults: Int) async throws -> GmailHistoryPage {
        guard (1...500).contains(maxResults), GmailNumber.unsigned(start) != nil else { throw GmailError.refused(.invalidArgument) }
        var query: [URLQueryItem] = [.init(name: "startHistoryId", value: start), .init(name: "maxResults", value: String(maxResults))]
        if let pageToken { query.append(.init(name: "pageToken", value: pageToken)) }
        return try await get(["history"], token: token, query: query)
    }
    func message(token: String, id: String, format: GmailFormat) async throws -> GmailMessage {
        let read: GmailReadMessage = try await get(["messages", id], token: token, query: formatQuery(format))
        return read.value
    }
    func thread(token: String, id: String, format: GmailFormat) async throws -> GmailThread {
        let read: GmailReadThread = try await get(["threads", id], token: token, query: formatQuery(format))
        return read.value
    }
    func attachment(token: String, messageID: String, attachmentID: String) async throws -> GmailPartBody {
        try await get(["messages", messageID, "attachments", attachmentID], token: token)
    }
    private func formatQuery(_ format: GmailFormat) -> [URLQueryItem] {
        var result = [URLQueryItem(name: "format", value: format.apiValue)]
        if format == .header {
            for name in ["From", "To", "Cc", "Bcc", "Subject", "Date", "Received", "Message-ID", "In-Reply-To",
                         "References", "List-ID", "List-Unsubscribe", "List-Unsubscribe-Post", "Authentication-Results", "DKIM-Signature"] {
                result.append(.init(name: "metadataHeaders", value: name))
            }
        }
        return result
    }
    func modify(token: String, id: String, add: [String], remove: [String]) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["addLabelIds": add, "removeLabelIds": remove])
        _ = try await send(["messages", id, "modify"], token: token, method: "POST", body: body)
    }
    func trash(token: String, id: String) async throws {
        _ = try await send(["messages", id, "trash"], token: token, method: "POST")
    }
    func untrash(token: String, id: String) async throws {
        _ = try await send(["messages", id, "untrash"], token: token, method: "POST")
    }
    func createLabel(token: String, name: String) async throws -> GmailLabel {
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "labelListVisibility": "labelHide",
                                                               "messageListVisibility": "hide"], options: .sortedKeys)
        let data = try await send(["labels"], token: token, method: "POST", body: body).data
        guard let label = try? JSONDecoder().decode(GmailLabel.self, from: data), label.id?.isEmpty == false,
              label.name == name else { throw GmailError.malformed }
        return label
    }

    func drafts(token: String, pageToken: String?) async throws -> GmailDraftPage {
        var query = [URLQueryItem(name: "maxResults", value: "100")]
        if let pageToken { query.append(.init(name: "pageToken", value: pageToken)) }
        return try await get(["drafts"], token: token, query: query)
    }
    func draft(token: String, id: String) async throws -> GmailDraftValue {
        let reply = try await send(["drafts", id], token: token, query: [.init(name: "format", value: "full")])
        guard var draft = try? JSONDecoder().decode(GmailDraftValue.self, from: reply.data), draft.id == id else {
            throw GmailError.malformed
        }
        if let revision = reply.overnightRevision, !revision.isEmpty, revision == draft.message.id {
            draft.confirmedOvernight = true
        }
        return draft
    }
    func uploadDraftPart(token: String, operationID: String, hash: String, data: Data) async throws {
        try Task.checkCancellation()
        guard allowed(), let partTransport else { throw GmailError.networkDisabled }
        guard data.count <= 1024 * 1024, UUID(uuidString: operationID) != nil,
              hash.count == 64, hash.allSatisfy({ $0.isASCII && ("0123456789abcdef".contains($0)) }) else { throw GmailError.refused(.invalidArgument) }
        try await partTransport(token, operationID, hash, data)
        try Task.checkCancellation()
        guard allowed() else { throw GmailError.networkDisabled }
    }
    func mutateDraft(token: String, request: GmailDraftMutation) async throws -> Data {
        try Task.checkCancellation()
        guard allowed(), let draftTransport else { throw GmailError.networkDisabled }
        let body = try JSONEncoder().encode(request)
        guard body.count <= 520 * 1024 else { throw GmailDraftValidationFailure.requestTooLarge }
        let result = try await draftTransport(token, body)
        try Task.checkCancellation()
        guard allowed() else { throw GmailError.networkDisabled }
        guard result.count <= maximumBytes else { throw GmailError.responseTooLarge }
        return result
    }

    private func get<T: Decodable>(_ path: [String], token: String, query: [URLQueryItem] = []) async throws -> T {
        let data = try await send(path, token: token, query: query).data
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw GmailError.malformed }
    }

    static func request(_ path: [String], token: String, query: [URLQueryItem] = [],
                        method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard !token.isEmpty, !token.hasPrefix("banana-mail:"), !path.isEmpty, path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw GmailError.refused(.invalidArgument)
        }
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var url = URLComponents(string: "https://gmail.googleapis.com")!
        url.percentEncodedPath = "/gmail/v1/users/me/" + path.map { $0.addingPercentEncoding(withAllowedCharacters: unreserved)! }.joined(separator: "/")
        if !query.isEmpty { url.queryItems = query; url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") }
        var request = URLRequest(url: url.url!)
        request.httpMethod = method; request.httpBody = body
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("Banana-Mail gzip", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    private func send(_ path: [String], token: String, query: [URLQueryItem] = [],
                      method: String = "GET", body: Data? = nil) async throws -> Reply {
        try Task.checkCancellation()
        guard allowed() else { throw GmailError.networkDisabled }
        if let cloudTransport {
            let reply = try await cloudTransport(path, token, query, method, body)
            guard reply.data.count <= maximumBytes else { throw GmailError.responseTooLarge }
            try Task.checkCancellation()
            guard allowed() else { throw GmailError.networkDisabled }
            return reply
        }
        let request = try Self.request(path, token: token, query: query, method: method, body: body)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw GmailError.malformed }
            let cap = (200..<300).contains(http.statusCode) ? maximumBytes : min(maximumBytes, 64 * 1024)
            guard response.expectedContentLength <= Int64(cap) else { throw GmailError.responseTooLarge }
            var data = Data(); data.reserveCapacity(min(cap, max(0, Int(response.expectedContentLength))))
            for try await byte in bytes {
                if data.count % 4096 == 0 {
                    try Task.checkCancellation()
                    guard allowed() else { throw GmailError.networkDisabled }
                }
                guard data.count < cap else { throw GmailError.responseTooLarge }
                data.append(byte)
            }
            guard (200..<300).contains(http.statusCode) else {
                let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                throw GmailHTTPRules.failure(status: http.statusCode, data: data, retryAfter: retry)
            }
            return Reply(data: data)
        } catch let error as GmailError { throw error }
        catch { throw GmailHTTPRules.transport(error) }
    }
}

#endif
