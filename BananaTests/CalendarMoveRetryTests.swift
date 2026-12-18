import XCTest

@MainActor
final class CalendarMoveRetryTests: XCTestCase {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private final class Remote {
        var start: Date
        var end: Date
        var version = 1
        var failures: [Error] = []
        var changeBeforeNextApply: ((Remote) -> Void)?
        var applied: [String] = []
        var landed: [UUID] = []
        var progress: [CalendarMoveRecoveryStore.Progress] = []

        init(start: Date, length: TimeInterval) {
            self.start = start
            end = start.addingTimeInterval(length)
        }

        var tag: String { "v\(version)" }

        func prepare(_ intent: CalendarMoveIntent) throws -> CalendarMoveIntent.PreparedMove {
            let length = end.timeIntervalSince(start)
            let destination: Date
            switch intent.basis(currentStart: start) {
            case .conflict: throw GoogleCalendarError.changedElsewhere
            case .applied: destination = start
            case .from: destination = intent.destination
            }
            return .init(accountEmail: "noor@plan.example", calendarID: "noor@plan.example", eventID: intent.eventID,
                         expectedETag: tag, destinationStart: destination,
                         destinationEnd: destination.addingTimeInterval(length), isAllDay: false,
                         timeZoneID: "Europe/London", notifyGuests: false)
        }

        func apply(_ move: CalendarMoveIntent.PreparedMove) throws {
            if !failures.isEmpty { throw failures.removeFirst() }
            if let change = changeBeforeNextApply {
                changeBeforeNextApply = nil
                change(self)
                version += 1
            }
            switch move.reconcile(start: start, end: end, etag: tag) {
            case .alreadyApplied: return
            case .conflict: throw GoogleCalendarError.changedElsewhere
            case .sendIfUnchanged:
                applied.append(move.expectedETag)
                start = move.destinationStart
                end = move.destinationEnd
                version += 1
            }
        }
    }

    private let clock = Clock()
    private var folder: URL!
    private let nine = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var hour: TimeInterval { 3_600 }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func store(_ remote: Remote) async -> CalendarMoveRecoveryStore {
        let store = CalendarMoveRecoveryStore(directory: folder, now: { [clock] in clock.now }, jitter: { 1 })
        store.start(.init(
            prepare: { try remote.prepare($0) },
            apply: { try remote.apply($0) },
            outcome: { CalendarWriteOutcome.result(of: $0) },
            isStale: GoogleCalendarError.isStale,
            status: CalendarWriteJournal.status(of:),
            landed: { remote.landed.append($0.id) },
            report: { progress, _ in remote.progress.append(progress) }))
        await store.drain()
        return store
    }

    private func move(from: Date, to: Date, after earlier: CalendarMoveIntent? = nil) -> CalendarMoveIntent {
        CalendarMoveIntent(eventID: "plan-review", title: "Plan review", originalStart: from,
                           originalEnd: from.addingTimeInterval(hour), destination: to, scope: .occurrence,
                           createdAt: (earlier?.createdAt ?? clock.now).addingTimeInterval(1))
    }

    private func journalOnDisk() async throws -> [CalendarMoveIntent] {
        try await CalendarMoveJournal(directory: folder).pending()
    }

    func testAMoveRefusedWith412IsPreparedAgainAndLands() async throws {
        let remote = Remote(start: nine, length: hour)
        let store = await store(remote)
        remote.changeBeforeNextApply = { _ in }
        let first = move(from: nine, to: nine.addingTimeInterval(hour))
        let message = await store.perform(first)
        XCTAssertNil(message)
        XCTAssertEqual(remote.applied, ["v2"], "the second attempt carries the fresh version")
        XCTAssertEqual(remote.start, nine.addingTimeInterval(hour))
        XCTAssertTrue(store.pending.isEmpty)
        let journal = try await journalOnDisk()
        XCTAssertTrue(journal.isEmpty)
    }

    func testAMoveAfterA412DoesNotBlockTheNextMove() async throws {
        let remote = Remote(start: nine, length: hour)
        let store = await store(remote)
        remote.changeBeforeNextApply = { _ in }
        let first = move(from: nine, to: nine.addingTimeInterval(hour))
        _ = await store.perform(first)
        let second = move(from: nine.addingTimeInterval(hour), to: nine.addingTimeInterval(2 * hour), after: first)
        let message = await store.perform(second)
        XCTAssertNil(message)
        XCTAssertEqual(remote.start, nine.addingTimeInterval(2 * hour))
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testARealConflictWaitsButANewerMoveOfTheSameEventStillGoesThrough() async throws {
        let remote = Remote(start: nine, length: hour)
        let store = await store(remote)
        let elsewhere = nine.addingTimeInterval(1_800)
        remote.changeBeforeNextApply = { $0.start = elsewhere }
        let first = move(from: nine, to: nine.addingTimeInterval(hour))
        let refused = await store.perform(first)
        XCTAssertNotNil(refused)
        XCTAssertEqual(store.pending.map(\.id), [first.id])
        XCTAssertTrue(store.refused.contains(first.id))
        XCTAssertNil(store.retryAt[first.id], "a real conflict is not retried on its own")

        let second = move(from: nine.addingTimeInterval(1_800), to: nine.addingTimeInterval(3 * hour), after: first)
        let message = await store.perform(second)
        XCTAssertNil(message)
        XCTAssertEqual(remote.start, nine.addingTimeInterval(3 * hour))
        XCTAssertTrue(store.pending.isEmpty, "the newer move replaces the conflicted one")
        let journal = try await journalOnDisk()
        XCTAssertTrue(journal.isEmpty)
    }

    func testATemporaryFailureIsRetriedOnItsOwn() async throws {
        let remote = Remote(start: nine, length: hour)
        let store = await store(remote)
        for (name, error) in CalendarWriteRetryTests.temporary {
            let from = remote.start
            remote.failures = [error]
            let intent = move(from: from, to: from.addingTimeInterval(hour))
            let message = await store.perform(intent)
            XCTAssertNotNil(message, name)
            let due = try XCTUnwrap(store.retryAt[intent.id], name)
            XCTAssertFalse(store.refused.contains(intent.id), name)
            clock.now = due.addingTimeInterval(-1)
            await store.drain()
            XCTAssertEqual(remote.start, from, "\(name) waits for its pause")
            clock.now = due
            await store.drain()
            XCTAssertEqual(remote.start, from.addingTimeInterval(hour), name)
            XCTAssertTrue(store.pending.isEmpty, name)
            XCTAssertEqual(remote.landed.last, intent.id, name)
        }
    }

    func testANewerMoveReplacesOneStillWaitingToBeSent() async throws {
        let remote = Remote(start: nine, length: hour)
        let store = await store(remote)
        remote.failures = [URLError(.notConnectedToInternet)]
        let first = move(from: nine, to: nine.addingTimeInterval(hour))
        _ = await store.perform(first)
        XCTAssertEqual(remote.start, nine)

        let second = move(from: nine.addingTimeInterval(hour), to: nine.addingTimeInterval(2 * hour), after: first)
        let message = await store.perform(second)
        XCTAssertNil(message)
        XCTAssertEqual(remote.start, nine.addingTimeInterval(2 * hour))
        XCTAssertEqual(remote.applied.count, 1, "only the newer move is written")
        XCTAssertTrue(store.pending.isEmpty)
        let journal = try await journalOnDisk()
        XCTAssertTrue(journal.isEmpty)
    }

    func testAnOlderMoveFoundAfterANewerOneIsDropped() async throws {
        let remote = Remote(start: nine, length: hour)
        let store = await store(remote)
        remote.failures = [URLError(.notConnectedToInternet)]
        let first = move(from: nine, to: nine.addingTimeInterval(hour))
        let second = move(from: nine, to: nine.addingTimeInterval(2 * hour), after: first)
        _ = await store.perform(second)
        XCTAssertEqual(store.pending.map(\.id), [second.id])
        let dropped = await store.perform(first)
        XCTAssertNil(dropped)
        XCTAssertEqual(store.pending.map(\.id), [second.id])
        XCTAssertEqual(remote.applied.count, 0)
    }

    func testEachMoveReportsItsProgress() async throws {
        let remote = Remote(start: nine, length: hour)
        let store = await store(remote)
        remote.failures = [GoogleCalendarError.api(status: 503, message: nil)]
        let intent = move(from: nine, to: nine.addingTimeInterval(hour))
        _ = await store.perform(intent)
        let due = try XCTUnwrap(store.retryAt[intent.id])
        clock.now = due
        await store.drain()
        XCTAssertEqual(remote.progress, [.saved, .sending, .retry(status: "503", next: due), .sending, .sent])
        let line = CalendarWriteJournal.line(.retry(status: "503", next: due), move: intent, now: due.addingTimeInterval(-5))
        XCTAssertEqual(line.event, "📅 change retry")
        XCTAssertEqual(line.detail, "move op \(CalendarWriteJournal.short(intent.id)) event plan-rev 503 next 5s")
    }

    func testTheMoveRemembersEveryPlaceTheEventCouldStillBe() {
        let first = move(from: nine, to: nine.addingTimeInterval(hour))
        let second = move(from: nine.addingTimeInterval(hour), to: nine.addingTimeInterval(2 * hour), after: first)
            .superseding(first)
        XCTAssertEqual(second.alsoFrom, [nine])
        XCTAssertEqual(second.basis(currentStart: nine), .from(nine))
        XCTAssertEqual(second.basis(currentStart: nine.addingTimeInterval(hour)), .from(nine.addingTimeInterval(hour)))
        XCTAssertEqual(second.basis(currentStart: nine.addingTimeInterval(2 * hour)), .applied)
        XCTAssertEqual(second.basis(currentStart: nine.addingTimeInterval(1_800)), .conflict)
    }
}
