import Foundation

struct MeetingInfo {
    var address: String?
    var searchDetails: String?
    var isAvailabilityOnly = false
}

struct Occurrence {
    let id: Int
    var title: String
    let start: Date
    var notes: String
    var location: String
    var participant: String
    var email: String
    var organizer: String
    var meeting: MeetingInfo?
}

struct PlanSearchSnapshot {
    let occurrences: [Occurrence]
    let index: PlanSearchIndex

    func select(_ query: String, limit: Int, now: Date = Date(), calendar: Calendar = .current) -> [Occurrence] {
        index.select(query, in: occurrences, limit: limit, now: now, calendar: calendar)
    }
}

final class OccurrenceStore {
    static let shared = OccurrenceStore()
    private var cachedPlanSearchIndex: PlanSearchIndex?
    var occurrences: [Occurrence] = [] {
        didSet {
            cachedPlanSearchIndex = nil
        }
    }

    var planSearchIndex: PlanSearchIndex {
        if let cachedPlanSearchIndex { return cachedPlanSearchIndex }
        let index = PlanSearchIndex(
            occurrences,
            start: \.start,
            title: \.title,
            address: { $0.meeting?.address },
            searchDetails: { $0.meeting?.searchDetails },
            isAvailabilityOnly: { $0.meeting?.isAvailabilityOnly ?? true }
        )
        cachedPlanSearchIndex = index
        return index
    }

    func currentPlanSearchSnapshot() -> PlanSearchSnapshot {
        PlanSearchSnapshot(occurrences: occurrences, index: planSearchIndex)
    }
}

struct Query {
    let text: String
    let expected: [Int]
}

let now = Date(timeIntervalSince1970: 1_790_078_400)
let cases = [
    Query(text: "zircon", expected: [0]),
    Query(text: "handover", expected: [1]),
    Query(text: "atrium", expected: [2]),
    Query(text: "Haddad", expected: [3]),
    Query(text: "noor@plan.example", expected: [3]),
    Query(text: "opal", expected: [4]),
    Query(text: "project", expected: [5, 6, 7, 8, 9]),
    Query(text: "absentneedle", expected: [])
]

func fixture(_ multiplier: Int) -> [Occurrence] {
    var rows = (0..<(3823 * multiplier)).map { index in
        let i = index % 3823
        return Occurrence(id: index, title: i < 3094 ? "Project \(i % 25)" : "",
                          start: now.addingTimeInterval(Double(index + 1) * 60),
                          notes: i < 173 ? String(repeating: "sample note ", count: 51) : "",
                          location: i < 222 ? "Sample address" : "",
                          participant: i < 771 ? "Sample guest" : "",
                          email: i < 771 ? "guest@plan.example" : "",
                          organizer: i < 3094 ? "Sample organizer" : "")
    }
    for i in 0..<5 { rows[i].title = "Review" }
    rows[0].title = "Zircon review"
    rows[1].notes += "handover"
    rows[2].location = "Atrium"
    rows[3].participant = "Noor Haddad"
    rows[3].email = "noor@plan.example"
    rows[4].organizer = "Opal"
    for i in rows.indices {
        let row = rows[i]
        let details = [row.notes, row.participant, row.email, row.organizer].filter { !$0.isEmpty }.joined(separator: "\n")
        rows[i].meeting = MeetingInfo(address: row.location.isEmpty ? nil : row.location,
                                      searchDetails: details.isEmpty ? nil : details)
    }
    return rows
}

var runs: [[String: Any]] = []
for scale in [1, 4] {
    OccurrenceStore.shared.occurrences = fixture(scale)
    var casesData: [[String: Any]] = []
    var samples = Array(repeating: [Double](), count: cases.count)
    var answers = Array(repeating: [Int](), count: cases.count)
    for trial in 0..<21 {
        for offset in cases.indices {
            let i = (offset + trial) % cases.count
            let start = ProcessInfo.processInfo.systemUptime
            let rows = Replay.matchingPlanOccurrences(cases[i].text, limit: 5, now: now)
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            let ids = rows.map(\.id)
            if trial == 0 { answers[i] = ids } else { precondition(ids == answers[i]) }
            samples[i].append(elapsed)
        }
    }
    for i in cases.indices {
        casesData.append(["query": cases[i].text, "expected": cases[i].expected,
                          "actual": answers[i], "ms": samples[i]])
    }
    runs.append(["rows": OccurrenceStore.shared.occurrences.count, "cases": casesData])
}
var controls = fixture(1)
controls[0].meeting?.searchDetails = "hiddenword"
controls[0].meeting?.isAvailabilityOnly = true
controls[1].meeting?.searchDetails = "Café, Zürich"
controls[2].title = "Zürich review"
let isolated = Array(controls.prefix(3))
OccurrenceStore.shared.occurrences = isolated
for (query, expected) in [("hiddenword", []), ("zur", [2, 1]), ("rev caf", [1]), ("afé", [])] {
    let baseline = Replay.selectPlanOccurrences(query, in: isolated, limit: 5, now: now)
    let indexed = Replay.matchingPlanOccurrences(query, limit: 5, now: now)
    precondition(baseline.map(\.id) == expected, "Unexpected calendar match for \(query)")
    precondition(indexed.map(\.id) == expected, "Unexpected indexed calendar match for \(query)")
}
var mutated = isolated
mutated.append(Occurrence(id: 99, title: "Cobalt sync", start: now.addingTimeInterval(600),
                          notes: "", location: "", participant: "", email: "", organizer: "", meeting: nil))
OccurrenceStore.shared.occurrences = mutated
precondition(Replay.matchingPlanOccurrences("cobalt", limit: 5, now: now).map(\.id) == [99])
mutated[3].title = "Quartz sync"
OccurrenceStore.shared.occurrences = mutated
precondition(Replay.matchingPlanOccurrences("cobalt", limit: 5, now: now).isEmpty)
precondition(Replay.matchingPlanOccurrences("quartz", limit: 5, now: now).map(\.id) == [99])
mutated.removeLast()
OccurrenceStore.shared.occurrences = mutated
precondition(Replay.matchingPlanOccurrences("quartz", limit: 5, now: now).isEmpty)
let data = try JSONSerialization.data(withJSONObject: runs)
try FileHandle.standardOutput.write(contentsOf: data)
