import Foundation
import Security

struct WidgetAgenda: Codable, Equatable {
    struct Event: Codable, Equatable, Identifiable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let colorHex: String?
        let location: String?
        let isVirtual: Bool
        let joinURL: URL?
        let leaveBy: Date?
        let travelMinutes: Int?
        let isTentative: Bool
        let showsAsFree: Bool
        var travelSymbol: String? = nil
    }

    var generatedAt: Date
    var events: [Event]

    static let widgetKinds = ["BananaNextMeeting", "BananaDayGrid"]
    private static let service = "com.boris.banana.widget.agenda"
    private static let account = "agenda"
    static func accessGroup(team: String?) -> [String: Any] {
        guard let team, !team.isEmpty else { return [:] }
        return [kSecAttrAccessGroup as String: "\(team).com.boris.banana.widget.agenda"]
    }
    private static let group = accessGroup(team: Bundle.main.object(forInfoDictionaryKey: "BananaTeamID") as? String)

    private static var match: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account].merging(group) { own, _ in own }
    }

    static func load() -> WidgetAgenda? {
        var query = match
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(WidgetAgenda.self, from: data)
    }

    @discardableResult
    func save() -> Bool {
        if let existing = Self.load(), existing.events == events { return false }
        guard let data = try? JSONEncoder().encode(self) else { return false }
        let update = SecItemUpdate(Self.match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        guard update == errSecItemNotFound else { return false }
        var insertion = Self.match
        insertion[kSecValueData as String] = data
        insertion[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(insertion as CFDictionary, nil) == errSecSuccess
    }

    func focus(at now: Date) -> Event? {
        let live = events.filter { !$0.showsAsFree }.sorted { $0.start < $1.start }
        if let current = live.first(where: { $0.start <= now && $0.end > now }) { return current }
        return live.first { $0.start > now }
    }

    func events(from: Date, to: Date) -> [Event] {
        events.filter { $0.end > from && $0.start < to }.sorted { $0.start < $1.start }
    }

    func changePoints(after now: Date, horizon: TimeInterval = 24 * 3600) -> [Date] {
        let limit = now.addingTimeInterval(horizon)
        let points = events.flatMap { [$0.leaveBy, $0.start, $0.end].compactMap { $0 } }
            .filter { $0 > now && $0 <= limit }
        return Array(Set(points)).sorted()
    }
}
