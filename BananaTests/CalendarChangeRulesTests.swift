import XCTest

final class CalendarChangeRulesTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let eventID = GoogleCalendarIDs.eventInfoID(calendarID: "noor@plan.example", eventID: "standup_20260101")

    private func entry(_ change: CalendarChange, state: PendingChangeState = .waiting,
                       attempts: Int = 0) -> PendingChange<CalendarChange> {
        var entry = PendingChange(id: UUID(), change: change, createdAt: start)
        entry.state = state
        entry.attempts = attempts
        return entry
    }

    private func delete(_ span: CalendarEditSpan = .thisEvent) -> CalendarChange {
        .delete(.init(eventID: eventID, title: "Standup", start: start, span: span))
    }

    private func reply(_ response: GoogleCalendarRSVP, to id: String? = nil) -> CalendarChange {
        .reply(.init(eventID: id ?? eventID, title: "Standup", response: response, account: "noor@plan.example"))
    }

    private var edit: CalendarChange {
        .edit(.init(eventID: eventID, title: "Standup moved", start: start.addingTimeInterval(3_600),
                    end: start.addingTimeInterval(5_400), location: "Room 2", saved: "Saved", request: Data()))
    }

    func testAPendingDeleteOrDeclineStaysHiddenUntilItFails() {
        XCTAssertEqual(CalendarChangeRules.hidden([entry(delete())]), [eventID])
        XCTAssertEqual(CalendarChangeRules.hidden([entry(delete(.futureEvents))]),
                       [CalendarEditSpan.futureEvents.hiding(eventID, start: start)])
        XCTAssertEqual(CalendarChangeRules.hidden([entry(reply(.declined), attempts: 3)]), [eventID],
                       "an offline decline keeps the event hidden while it retries")
        XCTAssertEqual(CalendarChangeRules.hidden([entry(delete(), state: .failed, attempts: 1)]), [],
                       "a refused delete brings the event back")
        XCTAssertEqual(CalendarChangeRules.hidden([entry(reply(.accepted)), entry(edit)]), [])
    }

    func testARefusedDeleteComesBackMarkedNotSaved() {
        let overlay = CalendarChangeRules.overlays([entry(delete(), state: .failed, attempts: 1)])[eventID]
        XCTAssertEqual(overlay?.isFailed, true)
        XCTAssertNil(overlay?.title)
        XCTAssertTrue(CalendarChangeRules.overlays([entry(delete())]).isEmpty)
    }

    func testARepliedInvitationShowsTheNewAnswerWhileItSaves() {
        let saving = entry(reply(.tentative))
        let overlay = CalendarChangeRules.overlays([saving])[eventID]
        XCTAssertEqual(overlay?.response, .tentative)
        XCTAssertEqual(overlay?.isWritten, false)
        XCTAssertEqual(overlay?.isFailed, false)
        XCTAssertEqual(CalendarChangeRules.overlays([saving], written: [saving.id])[eventID]?.isWritten, true)
    }

    func testAnEditAndAReplyToOneEventShowTogether() {
        let overlay = CalendarChangeRules.overlays([entry(edit), entry(reply(.accepted), state: .failed, attempts: 1)])[eventID]
        XCTAssertEqual(overlay?.title, "Standup moved")
        XCTAssertEqual(overlay?.start, start.addingTimeInterval(3_600))
        XCTAssertEqual(overlay?.location, "Room 2")
        XCTAssertEqual(overlay?.response, .accepted)
        XCTAssertEqual(overlay?.isFailed, true)
    }

    func testANewerReplyOrEditReplacesTheOlderOneForThatEventOnly() {
        let replaces = CalendarChangeRules.supersedes(reply(.accepted))
        XCTAssertTrue(replaces(reply(.tentative)))
        XCTAssertFalse(replaces(reply(.tentative, to: "other")))
        XCTAssertFalse(replaces(edit))
        XCTAssertFalse(replaces(delete()))
        XCTAssertTrue(CalendarChangeRules.supersedes(edit)(edit))
    }

    func testTheBarAppearsOnlyForRetriesAndRefusals() {
        XCTAssertNil(CalendarChangeRules.barTitle(moves: 0, entries: [entry(delete())], moveProblem: false),
                     "a first attempt in flight needs no bar")
        XCTAssertEqual(CalendarChangeRules.barTitle(moves: 0, entries: [entry(delete(), attempts: 2)], moveProblem: false),
                       "Calendar changes (1)")
        XCTAssertEqual(CalendarChangeRules.barTitle(moves: 1, entries: [entry(edit, state: .failed, attempts: 1)],
                                                    moveProblem: false),
                       "Calendar changes not saved (2)")
        XCTAssertEqual(CalendarChangeRules.barTitle(moves: 0, entries: [], moveProblem: true),
                       "Calendar move recovery needs attention")
    }

    func testFailureAndDeleteWordingNamesTheEvent() {
        XCTAssertEqual(CalendarChangeRules.failure(delete(), reason: "Forbidden"),
                       "Couldn\u{2019}t delete \u{201C}Standup\u{201D}: Forbidden")
        XCTAssertEqual(CalendarChangeRules.failure(reply(.accepted), reason: "Offline"),
                       "Couldn\u{2019}t reply to \u{201C}Standup\u{201D}: Offline")
        XCTAssertEqual(CalendarChangeRules.deleted(title: "Standup", span: .futureEvents),
                       "Deleted \u{201C}Standup\u{201D} and what follows")
        XCTAssertEqual(CalendarChangeRules.describe(reply(.tentative)), "Reply Maybe")
    }

    func testAChangeSurvivesEncodingForARelaunch() throws {
        let saved = [entry(delete(.allEvents)), entry(reply(.declined)), entry(edit, state: .failed, attempts: 2)]
        let restored = try JSONDecoder().decode([PendingChange<CalendarChange>].self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored, saved)
    }
}
