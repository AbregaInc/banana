import Foundation

struct WatchCalendarItem: Codable, Hashable, Identifiable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let location: String?
}

enum WatchCalendarSnapshotStore {
    static let widgetKind = "BananaLaunch.v9"
    private static let keychain = CalendarSnapshotKeychain(
        service: Bundle.main.object(forInfoDictionaryKey: "BananaWatchCalendarGroup") as? String ?? "com.boris.banana.watch.calendar",
        account: "upcoming-events"
    )

    static func accessGroup(team: String?) -> [String: Any] { keychain.accessGroup(team: team) }

    @discardableResult
    static func save(_ items: [WatchCalendarItem]) -> Bool { keychain.save(items) }

    static func load() -> [WatchCalendarItem] {
        sorted(keychain.load([WatchCalendarItem].self))
    }

    static func sorted(_ items: [WatchCalendarItem]?) -> [WatchCalendarItem] {
        (items ?? []).sorted { $0.start < $1.start }
    }

    static func upcoming(from items: [WatchCalendarItem], at date: Date, limit: Int = 2)
        -> [WatchCalendarItem] {
        Array(
            items
                .filter { $0.end > date }
                .sorted { lhs, rhs in
                    if lhs.start != rhs.start { return lhs.start < rhs.start }
                    return lhs.end < rhs.end
                }
                .prefix(limit)
        )
    }
}
