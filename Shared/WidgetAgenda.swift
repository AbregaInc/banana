import Foundation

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
    private static let keychain = CalendarSnapshotKeychain(
        service: Bundle.main.object(forInfoDictionaryKey: "BananaWidgetAgendaGroup") as? String ?? "com.boris.banana.widget.agenda",
        account: "agenda"
    )

    static func accessGroup(team: String?) -> [String: Any] { keychain.accessGroup(team: team) }

    static func load() -> WidgetAgenda? { keychain.load(Self.self) }

    @discardableResult
    func save() -> Bool {
        guard hasChanges(from: Self.load()) else { return false }
        return Self.keychain.save(self)
    }

    func hasChanges(from existing: WidgetAgenda?) -> Bool { existing?.events != events }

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
