import Foundation

enum CalendarLanePlan {
    struct Interval: Sendable {
        let id: String
        let start: Date
        let end: Date
    }
    struct Placement: Equatable, Sendable {
        let index: Int
        let lane: Int
        var laneCount: Int
        var laneSpan: Int = 1
    }

    private static let gap: CGFloat = 2
    private static let desktopTileWidth: CGFloat = 58
    static let desktopInset: CGFloat = 4
    static let mobileInset: CGFloat = 3
    static let mobileTileWidth: CGFloat = 78

    private static let leastLanes = 2

    private static func roomyLanes(width: CGFloat, inset: CGFloat, minimum: CGFloat) -> Int {
        guard width.isFinite else { return 1 }
        let count = (max(0, width - 2 * inset) + gap) / (minimum + gap)
        return max(1, Int(exactly: count.rounded(.down)) ?? 1)
    }

    private static func capacity(width: CGFloat, inset: CGFloat, minimum: CGFloat) -> Int {
        guard width.isFinite, width > 0 else { return 1 }
        return max(leastLanes, roomyLanes(width: width, inset: inset, minimum: minimum))
    }

    static func visibleMobileLanes(width: CGFloat, minimumTileWidth: CGFloat = mobileTileWidth) -> Int {
        capacity(width: width, inset: mobileInset, minimum: max(mobileTileWidth, minimumTileWidth))
    }

    struct MobileItem: Equatable {
        let id: String
        let start: Date
        let end: Date
        let lane: Int
        let laneCount: Int
        let laneSpan: Int
    }

    struct MobileSlot: Equatable {
        let lane: Int
        let count: Int
        let span: Int
    }

    static func desktopCapacity(width: CGFloat) -> Int {
        min(3, capacity(width: width, inset: desktopInset, minimum: desktopTileWidth))
    }

    static func hasRoomForBadge(width: CGFloat, badge: CGFloat) -> Bool {
        roomyLanes(width: width - badge, inset: desktopInset, minimum: desktopTileWidth) >= desktopCapacity(width: width)
    }

    static func slots(_ items: [MobileItem], capacity: Int) -> [MobileSlot?] {
        items.map { item in
            guard item.lane < capacity else { return nil }
            return MobileSlot(lane: item.lane, count: min(item.laneCount, capacity),
                              span: min(item.laneSpan, capacity - item.lane))
        }
    }

    static func revealing(_ selected: Int?, in items: [MobileItem], slots: [MobileSlot?],
                          capacity: Int) -> [MobileSlot?] {
        guard let selected, items.indices.contains(selected), slots.count == items.count,
              slots[selected] == nil, capacity > 0 else { return slots }
        let focus = items[selected]
        let lane = min(focus.laneCount, capacity) - 1
        guard lane >= 0 else { return slots }
        var result = slots
        for index in items.indices {
            guard let slot = slots[index], slot.lane <= lane, slot.lane + slot.span > lane,
                  items[index].start < focus.end, focus.start < items[index].end else { continue }
            result[index] = slot.lane == lane ? nil : MobileSlot(lane: slot.lane, count: slot.count,
                                                                 span: lane - slot.lane)
        }
        result[selected] = MobileSlot(lane: lane, count: lane + 1, span: 1)
        return result
    }

    final class MobileHistory {
        private struct Snapshot {
            let items: [MobileItem]
            let capacity: Int
            let slots: [MobileSlot?]
        }
        private var days: [Date: (current: Snapshot, previous: Snapshot?)] = [:]

        func retain(days mounted: [Date]) {
            for day in days.keys where !mounted.contains(day) { days.removeValue(forKey: day) }
        }

        func slots(for items: [MobileItem], on day: Date, capacity: Int) -> [MobileSlot?] {
            let history = days[day]
            if let current = history?.current, current.capacity == capacity, current.items == items { return current.slots }
            if let previous = history?.previous, previous.capacity == capacity, previous.items == items {
                days[day] = (previous, history?.current)
                return previous.slots
            }
            var slots = CalendarLanePlan.slots(items, capacity: capacity)
            if let current = history?.current, current.capacity == capacity,
               items.contains(where: { $0.laneCount > capacity }) {
                var held: [String: (item: MobileItem, lane: Int)] = [:]
                for (item, slot) in zip(current.items, current.slots) {
                    if let slot { held[item.id] = (item, slot.lane) }
                }
                var first = 0
                while first < items.count {
                    var next = first + 1, end = items[first].end
                    while next < items.count, end.timeIntervalSince(items[next].start) >= 60 {
                        end = max(end, items[next].end)
                        next += 1
                    }
                    if items[first].laneCount > capacity {
                        let group = first..<next
                        var pinned: [Int: Int] = [:]
                        for index in group {
                            let item = items[index]
                            if let old = held[item.id], old.item.start == item.start && old.item.end == item.end {
                                pinned[index] = old.lane
                            }
                        }
                        if pinned.contains(where: { slots[$0.key]?.lane != $0.value }) {
                            preserve(group: group, items: items, pinned: pinned, capacity: capacity, slots: &slots)
                        }
                    }
                    first = next
                }
            }
            days[day] = (Snapshot(items: items, capacity: capacity, slots: slots), history?.current)
            return slots
        }

        private func preserve(group: Range<Int>, items: [MobileItem], pinned: [Int: Int],
                              capacity: Int, slots: inout [MobileSlot?]) {
            var reserved = Array(repeating: [Int](), count: capacity)
            for index in group {
                if let lane = pinned[index] { reserved[lane].append(index) }
            }
            var cursor = Array(repeating: 0, count: capacity)
            var occupiedUntil = Array(repeating: Date.distantPast, count: capacity)
            for index in group {
                let item = items[index]
                var chosen = pinned[index]
                if chosen == nil {
                    func fits(_ lane: Int) -> Bool {
                        while cursor[lane] < reserved[lane].count {
                            let reservation = items[reserved[lane][cursor[lane]]]
                            if reservation.start > item.start { break }
                            occupiedUntil[lane] = max(occupiedUntil[lane], reservation.end)
                            cursor[lane] += 1
                        }
                        guard occupiedUntil[lane].timeIntervalSince(item.start) < 60 else { return false }
                        guard cursor[lane] < reserved[lane].count else { return true }
                        return item.end.timeIntervalSince(items[reserved[lane][cursor[lane]]].start) < 60
                    }
                    if item.lane < capacity, fits(item.lane) { chosen = item.lane }
                    else { chosen = (0..<capacity).first(where: fits) }
                }
                slots[index] = chosen.map { MobileSlot(lane: $0, count: capacity, span: 1) }
                if let chosen { occupiedUntil[chosen] = max(occupiedUntil[chosen], item.end) }
            }
        }
    }

    static func horizontalSpan(width: CGFloat, inset: CGFloat, lane: Int, lanes: Int, span: Int) -> Range<CGFloat> {
        let edge = min(inset, max(0, width) / 2)
        let available = max(0, width - 2 * edge)
        let gap = min(Self.gap, available / (2 * CGFloat(lanes)))
        let stride = (available + gap) / CGFloat(lanes)
        let start = edge + CGFloat(lane) * stride
        let end = min(edge + available, start + CGFloat(span) * stride - gap)
        return start..<max(start, end)
    }

    static func make(_ intervals: [Interval]) -> [Placement] {
        let sorted = intervals.indices.sorted {
            let a = intervals[$0], b = intervals[$1]
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            return a.id < b.id
        }
        var result: [Placement] = []
        result.reserveCapacity(intervals.count)
        var laneEnds: [Date] = []
        var clusterStart = 0
        var clusterEnd = Date.distantPast
        func finishCluster() {
            let cluster = clusterStart..<result.count
            var lanes = Array(repeating: [(start: Date, maxEnd: Date)](), count: laneEnds.count)
            for index in cluster {
                let placement = result[index], item = intervals[placement.index]
                let previous = lanes[placement.lane].last?.maxEnd ?? .distantPast
                lanes[placement.lane].append((item.start, max(previous, item.end)))
            }
            for index in cluster {
                result[index].laneCount = laneEnds.count
                let placement = result[index], item = intervals[placement.index]
                for lane in (placement.lane + 1)..<laneEnds.count {
                    let candidates = lanes[lane]
                    var low = 0, high = candidates.count
                    while low < high {
                        let middle = (low + high) / 2
                        if item.end.timeIntervalSince(candidates[middle].start) >= 60 { low = middle + 1 }
                        else { high = middle }
                    }
                    if low > 0, candidates[low - 1].maxEnd.timeIntervalSince(item.start) >= 60 { break }
                    result[index].laneSpan += 1
                }
            }
        }
        for index in sorted {
            let item = intervals[index]
            if !laneEnds.isEmpty, clusterEnd.timeIntervalSince(item.start) < 60 {
                finishCluster()
                clusterStart = result.count
                laneEnds.removeAll(keepingCapacity: true)
                clusterEnd = .distantPast
            }
            let lane = laneEnds.firstIndex { $0.timeIntervalSince(item.start) < 60 } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(item.end) }
            else { laneEnds[lane] = item.end }
            result.append(Placement(index: index, lane: lane, laneCount: 1))
            clusterEnd = max(clusterEnd, item.end)
        }
        finishCluster()
        return result
    }
}
