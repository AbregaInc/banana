import XCTest

@MainActor
final class PendingCalendarWriteRetryTests: XCTestCase {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private final class Provider {
        var events: [String: String] = [:]
        var failBeforeArriving: [Error] = []
        var loseAnswers: [Error] = []
        var sentIDs: [String] = []
        var written: [UUID] = []
        var journal: [CalendarWriteJournal.Line] = []

        func insert(_ entry: PendingCalendarWrite) throws -> (remoteID: String, calendarInfoID: String) {
            guard let id = entry.providerEventID else { throw URLError(.badURL) }
            sentIDs.append(id)
            if !failBeforeArriving.isEmpty { throw failBeforeArriving.removeFirst() }
            if events[id] == nil { events[id] = entry.input.title }
            if !loseAnswers.isEmpty { throw loseAnswers.removeFirst() }
            return (id, GoogleCalendarIDs.calendarInfoID("noor@plan.example"))
        }
    }

    private let clock = Clock()
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var input: CalendarEventInput {
        CalendarEventInput(title: "Lunch with Noor", start: clock.now, end: clock.now.addingTimeInterval(3_600),
                           isAllDay: false, location: "", notes: "", url: nil, availability: .busy,
                           alertMinutesBefore: 10)
    }

    private func store(_ calendar: Provider) -> PendingCalendarWriteStore {
        let store = PendingCalendarWriteStore(directory: folder, now: clock.now, clock: { [clock] in clock.now },
                                              jitter: { 1 })
        store.start(.init(
            write: { try calendar.insert($0) },
            outcome: { CalendarWriteOutcome.result(of: $0) },
            status: CalendarWriteJournal.status(of:),
            written: { entry, _, _ in calendar.written.append(entry.id) },
            journal: { calendar.journal.append($0) }))
        return store
    }

    func testANewEventThatFailedOfflineIsSentAgainAndCreatedOnce() async throws {
        let calendar = Provider()
        calendar.failBeforeArriving = [URLError(.notConnectedToInternet)]
        let store = store(calendar)
        await store.drain()
        let id = try store.enqueue(input: input, calendarID: "noor@plan.example", now: clock.now)
        await store.drain()
        let waiting = try XCTUnwrap(store.entry(id))
        XCTAssertEqual(waiting.state, .writing, "an offline create is not a failure")
        let due = try XCTUnwrap(waiting.retryAt)
        XCTAssertEqual(due, clock.now.addingTimeInterval(RetryPause.first))

        clock.now = due.addingTimeInterval(-1)
        await store.drain()
        XCTAssertEqual(calendar.sentIDs.count, 1, "nothing is resent before the pause ends")

        clock.now = due
        await store.drain()
        XCTAssertEqual(store.entry(id)?.state, .awaitingReadBack)
        XCTAssertEqual(calendar.events.count, 1)
        XCTAssertEqual(calendar.written, [id])
        XCTAssertEqual(Set(calendar.sentIDs).count, 1, "every attempt asks for the same event")
        XCTAssertEqual(calendar.journal.map(\.event), ["📅 change saved", "📅 change sending", "📅 change retry",
                                                       "📅 change sending", "📅 change sent"])
        XCTAssertTrue(calendar.journal[2].detail.hasSuffix("offline next 5s"), calendar.journal[2].detail)
    }

    func testALostAnswerIsSentAgainWithoutADuplicate() async throws {
        let calendar = Provider()
        calendar.loseAnswers = [URLError(.timedOut)]
        let store = store(calendar)
        let id = try store.enqueue(input: input, calendarID: "noor@plan.example", now: clock.now)
        await store.drain()
        XCTAssertEqual(calendar.events.count, 1)
        XCTAssertEqual(store.entry(id)?.state, .writing)
        clock.now = try XCTUnwrap(store.entry(id)?.retryAt)
        await store.drain()
        XCTAssertEqual(store.entry(id)?.state, .awaitingReadBack)
        XCTAssertEqual(calendar.events.count, 1, "the second send finds the event the first one made")
        XCTAssertEqual(calendar.sentIDs.count, 2)
        XCTAssertEqual(Set(calendar.sentIDs).count, 1)
    }

    func testEachTemporaryConditionIsSentAgainOnItsOwn() async throws {
        let calendar = Provider()
        let store = store(calendar)
        for (name, error) in CalendarWriteRetryTests.temporary {
            calendar.failBeforeArriving = [error]
            let id = try store.enqueue(input: input, calendarID: "noor@plan.example", now: clock.now)
            await store.drain()
            let due = try XCTUnwrap(store.entry(id)?.retryAt, name)
            XCTAssertEqual(store.entry(id)?.state, .writing, name)
            clock.now = due
            await store.drain()
            XCTAssertEqual(store.entry(id)?.state, .awaitingReadBack, name)
        }
        XCTAssertEqual(calendar.events.count, CalendarWriteRetryTests.temporary.count)
    }

    func testAStillRunningOperationWaitsOutTheServiceHold() async throws {
        let calendar = Provider()
        calendar.failBeforeArriving = [CloudOperationHeld(seconds: 65, reason: "409")]
        let store = store(calendar)
        let id = try store.enqueue(input: input, calendarID: "noor@plan.example", now: clock.now)
        await store.drain()
        XCTAssertEqual(store.entry(id)?.retryAt, clock.now.addingTimeInterval(65))
    }

    func testARefusedEventWaitsForTheirRetry() async throws {
        let calendar = Provider()
        calendar.failBeforeArriving = [GoogleCalendarError.api(status: 400, message: "Bad request")]
        let store = store(calendar)
        let id = try store.enqueue(input: input, calendarID: "noor@plan.example", now: clock.now)
        await store.drain()
        XCTAssertEqual(store.entry(id)?.state, .failed)
        XCTAssertEqual(calendar.journal.last?.event, "📅 change failed")
        clock.now = clock.now.addingTimeInterval(3_600)
        await store.drain()
        XCTAssertEqual(calendar.sentIDs.count, 1, "a refusal is not retried on its own")
        store.retry(id)
        await store.drain()
        XCTAssertEqual(store.entry(id)?.state, .awaitingReadBack)
        XCTAssertEqual(calendar.events.count, 1)
    }

    func testAWriteCutOffByARelaunchIsSentOnItsOwnAndCreatedOnce() async throws {
        let calendar = Provider()
        calendar.loseAnswers = [URLError(.networkConnectionLost)]
        let first = PendingCalendarWriteStore(directory: folder, now: clock.now, clock: { [clock] in clock.now },
                                              jitter: { 1 })
        let id = try first.enqueue(input: input, calendarID: "noor@plan.example", now: clock.now)
        let entry = try XCTUnwrap(first.entry(id))
        XCTAssertThrowsError(try calendar.insert(entry))
        let relaunched = store(calendar)
        await relaunched.drain()
        XCTAssertEqual(relaunched.entry(id)?.state, .awaitingReadBack)
        XCTAssertEqual(calendar.events.count, 1)
    }
}
