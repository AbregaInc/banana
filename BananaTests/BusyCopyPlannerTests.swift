import XCTest

final class BusyCopyPlannerTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var later: Date { now.addingTimeInterval(3_600) }
    private var earlier: Date { now.addingTimeInterval(-3_600) }

    private func wanted(_ id: String, _ fingerprint: Int = 1) -> BusyCopyPlanner.Desired {
        BusyCopyPlanner.Desired(appItemID: id, ledgerKey: "\(id)|work", fingerprint: fingerprint)
    }

    private func owned(_ eventID: String, etag: String = "e", end: Date? = nil) -> BusyCopyPlanner.Owned {
        BusyCopyPlanner.Owned(eventID: eventID, etag: etag, end: end ?? later)
    }

    func testExactOwnedMirrorsConvergeEvenWhenDevicesChooseDifferentKeys() {
        let content = ["Busy", "time", "8000", "9000"].joined(separator: "\u{1F}")
        let first = BusyCopyPlanner.Owned(eventID: "event-a", etag: "first", end: later, content: content)
        let second = BusyCopyPlanner.Owned(eventID: "event-b", etag: "second", end: later, content: content)
        let both = ["mirror-a": [first], "mirror-b": [second]]
        for key in ["mirror-a", "mirror-b", "mirror-new"] {
            var desired = wanted(key)
            desired.content = content
            let plan = BusyCopyPlanner.plan(desired: [desired], owned: both, recorded: [:], now: now)
            XCTAssertTrue(plan.writes.isEmpty)
            XCTAssertEqual(plan.matches.map(\.eventID), ["event-a"])
            XCTAssertEqual(plan.duplicates.map(\.eventID), ["event-b"])
            XCTAssertTrue(plan.unwanted.isEmpty)
        }
    }

    func testMirrorReuseRequiresIdenticalCoverageAndLeavesOtherWantedKeysAlone() {
        let timed = ["Busy", "time", "8000", "9000"].joined(separator: "\u{1F}")
        var desired = wanted("mirror-new")
        desired.content = timed
        var other = wanted("mirror-other")
        other.content = ["Busy", "day", "2026-11-01", "2026-11-02"].joined(separator: "\u{1F}")
        let copy = BusyCopyPlanner.Owned(eventID: "event", etag: "e", end: later, content: timed)
        let plan = BusyCopyPlanner.plan(desired: [desired, other], owned: ["mirror-other": [copy]], recorded: [:], now: now)
        XCTAssertEqual(plan.writes, [.create(index: 0), .update(index: 1, eventID: "event", etag: "e")])
        XCTAssertTrue(plan.duplicates.isEmpty)
        let mismatched = BusyCopyPlanner.plan(desired: [other], owned: ["mirror-old": [copy]], recorded: [:], now: now)
        XCTAssertEqual(mismatched.writes, [.create(index: 0)])
        XCTAssertTrue(mismatched.duplicates.isEmpty)
    }

    func testANewCalendarGetsOneCreatePerWantedBlock() {
        let plan = BusyCopyPlanner.plan(desired: [wanted("a"), wanted("b"), wanted("c")], owned: [:], recorded: [:], now: now)
        XCTAssertEqual(plan.creates, 3)
        XCTAssertEqual(plan.updates, 0)
        XCTAssertEqual(plan.removals, 0)
        XCTAssertEqual(plan.writes, [.create(index: 0), .create(index: 1), .create(index: 2)])
    }

    func testAnUnchangedCopyIsLeftAlone() {
        let recorded = ["a|work": BusyCopyPlanner.Recorded(eventID: "x", fingerprint: 1, etag: "e")]
        let plan = BusyCopyPlanner.plan(desired: [wanted("a")], owned: ["a": [owned("x")]], recorded: recorded, now: now)
        XCTAssertTrue(plan.writes.isEmpty)
    }

    func testAChangedOrUnrecordedCopyIsRewrittenInPlace() {
        let recorded = ["a|work": BusyCopyPlanner.Recorded(eventID: "x", fingerprint: 1, etag: "e")]
        let moved = BusyCopyPlanner.plan(desired: [wanted("a", 2)], owned: ["a": [owned("x")]], recorded: recorded, now: now)
        XCTAssertEqual(moved.writes, [.update(index: 0, eventID: "x", etag: "e")])
        let foreign = BusyCopyPlanner.plan(desired: [wanted("a")], owned: ["a": [owned("x", etag: "f")]], recorded: [:], now: now)
        XCTAssertEqual(foreign.writes, [.update(index: 0, eventID: "x", etag: "f")])
        XCTAssertEqual(foreign.creates, 0)
    }

    func testACopyAlreadySayingWhatIsWantedIsNeverWritten() {
        let wantedCopy = BusyCopyPlanner.Desired(appItemID: "a", ledgerKey: "a|work", fingerprint: 1, content: "Busy|10:00")
        let stale = ["a|work": BusyCopyPlanner.Recorded(eventID: "x", fingerprint: 1, etag: "old")]
        for recorded in [stale, [:]] {
            let plan = BusyCopyPlanner.plan(
                desired: [wantedCopy],
                owned: ["a": [BusyCopyPlanner.Owned(eventID: "x", etag: "new", end: later, content: "Busy|10:00")]],
                recorded: recorded, now: now)
            XCTAssertTrue(plan.writes.isEmpty, "a copy that already matches was written again")
            XCTAssertEqual(plan.matches, [.init(index: 0, eventID: "x", etag: "new")])
            XCTAssertEqual(plan.updates, 0)
        }
    }

    func testACopySayingSomethingElseIsRewrittenWhateverThisDeviceRecorded() {
        let recorded = ["a|work": BusyCopyPlanner.Recorded(eventID: "x", fingerprint: 1, etag: "e")]
        let plan = BusyCopyPlanner.plan(
            desired: [BusyCopyPlanner.Desired(appItemID: "a", ledgerKey: "a|work", fingerprint: 1, content: "Busy|10:00")],
            owned: ["a": [BusyCopyPlanner.Owned(eventID: "x", etag: "e", end: later, content: "Busy|10:05")]],
            recorded: recorded, now: now)
        XCTAssertEqual(plan.writes, [.update(index: 0, eventID: "x", etag: "e")])
        XCTAssertTrue(plan.matches.isEmpty)
    }

    func testDuplicatesKeepTheSameCopyOnEveryDevice() {
        let plan = BusyCopyPlanner.plan(desired: [wanted("a")], owned: ["a": [owned("y"), owned("x")]], recorded: [:], now: now)
        XCTAssertEqual(plan.duplicates.map(\.eventID), ["y"])
        XCTAssertEqual(plan.writes, [.update(index: 0, eventID: "x", etag: "e")])
        XCTAssertEqual(plan.removals, 1)
    }

    func testOnlyCurrentUnwantedCopiesAreCountedForRemoval() {
        let plan = BusyCopyPlanner.plan(desired: [], owned: ["gone": [owned("g")], "past": [owned("p", end: earlier)]],
                                        recorded: [:], now: now)
        XCTAssertEqual(Array(plan.unwanted.keys), ["gone"], "a block that is over protects nothing; removing it is churn")
        XCTAssertEqual(plan.removals, 1)
    }

    func testADeviceThatCannotReadRemindersLeavesTheirBlocksOnChosenCalendars() {
        let copies = ["task:walk": [owned("t")], "mirror-gone": [owned("m")]]
        func removed(read: Bool, reserves: Bool = true, chosen: Set<String> = ["work"]) -> Set<String> {
            let removals = BusyCopyRemovals(remindersWereRead: read, reservesTaskTime: reserves, chosenCalendars: chosen,
                                          choiceIsKnown: true)
            return Set(BusyCopyPlanner.plan(desired: [], owned: copies, recorded: [:], now: now,
                                            keeping: { removals.keeps($0, on: "work") }).unwanted.keys)
        }
        XCTAssertEqual(removed(read: false), ["mirror-gone"])
        XCTAssertEqual(removed(read: true), ["task:walk", "mirror-gone"], "a finished or deleted reminder frees its time")
        XCTAssertEqual(removed(read: false, reserves: false), ["task:walk", "mirror-gone"], "turning task time off clears it anywhere")
        XCTAssertEqual(removed(read: false, chosen: ["family"]), ["task:walk", "mirror-gone"], "leaving a calendar clears it from any device")
    }

    func testLeavingACalendarClearsItsPastBlocksToo() {
        let copies = ["mirror-over": [owned("p", end: earlier)], "mirror-ahead": [owned("a")], "task:over": [owned("t", end: earlier)]]
        func removed(chosen: Set<String>, known: Bool = true) -> Set<String> {
            let removals = BusyCopyRemovals(remindersWereRead: false, reservesTaskTime: true, chosenCalendars: chosen,
                                            choiceIsKnown: known)
            return Set(BusyCopyPlanner.plan(desired: [], owned: copies, recorded: [:], now: now,
                                            clearingPast: removals.clearsPast(on: "family"),
                                            keeping: { removals.keeps($0, on: "family") }).unwanted.keys)
        }
        XCTAssertEqual(removed(chosen: ["work"]), ["mirror-over", "mirror-ahead", "task:over"])
        XCTAssertEqual(removed(chosen: ["work", "family"]), ["mirror-ahead"], "history on a chosen calendar stays")
        XCTAssertEqual(removed(chosen: [], known: false), ["mirror-ahead"], "a device that does not know the choice leaves history alone")
    }

    private struct Server {
        var copies: [String: (eventID: String, etag: String, content: String)] = [:]
        var versions = 0
        var writes = 0

        mutating func write(_ item: String, content: String) {
            versions += 1
            writes += 1
            copies[item] = (copies[item]?.eventID ?? "event-\(item)", "v\(versions)", content)
        }

        func owned(readingContent: Bool) -> [String: [BusyCopyPlanner.Owned]] {
            copies.mapValues { [BusyCopyPlanner.Owned(eventID: $0.eventID, etag: $0.etag, end: Date.distantFuture,
                                                      content: readingContent ? $0.content : nil)] }
        }
    }

    private struct Device {
        var recorded: [String: BusyCopyPlanner.Recorded] = [:]

        mutating func pass(wanting items: [String: String], on server: inout Server, readingContent: Bool, now: Date) {
            let keys = items.keys.sorted()
            let desired = keys.map {
                BusyCopyPlanner.Desired(appItemID: $0, ledgerKey: "\($0)|work", fingerprint: items[$0]!.hashValue,
                                        content: readingContent ? items[$0] : nil)
            }
            let plan = BusyCopyPlanner.plan(desired: desired, owned: server.owned(readingContent: readingContent),
                                            recorded: recorded, now: now)
            for match in plan.matches {
                recorded[desired[match.index].ledgerKey] = .init(eventID: match.eventID,
                                                                 fingerprint: desired[match.index].fingerprint, etag: match.etag)
            }
            for write in plan.writes {
                let index: Int
                switch write {
                case .create(let i): index = i
                case .update(let i, _, _): index = i
                }
                let item = keys[index]
                server.write(item, content: items[item]!)
                recorded[desired[index].ledgerKey] = .init(eventID: server.copies[item]!.eventID,
                                                           fingerprint: desired[index].fingerprint,
                                                           etag: server.copies[item]!.etag)
            }
        }
    }

    func testTwoDevicesWantingTheSameBlocksSettleInsteadOfTakingTurns() {
        let wanted = ["travel-1": "Busy|15:35|15:45", "mirror-2": "Busy|09:00|10:00", "task-3": "Busy|12:00|12:30"]
        func run(readingContent: Bool) -> [Int] {
            var server = Server()
            var phone = Device(), iPad = Device()
            var writesPerRound: [Int] = []
            for _ in 0..<10 {
                let before = server.writes
                phone.pass(wanting: wanted, on: &server, readingContent: readingContent, now: now)
                iPad.pass(wanting: wanted, on: &server, readingContent: readingContent, now: now)
                writesPerRound.append(server.writes - before)
            }
            return writesPerRound
        }

        let byVersion = run(readingContent: false)
        XCTAssertEqual(byVersion.suffix(5), [6, 6, 6, 6, 6],
                       "the old rule: every round, both devices rewrite all three copies")
        let byContent = run(readingContent: true)
        XCTAssertEqual(byContent.first, 3, "the first device writes each block once")
        XCTAssertEqual(byContent.dropFirst().reduce(0, +), 0, "and then nobody writes again")
    }

    func testContentReadBackFromGoogleEqualsWhatWasWritten() {
        let wanted = Date(timeIntervalSince1970: 1_800_000_000.75)
        let stored = Date(timeIntervalSince1970: 1_800_000_000)
        let end = stored.addingTimeInterval(600)
        XCTAssertEqual(GoogleBusyBlocks.content(title: "Busy", start: wanted, end: end, isAllDay: false),
                       GoogleBusyBlocks.content(title: "Busy", start: stored, end: end, isAllDay: false))
        XCTAssertNotEqual(GoogleBusyBlocks.content(title: "Busy", start: stored, end: end, isAllDay: false),
                          GoogleBusyBlocks.content(title: "Busy", start: stored.addingTimeInterval(300), end: end, isAllDay: false))
        XCTAssertNotEqual(GoogleBusyBlocks.content(title: "Busy", start: stored, end: end, isAllDay: false),
                          GoogleBusyBlocks.content(title: "Lunch", start: stored, end: end, isAllDay: false))
        let body = GoogleBusyBlocks.body(title: "Busy", start: wanted, end: end, timeZoneID: "UTC",
                                         appItemID: "a", variant: "banana-beta")
        let sent = (body["start"] as? [String: Any])?["dateTime"] as? String
        XCTAssertEqual(sent.flatMap(GoogleCalendarDates.parseRFC3339), stored)
    }

    func testAllDayContentComparesDates() {
        let day = GoogleCalendarDates.parseDate("2026-12-01")!
        let next = GoogleCalendarDates.parseDate("2026-12-02")!
        XCTAssertEqual(GoogleBusyBlocks.content(title: "Busy", start: day, end: next, isAllDay: true),
                       GoogleBusyBlocks.content(title: "Busy", start: day, end: next, isAllDay: true))
        XCTAssertNotEqual(GoogleBusyBlocks.content(title: "Busy", start: day, end: next, isAllDay: true),
                          GoogleBusyBlocks.content(title: "Busy", start: day, end: next, isAllDay: false))
    }

    func testARefusedWriteWaitsUntilSomethingChanged() {
        var refusals = BusyCopyRefusals()
        refusals.refuse("a|work", fingerprint: 1, etag: "e", now: now)
        XCTAssertTrue(refusals.holds("a|work", fingerprint: 1, etag: "e", now: now.addingTimeInterval(60)),
                      "the same write over the same copy is not sent again a minute later")
        XCTAssertFalse(refusals.holds("a|work", fingerprint: 2, etag: "e", now: now), "a different write goes")
        XCTAssertFalse(refusals.holds("a|work", fingerprint: 1, etag: "f", now: now), "the copy changed: try again")
        XCTAssertFalse(refusals.holds("b|work", fingerprint: 1, etag: "e", now: now))
        XCTAssertFalse(refusals.holds("a|work", fingerprint: 1, etag: "e",
                                      now: now.addingTimeInterval(BusyCopyRefusals.quiet + 1)), "and in time anyway")
        refusals.clear("a|work")
        XCTAssertFalse(refusals.holds("a|work", fingerprint: 1, etag: "e", now: now))
        XCTAssertTrue(BusyCopyRefusals.isRefusal(status: 409))
        XCTAssertTrue(BusyCopyRefusals.isRefusal(status: 428))
        XCTAssertFalse(BusyCopyRefusals.isRefusal(status: 412), "a stale version is retried with the new one")
        XCTAssertFalse(BusyCopyRefusals.isRefusal(status: 502))
    }

    func testAPreviewOnlyAgreesWithTheSamePlan() {
        let shown = BusyCopyPreview(destinations: [.init(id: "w", title: "Work", creates: 12)], sources: ["Personal"])
        XCTAssertTrue(shown.agrees(with: shown))
        var more = shown
        more.destinations[0].creates = 13
        XCTAssertFalse(shown.agrees(with: more), "a yes for 12 is not a yes for 13")
        var elsewhere = shown
        elsewhere.destinations.append(.init(id: "p", title: "Personal", creates: 1))
        XCTAssertFalse(shown.agrees(with: elsewhere))
        XCTAssertEqual(elsewhere.creates, 13)
        XCTAssertEqual(elsewhere.changing.map(\.title), ["Work", "Personal"])
    }
}
