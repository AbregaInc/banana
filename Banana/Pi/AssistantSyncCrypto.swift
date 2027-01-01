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

typealias AssistantSyncEnvelope = SyncSealedEnvelope

final class AssistantSyncCrypto: Sendable {
    typealias OpenResult = SyncEnvelopeOpenResult<AssistantSyncedConversation>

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
        return SyncEnvelopeCodec.seal(
            conversation,
            using: store,
            updatedAt: Int64(conversation.updatedAt.rounded())
        ) { keyID in
            Self.aad(recordID: conversation.syncId, keyID: keyID)
        }
    }

    func open(_ envelope: AssistantSyncEnvelope, recordID: String) -> OpenResult {
        guard !recordID.isEmpty else { return .invalid }
        return SyncEnvelopeCodec.open(
            AssistantSyncedConversation.self,
            envelope: envelope,
            using: store,
            associatedData: { keyID in
                Self.aad(recordID: recordID, keyID: keyID)
            },
            validate: { decoded in
                decoded.syncId == recordID
            }
        )
    }

    enum BriefingOpenResult: Equatable {
        case ok(MorningBriefingSnapshot)
        case missingKey
        case invalid
    }

    func sealBriefing(_ briefing: MorningBriefingSnapshot) -> AssistantSyncEnvelope? {
        guard !briefing.dayKey.isEmpty else { return nil }
        return SyncEnvelopeCodec.seal(
            briefing,
            using: store,
            updatedAt: Int64(briefing.updatedAt.rounded())
        ) { keyID in
            Self.briefingAAD(recordID: briefing.dayKey, keyID: keyID)
        }
    }

    func openBriefing(_ envelope: AssistantSyncEnvelope, recordID: String) -> BriefingOpenResult {
        guard !recordID.isEmpty else { return .invalid }
        switch SyncEnvelopeCodec.open(
            MorningBriefingSnapshot.self,
            envelope: envelope,
            using: store,
            associatedData: { keyID in
                Self.briefingAAD(recordID: recordID, keyID: keyID)
            },
            validate: { decoded in
                decoded.dayKey == recordID
            }
        ) {
        case .ok(let decoded): return .ok(decoded)
        case .missingKey: return .missingKey
        case .invalid: return .invalid
        }
    }

    private static func briefingAAD(recordID: String, keyID: String) -> Data {
        Data("banana.assistant.morningBriefing.v1:\(recordID):\(keyID)".utf8)
    }

    private static func aad(recordID: String, keyID: String) -> Data {
        Data("banana.assistant.conversation.v1:\(recordID):\(keyID)".utf8)
    }

    static func keyID(for key: SymmetricKey) -> String { SyncKeyStore.keyID(for: key) }
}
