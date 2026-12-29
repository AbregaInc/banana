import XCTest

@MainActor
final class CalendarWriteRetryTests: XCTestCase {
    private struct Note: Codable, Sendable, Equatable {
        var text: String
    }

    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private let clock = Clock()
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    static let temporary: [(String, Error)] = [
        ("offline", URLError(.notConnectedToInternet)),
        ("timeout", URLError(.timedOut)),
        ("connection lost", URLError(.networkConnectionLost)),
        ("500", GoogleCalendarError.api(status: 500, message: nil)),
        ("502", GoogleCalendarError.api(status: 502, message: nil)),
        ("503", GoogleCalendarError.api(status: 503, message: nil)),
        ("504", GoogleCalendarError.api(status: 504, message: nil)),
        ("429", GoogleCalendarError.api(status: 429, message: nil)),
        ("408", GoogleCalendarError.api(status: 408, message: nil)),
        ("403 rate limit", GoogleCalendarError.api(status: 403, message: "Rate Limit Exceeded")),
        ("409 still running", CloudOperationHeld(seconds: 65, reason: "409")),
        ("unanswered", CloudOperationHeld(seconds: 45, reason: "unanswered")),
        ("service paused", CloudOperationHeld(seconds: 12, reason: "429")),
        ("service unreachable", CloudCalendarSnapshot.Failure.unavailable),
        ("context changed", CloudCalendarSnapshot.Failure.contextChanged),
        ("proving again", CloudCalendarSnapshot.Failure.withoutSession(signedIn: false, provingAgain: true)),
        ("signed in without a session", CloudCalendarSnapshot.Failure.withoutSession(signedIn: true, provingAgain: false)),
    ]

    func testEveryTemporaryConditionWaitsToRetry() {
        for (name, error) in Self.temporary {
            XCTAssertTrue(CalendarWriteOutcome.result(of: error).waitsToRetry, name)
        }
    }

    func testOnlyRealRefusalsWaitForThePerson() {
        let refusals: [(String, Error)] = [
            ("permission", GoogleCalendarError.api(status: 403, message: "Forbidden")),
            ("bad request", GoogleCalendarError.api(status: 400, message: nil)),
            ("sign-in refused", GoogleCalendarError.api(status: 401, message: nil)),
            ("412 conflict", GoogleCalendarError.changedElsewhere),
            ("not the organizer", GoogleCalendarError.notYours),
            ("signed out", CloudCalendarSnapshot.Failure.withoutSession(signedIn: false, provingAgain: false)),
        ]
        for (name, error) in refusals {
            XCTAssertEqual(CalendarWriteOutcome.result(of: error), .refused(error.localizedDescription), name)
        }
    }

    func testAGoneEventCountsAsDoneOnlyForADelete() {
        let gone = GoogleCalendarError.api(status: 410, message: nil)
        XCTAssertEqual(CalendarWriteOutcome.result(of: gone, goneMeansDone: true), .done)
        XCTAssertEqual(CalendarWriteOutcome.result(of: gone), .refused(gone.localizedDescription))
    }

    func testAHeldOperationWaitsAtLeastAsLongAsTheServiceHoldsIt() {
        XCTAssertEqual(CalendarWriteOutcome.result(of: CloudOperationHeld(seconds: 65, reason: "409")),
                       .held("Banana is still finishing this change.", seconds: 65))
        let entry = PendingChange(id: UUID(), change: Note(text: "Move lunch with Noor"), createdAt: clock.now)
        let next = PendingChangeRules.after(.held("still running", seconds: 65), entry, now: clock.now, jitter: 1)
        XCTAssertEqual(next?.state, .waiting)
        XCTAssertEqual(next?.retryAt, clock.now.addingTimeInterval(65))
    }

    func testEachTemporaryConditionIsSentAgainOnItsOwnWithoutATap() async throws {
        for (name, error) in Self.temporary {
            var sent = 0
            let queue = PendingChangeQueue<Note>(file: folder.appending(path: "\(UUID()).json"),
                                                 now: { [clock] in clock.now }, jitter: { 1 })
            queue.start { _ in
                sent += 1
                return sent == 1 ? CalendarWriteOutcome.result(of: error) : .done
            }
            let id = try queue.enqueue(Note(text: name))
            await queue.drain()
            let waiting = try XCTUnwrap(queue.entry(id), name)
            XCTAssertEqual(waiting.state, .waiting, name)
            let due = try XCTUnwrap(waiting.retryAt, name)
            clock.now = due.addingTimeInterval(-1)
            await queue.drain()
            XCTAssertEqual(sent, 1, "\(name) is not resent before its pause ends")
            clock.now = due
            await queue.drain()
            XCTAssertEqual(sent, 2, name)
            XCTAssertNil(queue.entry(id), name)
        }
    }

    func testAnOperationThatMayHaveArrivedIsHeldUntilTheServiceLeaseEnds() {
        var holds = CloudOperationHolds()
        let sentAt = clock.now
        let answeredAt = sentAt.addingTimeInterval(20)
        XCTAssertEqual(holds.unanswered("op", after: URLError(.timedOut), sentAt: sentAt, now: answeredAt), 45)
        XCTAssertEqual(holds.remaining("op", at: answeredAt.addingTimeInterval(10)), 35)
        XCTAssertNil(holds.remaining("other", at: answeredAt))
        XCTAssertNil(holds.remaining("op", at: sentAt.addingTimeInterval(65)))
    }

    func testAnOperationThatNeverLeftIsNotHeld() {
        var holds = CloudOperationHolds()
        for error: Error in [URLError(.notConnectedToInternet), URLError(.cannotConnectToHost),
                             CloudCalendarSnapshot.Failure.unavailable] {
            XCTAssertNil(holds.unanswered("op", after: error, sentAt: clock.now, now: clock.now))
            XCTAssertNil(holds.remaining("op", at: clock.now))
        }
    }

    func testAnUnsettled409IsHeldAndASettledAnswerClearsTheHold() {
        var holds = CloudOperationHolds()
        XCTAssertEqual(holds.answered("op", status: 409, settled: false, now: clock.now), 65)
        XCTAssertEqual(holds.remaining("op", at: clock.now.addingTimeInterval(5)), 60)
        XCTAssertNil(holds.answered("op", status: 409, settled: true, now: clock.now))
        XCTAssertNil(holds.remaining("op", at: clock.now))
        _ = holds.answered("op", status: 409, settled: false, now: clock.now)
        XCTAssertNil(holds.answered("op", status: 200, settled: true, now: clock.now))
        XCTAssertNil(holds.remaining("op", at: clock.now))
    }

    func testAReProofKeepsTheChangeAndASignOutStopsIt() {
        XCTAssertEqual(CloudCalendarSnapshot.Failure.withoutSession(signedIn: true, provingAgain: false), .unavailable)
        XCTAssertEqual(CloudCalendarSnapshot.Failure.withoutSession(signedIn: false, provingAgain: true), .contextChanged)
        XCTAssertEqual(CloudCalendarSnapshot.Failure.withoutSession(signedIn: false, provingAgain: false), .signedOut)
    }

    func testEachOperationWritesOneNamedJournalLine() throws {
        let operation = try XCTUnwrap(UUID(uuidString: "4F2A9C10-1111-2222-3333-444455556666"))
        let event = GoogleCalendarIDs.eventInfoID(calendarID: "noor@plan.example", eventID: "abc123def456_20261218T090000Z")
        let retry = CalendarWriteJournal.line(.retry, kind: "edit", operation: operation, event: event, status: "503",
                                              next: clock.now.addingTimeInterval(20), now: clock.now)
        XCTAssertEqual(retry.event, "📅 change retry")
        XCTAssertEqual(retry.detail, "edit op 4f2a9c10 event abc123de_20261218 503 next 20s")
        let saved = CalendarWriteJournal.line(.saved, kind: "create", operation: operation, event: nil)
        XCTAssertEqual(saved.event, "📅 change saved")
        XCTAssertEqual(saved.detail, "create op 4f2a9c10 event -")
        XCTAssertEqual(CalendarWriteJournal.shortEvent("4b2c9d0e1f@google.com"), "4b2c9d0e")
        XCTAssertEqual(CalendarWriteJournal.line(after: .done, kind: "reply", operation: operation, event: "e1",
                                                 status: "error", next: nil).event, "📅 change sent")
        XCTAssertEqual(CalendarWriteJournal.line(after: .held("held", seconds: 65), kind: "reply", operation: operation,
                                                 event: "e1", status: "409", next: clock.now.addingTimeInterval(65),
                                                 now: clock.now).detail, "reply op 4f2a9c10 event e1 409 next 65s")
        XCTAssertEqual(CalendarWriteJournal.line(after: .refused("no"), kind: "delete", operation: operation,
                                                 event: "e1", status: "403", next: nil).event, "📅 change failed")
    }

    func testTheJournalNamesWhyAWriteDidNotLand() {
        XCTAssertEqual(CalendarWriteJournal.status(of: URLError(.notConnectedToInternet)), "offline")
        XCTAssertEqual(CalendarWriteJournal.status(of: URLError(.timedOut)), "timeout")
        XCTAssertEqual(CalendarWriteJournal.status(of: GoogleCalendarError.api(status: 503, message: nil)), "503")
        XCTAssertEqual(CalendarWriteJournal.status(of: GoogleCalendarError.changedElsewhere), "412")
        XCTAssertEqual(CalendarWriteJournal.status(of: CloudOperationHeld(seconds: 65, reason: "409")), "409")
        XCTAssertEqual(CalendarWriteJournal.status(of: CloudCalendarSnapshot.Failure.contextChanged), "context-changed")
        XCTAssertEqual(CalendarWriteJournal.status(of: CloudCalendarSnapshot.Failure.signedOut), "signed-out")
    }

    func testAServiceAnswerNamesTheOperationItBelongsTo() throws {
        let calendar = try JSONSerialization.data(withJSONObject: [
            "action": "patch", "operationID": "4f2a9c10-1111-2222-3333-444455556666",
            "eventID": "abc123def456_20261218T090000Z", "calendarID": "noor@plan.example",
        ])
        XCTAssertEqual(BananaService.operationForLog(.calendarOperation(calendar)),
                       "patch op 4f2a9c10 event abc123de_20261218")
        let insert = try JSONSerialization.data(withJSONObject: [
            "action": "insert", "operationID": "9d8e7f60-1111-2222-3333-444455556666",
            "body": ["id": "0f1e2d3c4b5a69788796a5b4c3d2e1f0", "summary": "Lunch with Noor"],
        ])
        XCTAssertEqual(BananaService.operationForLog(.calendarOperation(insert)), "insert op 9d8e7f60 event 0f1e2d3c")
        let mail = try JSONSerialization.data(withJSONObject: ["action": "archive", "operationID": "ABCDEF12-0000"])
        XCTAssertEqual(BananaService.operationForLog(.mailOperation(mail)), "archive op abcdef12")
        XCTAssertNil(BananaService.operationForLog(.account))
    }

    func testAFailureStoredByAnOlderBuildIsReadByTodaysRules() {
        for (name, error) in Self.temporary {
            XCTAssertTrue(CalendarWriteOutcome.isTemporary(stored: error.localizedDescription), name)
        }
        let system = [
            "The Internet connection appears to be offline.",
            "The request timed out.",
            "The network connection was lost.",
            "Could not connect to the server.",
            "A server with the specified hostname could not be found.",
        ]
        for text in system { XCTAssertTrue(CalendarWriteOutcome.isTemporary(stored: text), "what URLSession said: \(text)") }
        XCTAssertEqual(CalendarWriteOutcome.systemText(.notConnectedToInternet), "The Internet connection appears to be offline.")
        let unsettled = [
            "Operation is still running. Retry with the same operation identity.",
            "An earlier operation on this item is still unresolved.",
            "Outcome is not confirmed. The saved operation has not been repeated.",
            "Outcome is not confirmed. Retry with the same operation identity to reconcile.",
            CalendarWriteOutcome.interrupted,
        ]
        for text in unsettled { XCTAssertTrue(CalendarWriteOutcome.isTemporary(stored: text), text) }
        let refusals: [Error] = [
            GoogleCalendarError.api(status: 403, message: "Forbidden"),
            GoogleCalendarError.api(status: 400, message: nil),
            GoogleCalendarError.api(status: 404, message: nil),
            GoogleCalendarError.api(status: 409, message: nil),
            GoogleCalendarError.changedElsewhere,
            GoogleCalendarError.notYours,
            CloudCalendarSnapshot.Failure.signedOut,
        ]
        for error in refusals {
            XCTAssertFalse(CalendarWriteOutcome.isTemporary(stored: error.localizedDescription), error.localizedDescription)
        }
    }

    func testAnUnsettledRetryIsJournaledAtMostOncePerHour() {
        var quiet = CalendarWriteJournal.Quiet()
        let operation = UUID()
        let t = clock.now
        func line(_ phase: CalendarWriteJournal.Phase, _ status: String? = nil) -> CalendarWriteJournal.Line {
            CalendarWriteJournal.line(phase, kind: "edit", operation: operation, event: "standup", status: status, now: t)
        }
        XCTAssertTrue(quiet.admits(line(.saved), now: t))
        XCTAssertTrue(quiet.admits(line(.sending), now: t))
        XCTAssertTrue(quiet.admits(line(.retry, "409"), now: t))
        XCTAssertFalse(quiet.admits(line(.sending), now: t.addingTimeInterval(65)))
        XCTAssertFalse(quiet.admits(line(.retry, "409"), now: t.addingTimeInterval(65)))
        XCTAssertFalse(quiet.admits(line(.retry, "held"), now: t.addingTimeInterval(1_800)))
        XCTAssertTrue(quiet.admits(line(.retry, "409"), now: t.addingTimeInterval(3_600)), "an hour later it is noted again")
        let other = CalendarWriteJournal.line(.retry, kind: "move", operation: UUID(), event: "lunch", status: "409", now: t)
        XCTAssertTrue(quiet.admits(other, now: t.addingTimeInterval(3_700)), "each operation has its own hour")
        XCTAssertTrue(quiet.admits(line(.retry, "503"), now: t.addingTimeInterval(3_700)), "other retries are always noted")
        XCTAssertTrue(quiet.admits(line(.retry, "409"), now: t.addingTimeInterval(3_701)))
        XCTAssertTrue(quiet.admits(line(.sent, "ok"), now: t.addingTimeInterval(4_000)))
    }
}

final class BusyCopyProblemTests: XCTestCase {
    func testAChangeStillInProgressIsNotReportedAsAProblem() {
        XCTAssertNil(BusyCopyProblem.message("Couldn’t write", CloudOperationHeld(seconds: 65, reason: "Operation is still running.")))
    }

    func testABlockAnotherDeviceAlreadyWroteIsNotAProblem() {
        XCTAssertNil(BusyCopyProblem.message("Couldn’t write", GoogleCalendarError.api(status: 409, message: "This busy block already exists.")))
        XCTAssertNil(BusyCopyProblem.message("Couldn’t write", GoogleCalendarError.changedElsewhere))
    }

    func testOnlyFailuresThatWillBeRetriedSettleThemselves() {
        for error in [CloudCalendarSnapshot.Failure.unavailable, GoogleCalendarError.api(status: 503, message: nil), URLError(.timedOut)] as [Error] {
            XCTAssertTrue(BusyCopyProblem.settlesItself(error), "\(error)")
        }
        XCTAssertFalse(BusyCopyProblem.settlesItself(GoogleCalendarError.api(status: 403, message: "Denied")))
    }

    func testARealFailureIsReported() {
        let refused = GoogleCalendarError.api(status: 500, message: "Google is down")
        XCTAssertEqual(BusyCopyProblem.message("Couldn’t write", refused), "Couldn’t write: Google is down")
    }
}

final class BusyCopyPassTests: XCTestCase {
    private let started = Date(timeIntervalSince1970: 1_798_000_000)

    private func verdict(_ calendar: String, chosen: [String] = ["work"], enabled: Bool = true, after: TimeInterval = 5) -> BusyCopyPass.Verdict {
        BusyCopyPass.verdict(calendarID: calendar, chosen: chosen, enabled: enabled, started: started, now: started.addingTimeInterval(after))
    }

    func testAPassKeepsWritingOnlyToCalendarsStillChosen() {
        XCTAssertEqual(verdict("work"), .go)
        XCTAssertEqual(verdict("family"), .skipCalendar, "unticked while the pass was running")
        XCTAssertEqual(verdict("work", enabled: false), .skipCalendar)
    }

    func testAPassThatSleptStartsAgainInsteadOfWritingAnOldPlan() {
        XCTAssertEqual(verdict("work", after: BusyCopyPass.longest), .go)
        XCTAssertEqual(verdict("work", after: 6 * 3600), .startAgain)
    }
}
