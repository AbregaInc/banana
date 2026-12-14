import CryptoKit
import Foundation
import Security

final class SyncKeyStore: @unchecked Sendable {
    enum Read {
        case found([Data])
        case missing
        case unavailable
    }

    private let lock = NSLock()
    private var keys: [String: SymmetricKey] = [:]
    private var preferredKeyID: String?
    private let read: (() -> Read)?
    private let insert: ((String, Data) -> OSStatus)?
    private let allowsGeneration: Bool
    private let preferredKeyStorageKey: String?
    private let preferredDefaults: UserDefaults?

    init(keys: [SymmetricKey]) {
        read = nil
        insert = nil
        allowsGeneration = false
        preferredKeyStorageKey = nil
        preferredDefaults = nil
        for key in keys { self.keys[Self.keyID(for: key)] = key }
    }

    init(
        read: @escaping () -> Read,
        insert: @escaping (String, Data) -> OSStatus,
        allowsGeneration: Bool = true,
        preferredKeyStorageKey: String? = nil,
        defaults: UserDefaults? = nil
    ) {
        self.read = read
        self.insert = insert
        self.allowsGeneration = allowsGeneration
        self.preferredKeyStorageKey = preferredKeyStorageKey
        self.preferredDefaults = defaults
        if let preferredKeyStorageKey {
            self.preferredKeyID = defaults?.string(forKey: preferredKeyStorageKey)
        }
    }

    convenience init(
        service: String,
        accountPrefix: String,
        allowsGeneration: Bool = true,
        preferredKeyStorageKey: String? = nil,
        defaults: UserDefaults? = .standard
    ) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        self.init(read: {
            var query = match
            query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitAll
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return .missing }
            guard status == errSecSuccess else { return .unavailable }
            if let items = result as? [Data] { return .found(items) }
            if let single = result as? Data { return .found([single]) }
            return .unavailable
        }, insert: { kid, data in
            var insertion = match
            insertion[kSecAttrAccount as String] = accountPrefix + kid
            insertion[kSecAttrSynchronizable as String] = true
            insertion[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            insertion[kSecValueData as String] = data
            return SecItemAdd(insertion as CFDictionary, nil)
        }, allowsGeneration: allowsGeneration, preferredKeyStorageKey: preferredKeyStorageKey, defaults: defaults)
    }

    func registerTestKey(_ key: SymmetricKey) {
        guard read == nil else { return }
        lock.withLock { keys[Self.keyID(for: key)] = key }
    }

    func existingPrimaryKey() -> (kid: String, key: SymmetricKey)? {
        lock.withLock {
            if let cached = cachedPrimaryLocked() { return cached }
            guard let read else { return primaryLocked() }
            switch read() {
            case .unavailable: return nil
            case .found(let items):
                cacheLocked(items)
                return primaryLocked()
            case .missing:
                return primaryLocked()
            }
        }
    }

    func primaryKey() -> (kid: String, key: SymmetricKey)? {
        lock.withLock {
            if let cached = cachedPrimaryLocked() { return cached }
            guard let read else { return primaryLocked() }
            switch read() {
            case .unavailable: return nil
            case .found(let items):
                cacheLocked(items)
                return primaryLocked()
            case .missing:
                if let existing = primaryLocked() { return existing }
                guard allowsGeneration, let insert else { return nil }
                let key = SymmetricKey(size: .bits256)
                let kid = Self.keyID(for: key)
                switch insert(kid, key.withUnsafeBytes { Data($0) }) {
                case errSecSuccess:
                    keys[kid] = key
                    return (kid, key)
                case errSecDuplicateItem:
                    guard case .found(let items) = read() else { return nil }
                    cacheLocked(items)
                    return primaryLocked()
                default: return nil
                }
            }
        }
    }

    func key(for kid: String) -> SymmetricKey? {
        lock.withLock {
            if let key = keys[kid] { return key }
            guard let read, case .found(let items) = read() else { return nil }
            cacheLocked(items)
            return keys[kid]
        }
    }

    private func cachedPrimaryLocked() -> (kid: String, key: SymmetricKey)? {
        if let preferredKeyID {
            guard let key = keys[preferredKeyID] else { return nil }
            return (preferredKeyID, key)
        }
        return primaryLocked()
    }

    private func primaryLocked() -> (kid: String, key: SymmetricKey)? {
        if let preferredKeyID, let key = keys[preferredKeyID] {
            return (preferredKeyID, key)
        }
        guard let kid = keys.keys.min(), let key = keys[kid] else { return nil }
        return (kid, key)
    }

    private func cacheLocked(_ items: [Data]) {
        for data in items where data.count == 32 {
            let key = SymmetricKey(data: data)
            keys[Self.keyID(for: key)] = key
        }
    }

    func exportPrimaryKeyBase64() -> String? {
        guard let primary = primaryKey() else { return nil }
        return primary.key.withUnsafeBytes { Data($0) }.base64EncodedString()
    }

    func importKeyBase64(_ raw: String, prefer: Bool = false) -> Bool {
        guard let data = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              data.count == 32 else { return false }
        let key = SymmetricKey(data: data)
        let kid = Self.keyID(for: key)
        return lock.withLock {
            if keys[kid] == nil {
                if let insert {
                    let status = insert(kid, data)
                    guard status == errSecSuccess || status == errSecDuplicateItem else { return false }
                }
                keys[kid] = key
            }
            if prefer {
                preferredKeyID = kid
                if let preferredKeyStorageKey {
                    preferredDefaults?.set(kid, forKey: preferredKeyStorageKey)
                }
            }
            return true
        }
    }

    func adoptPreferredKeyBase64(_ raw: String) -> Bool? {
        guard let data = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              data.count == 32 else { return nil }
        let key = SymmetricKey(data: data)
        let kid = Self.keyID(for: key)
        return lock.withLock {
            if keys[kid] == nil {
                _ = insert?(kid, data)
                keys[kid] = key
            }
            guard preferredKeyID != kid else { return false }
            preferredKeyID = kid
            if let preferredKeyStorageKey {
                preferredDefaults?.set(kid, forKey: preferredKeyStorageKey)
            }
            return true
        }
    }

    static func keyID(for key: SymmetricKey) -> String {
        let digest = key.withUnsafeBytes { SHA256.hash(data: $0) }
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
