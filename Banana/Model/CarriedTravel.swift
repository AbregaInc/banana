import Foundation

enum CarriedTravel {
    static let tolerance: TimeInterval = 60

    static func rows<Row>(from previous: [Row], isLocalTravel: (Row) -> Bool, id: (Row) -> String,
                          span: (Row) -> (start: Date, end: Date), blockIDs: Set<String>,
                          meetings: [(start: Date, end: Date)], after now: Date) -> [Row] {
        let local = previous.filter { isLocalTravel($0) && span($0).end > now }
        guard !local.isEmpty else { return [] }
        let starts = meetings.map(\.start).sorted()
        let ends = meetings.map(\.end).sorted()
        return local.filter { row in
            blockIDs.contains(id(row)) || holds(starts, near: span(row).end) || holds(ends, near: span(row).start)
        }
    }

    static func rechecked<Row>(_ base: [Row], travel: [Row], carried: Bool, id: (Row) -> String) -> [Row]? {
        guard carried || !travel.isEmpty else { return nil }
        return replacing(base, with: travel, id: id)
    }

    static func replacing<Row>(_ rows: [Row], with travel: [Row], id: (Row) -> String) -> [Row] {
        guard !travel.isEmpty else { return rows }
        let replaced = Set(travel.map(id))
        return rows.filter { !replaced.contains(id($0)) } + travel
    }

    private static func holds(_ sorted: [Date], near date: Date) -> Bool {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] <= date.addingTimeInterval(-tolerance) { low = middle + 1 } else { high = middle }
        }
        return low < sorted.count && sorted[low] < date.addingTimeInterval(tolerance)
    }
}
