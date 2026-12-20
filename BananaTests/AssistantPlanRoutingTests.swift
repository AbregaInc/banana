import XCTest

final class AssistantPlanRoutingTests: XCTestCase {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func freshDefaults() -> (UserDefaults, String) {
        let name = "AssistantPlanRoutingTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    func testEventCardRoutingResolvesMatchingGoogleEvent() throws {
        let start = try date(2026, 12, 3, 9, 0)
        let infoID = GoogleCalendarIDs.eventInfoID(calendarID: "work-cal", eventID: "evt-42")
        let key = AssistantCalendarQuery.eventKey(for: infoID)
        let itemID = try XCTUnwrap(AssistantPlanTarget.eventItemID(eventKey: key, date: "2026-12-03"))
        let candidates = [
            AssistantPlanTarget.OccurrenceCandidate(
                id: "occ-1",
                start: start,
                isTask: false,
                eventID: infoID
            )
        ]

        let target = AssistantPlanTarget.resolve(itemID: itemID, occurrences: candidates, calendar: calendar)
        XCTAssertEqual(target, BananaService.BookingPushTarget(calendarID: "work-cal", eventID: "evt-42", start: start))
    }

    func testEventCardRoutingFallsBackToDateWhenEventMissingLocally() throws {
        let itemID = try XCTUnwrap(AssistantPlanTarget.eventItemID(eventKey: "ev_deadbeef00000000", date: "2026-12-09"))
        let target = AssistantPlanTarget.resolve(itemID: itemID, occurrences: [], calendar: calendar)
        XCTAssertEqual(target, BananaService.BookingPushTarget(start: try date(2026, 12, 9)))
    }

    func testEventCardRoutingSupportsDateOnlyWithoutEventKey() throws {
        let itemID = try XCTUnwrap(AssistantPlanTarget.eventItemID(eventKey: nil, date: "2026-12-10"))
        let target = AssistantPlanTarget.resolve(itemID: itemID, occurrences: [], calendar: calendar)
        XCTAssertEqual(target, BananaService.BookingPushTarget(start: try date(2026, 12, 10)))
    }

    func testTaskCardRoutingResolvesMatchingTaskOccurrence() throws {
        let start = try date(2026, 12, 2, 16, 0)
        let itemID = try XCTUnwrap(AssistantPlanTarget.taskItemID(id: "rem:task-7", date: "2026-12-02", due: "2026-12-02 · 4:00 PM"))
        let candidates = [
            AssistantPlanTarget.OccurrenceCandidate(
                id: "rem:task-7",
                start: start,
                isTask: true,
                reminderID: "ek-rem-7"
            )
        ]

        let target = AssistantPlanTarget.resolve(itemID: itemID, occurrences: candidates, calendar: calendar)
        XCTAssertEqual(target, BananaService.BookingPushTarget(start: start, taskID: "rem:task-7"))
    }

    func testTaskCardRoutingFallsBackToDueDayWhenIdentifierMissing() throws {
        let itemID = try XCTUnwrap(AssistantPlanTarget.taskItemID(id: nil, date: nil, due: "2026-12-05 · 5:00 PM"))
        let target = AssistantPlanTarget.resolve(itemID: itemID, occurrences: [], calendar: calendar)
        XCTAssertEqual(target, BananaService.BookingPushTarget(start: try date(2026, 12, 5)))
    }

    func testTaskCardRoutingPreservesTaskIDAndFallbackDayWhenNotLoaded() throws {
        let itemID = try XCTUnwrap(AssistantPlanTarget.taskItemID(id: "rem:future", date: "2026-12-12", due: nil))
        let target = AssistantPlanTarget.resolve(itemID: itemID, occurrences: [], calendar: calendar)
        XCTAssertEqual(target, BananaService.BookingPushTarget(start: try date(2026, 12, 12), taskID: "rem:future"))
    }

    func testLegacyPlanPrefixResolvesBothTasksAndEvents() throws {
        let taskStart = try date(2026, 12, 4, 10, 0)
        let candidates = [
            AssistantPlanTarget.OccurrenceCandidate(id: "task-9", start: taskStart, isTask: true, reminderID: "ek-9")
        ]
        let target = AssistantPlanTarget.resolve(itemID: "plan:task-9", occurrences: candidates, calendar: calendar)
        XCTAssertEqual(target, BananaService.BookingPushTarget(start: taskStart, taskID: "task-9"))
    }

    @MainActor
    func testPlanOpenRequestsDeliversTaskTargetOnce() {
        let requests = PlanOpenRequests()
        let target = BananaService.BookingPushTarget(start: Date(timeIntervalSince1970: 1_700_000_000), taskID: "rem:1")
        requests.pending = target
        XCTAssertTrue(requests.take(target))
        XCTAssertNil(requests.pending)
        XCTAssertFalse(requests.take(target))
    }

    func testRetryPromptFindsPrecedingUserMessageAcrossTurns() {
        let messages = [
            AssistantRetryPrompt.Entry(id: "u1", role: "user", text: "What is on my calendar?"),
            AssistantRetryPrompt.Entry(id: "a1", role: "activity", text: "Checking calendar"),
            AssistantRetryPrompt.Entry(id: "e1", role: "error", text: "Timed out"),
            AssistantRetryPrompt.Entry(id: "u2", role: "user", text: "Show my reminders"),
            AssistantRetryPrompt.Entry(id: "e2", role: "error", text: "Connection lost"),
        ]

        XCTAssertEqual(
            AssistantRetryPrompt.precedingUserPrompt(forErrorMessageID: "e1", in: messages),
            "What is on my calendar?"
        )
        XCTAssertEqual(
            AssistantRetryPrompt.precedingUserPrompt(forErrorMessageID: "e2", in: messages),
            "Show my reminders"
        )
    }

    func testRetryPromptReturnsNilWhenNoUserPromptPrecedesError() {
        let messages = [
            AssistantRetryPrompt.Entry(id: "e0", role: "error", text: "Assistant unavailable"),
            AssistantRetryPrompt.Entry(id: "u1", role: "user", text: "   "),
            AssistantRetryPrompt.Entry(id: "e1", role: "error", text: "Empty prompt"),
        ]

        XCTAssertNil(AssistantRetryPrompt.precedingUserPrompt(forErrorMessageID: "e0", in: messages))
        XCTAssertNil(AssistantRetryPrompt.precedingUserPrompt(forErrorMessageID: "e1", in: messages))
        XCTAssertNil(AssistantRetryPrompt.precedingUserPrompt(forErrorMessageID: "missing", in: messages))
    }

    func testVoiceConsentPersistsFirstConfirmation() {
        let (defaults, name) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertFalse(AssistantVoiceConsent.hasConfirmed(in: defaults))
        XCTAssertTrue(AssistantVoiceConsent.shouldShowConfirmation(in: defaults))

        AssistantVoiceConsent.markConfirmed(in: defaults)

        XCTAssertTrue(AssistantVoiceConsent.hasConfirmed(in: defaults))
        XCTAssertFalse(AssistantVoiceConsent.shouldShowConfirmation(in: defaults))
    }
}
