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

    private func move(from: Date, to: Date, after earlier: CalendarMoveIntent? = nil,
                      scope: CalendarMoveIntent.Scope = .occurrence) -> CalendarMoveIntent {
        CalendarMoveIntent(eventID: "plan-review", title: "Plan review", originalStart: from,
                           originalEnd: from.addingTimeInterval(hour), destination: to, scope: scope,
                           createdAt: (earlier?.createdAt ?? clock.now).addingTimeInterval(1))
    }

    private func shown(_ store: CalendarMoveRecoveryStore) -> PendingEventEdit? {
        CalendarChangeRules.overlays([], moves: store.pending, refusedMoves: store.refused)["plan-review"]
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
        XCTAssertEqual(message, .sent)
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
        XCTAssertEqual(message, .sent)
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
        XCTAssertEqual(refused, .refused(GoogleCalendarError.changedElsewhere.localizedDescription))
        XCTAssertEqual(store.pending.map(\.id), [first.id])
        XCTAssertTrue(store.refused.contains(first.id))
        XCTAssertNil(store.retryAt[first.id], "a real conflict is not retried on its own")

        let second = move(from: nine.addingTimeInterval(1_800), to: nine.addingTimeInterval(3 * hour), after: first)
        let message = await store.perform(second)
        XCTAssertEqual(message, .sent)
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
            XCTAssertEqual(message, .waiting, name)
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
        XCTAssertEqual(message, .sent)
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
        XCTAssertEqual(dropped, .sent)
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

    func testOnlyARefusalPutsAMoveBack() {
        typealias Feedback = CalendarMoveRecoveryStore.Feedback
        XCTAssertEqual(Feedback(.done, message: "Saved"), .sent)
        XCTAssertEqual(Feedback(.temporary("offline"), message: "offline"), .waiting)
        XCTAssertEqual(Feedback(.held("still running", seconds: 65), message: "still running"), .waiting)
        XCTAssertEqual(Feedback(.refused("403"), message: "Only the organizer can move it."),
                       .refused("Only the organizer can move it."))
        XCTAssertNil(Feedback.sent.error)
        XCTAssertNil(Feedback.waiting.error)
        XCTAssertEqual(Feedback.refused("Not yours").error, "Not yours")
    }

    func testAMoveIsShownAtItsNewPlaceWhileSavedHeldOrWaitingAndBackOnlyWhenRefused() async throws {
        let cases: [(String, Error?, CalendarMoveRecoveryStore.Feedback)] = [
            ("saved", nil, .sent),
            ("held", CloudOperationHeld(seconds: 65, reason: "409"), .waiting),
            ("offline", URLError(.notConnectedToInternet), .waiting),
            ("503", GoogleCalendarError.api(status: 503, message: nil), .waiting),
            ("not the organizer", GoogleCalendarError.notYours, .refused(GoogleCalendarError.notYours.localizedDescription)),
        ]
        for (name, failure, expected) in cases {
            let remote = Remote(start: nine, length: hour)
            remote.failures = failure.map { [$0] } ?? []
            let store = CalendarMoveRecoveryStore(
                directory: folder.appendingPathComponent(name), now: { [clock] in clock.now }, jitter: { 1 })
            let intent = move(from: nine, to: nine.addingTimeInterval(2 * hour))
            let feedback = await store.perform(intent, prepare: { try remote.prepare($0) },
                                               apply: { try remote.apply($0) },
                                               isStale: GoogleCalendarError.isStale,
                                               outcome: { CalendarWriteOutcome.result(of: $0) })
            XCTAssertEqual(feedback, expected, name)
            XCTAssertEqual(store.needingAttention.map(\.id), expected == .sent ? [] : [intent.id],
                           "\(name): the changes bar counts it only once it did not land")
            let overlay = shown(store)
            switch expected {
            case .sent:
                XCTAssertNil(overlay, "\(name): the calendar itself now has it")
                XCTAssertEqual(remote.start, intent.destination, name)
            case .waiting:
                XCTAssertEqual(overlay?.start, intent.destination, name)
                XCTAssertEqual(overlay?.end, intent.destination.addingTimeInterval(hour), name)
                XCTAssertEqual(overlay?.isFailed, false, name)
                XCTAssertEqual(overlay?.isPending, true, name)
            case .refused:
                XCTAssertNil(overlay?.start, "\(name) goes back")
                XCTAssertEqual(overlay?.isFailed, true, name)
                XCTAssertEqual(store.errors[intent.id], GoogleCalendarError.notYours.localizedDescription, name)
            }
        }
    }

    func testAMoveSavedByAnOlderBuildIsTriedOnLaunchAndLands() async throws {
        let remote = Remote(start: nine, length: hour)
        let intent = move(from: nine, to: nine.addingTimeInterval(hour))
        try await CalendarMoveJournal(directory: folder).enqueue(intent)
        let store = await store(remote)
        XCTAssertEqual(remote.start, nine.addingTimeInterval(hour))
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testARefusalIsKeptAcrossRelaunchesAndNotSentAgainOnItsOwn() async throws {
        let remote = Remote(start: nine, length: hour)
        let intent = move(from: nine, to: nine.addingTimeInterval(hour))
        try await CalendarMoveJournal(directory: folder).enqueue(intent)
        remote.failures = [GoogleCalendarError.notYours]
        let first = await store(remote)
        XCTAssertTrue(first.refused.contains(intent.id))
        let stored = try await journalOnDisk()
        XCTAssertEqual(stored.map(\.refusal), [GoogleCalendarError.notYours.localizedDescription])

        let relaunched = await store(remote)
        XCTAssertTrue(relaunched.refused.contains(intent.id))
        XCTAssertEqual(relaunched.errors[intent.id], GoogleCalendarError.notYours.localizedDescription)
        XCTAssertEqual(remote.progress.filter { $0 == .sending }.count, 1, "a stored refusal waits for the person")
        XCTAssertEqual(shown(relaunched)?.isFailed, true)

        let retried = await relaunched.retry(intent.id)
        XCTAssertEqual(retried, .sent)
        XCTAssertEqual(remote.start, nine.addingTimeInterval(hour))
        let journal = try await journalOnDisk()
        XCTAssertTrue(journal.isEmpty)
    }

    func testAMoveStoredBeforeSeriesSplitsStillReads() throws {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","eventID":"plan-review","title":"Plan review","originalStart":800000000,
        "originalEnd":800003600,"destination":800007200,"scope":"occurrence","createdAt":800000000,
        "prepared":{"accountEmail":"noor@plan.example","calendarID":"noor@plan.example","eventID":"plan-review",
        "expectedETag":"v1","destinationStart":800007200,"destinationEnd":800010800,"isAllDay":false,
        "timeZoneID":"Europe/London","notifyGuests":false}}
        """
        let intent = try JSONDecoder().decode(CalendarMoveIntent.self, from: Data(json.utf8))
        XCTAssertNil(intent.refusal)
        XCTAssertNil(intent.prepared?.following)
        XCTAssertEqual(intent.prepared?.expectedETag, "v1")
    }

    func testEachDragSpanBecomesTheMatchingMove() {
        XCTAssertEqual(CalendarMoveIntent.Scope(.thisEvent), .occurrence)
        XCTAssertEqual(CalendarMoveIntent.Scope(.futureEvents), .following)
        XCTAssertEqual(CalendarMoveIntent.Scope(.allEvents), .series)
    }

    private final class Series {
        var lines = ["RRULE:FREQ=WEEKLY;BYDAY=MO"]
        var made: [String: Data] = [:]
        var ends = 0
        var failures: [Error] = []
        var lostAnswers: [Error] = []

        func prepare(_ intent: CalendarMoveIntent) -> CalendarMoveIntent.PreparedMove {
            .init(accountEmail: "noor@plan.example", calendarID: "noor@plan.example", eventID: "standup",
                  expectedETag: "s1", destinationStart: intent.destination,
                  destinationEnd: intent.destination.addingTimeInterval(1_800), isAllDay: false,
                  timeZoneID: "Europe/London", notifyGuests: false,
                  following: .init(seriesID: intent.followingSeriesID, series: Data(#"{"summary":"Standup"}"#.utf8),
                                   linesBefore: lines, linesAfter: ["RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20270104"]))
        }

        func apply(_ move: CalendarMoveIntent.PreparedMove) throws {
            let following = try XCTUnwrap(move.following)
            if !failures.isEmpty { throw failures.removeFirst() }
            made[following.seriesID] = following.series
            switch GoogleEventRebase.endSeries(base: following.linesBefore, current: lines,
                                               cut: { _ in following.linesAfter }) {
            case .alreadyThere: break
            case .conflict: throw GoogleCalendarError.changedElsewhere
            case .send(let ended):
                lines = ended
                ends += 1
            }
            if !lostAnswers.isEmpty { throw lostAnswers.removeFirst() }
        }
    }

    private func store(_ series: Series) async -> CalendarMoveRecoveryStore {
        let store = CalendarMoveRecoveryStore(directory: folder, now: { [clock] in clock.now }, jitter: { 1 })
        store.start(.init(prepare: { series.prepare($0) }, apply: { try series.apply($0) },
                          outcome: { CalendarWriteOutcome.result(of: $0) }, isStale: GoogleCalendarError.isStale))
        await store.drain()
        return store
    }

    func testAThisAndFollowingDragWaitsInTheSameDurableQueueAndSplitsTheSeriesOnce() async throws {
        let series = Series()
        series.failures = [URLError(.notConnectedToInternet)]
        let store = await store(series)
        let intent = move(from: nine, to: nine.addingTimeInterval(hour), scope: .following)
        let feedback = await store.perform(intent)
        XCTAssertEqual(feedback, .waiting)
        XCTAssertEqual(shown(store)?.start, intent.destination)
        let saved = try await journalOnDisk()
        XCTAssertEqual(saved.first?.prepared?.following?.seriesID, intent.followingSeriesID)
        XCTAssertEqual(intent.followingSeriesID.count, 32)
        XCTAssertTrue(intent.followingSeriesID.allSatisfy { "0123456789abcdef".contains($0) })

        let newer = move(from: intent.destination, to: nine.addingTimeInterval(3 * hour), after: intent)
        let blocked = await store.perform(newer)
        XCTAssertEqual(blocked, .refused(CalendarMoveRecoveryStore.seriesBusy))
        XCTAssertEqual(store.pending.map(\.id), [intent.id], "the split in flight is never replaced halfway")

        series.lostAnswers = [URLError(.networkConnectionLost)]
        clock.now = try XCTUnwrap(store.retryAt[intent.id])
        let relaunched = await self.store(series)
        XCTAssertEqual(relaunched.pending.map(\.id), [intent.id], "the answer was lost, so it is still owed")
        XCTAssertEqual(shown(relaunched)?.start, intent.destination)
        clock.now = try XCTUnwrap(relaunched.retryAt[intent.id])
        await relaunched.drain()
        XCTAssertTrue(relaunched.pending.isEmpty)
        XCTAssertEqual(series.made.keys.sorted(), [intent.followingSeriesID], "one new series, however many tries")
        XCTAssertEqual(series.ends, 1, "the old series is ended once")
        let journal = try await journalOnDisk()
        XCTAssertTrue(journal.isEmpty)
    }
}
