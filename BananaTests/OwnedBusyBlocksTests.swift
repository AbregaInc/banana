import XCTest

@MainActor
final class OwnedBusyBlocksTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let variant = "banana"
    private var windowStart: Date { now.addingTimeInterval(-7 * 86_400) }
    private var windowEnd: Date { now.addingTimeInterval(104 * 86_400) }

    private func block(_ id: String, item: String, etag: String, startsIn offset: TimeInterval, title: String = "Busy",
                       status: String = "confirmed", variant: String = "banana") -> GoogleEvent {
        let start = now.addingTimeInterval(offset)
        var raw: [String: Any] = [
            "id": id, "status": status, "summary": title,
            "start": ["dateTime": GoogleCalendarDates.rfc3339(start)],
            "end": ["dateTime": GoogleCalendarDates.rfc3339(start.addingTimeInterval(1_800))],
            "creator": ["email": "noor@plan.example"],
            "extendedProperties": ["private": [GoogleBusyBlocks.variantKey: variant, GoogleBusyBlocks.itemIDKey: item]]]
        if !etag.isEmpty { raw["etag"] = etag }
        return try! JSONDecoder().decode(GoogleEvent.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    private func snapshot(_ events: [GoogleEvent], age: TimeInterval = 0, from start: Date? = nil, to end: Date? = nil)
        -> GoogleEventSync.Snapshot {
        GoogleEventSync.Snapshot(start: start ?? now.addingTimeInterval(-8 * 86_400), end: end ?? now.addingTimeInterval(106 * 86_400),
                                 fetchedAt: now.addingTimeInterval(-age), fullReadAt: now, syncToken: "t", events: events)
    }

    private func shared(_ snapshot: GoogleEventSync.Snapshot) -> [String: [OwnedBusyBlock]]? {
        OwnedBusyBlocks.inSharedRead(snapshot, variant: variant, from: windowStart, to: windowEnd, now: now)
    }

    func testTheSharedReadGivesTheBlocksTheFilteredReadWouldGive() throws {
        let events = [block("a", item: "mirror-1", etag: "1", startsIn: 3_600),
                      block("b", item: "mirror-2", etag: "2", startsIn: -9 * 86_400),
                      block("c", item: "mirror-3", etag: "3", startsIn: 105 * 86_400),
                      block("d", item: "mirror-4", etag: "4", startsIn: 3_600, status: "cancelled"),
                      block("e", item: "mirror-5", etag: "5", startsIn: 3_600, variant: "banana-beta")]
        var filtered: [String: [OwnedBusyBlock]] = [:]
        try OwnedBusyBlocks.collect([events[0]], variant: variant, into: &filtered)
        XCTAssertEqual(shared(snapshot(events)), filtered)
    }

    func testAnOldPartialOrVersionlessSharedReadIsNotUsed() {
        let events = [block("a", item: "mirror-1", etag: "1", startsIn: 3_600)]
        XCTAssertNotNil(shared(snapshot(events, age: 119)))
        XCTAssertNil(shared(snapshot(events, age: 120)))
        XCTAssertNil(shared(snapshot(events, age: -1)))
        XCTAssertNil(shared(snapshot(events, from: now)))
        XCTAssertNil(shared(snapshot(events, to: now.addingTimeInterval(90 * 86_400))))
        XCTAssertNil(shared(snapshot([block("a", item: "mirror-1", etag: "", startsIn: 3_600)])))
    }

    private final class Account {
        var events: [GoogleEvent] = []
        var liveReads = 0
        var ledger: [String: BusyCopyPlanner.Recorded] = [:]
        var memory = OwnedBlockReadMemory()
    }

    private func desired(_ item: String, startsIn offset: TimeInterval) -> BusyCopyPlanner.Desired {
        let start = now.addingTimeInterval(offset), end = start.addingTimeInterval(1_800)
        return BusyCopyPlanner.Desired(appItemID: item, ledgerKey: item, fingerprint: Int(offset),
                                       content: GoogleBusyBlocks.content(title: "Busy", start: start, end: end, isAllDay: false),
                                       start: start, end: end)
    }

    private func planned(_ owned: [String: [OwnedBusyBlock]]) -> [String: [BusyCopyPlanner.Owned]] {
        owned.mapValues { $0.map { BusyCopyPlanner.Owned(eventID: $0.eventID, etag: $0.etag, end: $0.end, content: $0.content,
                                                         start: $0.start, blocksTime: $0.blocksTime) } }
    }

    @discardableResult
    private func pass(_ account: Account, _ wanted: [BusyCopyPlanner.Desired], at time: Date? = nil,
                      sharedSees: [GoogleEvent]? = nil) -> BusyCopyPlanner.CalendarPlan? {
        let time = time ?? now
        let sharedRead = shared(snapshot(sharedSees ?? account.events)).map(planned)
        guard !OwnedBlockReads.sharedReadSettles(calendarID: "work", desired: wanted, shared: sharedRead,
                                                 recorded: account.ledger, memory: account.memory, now: time) else { return nil }
        account.liveReads += 1
        let plan = BusyCopyPlanner.plan(desired: wanted, owned: planned(shared(snapshot(account.events))!),
                                        recorded: account.ledger, now: now)
        for match in plan.matches {
            account.ledger[wanted[match.index].ledgerKey] = .init(eventID: match.eventID, fingerprint: wanted[match.index].fingerprint, etag: match.etag)
        }
        if plan.leavesGoogleAsItIs { account.memory.liveReadNeededNothing("work", at: time) } else { account.memory.disturbed("work") }
        return plan
    }

    func testAnUnchangedPassReadsNoOwnedBlocks() {
        let account = Account()
        account.events = [block("a", item: "mirror-1", etag: "1", startsIn: 3_600)]
        let wanted = [desired("mirror-1", startsIn: 3_600)]
        pass(account, wanted)
        XCTAssertEqual(account.liveReads, 1)
        for _ in 0..<5 { pass(account, wanted) }
        XCTAssertEqual(account.liveReads, 1)
    }

    func testKeptReminderBlocksDoNotCauseAReadEveryPass() {
        let shared = ["task:walk": [BusyCopyPlanner.Owned(eventID: "t", etag: "1", end: now.addingTimeInterval(3_600))]]
        var memory = OwnedBlockReadMemory()
        memory.liveReadNeededNothing("work", at: now)
        func settles(read: Bool) -> Bool {
            let removals = BusyCopyRemovals(remindersWereRead: read, reservesTaskTime: true, chosenCalendars: ["work"],
                                          choiceIsKnown: true)
            return OwnedBlockReads.sharedReadSettles(calendarID: "work", desired: [], shared: shared, recorded: [:],
                                                     memory: memory, now: now, keeping: { removals.keeps($0, on: "work") })
        }
        XCTAssertTrue(settles(read: false))
        XCTAssertFalse(settles(read: true))
    }

    func testPastBlocksOnALeftCalendarAreNotSettled() {
        let shared = ["mirror-1": [BusyCopyPlanner.Owned(eventID: "p", etag: "1", end: now.addingTimeInterval(-3_600))]]
        var memory = OwnedBlockReadMemory()
        memory.liveReadNeededNothing("family", at: now)
        func settles(clearingPast: Bool) -> Bool {
            OwnedBlockReads.sharedReadSettles(calendarID: "family", desired: [], shared: shared, recorded: [:],
                                              memory: memory, now: now, clearingPast: clearingPast)
        }
        XCTAssertTrue(settles(clearingPast: false))
        XCTAssertFalse(settles(clearingPast: true))
    }

    func testABlockAnotherDeviceChangedIsReadAgainAndPutBack() {
        let account = Account()
        account.events = [block("a", item: "mirror-1", etag: "1", startsIn: 3_600)]
        let wanted = [desired("mirror-1", startsIn: 3_600)]
        pass(account, wanted)
        account.events = [block("a", item: "mirror-1", etag: "2", startsIn: 7_200)]
        XCTAssertEqual(pass(account, wanted)?.writes, [.update(index: 0, eventID: "a", etag: "2")])
        XCTAssertEqual(account.liveReads, 2)
        account.events = [block("a", item: "mirror-1", etag: "3", startsIn: 3_600)]
        XCTAssertNotNil(pass(account, wanted), "the pass after a write reads again")
        XCTAssertNil(pass(account, wanted))
        account.events = []
        XCTAssertEqual(pass(account, wanted)?.writes, [.create(index: 0)])
    }

    func testABlockAnotherDeviceRewroteIdenticallyIsAdoptedFromALiveRead() {
        let account = Account()
        account.events = [block("a", item: "mirror-1", etag: "1", startsIn: 3_600)]
        let wanted = [desired("mirror-1", startsIn: 3_600)]
        pass(account, wanted)
        account.events = [block("a", item: "mirror-1", etag: "9", startsIn: 3_600)]
        XCTAssertEqual(pass(account, wanted)?.writes, [])
        XCTAssertEqual(account.ledger["mirror-1"]?.etag, "9")
        XCTAssertNil(pass(account, wanted))
    }

    func testAWantedChangeIsNeverPlannedFromTheSharedReadAlone() {
        let account = Account()
        account.events = [block("a", item: "mirror-1", etag: "1", startsIn: 3_600)]
        let wanted = [desired("mirror-1", startsIn: 3_600)]
        pass(account, wanted)
        let both = wanted + [desired("mirror-2", startsIn: 9_000)]
        let before = account.events
        account.events.append(block("b", item: "mirror-2", etag: "5", startsIn: 9_000))
        XCTAssertEqual(pass(account, both, sharedSees: before)?.writes, [], "the live read finds the copy another device just made")
    }

    func testTheLiveReadIsRepeatedAfterSixHours() {
        let account = Account()
        account.events = [block("a", item: "mirror-1", etag: "1", startsIn: 3_600)]
        let wanted = [desired("mirror-1", startsIn: 3_600)]
        pass(account, wanted)
        XCTAssertNil(pass(account, wanted, at: now.addingTimeInterval(6 * 3_600 - 1)))
        XCTAssertNotNil(pass(account, wanted, at: now.addingTimeInterval(6 * 3_600)))
    }

    func testCalendarsAreReadTogetherAndFailuresStayTheirOwn() async {
        struct Refused: Error {}
        var running = 0, most = 0
        let answers = await OwnedBlockReads.together(["a", "b", "c", "d"]) { key in
            running += 1
            most = max(most, running)
            try await Task.sleep(for: .milliseconds(50))
            running -= 1
            if key == "c" { throw Refused() }
            return key.uppercased()
        }
        XCTAssertEqual(most, 4)
        XCTAssertEqual(answers.count, 4)
        XCTAssertEqual(try answers["a"]?.get(), "A")
        XCTAssertThrowsError(try answers["c"]!.get())
    }
}
