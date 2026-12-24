import Foundation

struct OneOffAlarm: Identifiable, Codable, Hashable {
    var id = UUID()
    var fire: Date
    var label: String

    var title: String {
        label.isEmpty ? "Alarm \u{00B7} \(fire.formatted(.dateTime.hour().minute()))" : label
    }
}

enum DailyAlarmRemoval {
    static func cancel(id: UUID?, cancel: (UUID) throws -> Void, scheduled: (UUID) throws -> Bool) throws {
        guard let id else { return }
        do {
            try cancel(id)
        } catch {
            if try scheduled(id) { throw error }
        }
    }
}

enum OneOffAlarmList {
    static func adding(_ alarm: OneOffAlarm, to list: [OneOffAlarm]) -> [OneOffAlarm] {
        (list.filter { $0.id != alarm.id } + [alarm]).sorted { $0.fire < $1.fire }
    }

    static func applying(_ alarm: OneOffAlarm?, id: UUID, to list: [OneOffAlarm], now: Date) -> [OneOffAlarm] {
        guard let alarm, alarm.fire > now else { return list.filter { $0.id != id } }
        return adding(alarm, to: list)
    }

    static func cloudItems(_ list: [OneOffAlarm]) -> [String: Data] {
        let encoder = JSONEncoder()
        var items: [String: Data] = [:]
        for alarm in list { items[alarm.id.uuidString] = try? encoder.encode(alarm) }
        return items
    }
}
