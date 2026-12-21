#if DEBUG && targetEnvironment(simulator)
import Darwin
import Foundation

@MainActor
enum PlanSearchBenchmark {
    struct Sample: Codable {
        let scale: Int
        let rows: Int
        let query: String
        let trial: Int
        let indexPayloadBytes: Int
        let phase: String
        let wallMS: Double
        let cpuMS: Double
        let matchCount: Int
    }

    private static let now = Date(timeIntervalSince1970: 1_790_078_400)

    private static let queries = [
        "zircon",
        "handover",
        "atrium",
        "Haddad",
        "noor@plan.example",
        "opal",
        "project",
        "absentneedle"
    ]

    private static func fixture(_ multiplier: Int) -> [Occurrence] {
        var rows = (0..<(3823 * multiplier)).map { index in
            let i = index % 3823
            let start = now.addingTimeInterval(Double(index + 1) * 60)
            let notes = i < 173 ? String(repeating: "sample note ", count: 51) : ""
            let location = i < 222 ? "Sample address" : ""
            let participant = i < 771 ? "Sample guest" : ""
            let email = i < 771 ? "guest@plan.example" : ""
            let organizer = i < 3094 ? "Sample organizer" : ""
            let details = [notes, participant, email, organizer].filter { !$0.isEmpty }.joined(separator: "\n")
            let meeting = MeetingInfo(
                start: start,
                end: start.addingTimeInterval(1800),
                coordinate: nil,
                address: location.isEmpty ? nil : location,
                isVirtual: location.isEmpty,
                title: i < 3094 ? "Project \(i % 25)" : "",
                eventID: "bench-\(index)",
                searchDetails: details.isEmpty ? nil : details
            )
            return Occurrence(
                id: "bench-\(index)",
                source: .external,
                behavior: .event,
                schedule: .init(mode: .fixed),
                title: i < 3094 ? "Project \(i % 25)" : "",
                icon: "calendar",
                tint: .blue,
                start: start,
                end: start.addingTimeInterval(1800),
                meeting: meeting
            )
        }
        for i in 0..<5 { rows[i].title = "Review" }
        rows[0].title = "Zircon review"
        let details = rows[1].meeting?.searchDetails ?? ""
        rows[1].meeting?.searchDetails = details + "\nhandover"
        rows[2].meeting?.address = "Atrium"
        rows[3].meeting?.searchDetails = "Noor Haddad\nnoor@plan.example"
        rows[4].meeting?.searchDetails = "Opal"
        return rows
    }

    static func run(to url: URL) throws {
        let initial = [
            Occurrence(id: "inv-0", source: .authored, behavior: .event,
                       schedule: .init(mode: .fixed), title: "Alpha review", icon: "calendar", tint: .blue,
                       start: now.addingTimeInterval(600))
        ]
        var addedItem = Occurrence(id: "inv-1", source: .authored, behavior: .event,
                                   schedule: .init(mode: .fixed), title: "Zircon launch", icon: "calendar", tint: .blue,
                                   start: now.addingTimeInterval(1200))
        let added = initial + [addedItem]
        addedItem.title = "Opal launch"
        let edited = initial + [addedItem]
        OccurrenceStore.shared.verifyStressPlanSearchReplacement(
            initial,
            added: added,
            edited: edited,
            removed: initial,
            at: now
        )

        var samples: [Sample] = []
        for scale in [1, 4] {
            let rows = fixture(scale)
            let index = PlanSearchIndex(rows)
            let payloadBytes = index.indexPayloadBytes

            for query in queries {
                let expected = ShellSearch.selectPlanOccurrences(query, in: rows, limit: 6, now: now).map(\.id)
                let indexed = index.select(query, in: rows, limit: 6, now: now).map(\.id)
                precondition(indexed == expected, "Indexed search mismatch for \(query)")
            }

            for trial in 0..<9 {
                for offset in queries.indices {
                    let query = queries[(offset + trial) % queries.count]
                    var phases = ["baseline", "cold", "warm"]
                    if !trial.isMultiple(of: 2) { phases.reverse() }
                    for phase in phases {
                        let cpu = clock()
                        let start = ProcessInfo.processInfo.systemUptime
                        let matches: [Occurrence]
                        switch phase {
                        case "baseline":
                            matches = ShellSearch.selectPlanOccurrences(query, in: rows, limit: 6, now: now)
                        case "cold":
                            matches = PlanSearchIndex(rows).select(query, in: rows, limit: 6, now: now)
                        default:
                            matches = index.select(query, in: rows, limit: 6, now: now)
                        }
                        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
                        let cpuMS = Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC)
                        samples.append(.init(
                            scale: scale,
                            rows: rows.count,
                            query: query,
                            trial: trial,
                            indexPayloadBytes: payloadBytes,
                            phase: phase,
                            wallMS: elapsed,
                            cpuMS: cpuMS,
                            matchCount: matches.count
                        ))
                    }
                }
            }
        }
        try JSONEncoder().encode(samples).write(to: url, options: .atomic)
    }
}
#endif
