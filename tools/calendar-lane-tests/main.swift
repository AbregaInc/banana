import Foundation

typealias Interval = CalendarLanePlan.Interval
typealias Placement = CalendarLanePlan.Placement
let anchor = Date(timeIntervalSince1970: 0)
func interval(_ id: String, _ start: Double, _ end: Double) -> Interval {
    Interval(id: id, start: anchor.addingTimeInterval(start), end: anchor.addingTimeInterval(end))
}
func reference(_ items: [Interval]) -> [Placement] {
    let sorted = items.indices.sorted {
        let a = items[$0], b = items[$1]
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end < b.end }
        return a.id < b.id
    }
    var result: [Placement] = [], cluster: [Int] = []
    var clusterEnd = Date.distantPast
    func appendCluster() {
        var ends: [Date] = [], assigned: [(Int, Int)] = []
        for index in cluster {
            let item = items[index]
            if let lane = ends.firstIndex(where: { $0.timeIntervalSince(item.start) < 60 }) {
                ends[lane] = item.end; assigned.append((index, lane))
            } else { ends.append(item.end); assigned.append((index, ends.count - 1)) }
        }
        result += assigned.map { Placement(index: $0.0, lane: $0.1, laneCount: max(1, ends.count)) }
    }
    for index in sorted {
        if !cluster.isEmpty, clusterEnd.timeIntervalSince(items[index].start) < 60 {
            appendCluster(); cluster.removeAll(keepingCapacity: true); clusterEnd = .distantPast
        }
        cluster.append(index); clusterEnd = max(clusterEnd, items[index].end)
    }
    appendCluster(); return result
}
var checks = 0
func check(_ condition: Bool, _ message: String) {
    checks += 1
    precondition(condition, message)
}
let boundary = [interval("a", 0, 120), interval("b", 60, 180), interval("c", 121, 240)]
check(CalendarLanePlan.make(boundary).map(\.lane) == [0, 1, 0], "strict 60-second boundary")
check(CalendarLanePlan.make([]).isEmpty, "empty")
check(CalendarLanePlan.make([interval("z", 0, 100), interval("a", 0, 100)]).map(\.index) == [1, 0], "stable ID tie break")
let stretched = CalendarLanePlan.make([interval("all-day", 0, 86400), interval("morning", 3600, 7200), interval("collision", 3600, 7200), interval("later", 14400, 18000)])
check(stretched.first { $0.index == 3 }?.laneSpan == 2, "later event fills the remaining two thirds")
check(stretched.first { $0.index == 1 }?.laneSpan == 1, "simultaneous event keeps its own third")
check(stretched.first { $0.index == 0 }?.laneSpan == 1, "all-day block cannot cover shorter events")
let blocked = CalendarLanePlan.make([interval("long", 0, 86400), interval("a", 3600, 7200), interval("b", 3600, 7200), interval("c", 3600, 7200), interval("wide", 14400, 25200), interval("inside", 18000, 21600)])
check(blocked.first { $0.index == 4 }?.laneSpan == 1, "expansion stops at an overlapping event")
check(blocked.first { $0.index == 5 }?.laneSpan == 2, "an event farther right can still use its own empty neighbour")
for width: CGFloat in [7, 48, 96, 160, 187.214285714, 393, 1024] {
    for count in [1, 2, 7, 8, 13, 14, 100, 1000] {
        var previousEnd: CGFloat = 3
        for lane in 0..<count {
            let cell = CalendarLanePlan.horizontalSpan(width: width, inset: 3, lane: lane, lanes: count, span: 1)
            check(cell.lowerBound >= previousEnd && cell.upperBound > cell.lowerBound,
                  "every lane must occupy distinct space at width \(width) and count \(count)")
            check(cell.upperBound <= width - 3, "lane exceeds its day column")
            let expanded = CalendarLanePlan.horizontalSpan(width: width, inset: 3, lane: lane, lanes: count, span: count - lane)
            check(expanded.lowerBound == cell.lowerBound && abs(expanded.upperBound - (width - 3)) < 1e-8,
                  "expansion must reach the last lane without crossing the day edge")
            previousEnd = cell.upperBound
        }
        check(abs(previousEnd - (width - 3)) < 1e-8, "final lane must reach the usable edge")
    }
}
check(CalendarLanePlan.horizontalSpan(width: 160, inset: 3, lane: 0, lanes: 2, span: 1) == 3..<79, "sparse leading lane")
check(CalendarLanePlan.horizontalSpan(width: 160, inset: 3, lane: 1, lanes: 2, span: 1) == 81..<157, "sparse trailing lane")
check(CalendarLanePlan.horizontalSpan(width: 4, inset: 3, lane: 1, lanes: 2, span: 1) == 2..<2, "a collapsed column has no usable space")
for width: CGFloat in [64, 117.666666667, 187.214285714, 353, 1024] {
    let capacity = CalendarLanePlan.visibleMobileLanes(width: width)
    check(capacity >= 2, "each supported column shows two overlapping events")
    for lane in 0..<capacity where capacity > 2 {
        let full = CalendarLanePlan.horizontalSpan(width: width, inset: 3, lane: lane, lanes: capacity, span: 1)
        check(full.upperBound - full.lowerBound >= CalendarLanePlan.mobileTileWidth - 1e-8, "a third or later lane must fit readable text and a tap")
    }
    let tooMany = CalendarLanePlan.horizontalSpan(width: width, inset: 3, lane: capacity, lanes: capacity + 1, span: 1)
    check(tooMany.upperBound - tooMany.lowerBound < CalendarLanePlan.mobileTileWidth, "overflow begins at the first unreadably narrow lane")
}
check(CalendarLanePlan.visibleMobileLanes(width: 353) == 6, "the crowded phone day presents six readable lanes")
check(CalendarLanePlan.visibleMobileLanes(width: 117.666666667) == 2, "the crowded phone week presents two readable lanes")
check(CalendarLanePlan.visibleMobileLanes(width: 187.214285714) == 3, "the crowded tablet week presents three readable lanes")
check(CalendarLanePlan.visibleMobileLanes(width: 187, minimumTileWidth: 74) == 2, "larger text needs wider lanes")
check(CalendarLanePlan.visibleMobileLanes(width: 64, minimumTileWidth: 74) == 2, "a narrow split still shows two overlapping events")
let populatedDay = (0..<100).map { i in
    let start = Double(i * 600)
    return interval("stress-event-\(i)", start, start + (i.isMultiple(of: 10) ? 86400 : 1800))
}
let dayPlan = CalendarLanePlan.make(populatedDay)
let finalMeeting = dayPlan.first { $0.index == 99 }!
var rescheduledDay = populatedDay
rescheduledDay[1] = interval("stress-event-1", 99 * 600, 99 * 600 + 1800)
let movedPlan = CalendarLanePlan.make(rescheduledDay)
for width: CGFloat in [117.666666667, 187.214285714] {
    let capacity = CalendarLanePlan.visibleMobileLanes(width: width)
    check(finalMeeting.lane >= capacity,
          "the meeting opened by the phone and tablet overflow workflow must actually be outside the grid")
    check(dayPlan.first { $0.index == 1 }!.lane < capacity && movedPlan.first { $0.index == 1 }!.lane >= capacity,
          "the provider update must move the 00:10 tile into the 16:30 overflow list on both widths")
}

func mobileItems(_ intervals: [Interval]) -> [CalendarLanePlan.MobileItem] {
    CalendarLanePlan.make(intervals).map { placement in
        let item = intervals[placement.index]
        return .init(id: item.id, start: item.start, end: item.end, lane: placement.lane,
                     laneCount: placement.laneCount, laneSpan: placement.laneSpan)
    }
}

for step in 0...2048 {
    let width = CGFloat(step) / 4
    let desktop = CalendarLanePlan.desktopCapacity(width: width)
    let mobile = CalendarLanePlan.visibleMobileLanes(width: width)
    for (count, inset, minimum) in [(desktop, CalendarLanePlan.desktopInset, CGFloat(58)),
                                    (mobile, CalendarLanePlan.mobileInset, CGFloat(48))] {
        var previous: CGFloat?
        for lane in 0..<count {
            let frame = CalendarLanePlan.horizontalSpan(width: width, inset: inset, lane: lane, lanes: count, span: 1)
            check(frame.lowerBound >= 0 && frame.upperBound <= width, "a visible lane fits its column")
            if count > 2 {
                check(frame.upperBound - frame.lowerBound >= minimum - 0.0001, "an added lane must be readable")
            }
            if let previous, width >= 16 { check(abs(frame.lowerBound - previous - 2) < 0.0001, "adjacent lanes keep their gap") }
            previous = frame.upperBound
        }
        let full = CalendarLanePlan.horizontalSpan(width: width, inset: inset, lane: 0, lanes: count, span: count)
        check(abs(full.upperBound - full.lowerBound - max(0, width - 2 * inset)) < 0.0001, "a full span uses only the available space")
    }
}
for width in [CGFloat.infinity, -.infinity, .nan] {
    check(CalendarLanePlan.desktopCapacity(width: width) == 1 && CalendarLanePlan.visibleMobileLanes(width: width) == 1,
          "unknown viewport width keeps one fallback lane")
}



for width in [CGFloat(64), 80, 100, 125, 126, 144, 185, 186, 220, 880] {
    let capacity = CalendarLanePlan.desktopCapacity(width: width)
    let expected = width >= 186 ? 3 : 2
    check(capacity == expected, "two events always fit and a third gets at least 58 points after insets")
    if CalendarLanePlan.hasRoomForBadge(width: width, badge: 38) {
        check((width - 38 - 8 - 2 * CGFloat(capacity - 1)) / CGFloat(capacity) >= 58,
              "a nearby overflow button cannot cover the event title")
    }
    let entries = (0..<12).map { interval("busy-\($0)", 60, 900) } + [interval("next", 900, 960)]
    let inputs = mobileItems(entries)
    let original = CalendarLanePlan.slots(inputs, capacity: capacity)
    for index in inputs.indices {
        let focused = CalendarLanePlan.revealing(index, in: inputs, slots: original, capacity: capacity)
        check(focused[index] != nil, "an inspected event remains visible in a compressed day")
        check(focused.compactMap { $0 }.count == capacity + 1, "all other entries remain in overflow")
        check(focused.last == original.last, "a meeting at the exact end stays in its own slot")
        if original[index] != nil { check(focused == original, "visible events never swap lanes") }
    }
    check(CalendarLanePlan.revealing(nil, in: inputs, slots: original, capacity: capacity) == original,
          "dismissing inspection restores the original lanes")
}

let tomorrow = Date(timeIntervalSince1970: 86400)
let twoDays = (0..<200).map { i -> Interval in
    let start = Double(i / 100 * 86400 + i % 100 * 600)
    return interval("stress-event-\(i)", start, start + (i.isMultiple(of: 10) ? 86400 : 1800))
}
func followingDay(_ intervals: [Interval]) -> [CalendarLanePlan.MobileItem] {
    mobileItems(intervals.filter { $0.end > tomorrow && $0.start < tomorrow.addingTimeInterval(86400) })
}
var later = twoDays
later[10] = interval("stress-event-10", 9600, 9600 + 86400)
let beforeMove = followingDay(twoDays), afterMove = followingDay(later)
for capacity in [2, 3, 6] {
    let history = CalendarLanePlan.MobileHistory()
    let before = history.slots(for: beforeMove, on: tomorrow, capacity: capacity)
    let after = history.slots(for: afterMove, on: tomorrow, capacity: capacity)
    let watched = "stress-event-110"
    let old = before[beforeMove.firstIndex { $0.id == watched }!]
    check(old != nil && after[afterMove.firstIndex { $0.id == watched }!] == old, "a neighbouring-day reschedule must preserve the reading tile")
    for i in afterMove.indices {
        guard let slot = after[i] else { continue }
        for j in afterMove.indices where i < j && after[j]?.lane == slot.lane {
            check(afterMove[i].end.timeIntervalSince(afterMove[j].start) < 60 ||
                  afterMove[j].end.timeIntervalSince(afterMove[i].start) < 60,
                  "retaining lanes must never put overlapping events in the same slot")
        }
    }
    check(history.slots(for: afterMove, on: tomorrow, capacity: capacity) == after, "a duplicate snapshot must preserve the entire layout")
    check(history.slots(for: beforeMove, on: tomorrow, capacity: capacity) == before, "restoring the provider snapshot must restore every tile and overflow entry")
}
var seed: UInt64 = 0xCA1E2026
func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1; return seed }
for trial in 0..<60 {
    let capacity = 1 + Int(next() % 6)
    let intervals = (0..<40).map { i -> Interval in
        let start = Double(next() % 18000)
        return interval("meeting-\(i)", start, start + Double(next() % 10800))
    }
    let initial = mobileItems(intervals)
    let history = CalendarLanePlan.MobileHistory()
    let original = history.slots(for: initial, on: tomorrow, capacity: capacity)
    let chosen = trial % intervals.count
    var edited = intervals
    edited[chosen] = interval("meeting-\(chosen)", 300, 13200)
    edited.remove(at: (chosen + 1) % intervals.count)
    edited.append(interval("added", 600, 14400))
    let current = mobileItems(edited)
    let slots = history.slots(for: current, on: tomorrow, capacity: capacity)
    for i in current.indices {
        let item = current[i]
        if let old = initial.firstIndex(where: { $0.id == item.id && $0.start == item.start && $0.end == item.end }),
           let retained = original[old] {
            check(slots[i] != nil, "an unrelated provider edit cannot hide a previously readable meeting")
            if item.laneCount > capacity { check(slots[i]?.lane == retained.lane, "a saturated group must keep the unchanged slot") }
        }
        guard let slot = slots[i] else { continue }
        for j in current.indices where j > i && slots[j]?.lane == slot.lane {
            check(item.end.timeIntervalSince(current[j].start) < 60 || current[j].end.timeIntervalSince(item.start) < 60,
                  "random provider updates must preserve conflict-free visible lanes")
        }
    }
    check(history.slots(for: initial, on: tomorrow, capacity: capacity) == original, "Undo must restore the exact prior projection")
}
for count in [0, 1, 2, 10, 100, 300, 1000, 4000] {
    for trial in 0..<30 {
        let items = (0..<count).map { i -> Interval in
            let start = Double(next() % 180000) - 86000
            return interval("\(trial)-\(i)", start, start + Double(next() % 10000) - 100)
        }
        let actual = CalendarLanePlan.make(items)
        check(zip(actual, reference(items)).allSatisfy { $0.index == $1.index && $0.lane == $1.lane && $0.laneCount == $1.laneCount }, "oracle mismatch at \(count), \(trial)")
        let reversed = Array(items.reversed())
        let other = CalendarLanePlan.make(reversed)
        check(zip(actual, other).allSatisfy {
            items[$0.index].id == reversed[$1.index].id && $0.lane == $1.lane && $0.laneCount == $1.laneCount && $0.laneSpan == $1.laneSpan
        }, "source ordering changed lanes")
    }
}
if let path = CommandLine.arguments.dropFirst().first {
    var reports: [[String: Any]] = []
    var checksum = 0
    for count in [100, 300, 1000, 4000] {
        let items = (0..<count).map { i -> Interval in
            let start = Double(next() % 86400)
            return interval("event-\(i)", start, start + Double(next() % 7200) + 60)
        }
        let prepared = CalendarLanePlan.make(items)
        let variants: [(String, () -> [Placement])] = [
            ("old-cold-or-rebuild", { reference(items) }),
            ("prepared-cold-or-rebuild", { CalendarLanePlan.make(items) }),
            ("prepared-warm", { prepared })
        ]
        var samples = Array(repeating: [Double](), count: variants.count)
        for trial in 0..<201 {
            for offset in variants.indices {
                let index = (trial + offset) % variants.count
                let start = DispatchTime.now().uptimeNanoseconds
                let result = variants[index].1()
                checksum &+= result.reduce(0) { $0 &+ $1.index &+ $1.lane &+ $1.laneCount }
                samples[index].append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
        }
        for index in variants.indices {
            let sorted = samples[index].sorted()
            reports.append(["count": count, "policy": variants[index].0, "samplesMS": samples[index],
                "p50MS": sorted[100], "p95MS": sorted[190], "maxMS": sorted.last!,
                "retainedPlanBytes": prepared.count * MemoryLayout<Placement>.stride])
        }
    }
    let data = try JSONSerialization.data(withJSONObject: ["checks": checks, "checksum": checksum,
        "scope": "Release macOS pure lane layout; excludes views, input, compositor and Occurrence adaptation",
        "reports": reports], options: [.prettyPrinted, .sortedKeys])
    try data.write(to: URL(fileURLWithPath: path))
}
print("PASS: \(checks) lane layout parity and ordering checks")
