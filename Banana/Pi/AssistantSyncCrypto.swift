import CryptoKit
import Foundation
import Security

struct AssistantSyncedMessage: Codable, Equatable, Sendable {
    var id: String
    var role: String
    var text: String
    var timestamp: Double
}

struct AssistantSyncedConversation: Codable, Equatable, Sendable {
    static let maxSyncedMessages = 60
    static let maxSyncedBytes = 150_000

    var syncId: String
    var title: String
    var updatedAt: Double
    var deletedAt: Double?
    var messages: [AssistantSyncedMessage]

    static func normalizedMessages(_ messages: [AssistantSyncedMessage]) -> [AssistantSyncedMessage] {
        var byID: [String: AssistantSyncedMessage] = [:]
        for message in messages where !message.id.isEmpty && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if byID[message.id] == nil {
                byID[message.id] = message
            }
        }
        let sorted = byID.values.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            return lhs.id < rhs.id
        }
        var kept = sorted.count > maxSyncedMessages ? Array(sorted.suffix(maxSyncedMessages)) : sorted
        let encoder = JSONEncoder()
        while kept.count > 1 {
            if let encoded = try? encoder.encode(kept), encoded.count <= maxSyncedBytes {
                break
            }
            kept.removeFirst()
        }
        return kept
    }

    static func merged(local: AssistantSyncedConversation?, incoming: AssistantSyncedConversation) -> (merged: AssistantSyncedConversation, localHadNewerOrExtra: Bool) {
        let incomingMessages = normalizedMessages(incoming.messages)
        guard let local else {
            let effectiveUpdated = max(incoming.updatedAt, incomingMessages.last?.timestamp ?? 0, incoming.deletedAt ?? 0)
            let result = AssistantSyncedConversation(
                syncId: incoming.syncId,
                title: incoming.title,
                updatedAt: effectiveUpdated,
                deletedAt: incoming.deletedAt,
                messages: incoming.deletedAt == nil ? incomingMessages : []
            )
            return (result, false)
        }

        let localDeleted = local.deletedAt
        let incomingDeleted = incoming.deletedAt
        if let localDeleted, let incomingDeleted {
            let effectiveDeleted = max(localDeleted, incomingDeleted)
            let effectiveUpdated = max(local.updatedAt, incoming.updatedAt, effectiveDeleted)
            let localNewer = local.updatedAt > incoming.updatedAt || localDeleted > incomingDeleted
            let title = local.title.isEmpty ? incoming.title : local.title
            return (AssistantSyncedConversation(syncId: local.syncId, title: title, updatedAt: effectiveUpdated, deletedAt: effectiveDeleted, messages: []), localNewer)
        }
        if let localDeleted {
            if localDeleted >= incoming.updatedAt {
                let effectiveUpdated = max(local.updatedAt, localDeleted)
                let title = local.title.isEmpty ? incoming.title : local.title
                return (AssistantSyncedConversation(syncId: local.syncId, title: title, updatedAt: effectiveUpdated, deletedAt: localDeleted, messages: []), true)
            }
            let effectiveUpdated = max(incoming.updatedAt, incomingMessages.last?.timestamp ?? 0)
            let title = incoming.title.isEmpty ? local.title : incoming.title
            return (AssistantSyncedConversation(syncId: incoming.syncId, title: title, updatedAt: effectiveUpdated, deletedAt: nil, messages: incomingMessages), false)
        }
        if let incomingDeleted {
            if incomingDeleted >= local.updatedAt {
                let effectiveUpdated = max(incoming.updatedAt, incomingDeleted)
                let title = incoming.title.isEmpty ? local.title : incoming.title
                return (AssistantSyncedConversation(syncId: local.syncId, title: title, updatedAt: effectiveUpdated, deletedAt: incomingDeleted, messages: []), false)
            }
            let localMessages = normalizedMessages(local.messages)
            let effectiveUpdated = max(local.updatedAt, localMessages.last?.timestamp ?? 0)
            return (AssistantSyncedConversation(syncId: local.syncId, title: local.title, updatedAt: effectiveUpdated, deletedAt: nil, messages: localMessages), true)
        }

        let localMessages = normalizedMessages(local.messages)
        let incomingIDs = Set(incomingMessages.map(\.id))
        let localHadExtraMessage = localMessages.contains { !incomingIDs.contains($0.id) }
        let mergedMessages = normalizedMessages(localMessages + incomingMessages)
        let preferredTitle: String = {
            if local.updatedAt >= incoming.updatedAt {
                return local.title.isEmpty ? incoming.title : local.title
            }
            return incoming.title.isEmpty ? local.title : incoming.title
        }()
        let effectiveUpdated = max(local.updatedAt, incoming.updatedAt, mergedMessages.last?.timestamp ?? 0)
        let merged = AssistantSyncedConversation(
            syncId: local.syncId,
            title: preferredTitle,
            updatedAt: effectiveUpdated,
            deletedAt: nil,
            messages: mergedMessages
        )
        let localHadNewerEdit = local.updatedAt > incoming.updatedAt
            && (mergedMessages != incomingMessages || preferredTitle != incoming.title)
        return (merged, localHadExtraMessage || localHadNewerEdit)
    }
}

struct AssistantSyncEnvelope: Codable, Equatable, Sendable {
    var v: Int
    var kid: String
    var sealed: String
    var updatedAt: Int64
}

/// End-to-end encryption for synced Pi Durable assistant conversations (`assistant.conversation`).
/// Symmetric keys live solely in iCloud Keychain (or test-injected memory) so the server never sees conversation text.
final class AssistantSyncCrypto: @unchecked Sendable {
    enum OpenResult: Equatable, Sendable {
        case ok(AssistantSyncedConversation)
        case missingKey
        case invalid
    }

    static let shared = AssistantSyncCrypto()

    private static let service = "com.bananatheapp.assistant-sync"
    private static let accountPrefix = "assistant-sync-key-v1:"

    private let lock = NSLock()
    private let keychainBacked: Bool
    private var keys: [String: SymmetricKey] = [:]

    private init() {
        self.keychainBacked = true
    }

    init(key: SymmetricKey) {
        self.keychainBacked = false
        let kid = Self.keyID(for: key)
        self.keys = [kid: key]
    }

    init(keys: [SymmetricKey]) {
        self.keychainBacked = false
        var map: [String: SymmetricKey] = [:]
        for key in keys {
            map[Self.keyID(for: key)] = key
        }
        self.keys = map
    }

    #if DEBUG
    func registerTestKey(_ key: SymmetricKey) {
        guard !keychainBacked else { return }
        lock.withLock {
            keys[Self.keyID(for: key)] = key
        }
    }
    #endif

    func canSeal() -> Bool {
        lock.withLock {
            primaryKeyLocked() != nil
        }
    }

    func seal(_ conversation: AssistantSyncedConversation) -> AssistantSyncEnvelope? {
        guard !conversation.syncId.isEmpty else { return nil }
        guard let (kid, key) = lock.withLock({ primaryKeyLocked() }) else { return nil }
        guard let payload = try? JSONEncoder().encode(conversation),
              let box = try? ChaChaPoly.seal(payload, using: key, authenticating: Self.aad(recordID: conversation.syncId, keyID: kid)) else {
            return nil
        }
        return AssistantSyncEnvelope(
            v: 1,
            kid: kid,
            sealed: box.combined.base64EncodedString(),
            updatedAt: Int64(conversation.updatedAt.rounded())
        )
    }

    func open(_ envelope: AssistantSyncEnvelope, recordID: String) -> OpenResult {
        guard envelope.v == 1,
              !envelope.kid.isEmpty,
              !recordID.isEmpty,
              let combined = Data(base64Encoded: envelope.sealed),
              let box = try? ChaChaPoly.SealedBox(combined: combined) else {
            return .invalid
        }
        guard let key = lock.withLock({ keyLocked(for: envelope.kid) }) else {
            return .missingKey
        }
        guard let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: Self.aad(recordID: recordID, keyID: envelope.kid)),
              let decoded = try? JSONDecoder().decode(AssistantSyncedConversation.self, from: plaintext),
              decoded.syncId == recordID else {
            return .invalid
        }
        return .ok(decoded)
    }

    private func primaryKeyLocked() -> (kid: String, key: SymmetricKey)? {
        if let kid = keys.keys.min(), let key = keys[kid] {
            return (kid, key)
        }
        guard keychainBacked else { return nil }
        reloadKeychainLocked()
        if let kid = keys.keys.min(), let key = keys[kid] {
            return (kid, key)
        }
        guard let generated = createAndStoreKeychainKeyLocked() else { return nil }
        return generated
    }

    private func keyLocked(for kid: String) -> SymmetricKey? {
        if let existing = keys[kid] { return existing }
        guard keychainBacked else { return nil }
        reloadKeychainLocked()
        return keys[kid]
    }

    private func reloadKeychainLocked() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return }
        let items: [Data]
        if let array = result as? [Data] {
            items = array
        } else if let single = result as? Data {
            items = [single]
        } else {
            items = []
        }
        for data in items where data.count == 32 {
            let key = SymmetricKey(data: data)
            keys[Self.keyID(for: key)] = key
        }
    }

    private func createAndStoreKeychainKeyLocked() -> (kid: String, key: SymmetricKey)? {
        let key = SymmetricKey(size: .bits256)
        let kid = Self.keyID(for: key)
        let data = key.withUnsafeBytes { Data($0) }
        let insertion: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.accountPrefix + kid,
            kSecAttrSynchronizable as String: true,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(insertion as CFDictionary, nil)
        if status == errSecSuccess {
            keys[kid] = key
            return (kid, key)
        }
        if status == errSecDuplicateItem {
            reloadKeychainLocked()
            if let existingKid = keys.keys.min(), let existingKey = keys[existingKid] {
                return (existingKid, existingKey)
            }
        }
        return nil
    }

    private static func aad(recordID: String, keyID: String) -> Data {
        Data("banana.assistant.conversation.v1:\(recordID):\(keyID)".utf8)
    }

    static func keyID(for key: SymmetricKey) -> String {
        let digest = key.withUnsafeBytes { SHA256.hash(data: $0) }
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
