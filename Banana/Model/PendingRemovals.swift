import Foundation

enum PendingRemovals {
    private static let seriesPrefix = "series|"

    static func visible<T>(_ items: [T], id: (T) -> String?, hiding hidden: Set<String>) -> [T] {
        guard !hidden.isEmpty else { return items }
        return items.filter { item in id(item).map { !hidden.contains($0) } ?? true }
    }

    static func visible<T>(_ items: [T], id: (T) -> String?, start: (T) -> Date, hiding hidden: Set<String>) -> [T] {
        guard !hidden.isEmpty else { return items }
        return items.filter { !isHidden(eventID: id($0), start: start($0), hidden: hidden) }
    }

    static func seriesToken(eventInfoID: String, from cutoff: Date?) -> String? {
        guard let route = GoogleCalendarIDs.rawEventRoute(from: eventInfoID) else { return nil }
        let master = masterID(route.eventID)
        let from = cutoff.map { String(Int($0.timeIntervalSince1970)) } ?? ""
        return [seriesPrefix + route.calendarID, master, from].joined(separator: "|")
    }

    static func isHidden(eventID: String?, start: Date, hidden: Set<String>) -> Bool {
        guard let eventID, !hidden.isEmpty else { return false }
        if hidden.contains(eventID) { return true }
        let series = hidden.filter { $0.hasPrefix(seriesPrefix) }
        guard !series.isEmpty, let route = GoogleCalendarIDs.rawEventRoute(from: eventID) else { return false }
        let master = masterID(route.eventID)
        return series.contains { token in
            let parts = token.dropFirst(seriesPrefix.count).split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0] == Substring(route.calendarID), parts[1] == Substring(master) else {
                return false
            }
            guard let from = Double(parts[2]) else { return true }
            return start.timeIntervalSince1970 >= from - 1
        }
    }

    private static func masterID(_ eventID: String) -> String {
        eventID.split(separator: "_", maxSplits: 1).first.map(String.init) ?? eventID
    }
}

extension CalendarEditSpan {
    func hiding(_ eventInfoID: String, start: Date) -> String {
        switch self {
        case .thisEvent: return eventInfoID
        case .futureEvents: return PendingRemovals.seriesToken(eventInfoID: eventInfoID, from: start) ?? eventInfoID
        case .allEvents: return PendingRemovals.seriesToken(eventInfoID: eventInfoID, from: nil) ?? eventInfoID
        }
    }
}

struct Removed<Item> {
    let item: Item
    let index: Int
}

extension Array {
    mutating func take(where matches: (Element) -> Bool) -> Removed<Element>? {
        guard let index = firstIndex(where: matches) else { return nil }
        return Removed(item: remove(at: index), index: index)
    }
}

extension Array where Element: Identifiable {
    mutating func putBack(_ removed: Removed<Element>) {
        removeAll { $0.id == removed.item.id }
        insert(removed.item, at: Swift.min(Swift.max(removed.index, 0), count))
    }
}
