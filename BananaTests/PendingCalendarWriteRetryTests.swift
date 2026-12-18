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

    func testANeverConfirmedOperationBacksOffToHalfAnHourAndIsJournaledOncePerHour() async throws {
        let calendar = Provider()
        calendar.failBeforeArriving = Array(repeating: CloudOperationHeld(seconds: 65, reason: "409"), count: 12)
        let store = store(calendar)
        let id = try store.enqueue(input: input, calendarID: "noor@plan.example", now: clock.now)
        let began = clock.now
        var waits: [TimeInterval] = []
        var quiet = CalendarWriteJournal.Quiet()
        var noted: [CalendarWriteJournal.Phase: [TimeInterval]] = [:]
        var read = 0
        func note() {
            for line in calendar.journal[read...] where quiet.admits(line, now: clock.now) {
                noted[line.phase, default: []].append(clock.now.timeIntervalSince(began))
            }
            read = calendar.journal.count
        }
        for _ in 0..<12 {
            await store.drain()
            note()
            let due = try XCTUnwrap(store.entry(id)?.retryAt)
            waits.append(due.timeIntervalSince(clock.now))
            clock.now = due
        }
        XCTAssertEqual(waits, [65, 65, 65, 65, 80, 160, 320, 640, 1_280, 1_800, 1_800, 1_800])
        XCTAssertEqual(noted[.retry], [0, 4_540], "nearly two hours of retries leave two lines")
        XCTAssertEqual(noted[.sending], [0], "the quiet resends are not noted either")
        await store.drain()
        note()
        XCTAssertEqual(noted[.sending], [0])
        XCTAssertEqual(noted[.sent], [8_140])
        XCTAssertEqual(store.entry(id)?.state, .awaitingReadBack)
        XCTAssertEqual(calendar.events.count, 1)
    }

    private func olderBuildFailure(_ error: String) -> PendingCalendarWrite {
        var entry = PendingCalendarWrite(input: input, calendarID: "noor@plan.example", createdAt: clock.now)
        entry.input.clientOperationID = entry.id
        entry.state = .failed
        entry.lastError = error
        entry.attempts = 1
        return entry
    }

    private func saveAsOlderBuild(_ entries: [PendingCalendarWrite]) throws {
        try JSONEncoder().encode(entries).write(to: folder.appendingPathComponent("pending-calendar-writes.json"))
    }

    func testFailuresAnOlderBuildSavedThatCanStillSucceedAreSentAgainOnLaunch() async throws {
        let temporary = [
            "The Internet connection appears to be offline.",
            "The request timed out.",
            CloudCalendarSnapshot.Failure.unavailable.localizedDescription,
            GoogleCalendarError.api(status: 503, message: nil).localizedDescription,
            "Operation is still running. Retry with the same operation identity.",
            CalendarWriteOutcome.interrupted,
        ]
        let refusals = [
            GoogleCalendarError.notYours.localizedDescription,
            GoogleCalendarError.api(status: 400, message: "Bad request").localizedDescription,
        ]
        let retried = temporary.map { olderBuildFailure($0) }
        let left = refusals.map { olderBuildFailure($0) }
        try saveAsOlderBuild(retried + left)
        let calendar = Provider()
        let store = store(calendar)
        await store.drain()
        for entry in retried {
            XCTAssertEqual(store.entry(entry.id)?.state, .awaitingReadBack, entry.lastError ?? "")
        }
        for entry in left {
            XCTAssertEqual(store.entry(entry.id)?.state, .failed, entry.lastError ?? "")
            XCTAssertEqual(store.entry(entry.id)?.lastError, entry.lastError)
        }
        XCTAssertEqual(calendar.events.count, temporary.count)
        XCTAssertEqual(calendar.sentIDs.count, temporary.count, "each is sent once")
    }

    func testAnOlderFailureIsPutBackOnceAndARefusalAfterThatIsLeftForThePerson() async throws {
        let entry = olderBuildFailure("The request timed out.")
        try saveAsOlderBuild([entry])
        let calendar = Provider()
        calendar.failBeforeArriving = [GoogleCalendarError.notYours]
        let first = store(calendar)
        await first.drain()
        XCTAssertEqual(first.entry(entry.id)?.state, .failed)
        XCTAssertEqual(first.entry(entry.id)?.status, "not-allowed")

        let relaunched = store(calendar)
        await relaunched.drain()
        XCTAssertEqual(relaunched.entry(entry.id)?.state, .failed)
        XCTAssertEqual(calendar.sentIDs.count, 1)
    }

    func testAnOlderFailureWithoutAStableIdIsNotSentAgain() async throws {
        var entry = olderBuildFailure(URLError(.timedOut).localizedDescription)
        entry.input.clientOperationID = nil
        try saveAsOlderBuild([entry])
        let calendar = Provider()
        let store = store(calendar)
        await store.drain()
        XCTAssertEqual(store.entry(entry.id)?.state, .failed, "a resend could make a second event")
        XCTAssertTrue(calendar.sentIDs.isEmpty)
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
