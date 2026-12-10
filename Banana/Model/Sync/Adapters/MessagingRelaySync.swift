import CryptoKit
import Foundation
import Security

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
}

struct MessagingRelayMediaPayload: Codable, Equatable, Sendable {
    var filename: String
    var mimeType: String
    var dataBase64: String
}

struct MessagingRelayHistoryRequest: Codable, Equatable, Sendable {
    var chatJID: String
    var limit: Int
    var anchor: String?
}

struct MessagingRelaySearchRequest: Codable, Equatable, Sendable {
    var query: String
    var limit: Int
    var cursor: String?
}

struct MessagingRelaySearchResponse: Codable, Equatable, Sendable {
    var messages: [MessagingRelayMessage]
    var nextCursor: String?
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

final class MessagingSyncCrypto: @unchecked Sendable {
    enum OpenResult<Value: Equatable & Sendable>: Equatable, Sendable {
        case ok(Value)
        case missingKey
        case invalid
    }

    static let shared = MessagingSyncCrypto()
    static let maxEnvelopeFieldBytes = 250_000

    private static let service = "com.bananatheapp.messaging-sync"
    private static let accountPrefix = "messaging-sync-key-v1:"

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

    func registerTestKey(_ key: SymmetricKey) {
        guard !keychainBacked else { return }
        lock.withLock {
            keys[Self.keyID(for: key)] = key
        }
    }

    func canSeal() -> Bool {
        lock.withLock { primaryKeyLocked() != nil }
    }

    func exportPrimaryKeyBase64() -> String? {
        lock.withLock {
            guard let (_, key) = primaryKeyLocked() else { return nil }
            return key.withUnsafeBytes { Data($0) }.base64EncodedString()
        }
    }

    @discardableResult
    func importKeyBase64(_ raw: String) -> Bool {
        guard let data = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              data.count == 32 else { return false }
        let key = SymmetricKey(data: data)
        let kid = Self.keyID(for: key)
        return lock.withLock {
            if keys[kid] != nil { return true }
            if keychainBacked {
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
                if status != errSecSuccess && status != errSecDuplicateItem {
                    return false
                }
            }
            keys[kid] = key
            return true
        }
    }

    func seal<Value: Encodable>(_ value: Value, syncType: String, recordID: String, updatedAt: Int64) -> MessagingSyncEnvelope? {
        guard !syncType.isEmpty, !recordID.isEmpty else { return nil }
        guard let (kid, key) = lock.withLock({ primaryKeyLocked() }) else { return nil }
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
        guard let key = lock.withLock({ keyLocked(for: envelope.kid) }) else {
            return .missingKey
        }
        guard let plaintext = try? ChaChaPoly.open(box, using: key, authenticating: Self.aad(syncType: syncType, recordID: recordID, keyID: envelope.kid)),
              let decoded = try? JSONDecoder().decode(Value.self, from: plaintext) else {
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
        return createAndStoreKeychainKeyLocked()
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
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return }
        let items: [Data]
        if let array = result as? [Data] { items = array }
        else if let single = result as? Data { items = [single] }
        else { items = [] }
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

    private static func aad(syncType: String, recordID: String, keyID: String) -> Data {
        Data("banana.messaging.v1:\(syncType):\(recordID):\(keyID)".utf8)
    }

    static func keyID(for key: SymmetricKey) -> String {
        let digest = key.withUnsafeBytes { SHA256.hash(data: $0) }
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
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
