import XCTest

final class GoogleEventRebaseTests: XCTestCase {
    private typealias Fields = GoogleEventPatch.Fields

    private struct Stale: Error {}
    private struct Conflict: Error {}

    private final class Remote {
        var fields: Fields
        var version: Int
        var sends: [(fields: Fields, ifMatch: String?)] = []
        var reads = 0
        var changeBeforeNextSend: ((inout Fields) -> Void)?

        init(_ fields: Fields, version: Int = 1) {
            self.fields = fields
            self.version = version
        }

        var tag: String { "v\(version)" }

        func copy() -> GoogleEventRebase.Copy<Void> {
            reads += 1
            return .init(fields: fields, version: tag, context: ())
        }

        func send(_ next: Fields, ifMatch: String?) throws {
            sends.append((next, ifMatch))
            if let change = changeBeforeNextSend {
                changeBeforeNextSend = nil
                change(&fields)
                version += 1
            }
            if let ifMatch, ifMatch != tag { throw Stale() }
            fields = next
            version += 1
        }
    }

    private let nine = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var original: Fields {
        Fields(title: "Plan review", start: nine, end: nine.addingTimeInterval(3_600), isAllDay: false,
               location: "Room 2", notes: "", availability: .busy, reminders: nil, timeZoneID: "Europe/London")
    }

    private func write(_ remote: Remote, base: Fields?, mine: Fields, expected: String?, earlier: [Fields] = [],
                       mustSend: Bool = false, initial: GoogleEventRebase.Copy<Void>? = nil,
                       ownChangeFirst: (() async throws -> Void)? = nil) async throws -> GoogleEventRebase.Written {
        try await GoogleEventRebase.write(
            base: base, mine: mine, expected: expected, earlier: earlier, mustSend: mustSend, initial: initial,
            ownChangeFirst: ownChangeFirst, read: { remote.copy() },
            send: { fields, _, ifMatch in try remote.send(fields, ifMatch: ifMatch) },
            isStale: { $0 is Stale }, conflict: { Conflict() })
    }

    func testChangesToDifferentFieldsAreKeptTogether() {
        var mine = original
        mine.title = "Plan review with Noor"
        var theirs = original
        theirs.location = "Room 5"
        guard case .merged(let merged, let changed) = GoogleEventRebase.merge(base: original, mine: mine, theirs: theirs) else {
            return XCTFail("different fields must not conflict")
        }
        XCTAssertTrue(changed)
        XCTAssertEqual(merged.title, "Plan review with Noor")
        XCTAssertEqual(merged.location, "Room 5")
        XCTAssertEqual(merged.start, original.start)
    }

    func testTheSameFieldChangedBothWaysIsAConflict() {
        var mine = original
        mine.start = nine.addingTimeInterval(3_600)
        mine.end = nine.addingTimeInterval(7_200)
        var theirs = original
        theirs.start = nine.addingTimeInterval(1_800)
        theirs.end = nine.addingTimeInterval(5_400)
        XCTAssertEqual(GoogleEventRebase.merge(base: original, mine: mine, theirs: theirs), .conflict)
    }

    func testAChangeAlreadyThereNeedsNoWrite() {
        var mine = original
        mine.notes = "Bring the draft"
        guard case .merged(_, let changed) = GoogleEventRebase.merge(base: original, mine: mine, theirs: mine) else {
            return XCTFail("an identical change is not a conflict")
        }
        XCTAssertFalse(changed)
    }

    func testOurOwnEarlierEditIsNotSomeoneElsesChange() {
        var first = original
        first.title = "Plan review (moved)"
        var mine = first
        mine.title = "Plan review with Noor"
        XCTAssertEqual(GoogleEventRebase.merge(base: original, mine: mine, theirs: first), .conflict)
        guard case .merged(let merged, true) = GoogleEventRebase.merge(base: original, mine: mine, theirs: first,
                                                                     earlier: [first]) else {
            return XCTFail("our earlier edit landing first must not block the newer one")
        }
        XCTAssertEqual(merged.title, "Plan review with Noor")
    }

    func testRemindersLeftAloneAreNeverWritten() {
        var mine = original
        mine.title = "Plan review with Noor"
        var theirs = original
        theirs.reminders = .custom([30])
        guard case .merged(let merged, _) = GoogleEventRebase.merge(base: original, mine: mine, theirs: theirs) else {
            return XCTFail("reminders were not touched")
        }
        XCTAssertNil(merged.reminders)
    }

    func testA412RebasesOnceAndLandsWhenTheFieldsDoNotOverlap() async throws {
        let remote = Remote(original)
        remote.changeBeforeNextSend = { $0.location = "Room 5" }
        var mine = original
        mine.title = "Plan review with Noor"
        let written = try await write(remote, base: original, mine: mine, expected: "v1")
        XCTAssertEqual(written, .sent)
        XCTAssertEqual(remote.sends.map(\.ifMatch), ["v1", "v2"], "the second send carries the fresh version")
        XCTAssertEqual(remote.fields.title, "Plan review with Noor")
        XCTAssertEqual(remote.fields.location, "Room 5", "their change survives")
    }

    func testA412StaysAConflictWhenTheSameFieldChanged() async throws {
        let remote = Remote(original)
        remote.changeBeforeNextSend = {
            $0.start = self.nine.addingTimeInterval(1_800)
            $0.end = self.nine.addingTimeInterval(5_400)
        }
        var mine = original
        mine.start = nine.addingTimeInterval(3_600)
        mine.end = nine.addingTimeInterval(7_200)
        do {
            _ = try await write(remote, base: original, mine: mine, expected: "v1")
            XCTFail("overlapping changes must stay a conflict")
        } catch {
            XCTAssertTrue(error is Conflict)
        }
        XCTAssertEqual(remote.sends.count, 1, "nothing is written over their change")
        XCTAssertEqual(remote.fields.start, nine.addingTimeInterval(1_800))
    }

    func testAChangeFoundBeforeSendingIsRebasedWithoutADoomedWrite() async throws {
        var theirs = original
        theirs.notes = "Agenda attached"
        let remote = Remote(theirs, version: 2)
        var mine = original
        mine.title = "Plan review with Noor"
        _ = try await write(remote, base: original, mine: mine, expected: "v1", initial: remote.copy())
        XCTAssertEqual(remote.sends.map(\.ifMatch), ["v2"])
        XCTAssertEqual(remote.fields.notes, "Agenda attached")
        XCTAssertEqual(remote.fields.title, "Plan review with Noor")
    }

    func testASecond412DuringTheRebaseIsAConflictNotALoop() async throws {
        let remote = Remote(original)
        remote.changeBeforeNextSend = { $0.location = "Room 5" }
        var mine = original
        mine.title = "Plan review with Noor"
        let result = try? await GoogleEventRebase.write(
            base: original, mine: mine, expected: "v1", read: { remote.copy() },
            send: { fields, _, ifMatch in
                try remote.send(fields, ifMatch: ifMatch)
                if remote.sends.count == 2 { throw Stale() }
            },
            isStale: { $0 is Stale }, conflict: { Conflict() })
        XCTAssertNil(result)
        XCTAssertEqual(remote.sends.count, 2)
    }

    func testASeriesEditComparesTheSeriesVersion() async throws {
        XCTAssertEqual(GoogleEventRebase.expectedVersion(patchesSeries: true, occurrence: "occurrence-1",
                                                         series: "v1"), "v1")
        XCTAssertEqual(GoogleEventRebase.expectedVersion(patchesSeries: false, occurrence: "occurrence-1",
                                                         series: "v1"), "occurrence-1")

        let unchanged = Remote(original)
        var mine = original
        mine.title = "Weekly plan review"
        let expected = GoogleEventRebase.expectedVersion(patchesSeries: true, occurrence: "occurrence-1", series: "v1")
        _ = try await write(unchanged, base: original, mine: mine, expected: expected, initial: unchanged.copy())
        XCTAssertEqual(unchanged.sends.map(\.ifMatch), ["v1"], "an untouched series is patched straight away")

        var theirs = original
        theirs.location = "Room 5"
        let changed = Remote(theirs, version: 2)
        _ = try await write(changed, base: original, mine: mine, expected: expected, initial: changed.copy())
        XCTAssertEqual(changed.sends.map(\.ifMatch), ["v2"], "a series changed elsewhere is caught before sending")
        XCTAssertEqual(changed.fields.location, "Room 5")
    }

    func testEndingTheSeriesFirstThenChangingSendsTheFreshVersion() async throws {
        let remote = Remote(original)
        var order: [String] = []
        var mine = original
        mine.title = "Last plan review"
        _ = try await write(remote, base: original, mine: mine, expected: "v1", mustSend: true, ownChangeFirst: {
            order.append("end series")
            remote.version += 1
        })
        XCTAssertEqual(order, ["end series"])
        XCTAssertEqual(remote.reads, 1, "the series is read again after it was ended")
        XCTAssertEqual(remote.sends.map(\.ifMatch), ["v2"], "the change never reuses the version from before")
        XCTAssertEqual(remote.fields.title, "Last plan review")
    }

    func testAWriteWithoutAVersionIsSentAgainOnce() async throws {
        let remote = Remote(original)
        var attempts = 0
        var mine = original
        mine.title = "Plan review with Noor"
        _ = try await GoogleEventRebase.write(
            base: nil, mine: mine, expected: nil, read: { remote.copy() },
            send: { fields, _, ifMatch in
                attempts += 1
                if attempts == 1 { throw Stale() }
                try remote.send(fields, ifMatch: ifMatch)
            },
            isStale: { $0 is Stale }, conflict: { Conflict() })
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(remote.fields.title, "Plan review with Noor")
    }

    func testAnAlreadyLandedChangeIsNotWrittenAgainUnlessItMust() async throws {
        var mine = original
        mine.title = "Plan review with Noor"
        let remote = Remote(mine, version: 2)
        let skipped = try await write(remote, base: original, mine: mine, expected: "v1", initial: remote.copy())
        XCTAssertEqual(skipped, .alreadyThere)
        XCTAssertTrue(remote.sends.isEmpty)
        let forced = try await write(remote, base: original, mine: mine, expected: "v1", mustSend: true,
                                     initial: remote.copy())
        XCTAssertEqual(forced, .sent)
        XCTAssertEqual(remote.sends.map(\.ifMatch), ["v2"])
    }

    func testEndingASeriesRebasesOnTheFreshRules() {
        let weekly = ["RRULE:FREQ=WEEKLY;BYDAY=MO"]
        let cut: ([String]) -> [String] = { $0.map { $0 + ";UNTIL=20261231T000000Z" } }
        XCTAssertEqual(GoogleEventRebase.endSeries(base: weekly, current: weekly, cut: cut), .send(cut(weekly)))
        XCTAssertEqual(GoogleEventRebase.endSeries(base: weekly, current: cut(weekly), cut: cut), .alreadyThere)
        XCTAssertEqual(GoogleEventRebase.endSeries(base: weekly, current: ["RRULE:FREQ=DAILY"], cut: cut), .conflict)
    }

    func testAnAnswerSentAgainAfterA412IsTriedOnce() async throws {
        var attempts = 0
        let value = try await GoogleEventRebase.once(isStale: { $0 is Stale }) { () async throws -> Int in
            attempts += 1
            if attempts == 1 { throw Stale() }
            return attempts
        }
        XCTAssertEqual(value, 2)
        attempts = 0
        do {
            _ = try await GoogleEventRebase.once(isStale: { $0 is Stale }) { () async throws -> Int in
                attempts += 1
                throw URLError(.badURL)
            }
            XCTFail("other errors pass through")
        } catch {
            XCTAssertEqual(attempts, 1)
        }
    }
}
