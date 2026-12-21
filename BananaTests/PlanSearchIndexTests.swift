import XCTest

final class PlanSearchIndexTests: XCTestCase {
    private struct TestRow: Equatable {
        var id: Int
        var title: String
        var start: Date
        var address: String? = nil
        var searchDetails: String? = nil
        var isAvailabilityOnly: Bool = false
        var hasMeeting: Bool = true
    }

    private func makeIndex(_ rows: [TestRow]) -> PlanSearchIndex {
        PlanSearchIndex(
            rows,
            start: \.start,
            title: \.title,
            address: { $0.hasMeeting ? $0.address : nil },
            searchDetails: { $0.hasMeeting ? $0.searchDetails : nil },
            isAvailabilityOnly: { !$0.hasMeeting || $0.isAvailabilityOnly }
        )
    }

    private func baselineSelect(_ query: String, in rows: [TestRow], limit: Int, now: Date, calendar: Calendar) -> [TestRow] {
        let wanted = ShellSearchRules.words(query)
        guard !wanted.isEmpty, limit > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        var titles: [TestRow] = []
        var details: [TestRow] = []
        for item in rows {
            let remaining = wanted.filter { !ShellSearchRules.containsPrefix($0, in: item.title) }
            if remaining.isEmpty {
                titles.append(item)
            } else if item.hasMeeting, !item.isAvailabilityOnly {
                if remaining.allSatisfy({ word in
                    ShellSearchRules.containsPrefix(word, in: item.address ?? "") ||
                        ShellSearchRules.containsPrefix(word, in: item.searchDetails ?? "")
                }) {
                    details.append(item)
                }
            }
        }
        func ordered(_ matches: [TestRow]) -> [TestRow] {
            matches.sorted { lhs, rhs in
                if (lhs.start >= today) != (rhs.start >= today) { return lhs.start >= today }
                return lhs.start >= today ? lhs.start < rhs.start : lhs.start > rhs.start
            }
        }
        let first = Array(ordered(titles).prefix(limit))
        return first.count == limit ? first : first + ordered(details).prefix(limit - first.count)
    }

    func testASCIIFoldedWordsMatchShellSearchRulesAcrossAllASCIIBytes() {
        let scalars = (0..<128).compactMap { UnicodeScalar($0) }.map(String.init).joined()
        var fast: [String] = []
        PlanSearchIndex.forEachFoldedWord(in: scalars) { fast.append($0) }
        XCTAssertEqual(fast, ShellSearchRules.words(scalars))

        for sample in ["", "   ", "noor@plan.example", "Q4-Review_2026!", "A1 b2 C3", "Project 12"] {
            var tokens: [String] = []
            PlanSearchIndex.forEachFoldedWord(in: sample) { tokens.append($0) }
            XCTAssertEqual(tokens, ShellSearchRules.words(sample), "Mismatch for \(sample)")
        }
    }

    func testParityForASCIIUnicodeCrossFieldAvailabilityAndLimits() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_790_078_400)
        let today = calendar.startOfDay(for: now)

        let rows = [
            TestRow(id: 0, title: "Zircon review", start: today.addingTimeInterval(-7200),
                    address: "Hidden room", searchDetails: "hiddenword", isAvailabilityOnly: true),
            TestRow(id: 1, title: "Review", start: today.addingTimeInterval(-3600),
                    address: "Atrium", searchDetails: "Café, Zürich"),
            TestRow(id: 2, title: "Zürich review", start: today.addingTimeInterval(3600),
                    address: "Sample address", searchDetails: "Noor Haddad\nnoor@plan.example"),
            TestRow(id: 3, title: "Café standup", start: today.addingTimeInterval(7200),
                    address: "Zürich West", searchDetails: "handover notes"),
            TestRow(id: 4, title: "Project alpha", start: today.addingTimeInterval(3600),
                    address: "North hall", searchDetails: "Project handover"),
            TestRow(id: 5, title: "Project beta", start: today.addingTimeInterval(3600),
                    address: "South hall", searchDetails: "Opal"),
            TestRow(id: 6, title: "Project past tie A", start: today.addingTimeInterval(-3600),
                    address: "Archive", searchDetails: "handover"),
            TestRow(id: 7, title: "Project past tie B", start: today.addingTimeInterval(-3600),
                    address: "Archive", searchDetails: "handover"),
            TestRow(id: 8, title: "Solo note", start: today.addingTimeInterval(1800),
                    address: "Should not match", searchDetails: "Should not match", hasMeeting: false)
        ]

        let sortedRows = rows.sorted { $0.start < $1.start }
        let unsortedRows = Array(rows.reversed())

        let queries = [
            "", "   ", "!!!",
            "zircon", "hiddenword", "hidden",
            "zur", "ZÜRICH", "cafe", "café", "afé",
            "rev caf", "rev zur", "review handover", "atrium cafe",
            "noor@plan.example", "haddad", "opal",
            "project", "proj", "pro pro",
            "should", "solo", "absentneedle"
        ]

        for dataset in [sortedRows, unsortedRows] {
            let index = makeIndex(dataset)
            for query in queries {
                for limit in [0, 1, 2, 3, 5, 6, 7, 20] {
                    let expected = baselineSelect(query, in: dataset, limit: limit, now: now, calendar: calendar)
                    let actual = index.select(query, in: dataset, limit: limit, now: now, calendar: calendar)
                    XCTAssertEqual(actual.map(\.id), expected.map(\.id),
                                   "Parity mismatch for query '\(query)' limit \(limit)")
                }
            }
        }
    }

    func testEqualStartTieBreakingInPastAndUpcomingTiers() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_790_078_400)
        let today = calendar.startOfDay(for: now)

        let rows = [
            TestRow(id: 10, title: "Sync", start: today.addingTimeInterval(-7200)),
            TestRow(id: 11, title: "Sync", start: today.addingTimeInterval(-3600)),
            TestRow(id: 12, title: "Sync", start: today.addingTimeInterval(-3600)),
            TestRow(id: 13, title: "Sync", start: today.addingTimeInterval(-3600)),
            TestRow(id: 14, title: "Sync", start: today.addingTimeInterval(0)),
            TestRow(id: 15, title: "Sync", start: today.addingTimeInterval(0)),
            TestRow(id: 16, title: "Sync", start: today.addingTimeInterval(3600))
        ]
        let index = makeIndex(rows)
        for limit in 1...8 {
            let expected = baselineSelect("sync", in: rows, limit: limit, now: now, calendar: calendar)
            let actual = index.select("sync", in: rows, limit: limit, now: now, calendar: calendar)
            XCTAssertEqual(actual.map(\.id), expected.map(\.id), "Tie-breaking mismatch for limit \(limit)")
        }
    }

    func testEmptyIndexReturnsEmpty() {
        let index = PlanSearchIndex()
        XCTAssertEqual(index.count, 0)
        XCTAssertTrue(index.matchingOffsets(for: "review", limit: 5, now: Date()).isEmpty)
    }

    func testCancelledTaskReturnsEmptyPromptly() async {
        let now = Date(timeIntervalSince1970: 1_790_078_400)
        let rows = (0..<200).map { i in
            TestRow(id: i, title: "Project \(i % 10)", start: now.addingTimeInterval(Double(i) * 60))
        }
        let index = makeIndex(rows)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return index.matchingOffsets(for: "project", limit: 6, now: now)
        }
        let result = await task.value
        XCTAssertTrue(result.isEmpty)
    }

    func testIndexInvalidationAfterAddingEditingAndRemovingOccurrences() {
        let now = Date(timeIntervalSince1970: 1_790_078_400)
        final class CachedBox {
            var rows: [TestRow] = [] {
                didSet { cached = nil }
            }
            private(set) var cached: PlanSearchIndex?
            private(set) var buildCount = 0

            func search(_ query: String, limit: Int, now: Date) -> [TestRow] {
                let index: PlanSearchIndex
                if let existing = cached {
                    index = existing
                } else {
                    index = PlanSearchIndex(
                        rows,
                        start: \.start,
                        title: \.title,
                        address: { $0.hasMeeting ? $0.address : nil },
                        searchDetails: { $0.hasMeeting ? $0.searchDetails : nil },
                        isAvailabilityOnly: { !$0.hasMeeting || $0.isAvailabilityOnly }
                    )
                    cached = index
                    buildCount += 1
                }
                return index.select(query, in: rows, limit: limit, now: now)
            }
        }

        let store = CachedBox()
        store.rows = [TestRow(id: 1, title: "Alpha review", start: now.addingTimeInterval(600))]
        XCTAssertNil(store.cached)
        XCTAssertEqual(store.search("alpha", limit: 5, now: now).map(\.id), [1])
        XCTAssertEqual(store.buildCount, 1)
        XCTAssertEqual(store.search("alpha", limit: 5, now: now).map(\.id), [1])
        XCTAssertEqual(store.buildCount, 1)

        store.rows.append(TestRow(id: 2, title: "Zircon launch", start: now.addingTimeInterval(1200)))
        XCTAssertNil(store.cached)
        XCTAssertEqual(store.search("zircon", limit: 5, now: now).map(\.id), [2])
        XCTAssertEqual(store.buildCount, 2)

        store.rows[1].title = "Opal launch"
        XCTAssertNil(store.cached)
        XCTAssertTrue(store.search("zircon", limit: 5, now: now).isEmpty)
        XCTAssertEqual(store.search("opal", limit: 5, now: now).map(\.id), [2])
        XCTAssertEqual(store.buildCount, 3)

        store.rows.removeLast()
        XCTAssertNil(store.cached)
        XCTAssertTrue(store.search("opal", limit: 5, now: now).isEmpty)
        XCTAssertEqual(store.buildCount, 4)
    }

    func testOccurrenceStoreInvalidatesSearchIndexAndAssistantWorkspaceAwaitsSearch() throws {
        let storeSource = try String(
            contentsOf: SourceTree.root.appendingPathComponent("Banana/Model/OccurrenceStore.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(storeSource.contains("cachedPlanSearchIndex = nil"))
        XCTAssertTrue(storeSource.contains("planSearchIndexTask = nil"))
        XCTAssertTrue(storeSource.contains("func planSearchSnapshot() async -> PlanSearchSnapshot"))

        let assistantSource = try String(
            contentsOf: SourceTree.root.appendingPathComponent("Banana/Pi/AssistantWorkspace.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(assistantSource.contains("let found = await calendarSearch(query)"))
        XCTAssertTrue(assistantSource.contains("private static func calendarSearch(_ query: String) async ->"))
        XCTAssertTrue(assistantSource.contains("await ShellSearch.searchPlanOccurrences(query, limit: 7)"))
    }
}
