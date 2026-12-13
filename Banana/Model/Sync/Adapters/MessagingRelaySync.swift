import CryptoKit
import Foundation

struct MessagingRelayChat: Codable, Equatable, Sendable {
    var jid: String
    var name: String
    var title: String
    var kind: String
    var lastMessageMS: Int64
    var archived: Bool
    var unread: Bool
    var preview: String
}

struct MessagingRelayState: Codable, Equatable, Sendable {
    static let maxChats = 200
    static let maxPlaintextBytes = 150_000

    var ownerJID: String
    var accountID: String
    var macOnline: Bool
    var updatedAtMS: Int64
    var chats: [MessagingRelayChat]
    var names: [String: String]
    var groups: [String: String]
    var aliases: [String: String]

    func hasSameContent(as other: Self) -> Bool {
        var comparable = self
        comparable.updatedAtMS = other.updatedAtMS
        return comparable == other
    }

    func capped(maxChats: Int = Self.maxChats, maxBytes: Int = Self.maxPlaintextBytes) -> MessagingRelayState {
        var copy = self
        copy.chats = copy.chats.sorted {
            if $0.lastMessageMS != $1.lastMessageMS { return $0.lastMessageMS > $1.lastMessageMS }
            return $0.jid < $1.jid
        }
        if copy.chats.count > maxChats {
            copy.chats = Array(copy.chats.prefix(maxChats))
        }
        let encoder = JSONEncoder()
        while copy.chats.count > 1 {
            if let data = try? encoder.encode(copy), data.count <= maxBytes { return copy }
            copy.chats.removeLast()
        }
        if let data = try? encoder.encode(copy), data.count > maxBytes {
            copy.names = [:]
            copy.groups = [:]
            copy.aliases = [:]
        }
        return copy
    }
}

struct MessagingRelayLocation: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var name: String
    var address: String
    var live: Bool
}

struct MessagingRelayPoll: Codable, Equatable, Sendable {
    var question: String
    var options: [String]
    var limit: Int
    var ballots: [String: [String]]
    var incomplete: Bool
}

struct MessagingRelayButton: Codable, Equatable, Sendable {
    var type: String
    var displayText: String
    var id: String?
}

struct MessagingRelayMention: Codable, Equatable, Sendable {
    var location: Int
    var length: Int
    var jid: String
    var name: String
}

struct MessagingRelayMessage: Codable, Equatable, Sendable {
    var chatJID: String
    var msgID: String
    var senderName: String
    var senderJID: String
    var timestampMS: Int64?
    var chatName: String?
    var quotedMsgID: String?
    var quotedSenderJID: String?
    var mediaCaption: String?
    var filename: String?
    var reactionToID: String?
    var reactionEmoji: String?
    var fromMe: Bool
    var displayText: String
    var text: String
    var mediaType: String
    var revoked: Bool
    var deletedForMe: Bool
    var location: MessagingRelayLocation?
    var pollTarget: String?
    var poll: MessagingRelayPoll?
    var archiveNotice: String?
    var payloadKind: String?
    var buttons: [MessagingRelayButton]?
    var readBy: Int?
    var deliveredTo: Int?
    var edited: Bool?
    var isForwarded: Bool?
    var mentions: [MessagingRelayMention]?
}

struct MessagingRelayThread: Codable, Equatable, Sendable {
    static let maxMessages = 45
    static let maxPlaintextBytes = 140_000

    var ownerJID: String
    var chatJID: String
    var updatedAtMS: Int64
    var hasEarlierOnMac: Bool
    var messages: [MessagingRelayMessage]

    func capped(maxMessages: Int = Self.maxMessages, maxBytes: Int = Self.maxPlaintextBytes) -> MessagingRelayThread {
        var copy = self
        if copy.messages.count > maxMessages {
            copy.messages = Array(copy.messages.suffix(maxMessages))
        }
        let encoder = JSONEncoder()
        while copy.messages.count > 1 {
            if let data = try? encoder.encode(copy), data.count <= maxBytes { break }
            copy.messages.removeFirst()
        }
        return copy
    }
}

struct MessagingRelayAction: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case send
        case react
        case vote
        case read
        case archive
        case unarchive
        case markUnread
    }

    enum Status: String, Codable, Equatable, Sendable {
        case pending
        case done
        case failed
    }

    var id: String
    var ownerJID: String
    var kind: Kind
    var chatJID: String
    var text: String?
    var messageID: String?
    var senderJID: String?
    var options: [String]?
    var createdAtMS: Int64
    var updatedAtMS: Int64
    var status: Status
    var error: String?
    var deliveryUnconfirmed: Bool?

    var identity: String { ownerJID + "\n" + id }

    var unconfirmedReceipt: Self {
        var receipt = self
        receipt.status = .failed
        receipt.deliveryUnconfirmed = true
        receipt.error = "Delivery unconfirmed. Check the conversation before sending again."
        return receipt
    }

    func missingReceipt(error: String) -> Self {
        if kind == .send { return unconfirmedReceipt }
        var failed = self
        failed.status = .failed
        failed.error = error
        return failed
    }
}

struct MessagingRelayMediaPayload: Codable, Equatable, Sendable {
    var filename: String
    var mimeType: String
    var dataBase64: String
    var ownerJID: String?
}

struct MessagingRelayHistoryRequest: Codable, Equatable, Sendable {
    var chatJID: String
    var limit: Int
    var anchor: String?
}

struct MessagingRelaySearchRequest: Codable, Equatable, Sendable {
    var archivedChatsOnly: Bool? = nil
    var query: String
    var limit: Int
    var cursor: String?
}

struct MessagingRelaySearchResponse: Codable, Equatable, Sendable {
    var archivedChats: [MessagingRelayChat]? = nil
    var messages: [MessagingRelayMessage]
    var nextCursor: String?
    var ownerJID: String?
}

struct MessagingRelayMediaRequest: Codable, Equatable, Sendable {
    var chatJID: String
    var messageID: String
    var recover: Bool
}

struct MessagingSyncEnvelope: Codable, Equatable, Sendable {
    var v: Int
    var kid: String
    var sealed: String
    var updatedAt: Int64
}

final class MessagingSyncCrypto: Sendable {
    enum OpenResult<Value: Equatable & Sendable>: Equatable, Sendable {
        case ok(Value)
        case missingKey
        case invalid
    }

    static let shared = MessagingSyncCrypto()
    static let maxEnvelopeFieldBytes = 250_000

    private static let service = "com.bananatheapp.messaging-sync"
    private static let accountPrefix = "messaging-sync-key-v1:"

    private let store: SyncKeyStore

    private init() {
        #if os(iOS)
        store = SyncKeyStore(
            service: Self.service,
            accountPrefix: Self.accountPrefix,
            allowsGeneration: false,
            preferredKeyStorageKey: "messaging.sync.preferredKeyID"
        )
        #else
        store = SyncKeyStore(service: Self.service, accountPrefix: Self.accountPrefix)
        #endif
    }

    convenience init(key: SymmetricKey) { self.init(keys: [key]) }
    init(keys: [SymmetricKey]) { store = SyncKeyStore(keys: keys) }

    init(
        read: @escaping () -> SyncKeyStore.Read,
        insert: @escaping (String, Data) -> OSStatus,
        allowsGeneration: Bool,
        preferredKeyStorageKey: String? = nil,
        defaults: UserDefaults? = nil
    ) {
        store = SyncKeyStore(
            read: read,
            insert: insert,
            allowsGeneration: allowsGeneration,
            preferredKeyStorageKey: preferredKeyStorageKey,
            defaults: defaults
        )
    }

    func registerTestKey(_ key: SymmetricKey) { store.registerTestKey(key) }
    func hasExistingKey() -> Bool { store.existingPrimaryKey() != nil }
    func canSeal() -> Bool { store.primaryKey() != nil }

    func exportPrimaryKeyBase64() -> String? { store.exportPrimaryKeyBase64() }

    @discardableResult
    func importKeyBase64(_ raw: String, prefer: Bool = false) -> Bool { store.importKeyBase64(raw, prefer: prefer) }

    func seal<Value: Encodable>(_ value: Value, syncType: String, recordID: String, updatedAt: Int64) -> MessagingSyncEnvelope? {
        guard !syncType.isEmpty, !recordID.isEmpty else { return nil }
        guard let (kid, key) = store.primaryKey() else { return nil }
        guard let payload = try? JSONEncoder().encode(value),
              let box = try? ChaChaPoly.seal(payload, using: key, authenticating: Self.aad(syncType: syncType, recordID: recordID, keyID: kid)) else {
            return nil
        }
        let envelope = MessagingSyncEnvelope(
            v: 1,
            kid: kid,
            sealed: box.combined.base64EncodedString(),
            updatedAt: updatedAt
        )
        guard let encoded = try? JSONEncoder().encode(envelope), encoded.count <= Self.maxEnvelopeFieldBytes else {
            return nil
        }
        return envelope
    }

    func open<Value: Decodable & Equatable & Sendable>(_ type: Value.Type, envelope: MessagingSyncEnvelope, syncType: String, recordID: String) -> OpenResult<Value> {
        guard envelope.v == 1,
              !envelope.kid.isEmpty,
              !syncType.isEmpty,
              !recordID.isEmpty,
              let combined = Data(base64Encoded: envelope.sealed),
              let box = try? ChaChaPoly.SealedBox(combined: combined) else {
            return .invalid
        }
        guard let key = store.key(for: envelope.kid) else {
            return .missingKey
        }
        guard let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: Self.aad(syncType: syncType, recordID: recordID, keyID: envelope.kid)),
              let decoded = try? JSONDecoder().decode(Value.self, from: plaintext) else {
            return .invalid
        }
        return .ok(decoded)
    }

    private static func aad(syncType: String, recordID: String, keyID: String) -> Data {
        Data("banana.messaging.v1:\(syncType):\(recordID):\(keyID)".utf8)
    }

    static func keyID(for key: SymmetricKey) -> String { SyncKeyStore.keyID(for: key) }
}

@MainActor
protocol MessagingRelaySyncSource: AnyObject {
    func syncSnapshotMessagingStates() -> [String: MessagingRelayState]
    func syncSnapshotMessagingThreads() -> [String: MessagingRelayThread]
    func syncSnapshotMessagingActions() -> [String: MessagingRelayAction]
    func adoptSyncedMessagingStates(_ incoming: [(id: String, state: MessagingRelayState)]) -> [String: SyncApplied]
    func adoptSyncedMessagingThreads(_ incoming: [(id: String, thread: MessagingRelayThread)]) -> [String: SyncApplied]
    func adoptSyncedMessagingActions(_ incoming: [(id: String, action: MessagingRelayAction)]) -> [String: SyncApplied]
    func removeSyncedMessagingRecords(type: String, ids: [String])
    func noteMissingMessagingSyncKey()
}

enum MessagingSyncAdapter {
    static let stateType = "messaging.state"
    static let threadType = "messaging.thread"
    static let actionType = "messaging.action"
    static let allTypes = [stateType, threadType, actionType]
    static let whatsAppStateID = "whatsapp"

    static func threadRecordID(ownerJID: String, chatJID: String) -> String {
        let input = ownerJID.lowercased() + ":" + chatJID.lowercased()
        let digest = SHA256.hash(data: Data(input.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return "wa:" + digest
    }

    static func actionRecordID(_ actionID: String) -> String {
        "act:" + actionID
    }

    @MainActor
    static func adapter(_ source: MessagingRelaySyncSource,
                        crypto: MessagingSyncCrypto = .shared) -> BoundAdapter {
        BoundAdapter("messaging relay", [
            binding(
                type: stateType,
                source: source,
                crypto: crypto,
                snapshot: { $0.syncSnapshotMessagingStates() },
                updatedAtMS: { $0.updatedAtMS },
                adopt: { source, decoded in source.adoptSyncedMessagingStates(decoded.map { ($0.0, $0.1) }) }
            ),
            binding(
                type: threadType,
                source: source,
                crypto: crypto,
                snapshot: { $0.syncSnapshotMessagingThreads() },
                updatedAtMS: { $0.updatedAtMS },
                adopt: { source, decoded in source.adoptSyncedMessagingThreads(decoded.map { ($0.0, $0.1) }) }
            ),
            binding(
                type: actionType,
                source: source,
                crypto: crypto,
                snapshot: { $0.syncSnapshotMessagingActions() },
                updatedAtMS: { $0.updatedAtMS },
                adopt: { source, decoded in source.adoptSyncedMessagingActions(decoded.map { ($0.0, $0.1) }) }
            ),
        ])
    }

    @MainActor
    private static func binding<Value: Codable & Equatable & Sendable>(
        type: String,
        source: MessagingRelaySyncSource,
        crypto: MessagingSyncCrypto,
        snapshot: @escaping @MainActor (MessagingRelaySyncSource) -> [String: Value],
        updatedAtMS: @escaping @Sendable (Value) -> Int64,
        adopt: @escaping @MainActor (MessagingRelaySyncSource, [(String, Value)]) -> [String: SyncApplied]
    ) -> SyncBinding {
        weak var weakSource = source
        var binding = SyncBinding(
            type: type,
            snapshot: { [:] },
            items: { ids in
                guard let source = weakSource, crypto.canSeal() else { return [:] }
                var out: [String: any Encodable & Sendable] = [:]
                for (id, value) in snapshot(source) where ids.contains(id) {
                    out[id] = PreparedItem {
                        guard let envelope = crypto.seal(value, syncType: type, recordID: id, updatedAt: updatedAtMS(value)) else {
                            throw SyncShapeError.missingValue
                        }
                        return try SyncShape.wrapped.encode(envelope)
                    }
                }
                return out
            },
            apply: { records in
                var results: [String: SyncApplied] = [:]
                var decoded: [(String, Value)] = []
                var sawMissingKey = false
                for record in records {
                    guard let envelope = try? SyncShape.wrapped.decode(MessagingSyncEnvelope.self, from: record.fields) else {
                        results[record.id] = .taken
                        continue
                    }
                    switch crypto.open(Value.self, envelope: envelope, syncType: type, recordID: record.id) {
                    case .ok(let value):
                        decoded.append((record.id, value))
                    case .missingKey:
                        sawMissingKey = true
                        results[record.id] = .notYet
                    case .invalid:
                        results[record.id] = .taken
                    }
                }
                if sawMissingKey {
                    weakSource?.noteMissingMessagingSyncKey()
                }
                if !decoded.isEmpty, let source = weakSource {
                    let outcomes = adopt(source, decoded)
                    for (id, outcome) in outcomes { results[id] = outcome }
                    for (id, _) in decoded where results[id] == nil { results[id] = .taken }
                } else {
                    for (id, _) in decoded { results[id] = .taken }
                }
                return results
            },
            remove: { ids in
                weakSource?.removeSyncedMessagingRecords(type: type, ids: ids)
            }
        )
        binding.snapshot = {
            guard let source = weakSource, crypto.canSeal() else { return [:] }
            var out: [String: any Encodable & Sendable] = [:]
            for (id, value) in snapshot(source) {
                out[id] = PreparedItem {
                    guard let envelope = crypto.seal(value, syncType: type, recordID: id, updatedAt: updatedAtMS(value)) else {
                        throw SyncShapeError.missingValue
                    }
                    return try SyncShape.wrapped.encode(envelope)
                }
            }
            return out
        }
        binding.seedClock = { id in
            guard let source = weakSource, let item = snapshot(source)[id] else { return nil }
            let ms = updatedAtMS(item)
            return ms > 0 ? Date(timeIntervalSince1970: Double(ms) / 1_000) : nil
        }
        return binding
    }
}

@MainActor
final class MessagingRelayDeliveries {
    private let file: URL
    private var receipts: [String: MessagingRelayAction]?
    private var running: [String: Task<MessagingRelayAction, Error>] = [:]

    init(file: URL) {
        self.file = file
    }

    func reset() {
        running.values.forEach { $0.cancel() }
        running.removeAll()
        receipts = nil
    }

    func execute(
        _ action: MessagingRelayAction,
        owner: String,
        afterDelivery: @escaping @MainActor () -> Void = {},
        dispatch: @escaping @MainActor () async -> MessagingRelayAction
    ) async throws -> MessagingRelayAction {
        let key = action.identity
        if let task = running[key] { return try await task.value }
        if receipts == nil {
            var loaded: [String: MessagingRelayAction] = [:]
            if FileManager.default.fileExists(atPath: file.path) {
                let data = try Data(contentsOf: file)
                for receipt in try JSONDecoder().decode([String: MessagingRelayAction].self, from: data).values {
                    loaded[receipt.identity] = receipt
                }
            }
            receipts = loaded
        }
        if let receipt = receipts?[key] { return receipt }
        guard !owner.isEmpty, owner == action.ownerJID, action.status == .pending else {
            var failed = action
            failed.status = .failed
            failed.error = "The linked WhatsApp account changed."
            return failed
        }
        let task = Task { @MainActor in
            defer { if !Task.isCancelled { running[key] = nil } }
            try Task.checkCancellation()
            if action.kind == .send {
                try record(action.unconfirmedReceipt)
            }
            let receipt = await dispatch()
            if !Task.isCancelled {
                try? record(receipt)
                receipts?[key] = receipt
                if receipt.status == .done { afterDelivery() }
            }
            return receipt
        }
        running[key] = task
        return try await task.value
    }

    private func record(_ receipt: MessagingRelayAction) throws {
        var updated = receipts ?? [:]
        updated[receipt.identity] = receipt
        if updated.count > 500 {
            let expired = updated.values
                .filter { $0.deliveryUnconfirmed != true && $0.identity != receipt.identity }
                .sorted { $0.updatedAtMS < $1.updatedAtMS }
                .prefix(updated.count - 500)
            for item in expired { updated[item.identity] = nil }
        }
        try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        receipts = updated
    }
}

struct MessagingRelayThreadCache {
    private var byOwner: [String: [String: MessagingRelayThread]] = [:]

    func threads(owner: String) -> [String: MessagingRelayThread] {
        byOwner[owner] ?? [:]
    }

    mutating func adopt(_ thread: MessagingRelayThread) -> Bool {
        let owner = thread.ownerJID
        let chat = thread.chatJID
        let previous = byOwner[owner]?[chat]
        guard thread.updatedAtMS >= (previous?.updatedAtMS ?? 0) else { return false }
        byOwner[owner, default: [:]][chat] = thread
        return previous?.messages != thread.messages || previous?.hasEarlierOnMac != thread.hasEarlierOnMac
    }
}
