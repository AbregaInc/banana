import Foundation
import Security

/// One connected Google account: who it is, and the long-lived credential that can mint access
/// tokens for it.
///
/// The refresh token is the only durable secret — access tokens last an hour and are minted on
/// demand — so this is all that needs storing or syncing.
struct GoogleAccountCredential: Codable, Equatable, Identifiable, Sendable {
    var email: String
    var refreshToken: String
    var grantedScopes: [String]
    var cloudOnly: Bool? = nil

    var id: String { email.lowercased() }

    /// Whether this device holds a local Google refresh token capable of minting an ID token.
    /// Cloud-only accounts intentionally retire local refresh tokens once cloud reads succeed.
    var hasLocalRefreshToken: Bool {
        cloudOnly != true && !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Keychain-backed store of every connected Google account.
///
/// Replaces `GIDSignIn`'s single `currentUser` as the source of truth for *who is connected*.
/// The SDK is still used for the interactive consent flow — it handles the platform differences,
/// PKCE and the redirect properly — but the session it keeps afterwards holds exactly one user,
/// which is why connecting a second Google account used to disconnect the first.
///
/// Stored as one keychain item holding all accounts, marked `kSecAttrSynchronizable` so iCloud
/// Keychain carries it between this person's devices. That is what makes signing in on the Mac
/// also sign in on the iPhone; iCloud Keychain is end-to-end encrypted and is the mechanism Apple
/// provides for exactly this, which is why the tokens are not put anywhere else.
enum GoogleAccountStore {
    private static let service = AppVariant.current.googleKeychainService
    private static let account = "credentials"

    static func load() -> [GoogleAccountCredential] {
        SyncedKeychain.read(service: service, account: account) {
            try? JSONDecoder().decode([GoogleAccountCredential].self, from: $0)
        } ?? []
    }

    @discardableResult
    static func save(_ credentials: [GoogleAccountCredential]) -> Bool {
        guard let data = try? JSONEncoder().encode(credentials) else { return false }
        return SyncedKeychain.write(data, service: service, account: account)
    }

    /// Adds or replaces one account, keyed by email. Returns the full set afterwards.
    @discardableResult
    static func upsert(_ credential: GoogleAccountCredential) -> [GoogleAccountCredential] {
        var all = load()
        all.removeAll { $0.id == credential.id }
        all.append(credential)
        all.sort { $0.email.localizedCaseInsensitiveCompare($1.email) == .orderedAscending }
        save(all)
        return all
    }

    static func retiringDirectAccess(_ credentials: [GoogleAccountCredential], email: String) -> [GoogleAccountCredential] {
        credentials.map { credential in
            guard credential.id == email.lowercased() else { return credential }
            var identity = credential
            identity.refreshToken = ""
            identity.cloudOnly = true
            return identity
        }
    }

    /// Called only after an authenticated cloud provider read succeeds for this linked account.
    static func retireDirectAccess(email: String) -> Bool {
        let previous = load()
        let next = retiringDirectAccess(previous, email: email)
        return next == previous || save(next)
    }

    @discardableResult
    static func remove(email: String) -> [GoogleAccountCredential] {
        var all = load()
        all.removeAll { $0.id == email.lowercased() }
        save(all)
        return all
    }

    static func removeAll() {
        SyncedKeychain.delete(service: service, account: account)
    }
}

/// One keychain item that iCloud Keychain carries between this person's devices, with a
/// device-local copy in the Data Protection keychain (and legacy keychain fallback on macOS).
/// Used for the Google credentials and the Banana session (`BananaAccount`).
enum SyncedKeychain {
    /// The synced item first, then a device-local one: the first that `decode` can read.
    static func read<Value>(service: String, account: String, _ decode: (Data) -> Value?) -> Value? {
        readSynced(service: service, account: account, decode)
            ?? readLocal(service: service, account: account, decode)
    }

    static func readSynced<Value>(service: String, account: String, _ decode: (Data) -> Value?) -> Value? {
        read(service: service, account: account, synchronizable: true, dataProtection: true).flatMap(decode)
    }

    static func readLocal<Value>(service: String, account: String, _ decode: (Data) -> Value?) -> Value? {
        if let value = read(service: service, account: account, synchronizable: false, dataProtection: true).flatMap(decode) {
            return value
        }
        #if os(macOS)
        return read(service: service, account: account, synchronizable: false, dataProtection: false).flatMap(decode)
        #else
        return nil
        #endif
    }

    private static func read(service: String, account: String, synchronizable: Bool, dataProtection: Bool) -> Data? {
        var query = baseQuery(service: service, account: account, synchronizable: synchronizable, dataProtection: dataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    @discardableResult
    static func write(_ data: Data, service: String, account: String) -> Bool {
        // Syncing is the point, but it is not worth losing the item over: if the synchronized
        // item cannot be written — iCloud Keychain off, or an entitlement the build does not
        // carry — fall back to a device-local item so it still works here.
        if writeSynced(data, service: service, account: account) { return true }
        return writeLocal(data, service: service, account: account)
    }

    @discardableResult
    static func writeSynced(_ data: Data, service: String, account: String) -> Bool {
        write(data, service: service, account: account, synchronizable: true, dataProtection: true)
    }

    @discardableResult
    static func writeLocal(_ data: Data, service: String, account: String) -> Bool {
        if write(data, service: service, account: account, synchronizable: false, dataProtection: true) {
            return true
        }
        #if os(macOS)
        return write(data, service: service, account: account, synchronizable: false, dataProtection: false)
        #else
        return false
        #endif
    }

    @discardableResult
    static func writeSyncedAndLocal(_ data: Data, service: String, account: String) -> Bool {
        let localOK = writeLocal(data, service: service, account: account)
        let syncedOK = writeSynced(data, service: service, account: account)
        return localOK || syncedOK
    }

    private static func write(_ data: Data, service: String, account: String,
                              synchronizable: Bool, dataProtection: Bool) -> Bool {
        let query = baseQuery(service: service, account: account, synchronizable: synchronizable, dataProtection: dataProtection)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var insert = query
        insert[kSecValueData as String] = data
        // Available once the device has been unlocked after boot. Local items stay on this device
        // (`ThisDeviceOnly`) so they never mirror or collide with the iCloud Keychain entry.
        insert[kSecAttrAccessible as String] = synchronizable
            ? kSecAttrAccessibleAfterFirstUnlock
            : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
    }

    static func delete(service: String, account: String) {
        deleteSynced(service: service, account: account)
        deleteLocal(service: service, account: account)
    }

    static func deleteSynced(service: String, account: String) {
        SecItemDelete(baseQuery(service: service, account: account, synchronizable: true, dataProtection: true) as CFDictionary)
    }

    static func deleteLocal(service: String, account: String) {
        SecItemDelete(baseQuery(service: service, account: account, synchronizable: false, dataProtection: true) as CFDictionary)
        #if os(macOS)
        SecItemDelete(baseQuery(service: service, account: account, synchronizable: false, dataProtection: false) as CFDictionary)
        #endif
    }

    /// Forgets a stored session (`BananaAccount`) under each of `accounts`: the device-local item,
    /// and the synced one unless `includeSynced` is false. With `refused`, only items still holding
    /// it go.
    static func forgetSession(service: String, accounts: [String], refused: Data?, includeSynced: Bool) {
        for account in accounts {
            if let refused {
                deleteLocal(service: service, account: account, ifHolding: refused)
                if includeSynced { deleteSynced(service: service, account: account, ifHolding: refused) }
            } else {
                deleteLocal(service: service, account: account)
                if includeSynced { deleteSynced(service: service, account: account) }
            }
        }
    }

    /// Deletes the synced and the device-local item only where it still holds `value`: a refused
    /// copy never takes a newer one with it.
    static func delete(service: String, account: String, ifHolding value: Data) {
        deleteSynced(service: service, account: account, ifHolding: value)
        deleteLocal(service: service, account: account, ifHolding: value)
    }

    static func deleteSynced(service: String, account: String, ifHolding value: Data) {
        if read(service: service, account: account, synchronizable: true, dataProtection: true) == value {
            SecItemDelete(baseQuery(service: service, account: account, synchronizable: true, dataProtection: true) as CFDictionary)
        }
    }

    static func deleteLocal(service: String, account: String, ifHolding value: Data) {
        if read(service: service, account: account, synchronizable: false, dataProtection: true) == value {
            SecItemDelete(baseQuery(service: service, account: account, synchronizable: false, dataProtection: true) as CFDictionary)
        }
        #if os(macOS)
        if read(service: service, account: account, synchronizable: false, dataProtection: false) == value {
            SecItemDelete(baseQuery(service: service, account: account, synchronizable: false, dataProtection: false) as CFDictionary)
        }
        #endif
    }

    private static func baseQuery(service: String, account: String, synchronizable: Bool, dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: (synchronizable ? kCFBooleanTrue : kCFBooleanFalse) as Any,
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }
}

/// One keychain item for this device only: never synced, not restored onto another device. Used
/// for this install's device secret (`BananaAccount`).
enum DeviceKeychain {
    static func read(service: String, account: String) -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String, service: String, account: String) -> Bool {
        let query = baseQuery(service: service, account: account)
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(insert as CFDictionary, nil) == errSecSuccess
    }

    static func delete(service: String, account: String) {
        SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }
}
