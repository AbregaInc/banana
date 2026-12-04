import XCTest

final class TravelCopyRefreshTests: XCTestCase {
    private let meeting = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let now = Date(timeIntervalSinceReferenceDate: 799_990_000)
    private let inputs = GoogleBusyBlocks.inputsHash(["travel-1", "work", "Travel to Lunch with Noor Haddad", "drive", "Cafe", "40.700,-74.000", "40.750,-73.990"])

    private func content(_ start: Date, _ end: Date, title: String = "Travel to Lunch with Noor Haddad") -> String {
        GoogleBusyBlocks.content(title: title, start: start, end: end, isAllDay: false)
    }

    private func wanted(minutes: Double, inputs: String? = nil, refreshable: Bool = true) -> BusyCopyPlanner.Desired {
        let start = meeting.addingTimeInterval(-minutes * 60)
        return BusyCopyPlanner.Desired(appItemID: "travel-1", ledgerKey: "travel-1|work", fingerprint: Int(minutes),
                                       content: content(start, meeting), inputs: inputs ?? self.inputs,
                                       refreshable: refreshable, start: start, end: meeting)
    }

    private func onGoogle(minutes: Double, age: TimeInterval, inputs: String?? = .some(nil),
                          title: String = "Travel to Lunch with Noor Haddad") -> BusyCopyPlanner.Owned {
        let start = meeting.addingTimeInterval(-minutes * 60)
        let stamp: String? = inputs ?? self.inputs
        return BusyCopyPlanner.Owned(eventID: "g1", etag: "e1", end: meeting, content: content(start, meeting, title: title),
                                     start: start, inputs: stamp, updated: now.addingTimeInterval(-age))
    }

    private func plan(_ want: BusyCopyPlanner.Desired, _ have: BusyCopyPlanner.Owned, at time: Date? = nil) -> BusyCopyPlanner.CalendarPlan {
        BusyCopyPlanner.plan(desired: [want], owned: ["travel-1": [have]], recorded: [:], now: time ?? now)
    }

    func testChangedInputsAreWrittenAtOnceWhoeverWroteIt() {
        let p = plan(wanted(minutes: 25, inputs: GoogleBusyBlocks.inputsHash(["travel-1", "other place"])),
                     onGoogle(minutes: 20, age: 10, inputs: .some(inputs)))
        XCTAssertEqual(p.writes, [.update(index: 0, eventID: "g1", etag: "e1")])
        XCTAssertTrue(p.held.isEmpty)
    }

    func testSameInputsAndAYoungBlockAreLeftEvenForABigDifference() {
        let p = plan(wanted(minutes: 35), onGoogle(minutes: 20, age: 30 * 60, inputs: .some(inputs)))
        XCTAssertTrue(p.writes.isEmpty)
        XCTAssertEqual(p.held.map(\.eventID), ["g1"])
    }

    func testSameInputsAnOldBlockAndUnderFiveMinutesAreLeft() {
        let p = plan(wanted(minutes: 24), onGoogle(minutes: 20, age: 2 * 3600, inputs: .some(inputs)))
        XCTAssertTrue(p.writes.isEmpty)
        XCTAssertEqual(p.held.count, 1)
    }

    func testSameInputsAnOldBlockAndFiveMinutesOrMoreAreWritten() {
        XCTAssertEqual(plan(wanted(minutes: 25), onGoogle(minutes: 20, age: CopyRefresh.travelRefreshHold + 1, inputs: .some(inputs))).writes,
                       [.update(index: 0, eventID: "g1", etag: "e1")])
        XCTAssertTrue(plan(wanted(minutes: 25), onGoogle(minutes: 20, age: CopyRefresh.travelRefreshHold - 1, inputs: .some(inputs))).writes.isEmpty)
    }

    func testAnUnstampedBlockIsAdoptedWhenOnlyItsTimesDifferALittle() {
        let adopted = plan(wanted(minutes: 22), onGoogle(minutes: 20, age: 60))
        XCTAssertTrue(adopted.writes.isEmpty)
        XCTAssertEqual(plan(wanted(minutes: 30), onGoogle(minutes: 20, age: 60)).writes.count, 1)
        XCTAssertEqual(plan(wanted(minutes: 20), onGoogle(minutes: 20, age: 60, title: "Travel to Somewhere else")).writes.count, 1)
        XCTAssertEqual(plan(wanted(minutes: 20), onGoogle(minutes: 20, age: 60)).matches.count, 1)
    }

    func testBusyCopiesAndTaskBlocksAreNeverHeld() {
        let p = plan(wanted(minutes: 22, refreshable: false), onGoogle(minutes: 20, age: 60, inputs: .some(inputs)))
        XCTAssertEqual(p.writes.count, 1)
    }

    func testACancelledSourceRemovesTheBlockWhoeverWroteIt() {
        let p = BusyCopyPlanner.plan(desired: [], owned: ["travel-1": [onGoogle(minutes: 20, age: 10, inputs: .some(inputs))]],
                                     recorded: [:], now: now)
        XCTAssertEqual(p.unwanted["travel-1"]?.map(\.eventID), ["g1"])
        XCTAssertTrue(p.writes.isEmpty)
    }

    func testTwoDevicesWithDifferentEstimatesConvergeWithNoRewrites() {
        var server: BusyCopyPlanner.Owned?
        var writes = 0
        var clock = now
        let estimates: [Double] = [20, 23]
        for pass in 0..<(3 * 3600 / 20) {
            let want = wanted(minutes: estimates[pass % 2])
            let p = BusyCopyPlanner.plan(desired: [want], owned: server.map { ["travel-1": [$0]] } ?? [:],
                                         recorded: [:], now: clock)
            for write in p.writes {
                writes += 1
                if case .create = write {} else { XCTFail("rewrote at pass \(pass)") }
                server = BusyCopyPlanner.Owned(eventID: "g1", etag: "e\(writes)", end: want.end!, content: want.content,
                                               start: want.start, inputs: want.inputs, updated: clock)
            }
            clock = clock.addingTimeInterval(20)
        }
        XCTAssertEqual(writes, 1)
    }
}
