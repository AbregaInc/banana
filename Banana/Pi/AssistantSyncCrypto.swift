import CryptoKit
import Foundation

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

final class AssistantSyncCrypto: Sendable {
    enum OpenResult: Equatable, Sendable {
        case ok(AssistantSyncedConversation)
        case missingKey
        case invalid
    }

    static let shared = AssistantSyncCrypto()

    private static let service = "com.bananatheapp.assistant-sync"
    private static let accountPrefix = "assistant-sync-key-v1:"

    private let store: SyncKeyStore

    private init() {
        store = SyncKeyStore(service: Self.service, accountPrefix: Self.accountPrefix)
    }

    convenience init(key: SymmetricKey) { self.init(keys: [key]) }
    init(keys: [SymmetricKey]) { store = SyncKeyStore(keys: keys) }

    func registerTestKey(_ key: SymmetricKey) { store.registerTestKey(key) }
    func canSeal() -> Bool { store.primaryKey() != nil }

    func seal(_ conversation: AssistantSyncedConversation) -> AssistantSyncEnvelope? {
        guard !conversation.syncId.isEmpty else { return nil }
        guard let (kid, key) = store.primaryKey() else { return nil }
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
        guard let key = store.key(for: envelope.kid) else {
            return .missingKey
        }
        guard let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: Self.aad(recordID: recordID, keyID: envelope.kid)),
              let decoded = try? JSONDecoder().decode(AssistantSyncedConversation.self, from: plaintext),
              decoded.syncId == recordID else {
            return .invalid
        }
        return .ok(decoded)
    }

    private static func aad(recordID: String, keyID: String) -> Data {
        Data("banana.assistant.conversation.v1:\(recordID):\(keyID)".utf8)
    }

    static func keyID(for key: SymmetricKey) -> String { SyncKeyStore.keyID(for: key) }
}
