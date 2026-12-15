import Foundation
import Security

struct CalendarSnapshotKeychain {
    let service: String
    let account: String

    func accessGroup(team: String?) -> [String: Any] {
        guard let team, !team.isEmpty else { return [:] }
        return [kSecAttrAccessGroup as String: "\(team).\(service)"]
    }

    private var match: [String: Any] {
        let team = Bundle.main.object(forInfoDictionaryKey: "BananaTeamID") as? String
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account].merging(accessGroup(team: team)) { own, _ in own }
    }

    func load<Value: Decodable>(_ type: Value.Type) -> Value? {
        var query = match
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func save<Value: Encodable>(_ value: Value,
                                update: (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
                                insert: (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        var item = match
        let attributes = [kSecValueData as String: data]
        let result = update(item as CFDictionary, attributes as CFDictionary)
        if result == errSecSuccess { return true }
        guard result == errSecItemNotFound else { return false }
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return insert(item as CFDictionary) == errSecSuccess
    }
}
