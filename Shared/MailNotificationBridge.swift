import Foundation
import Security

enum MailNotificationBridge {
    static let currentPayloadVersion = 1
    static let maxStoredEntries = 40
    static let maxEntryAgeMS: Int64 = 48 * 60 * 60 * 1_000
    static let maxResponseBytes = 2 * 1_024 * 1_024

    struct AuthCredentials: Codable, Equatable, Sendable {
        var host: String
        var session: String
    }

    struct MailAlertTarget: Equatable, Sendable {
        var account: String
        var thread: String?
        var messageID: String?
    }

    struct PrefetchedMailEntry: Codable, Equatable, Sendable {
        var version: Int
        var fetchedAtMS: Int64
        var account: String
        var thread: String?
        var messageID: String
        var contentResponseData: Data
    }

    static func appGroup(in bundle: Bundle = .main) -> String? {
        nonEmptyInfoValue("BananaAppGroup", in: bundle)
    }

    static func authGroup(in bundle: Bundle = .main) -> String? {
        nonEmptyInfoValue("BananaNotificationAuthGroup", in: bundle)
    }

    static func teamID(in bundle: Bundle = .main) -> String? {
        nonEmptyInfoValue("BananaTeamID", in: bundle)
    }

    private static func nonEmptyInfoValue(_ key: String, in bundle: Bundle) -> String? {
        guard let raw = bundle.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else { return nil }
        return trimmed
    }

    static func parseMailAlert(userInfo: [AnyHashable: Any]) -> MailAlertTarget? {
        guard let payload = userInfo["b"] as? [AnyHashable: Any],
              (payload["k"] as? String) == "mail-alert",
              let rawAccount = payload["a"] as? String else { return nil }
        let account = rawAccount.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !account.isEmpty else { return nil }
        let thread = (payload["t"] as? String).flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let messageID = (payload["m"] as? String).flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return MailAlertTarget(account: account, thread: thread, messageID: messageID)
    }

    struct KeychainAuthStore {
        let service: String
        let team: String?
        let account: String

        init(service: String, team: String?, account: String = "mail-prefetch-auth") {
            self.service = service
            self.team = team
            self.account = account
        }

        static func fromBundle(_ bundle: Bundle = .main) -> KeychainAuthStore? {
            guard let service = MailNotificationBridge.authGroup(in: bundle) else { return nil }
            return KeychainAuthStore(service: service, team: MailNotificationBridge.teamID(in: bundle))
        }

        func accessGroupEntry() -> [String: Any] {
            guard let team, !team.isEmpty else { return [:] }
            return [kSecAttrAccessGroup as String: "\(team).\(service)"]
        }

        private var baseQuery: [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: false,
            ].merging(accessGroupEntry()) { own, _ in own }
        }

        func load(copy: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemCopyMatching) -> AuthCredentials? {
            var query = baseQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            guard copy(query as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data,
                  let decoded = try? JSONDecoder().decode(AuthCredentials.self, from: data),
                  !decoded.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !decoded.session.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return decoded
        }

        @discardableResult
        func save(_ credentials: AuthCredentials,
                  update: (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
                  insert: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }) -> Bool {
            let trimmedHost = credentials.host.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSession = credentials.session.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty, !trimmedSession.isEmpty,
                  let data = try? JSONEncoder().encode(AuthCredentials(host: trimmedHost, session: trimmedSession)) else {
                return false
            }
            let query = baseQuery
            let attributes: [String: Any] = [kSecValueData as String: data]
            let status = update(query as CFDictionary, attributes as CFDictionary)
            if status == errSecSuccess { return true }
            guard status == errSecItemNotFound else { return false }
            var insertQuery = query
            insertQuery[kSecValueData as String] = data
            insertQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return insert(insertQuery as CFDictionary) == errSecSuccess
        }

        @discardableResult
        func clear(delete: (CFDictionary) -> OSStatus = SecItemDelete) -> Bool {
            let status = delete(baseQuery as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
    }

    struct PrefetchDropBox: Sendable {
        let directory: URL

        init(directory: URL) {
            self.directory = directory
        }

        static func fromBundle(_ bundle: Bundle = .main, fileManager: FileManager = .default) -> PrefetchDropBox? {
            guard let group = MailNotificationBridge.appGroup(in: bundle),
                  let container = fileManager.containerURL(forSecurityApplicationGroupIdentifier: group) else {
                return nil
            }
            return PrefetchDropBox(directory: container.appending(path: "MailPrefetch", directoryHint: .isDirectory))
        }

        func save(_ entry: PrefetchedMailEntry,
                  nowMS: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
                  fileManager: FileManager = .default) throws {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let safeID = Self.sanitizeIdentifier(entry.messageID)
            let filename = "\(entry.fetchedAtMS)-\(safeID).json"
            let destination = directory.appending(path: filename)
            let data = try JSONEncoder().encode(entry)
            #if os(iOS)
            try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: destination, options: [.atomic])
            #endif
            prune(nowMS: nowMS, fileManager: fileManager)
        }

        func pendingEntries(nowMS: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
                            fileManager: FileManager = .default) -> [(url: URL, entry: PrefetchedMailEntry)] {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return [] }
            let jsonFiles = urls.filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            var entries: [(url: URL, entry: PrefetchedMailEntry)] = []
            for url in jsonFiles {
                guard let data = try? Data(contentsOf: url),
                      let decoded = try? JSONDecoder().decode(PrefetchedMailEntry.self, from: data),
                      decoded.version == MailNotificationBridge.currentPayloadVersion,
                      !decoded.account.isEmpty,
                      !decoded.messageID.isEmpty,
                      !decoded.contentResponseData.isEmpty,
                      nowMS - decoded.fetchedAtMS <= MailNotificationBridge.maxEntryAgeMS else {
                    try? fileManager.removeItem(at: url)
                    continue
                }
                entries.append((url, decoded))
            }
            return entries
        }

        func remove(_ url: URL, fileManager: FileManager = .default) {
            try? fileManager.removeItem(at: url)
        }

        func prune(nowMS: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
                   fileManager: FileManager = .default) {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return }
            let jsonFiles = urls.filter { $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            var kept: [URL] = []
            for url in jsonFiles {
                if let prefix = url.deletingPathExtension().lastPathComponent.split(separator: "-", maxSplits: 1).first,
                   let ts = Int64(prefix),
                   nowMS - ts > MailNotificationBridge.maxEntryAgeMS {
                    try? fileManager.removeItem(at: url)
                    continue
                }
                kept.append(url)
            }
            if kept.count > MailNotificationBridge.maxStoredEntries {
                for stale in kept.prefix(kept.count - MailNotificationBridge.maxStoredEntries) {
                    try? fileManager.removeItem(at: stale)
                }
            }
        }

        static func sanitizeIdentifier(_ value: String) -> String {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
            let cleaned = String(value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.prefix(80))
            return cleaned.isEmpty ? "message" : cleaned
        }
    }

    enum MailPrefetchClient {
        typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

        static func contentRequest(host rawHost: String, session: String, account: String, messageID: String) -> URLRequest? {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty,
                  !host.contains("/"),
                  !host.contains("?"),
                  !host.contains("#"),
                  !host.contains("@"),
                  !session.isEmpty,
                  !account.isEmpty,
                  !messageID.isEmpty else { return nil }
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.path = "/v1/mail/content"
            guard let url = components.url else { return nil }
            let payload: [String: Any] = [
                "email": account.lowercased(),
                "ids": [messageID],
            ]
            guard let body = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
                return nil
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer \(session)", forHTTPHeaderField: "Authorization")
            return request
        }

        @discardableResult
        static func prefetch(target: MailAlertTarget,
                             credentials: AuthCredentials,
                             dropBox: PrefetchDropBox,
                             nowMS: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
                             transport: Transport? = nil) async -> Bool {
            guard let messageID = target.messageID, !messageID.isEmpty,
                  let request = contentRequest(
                      host: credentials.host,
                      session: credentials.session,
                      account: target.account,
                      messageID: messageID
                  ) else {
                return false
            }
            let send: Transport = transport ?? { req in
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 10
                config.timeoutIntervalForResource = 12
                let session = URLSession(configuration: config)
                defer { session.finishTasksAndInvalidate() }
                return try await session.data(for: req)
            }
            do {
                let (data, response) = try await send(request)
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      !data.isEmpty,
                      data.count <= MailNotificationBridge.maxResponseBytes,
                      (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                    return false
                }
                let entry = PrefetchedMailEntry(
                    version: MailNotificationBridge.currentPayloadVersion,
                    fetchedAtMS: nowMS,
                    account: target.account,
                    thread: target.thread,
                    messageID: messageID,
                    contentResponseData: data
                )
                try dropBox.save(entry, nowMS: nowMS)
                return true
            } catch {
                return false
            }
        }
    }
}
