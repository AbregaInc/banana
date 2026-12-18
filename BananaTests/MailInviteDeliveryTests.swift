import XCTest

@MainActor
final class MailInviteDeliveryTests: XCTestCase {
    private final class Record {
        var calls: [String] = []
        var mails: [GmailDraftMutation] = []
        var imported: [Data] = []
    }

    private let calendarID = "noor@plan.example"
    private let answerID = UUID(uuidString: "6B1F4D8E-2C3A-4E5B-9F60-718293A4B5C6")!
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func invitation(_ response: GoogleCalendarRSVP = .accepted, uid: String = "call-1@host.example",
                            recurrenceID: String? = nil,
                            copy: Data? = Data(#"{"iCalUID":"call-1@host.example"}"#.utf8)) -> CalendarChange.Invitation {
        .init(account: "noor@plan.example", uid: uid, recurrenceID: recurrenceID, title: "Call", response: response,
              attendee: "Noor@Plan.example", organizer: "sam@host.example", organizerName: "Sam Rivera",
              subject: "Accepted: Call", note: "Noor Haddad has accepted this invitation.",
              calendar: "BEGIN:VCALENDAR\r\nMETHOD:REPLY\r\nEND:VCALENDAR\r\n", copy: copy)
    }

    private func event(id: String, copy: Bool = false, guest: Bool = true, recurring: Bool = false,
                       status: String = "confirmed", original: String? = nil) throws -> GoogleEvent {
        var fields = [#""id":"\#(id)""#, #""iCalUID":"call-1@host.example""#, #""status":"\#(status)""#,
                      #""start":{"dateTime":"2026-12-15T18:00:00Z"}"#, #""end":{"dateTime":"2026-12-15T18:30:00Z"}"#]
        if guest || copy {
            let answer = copy ? "tentative" : "needsAction"
            fields.append(#""attendees":[{"email":"noor@plan.example","self":\#(guest),"responseStatus":"\#(answer)"}]"#)
        }
        if copy { fields.append(#""extendedProperties":{"private":{"bananaInvitationCopy":"noor@plan.example"}}"#) }
        if recurring { fields.append(#""recurringEventId":"series""#) }
        if let original { fields.append(#""originalStartTime":{"dateTime":"\#(original)"}"#) }
        return try JSONDecoder().decode(GoogleEvent.self, from: Data(("{" + fields.joined(separator: ",") + "}").utf8))
    }

    private func delivery(_ record: Record, found: @escaping () throws -> MailInviteDelivery.Found? = { [] },
                          mailFailure: Error? = nil, copyFailure: Error? = nil) -> MailInviteDelivery {
        MailInviteDelivery(
            find: { account, uid in
                record.calls.append("find \(account) \(uid)")
                return try found()
            },
            respond: { account, calendarID, eventID, response in
                record.calls.append("respond \(account) \(calendarID) \(eventID) \(response.rawValue)")
            },
            mail: { account, request in
                record.calls.append("mail \(account) \(request.action.rawValue)")
                record.mails.append(request)
                if let mailFailure { throw mailFailure }
                return request.action == .create ? Data(#"{"id":"draft-1","message":{"id":"message-1"}}"#.utf8) : Data("{}".utf8)
            },
            importCopy: { account, calendarID, body in
                record.calls.append("import \(account) \(calendarID)")
                record.imported.append(body)
                if let copyFailure { throw copyFailure }
            },
            answerCopy: { account, calendarID, eventID, attendee, response in
                record.calls.append("answer copy \(account) \(calendarID) \(eventID) \(attendee) \(response.rawValue)")
                if let copyFailure { throw copyFailure }
            },
            calendarOutcome: { PendingChangeRules.result(of: $0) })
    }

    func testTheRealInvitationIsPreferredOverBananasCopy() throws {
        XCTAssertEqual(MailInviteRoute.decide([], recurrenceID: nil), .email(copy: nil))
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [try event(id: "not-mine", guest: false)])], recurrenceID: nil),
                       .email(copy: nil))
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [try event(id: "copy", copy: true, guest: false)])], recurrenceID: nil),
                       .email(copy: .init(calendarID: calendarID, eventID: "copy")))
        XCTAssertEqual(MailInviteRoute.decide([
            (calendarID, [try event(id: "copy", copy: true, guest: false)]),
            ("work", [try event(id: "instance", recurring: true), try event(id: "series")]),
        ], recurrenceID: nil), .google(calendarID: "work", eventID: "series"))
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [try event(id: "copy", copy: true)])], recurrenceID: nil),
                       .email(copy: .init(calendarID: calendarID, eventID: "copy")),
                       "Google marks the calendar owner as self on an imported copy; it is still Banana's copy")
    }

    func testACancelledOrDeletedInvitationIsNeverAnswered() async throws {
        let gone = try event(id: "gone", status: "cancelled")
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [gone])], recurrenceID: nil), .cancelled)
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [gone, try event(id: "copy", copy: true, guest: false)])],
                                              recurrenceID: nil), .cancelled)
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [gone]), ("work", [try event(id: "live")])], recurrenceID: nil),
                       .google(calendarID: "work", eventID: "live"), "a live copy of the invitation elsewhere still answers")
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [try event(id: "copy", copy: true, guest: false, status: "cancelled")])],
                                              recurrenceID: nil), .email(copy: nil), "a deleted Banana copy is not a cancellation")
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [try event(id: "series"),
                                                             try event(id: "skipped", recurring: true, status: "cancelled",
                                                                       original: "2026-12-22T18:00:00Z")])], recurrenceID: nil),
                       .google(calendarID: calendarID, eventID: "series"), "one cancelled week leaves the series answerable")
        let record = Record()
        let result = await delivery(record, found: { [(self.calendarID, [gone])] }).deliver(invitation(), id: answerID)
        XCTAssertEqual(result, .refused("the event was cancelled"))
        XCTAssertEqual(record.calls, ["find noor@plan.example call-1@host.example"])
    }

    func testAnOccurrenceIsAnsweredOnlyForThatOccurrence() async throws {
        let occurrence = "RECURRENCE-ID:20261229T200000Z"
        let series = try event(id: "series"), copy = try event(id: "copy", copy: true, guest: false)
        let moved = try event(id: "moved", recurring: true, original: "2026-12-29T15:00:00-05:00")
        let other = try event(id: "other", recurring: true, original: "2027-01-05T15:00:00-05:00")
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [series, other, moved])], recurrenceID: occurrence),
                       .google(calendarID: calendarID, eventID: "moved"))
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [series, other, copy])], recurrenceID: occurrence), .email(copy: nil),
                       "neither the series nor Banana's series copy answers for one occurrence")
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [try event(id: "series", status: "cancelled"), moved])],
                                              recurrenceID: occurrence), .google(calendarID: calendarID, eventID: "moved"))
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [try event(id: "series", status: "cancelled")])],
                                              recurrenceID: occurrence), .cancelled)
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [series, try event(id: "moved", recurring: true, status: "cancelled",
                                                                              original: "2026-12-29T20:00:00Z")])],
                                              recurrenceID: occurrence), .cancelled)
        XCTAssertEqual(MailInviteRoute.decide([(calendarID, [series, moved])],
                                              recurrenceID: "RECURRENCE-ID;TZID=Custom:20261229T150000"), .email(copy: nil))
        let record = Record()
        let result = await delivery(record, found: { [(self.calendarID, [series, copy])] })
            .deliver(invitation(.declined, recurrenceID: occurrence, copy: nil), id: answerID)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(record.calls, ["find noor@plan.example call-1@host.example", "mail noor@plan.example create",
                                      "mail noor@plan.example send"])
    }

    func testAnAccountWithoutACalendarStillEmailsTheOrganizer() async {
        let record = Record()
        let result = await delivery(record, found: { nil }).deliver(invitation(), id: answerID)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(record.calls, ["find noor@plan.example call-1@host.example", "mail noor@plan.example create",
                                      "mail noor@plan.example send"])
    }

    func testAnOccurrenceAndItsSeriesAreSeparateAnswers() {
        let series = CalendarChange.invitation(invitation(.accepted))
        let occurrence = CalendarChange.invitation(invitation(.declined, recurrenceID: "RECURRENCE-ID:20261229T200000Z"))
        XCTAssertFalse(CalendarChangeRules.supersedes(occurrence)(series))
        XCTAssertFalse(CalendarChangeRules.supersedes(series)(occurrence))
        let entries = [series, occurrence].map { PendingChange(id: UUID(), change: $0, createdAt: Date()) }
        XCTAssertEqual(CalendarChangeRules.answer(account: "noor@plan.example", uid: "call-1@host.example", recurrenceID: nil,
                                                  eventID: nil, in: entries), .accepted)
        XCTAssertEqual(CalendarChangeRules.answer(account: "noor@plan.example", uid: "call-1@host.example",
                                                  recurrenceID: "RECURRENCE-ID:20261229T200000Z", eventID: nil, in: entries),
                       .declined)
    }

    func testAnInvitationInGoogleIsAnsweredThereWithoutAnEmail() async throws {
        let record = Record(), found = try event(id: "event")
        let result = await delivery(record, found: { [("work", [found])] }).deliver(invitation(.tentative), id: answerID)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(record.calls, ["find noor@plan.example call-1@host.example",
                                      "respond noor@plan.example work event tentative"])
    }

    func testAMissingInvitationEmailsTheOrganizerThenAddsTheCopy() async throws {
        let record = Record()
        let result = await delivery(record).deliver(invitation(), id: answerID)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(record.calls, ["find noor@plan.example call-1@host.example", "mail noor@plan.example create",
                                      "mail noor@plan.example send", "import noor@plan.example noor@plan.example"])
        let create = try XCTUnwrap(record.mails.first), send = try XCTUnwrap(record.mails.last)
        XCTAssertEqual(create.email, "noor@plan.example")
        XCTAssertEqual(create.content, MailInviteDelivery.composition(invitation()))
        XCTAssertEqual(create.content?.to, [.init(address: "sam@host.example", name: "Sam Rivera")])
        XCTAssertEqual(create.content?.from.address, "noor@plan.example")
        XCTAssertEqual(create.content?.subject, "Accepted: Call")
        XCTAssertEqual(create.content?.plain, "Noor Haddad has accepted this invitation.")
        XCTAssertEqual(create.content?.calendar, GmailDraftComposition.CalendarPart(method: "REPLY", content: invitation().calendar))
        XCTAssertEqual(send.action, .send)
        XCTAssertEqual(send.id, "draft-1")
        XCTAssertEqual(send.expectedMessageID, "message-1")
        XCTAssertNil(send.content)
        XCTAssertEqual(record.imported, [try XCTUnwrap(invitation().copy)])
    }

    func testAnEarlierCopyTakesTheNewAnswerInsteadOfASecondImport() async throws {
        let record = Record(), copy = try event(id: "copy", copy: true, guest: false)
        let result = await delivery(record, found: { [(self.calendarID, [copy])] }).deliver(invitation(.declined), id: answerID)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(record.calls.last, "answer copy noor@plan.example noor@plan.example copy Noor@Plan.example declined")
        XCTAssertTrue(record.imported.isEmpty)
    }

    func testAnOccurrenceReplyIsEmailedWithoutACopy() async {
        let record = Record()
        let result = await delivery(record).deliver(invitation(copy: nil), id: answerID)
        XCTAssertEqual(result, .done)
        XCTAssertEqual(record.calls.count, 3)
        XCTAssertTrue(record.imported.isEmpty)
    }

    func testRetriesReuseTheEmailOperationsSoTheOrganizerGetsOneReply() async {
        let first = Record(), second = Record(), other = Record()
        _ = await delivery(first, copyFailure: URLError(.timedOut)).deliver(invitation(), id: answerID)
        _ = await delivery(second).deliver(invitation(), id: answerID)
        _ = await delivery(other).deliver(invitation(), id: UUID())
        let ids = first.mails.map(\.operationID)
        XCTAssertEqual(ids.count, 2)
        XCTAssertNotEqual(ids[0], ids[1])
        XCTAssertEqual(second.mails.map(\.operationID), ids)
        XCTAssertTrue(Set(other.mails.map(\.operationID)).isDisjoint(with: ids))
        XCTAssertTrue(ids.allSatisfy { UUID(uuidString: $0)?.uuidString.lowercased() == $0 })
        XCTAssertEqual(MailInviteDelivery.operation(answerID, "create"), ids[0])
    }

    func testAFailedLookupWaitsWithoutSendingAnything() async {
        let record = Record()
        let result = await delivery(record, found: { throw URLError(.notConnectedToInternet) }).deliver(invitation(), id: answerID)
        guard case .temporary = result else { return XCTFail("expected a retry, got \(result)") }
        XCTAssertEqual(record.calls.count, 1)
    }

    func testAnEmailThatCouldNotGoOutAddsNoCopy() async {
        let record = Record()
        let result = await delivery(record, mailFailure: GmailError.server(503)).deliver(invitation(), id: answerID)
        guard case .temporary = result else { return XCTFail("expected a retry, got \(result)") }
        XCTAssertEqual(record.calls.last, "mail noor@plan.example create")
        XCTAssertTrue(record.imported.isEmpty)
    }

    func testACopyThatCannotBeAddedSaysTheReplyStillWent() async {
        let refused = await delivery(Record(), copyFailure: URLError(.userAuthenticationRequired))
            .deliver(invitation(), id: answerID)
        guard case .refused(let reason) = refused else { return XCTFail("expected a refusal, got \(refused)") }
        XCTAssertTrue(reason.hasPrefix("the reply was sent, but it couldn\u{2019}t be added to your calendar ("))
        let waiting = await delivery(Record(), copyFailure: URLError(.timedOut)).deliver(invitation(), id: answerID)
        guard case .temporary = waiting else { return XCTFail("expected a retry, got \(waiting)") }
    }

    func testEmailFailuresRetryOnlyWhenTheyCanStillSucceed() {
        func rejection(_ status: Int, _ body: String = "{}") -> Error {
            GmailDraftRejection(status: status, body: Data(body.utf8))
        }
        func isTemporary(_ error: Error) -> Bool {
            if case .temporary = MailInviteDelivery.mailOutcome(error) { return true }
            return false
        }
        func conflict(_ message: String) -> Error {
            rejection(409, #"{"error":{"code":409,"message":"\#(message)"}}"#)
        }
        for error in [rejection(503), rejection(429), rejection(401), GmailError.unknownOutcome,
                      GmailError.neverLeft, GmailError.networkDisabled, GmailError.server(500), URLError(.timedOut),
                      conflict("Operation is still running. Retry with the same operation identity."),
                      conflict("An earlier operation on this item is still unresolved."),
                      conflict("Outcome changed; read the operation again."),
                      conflict("Operation ownership changed before dispatch.")] {
            XCTAssertTrue(isTemporary(error), "\(error)")
        }
        for error in [rejection(400, #"{"error":"bad_request"}"#), rejection(403), rejection(404), rejection(409),
                      rejection(503, #"{"bananaOperation":{"state":"done"}}"#), GmailError.unauthorized,
                      GmailError.refused(.invalidTo),
                      conflict("This operation identity belongs to a different request."),
                      conflict("Outcome is not confirmed. The saved operation has not been repeated."),
                      conflict("The Gmail draft changed. Keep your local edit and refresh before continuing.")] {
            XCTAssertFalse(isTemporary(error), "\(error)")
        }
        XCTAssertEqual(MailInviteDelivery.mailOutcome(rejection(403, #"{"error":{"message":"Sending is turned off"}}"#)),
                       .refused("the email couldn\u{2019}t be sent (Sending is turned off)"))
        XCTAssertEqual(MailInviteDelivery.mailOutcome(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: ""))),
                       .refused("the email service answered unexpectedly"))
    }

    func testAnAnswerStopsRetryingAfterAWeek() {
        let queued = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let waiting = PendingChangeResult.temporary("offline")
        XCTAssertEqual(MailInviteDelivery.settled(waiting, queuedAt: queued, now: queued.addingTimeInterval(6 * 86_400)), waiting)
        XCTAssertEqual(MailInviteDelivery.settled(waiting, queuedAt: queued, now: queued.addingTimeInterval(7 * 86_400)),
                       .refused("it kept failing for a week (offline)"))
        XCTAssertEqual(MailInviteDelivery.settled(.done, queuedAt: queued, now: queued.addingTimeInterval(30 * 86_400)), .done)
        XCTAssertEqual(MailInviteDelivery.settled(.refused("no"), queuedAt: queued, now: queued), .refused("no"))
    }

    func testBananasCopyReadsAsTheInvitationWithItsAnswer() throws {
        let copy = try XCTUnwrap(MailInviteEvent(try event(id: "copy", copy: true, guest: false), calendarID: calendarID))
        XCTAssertTrue(copy.isCopy)
        XCTAssertEqual(copy.response, .tentative)
        let real = try XCTUnwrap(MailInviteEvent(try event(id: "event"), calendarID: calendarID))
        XCTAssertFalse(real.isCopy)
        XCTAssertNil(MailInviteEvent(try event(id: "not-mine", guest: false), calendarID: calendarID))
    }

    func testAnAnswerSurvivesRelaunchAndTheLatestAnswerWins() throws {
        let file = folder.appendingPathComponent("calendar-changes.json")
        let queue = PendingChangeQueue<CalendarChange>(file: file)
        let accepted = CalendarChange.invitation(invitation(.accepted))
        try queue.enqueue(accepted, replacing: CalendarChangeRules.supersedes(accepted))
        let declined = CalendarChange.invitation(invitation(.declined))
        try queue.enqueue(declined, replacing: CalendarChangeRules.supersedes(declined))
        let other = CalendarChange.invitation(invitation(.tentative, uid: "other@host.example"))
        try queue.enqueue(other, replacing: CalendarChangeRules.supersedes(other))
        let relaunched = PendingChangeQueue<CalendarChange>(file: file)
        XCTAssertEqual(relaunched.changes.map(\.change), [declined, other])
        XCTAssertEqual(CalendarChangeRules.answer(account: "NOOR@plan.example", uid: "call-1@host.example", recurrenceID: nil, eventID: nil,
                                                  in: relaunched.changes), .declined)
        XCTAssertNil(CalendarChangeRules.answer(account: "other@plan.example", uid: "call-1@host.example", recurrenceID: nil, eventID: nil,
                                                in: relaunched.changes))
        var failed = relaunched.changes[0]
        failed.state = .failed
        XCTAssertNil(CalendarChangeRules.answer(account: "noor@plan.example", uid: "call-1@host.example", recurrenceID: nil,
                                                eventID: nil, in: [failed]))
        XCTAssertEqual(CalendarChangeRules.failure(declined, reason: "the email couldn\u{2019}t be sent"),
                       "Couldn\u{2019}t finish replying to \u{201C}Call\u{201D}: the email couldn\u{2019}t be sent")
        XCTAssertEqual(CalendarChangeRules.hidden(relaunched.changes), [])
        XCTAssertTrue(CalendarChangeRules.overlays(relaunched.changes).isEmpty)
    }

    func testAnAnswerCutOffMidSendIsSentAgainAfterRelaunch() async throws {
        let file = folder.appendingPathComponent("calendar-changes.json")
        var sending = PendingChange(id: answerID, change: CalendarChange.invitation(invitation()), createdAt: Date())
        sending.state = .sending
        try JSONEncoder().encode([sending]).write(to: file)
        let queue = PendingChangeQueue<CalendarChange>(file: file)
        XCTAssertEqual(queue.changes.first?.state, .waiting)
        let record = Record(), delivery = delivery(record)
        queue.start { entry in
            guard case .invitation(let answer) = entry.change else { return .refused("unexpected") }
            return await delivery.deliver(answer, id: entry.id)
        }
        await queue.drain()
        XCTAssertTrue(queue.changes.isEmpty)
        XCTAssertEqual(record.mails.first?.operationID, MailInviteDelivery.operation(answerID, "create"))
    }
}
