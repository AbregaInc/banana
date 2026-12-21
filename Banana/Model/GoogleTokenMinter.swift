import Foundation

enum GoogleTokenMinter {
    private static let endpoint = URL(string: "https://oauth2.googleapis.com/token")!

    struct MintedToken: Equatable, Sendable {
        var accessToken: String
        var expiresAt: Date
        var idToken: String? = nil
        var scopes: Set<String>? = nil
    }

    enum MintError: LocalizedError {
        case credentialRejected(reason: String?)
        case transport(String)

        var errorDescription: String? {
            switch self {
            case .credentialRejected(let reason):
                return GoogleTokenMinter.reconnectGuidance(for: reason)
            case .transport(let message):
                return message
            }
        }
    }

    static func reconnectGuidance(for reason: String?) -> String {
        let normalized = reason?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if normalized.contains("revoked") {
            return "Google access was revoked. Reconnect this account to resume calendar sync."
        }
        if normalized.contains("expired") {
            return "Your Google sign-in expired. Reconnect this account to resume calendar sync."
        }
        if normalized.contains("invalid_grant") {
            return "Your Google sign-in expired or was revoked. Reconnect this account to resume calendar sync."
        }
        if normalized.contains("unauthorized_client") || normalized.contains("invalid_client") {
            return "Google rejected this app\u{2019}s sign-in. Reconnect this account to try again."
        }
        if normalized.contains("access_denied") || normalized.contains("insufficient_scope") || normalized.contains("permission") {
            return "Banana needs Google Calendar permission again. Reconnect this account to grant access."
        }
        return "Google signed this account out. Reconnect it to resume calendar sync."
    }

    static func mint(refreshToken: String, clientID: String, session: URLSession = .shared) async throws -> MintedToken {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = refreshBody(refreshToken: refreshToken, clientID: clientID)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw MintError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MintError.transport("Unexpected response from Google.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let oauth = OAuthError.parse(data)
            if Self.isCredentialRejection(status: http.statusCode, error: oauth?.error) {
                throw MintError.credentialRejected(reason: oauth?.summary)
            }
            throw MintError.transport(
                "Google returned \(http.statusCode) refreshing this account"
                    + (oauth?.summary.map { ": \($0)" } ?? "."))
        }
        guard let token = token(from: data, now: Date()) else {
            throw MintError.transport("Couldn’t read Google’s token response.")
        }
        return token
    }

    static func refreshBody(refreshToken: String, clientID: String) -> Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: allowed)! }
        return Data("client_id=\(encode(clientID))&refresh_token=\(encode(refreshToken))&grant_type=refresh_token".utf8)
    }

    static func token(from data: Data, now: Date) -> MintedToken? {
        guard let decoded = try? JSONDecoder().decode(RefreshResponse.self, from: data),
              !decoded.access_token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              decoded.expires_in > 0 else { return nil }
        let values = decoded.scope?.split(whereSeparator: \.isWhitespace).map(String.init) ?? []
        return MintedToken(
            accessToken: decoded.access_token,
            expiresAt: now.addingTimeInterval(TimeInterval(max(0, decoded.expires_in - 60))),
            idToken: decoded.id_token, scopes: values.isEmpty ? nil : Set(values))
    }

    static func isCredentialRejection(status: Int, error: String?) -> Bool {
        switch error {
        case "invalid_grant", "unauthorized_client", "invalid_client":
            return true
        case .some:
            return false
        case nil:
            return status == 401
        }
    }

    struct OAuthError: Decodable, Equatable {
        let error: String
        let error_description: String?

        var summary: String? {
            error_description.map { "\(error): \($0)" } ?? error
        }

        static func parse(_ data: Data) -> OAuthError? {
            try? JSONDecoder().decode(OAuthError.self, from: data)
        }
    }

    private struct RefreshResponse: Decodable {
        let access_token: String
        let expires_in: Int
        let id_token: String?
        let scope: String?
    }
}
