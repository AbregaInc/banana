import Foundation

enum PlanningWindowSlice {
    static func replacing<Item>(_ cached: [Item], with fresh: [Item], from lo: Date, to hi: Date,
                                span: (Item) -> (start: Date, end: Date?)) -> [Item] {
        func touches(_ item: Item) -> Bool {
            let (start, end) = span(item)
            return start < hi && max(end ?? start, start.addingTimeInterval(1)) > lo
        }
        return cached.filter { !touches($0) } + fresh.filter { touches($0) }
    }

    static func keepingUncovered<Item>(_ fresh: [Item], known: [Item], complete: Bool, covered: Set<String>,
                                       from lo: Date, to hi: Date,
                                       calendarID: (Item) -> String?, id: (Item) -> String?,
                                       span: (Item) -> (start: Date, end: Date?)) -> [Item] {
        guard !complete else { return fresh }
        var seen = Set(fresh.compactMap(id))
        var kept: [Item] = []
        for item in known {
            guard let calendar = calendarID(item), !covered.contains(calendar) else { continue }
            let (start, end) = span(item)
            guard (end ?? start) > lo, start < hi else { continue }
            if let key = id(item), !seen.insert(key).inserted { continue }
            kept.append(item)
        }
        return fresh + kept
    }
}
