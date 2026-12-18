import XCTest

@MainActor
final class MailInviteLookupTests: XCTestCase {
    private let event = MailInviteEvent(calendarID: "noor@plan.example", eventID: "event", title: "Review", start: .distantPast, end: .distantFuture, isAllDay: false, response: nil)

    func testMissingAndFailedLookupsStayDistinctAndRetryCanRecover() async {
        let lookup = MailInviteLookup()
        await lookup.load(account: "noor@plan.example", uid: "uid") { _, _ in nil }
        XCTAssertEqual(lookup.phase, .missing)
        await lookup.load(account: "noor@plan.example", uid: "uid") { _, _ in throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(lookup.phase, .failed)
        let event = event
        await lookup.load(account: "noor@plan.example", uid: "uid") { _, _ in event }
        XCTAssertEqual(lookup.phase, .ready(event))
    }

    func testLateOldAccountResultCannotReplaceTheNewAccount() async {
        let lookup = MailInviteLookup(), waiting = expectation(description: "old lookup waiting")
        var finish: CheckedContinuation<MailInviteEvent?, Never>?
        let old = Task { await lookup.load(account: "old@plan.example", uid: "same") { _, _ in
            await withCheckedContinuation { finish = $0; waiting.fulfill() }
        } }
        await fulfillment(of: [waiting], timeout: 3)
        await lookup.load(account: "new@plan.example", uid: "same") { _, _ in nil }
        finish?.resume(returning: event)
        await old.value
        XCTAssertEqual(lookup.phase, .missing)
    }

    func testSearchIncludesOnlyThisAccountsOwnedCalendars() throws {
        func calendar(_ id: String, account: String, role: String) throws -> GoogleCalendar {
            var result = try JSONDecoder().decode(GoogleCalendar.self, from: Data("{\"id\":\"\(id)\",\"accessRole\":\"\(role)\"}".utf8))
            result.accountEmail = account
            return result
        }
        let calendars = [
            try calendar("owned", account: "noor@plan.example", role: "owner"),
            try calendar("shared", account: "noor@plan.example", role: "writer"),
            try calendar("other", account: "other@plan.example", role: "owner")]
        let ids = MailInviteLookup.calendarIDs(account: "NOOR@plan.example", connected: ["noor@plan.example"], calendars: calendars)
        XCTAssertEqual(ids, ["noor@plan.example", "owned"])
        XCTAssertEqual(MailInviteLookup.calendarIDs(account: "noor@plan.example", connected: ["other@plan.example"],
                                                    calendars: calendars), [], "mail without its calendar connected looks nowhere")
    }

    func testFailedReadRecoversOnlyAnExactCachedInvitation() async throws {
        let uid = "meeting@plan.example"
        func googleEvent(id: String, uid: String) throws -> GoogleEvent {
            try JSONDecoder().decode(GoogleEvent.self, from: Data("""
                {"id":"\(id)","iCalUID":"\(uid)","status":"confirmed",
                 "start":{"date":"2026-11-11"},"end":{"date":"2026-11-12"},
                 "attendees":[{"email":"noor@plan.example","self":true}]}
                """.utf8))
        }
        let matching = try googleEvent(id: "exact", uid: uid)
        let unrelated = try googleEvent(id: "different", uid: "other@plan.example")
        let calendar = "noor@plan.example"
        let cached = try await MailInviteLookup.find(uid: uid, calendars: [calendar], cachedAfterFailure: { id, error in
            XCTAssertEqual(id, calendar)
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
            return [unrelated, matching]
        }) { _ in throw URLError(.timedOut) }
        XCTAssertEqual(cached?.eventID, "exact")

        let missing = try await MailInviteLookup.find(uid: uid, calendars: [calendar], cachedAfterFailure: { _, _ in
            XCTFail("A successful empty read must not revive an old event")
            return [matching]
        }) { _ in [] }
        XCTAssertNil(missing)

        let live = try await MailInviteLookup.find(uid: uid, calendars: [calendar, "other"], cachedAfterFailure: { _, _ in
            XCTFail("A later live match takes precedence over the failed calendar's cache")
            return [matching]
        }) { id in
            if id == calendar { throw URLError(.timedOut) }
            return [matching]
        }
        XCTAssertEqual(live?.calendarID, "other")
    }

    func testInvitationLookupQueryIncludesHiddenAndDeletedEvents() {
        let base = MailInviteEvent.lookupQueryItems(iCalUID: "invite-1@plan.example")
        XCTAssertEqual(base, [
            URLQueryItem(name: "iCalUID", value: "invite-1@plan.example"),
            URLQueryItem(name: "showHiddenInvitations", value: "true"),
            URLQueryItem(name: "showDeleted", value: "true"),
        ])
        let paged = MailInviteEvent.lookupQueryItems(iCalUID: "invite-1@plan.example", pageToken: "next-page")
        XCTAssertEqual(paged, [
            URLQueryItem(name: "iCalUID", value: "invite-1@plan.example"),
            URLQueryItem(name: "showHiddenInvitations", value: "true"),
            URLQueryItem(name: "showDeleted", value: "true"),
            URLQueryItem(name: "pageToken", value: "next-page"),
        ])
    }

    private func decoded(_ json: String) throws -> GoogleEvent {
        try JSONDecoder().decode(GoogleEvent.self, from: Data(json.utf8))
    }

    func testACancelledInvitationIsReportedUnlessALiveCopyExistsElsewhere() async throws {
        let uid = "meeting@plan.example"
        let cancelled = try decoded(#"{"id":"gone","iCalUID":"meeting@plan.example","status":"cancelled","sequence":1}"#)
        let live = try decoded(#"""
            {"id":"live","iCalUID":"meeting@plan.example","status":"confirmed",
             "start":{"date":"2026-11-11"},"end":{"date":"2026-11-12"},
             "attendees":[{"email":"noor@plan.example","self":true}]}
            """#)
        let onlyCancelled = try await MailInviteLookup.find(uid: uid, calendars: ["a", "b"]) { $0 == "a" ? [cancelled] : [] }
        XCTAssertEqual(onlyCancelled?.isCancelled, true)
        XCTAssertEqual(onlyCancelled?.eventID, "gone")
        let liveElsewhere = try await MailInviteLookup.find(uid: uid, calendars: ["a", "b"]) { $0 == "a" ? [cancelled] : [live] }
        XCTAssertEqual(liveElsewhere?.eventID, "live")
        XCTAssertEqual(liveElsewhere?.isCancelled, false)
    }

    func testARemovedEventIsNotACancellationOfANewerOrEqualInvitation() async throws {
        let uid = "meeting@plan.example"
        let removed = try decoded(#"{"id":"gone","iCalUID":"meeting@plan.example","status":"cancelled"}"#)
        let earlier = try decoded(#"{"id":"gone","iCalUID":"meeting@plan.example","status":"cancelled","sequence":1}"#)
        let unnumbered = try await MailInviteLookup.find(uid: uid, sequence: 0, calendars: ["a"]) { _ in [removed] }
        XCTAssertNil(unnumbered, "the guest removing the event is answered by email")
        let resent = try await MailInviteLookup.find(uid: uid, sequence: 1, calendars: ["a"]) { _ in [earlier] }
        XCTAssertNil(resent)
        let reissued = try await MailInviteLookup.find(uid: uid, sequence: 2, calendars: ["a"]) { _ in [earlier] }
        XCTAssertNil(reissued, "an invitation sent after the cancellation is answerable")
        let outdated = try await MailInviteLookup.find(uid: uid, sequence: 0, calendars: ["a"]) { _ in [earlier] }
        XCTAssertEqual(outdated?.isCancelled, true)
    }

    func testAnOccurrenceInvitationFindsOnlyThatOccurrence() async throws {
        let series = try decoded(#"""
            {"id":"series","iCalUID":"weekly@plan.example","status":"confirmed",
             "start":{"dateTime":"2026-12-15T15:00:00-05:00"},"end":{"dateTime":"2026-12-15T15:30:00-05:00"},
             "attendees":[{"email":"noor@plan.example","self":true,"responseStatus":"accepted"}]}
            """#)
        let moved = try decoded(#"""
            {"id":"series_20261229T200000Z","iCalUID":"weekly@plan.example","status":"confirmed","recurringEventId":"series",
             "originalStartTime":{"dateTime":"2026-12-29T15:00:00-05:00"},
             "start":{"dateTime":"2026-12-29T16:00:00-05:00"},"end":{"dateTime":"2026-12-29T16:30:00-05:00"},
             "attendees":[{"email":"noor@plan.example","self":true,"responseStatus":"needsAction"}]}
            """#)
        let found = try await MailInviteLookup.find(uid: "weekly@plan.example", recurrenceID: "RECURRENCE-ID:20261229T200000Z",
                                                    calendars: ["a"]) { _ in [series, moved] }
        XCTAssertEqual(found?.eventID, "series_20261229T200000Z")
        XCTAssertNil(found?.response)
        let missing = try await MailInviteLookup.find(uid: "weekly@plan.example", recurrenceID: "RECURRENCE-ID:20270105T200000Z",
                                                      calendars: ["a"]) { _ in [series, moved] }
        XCTAssertNil(missing, "an occurrence Google holds no exception for is answered by email, not on the series")
        let seriesAnswer = try await MailInviteLookup.find(uid: "weekly@plan.example", calendars: ["a"]) { _ in [series, moved] }
        XCTAssertEqual(seriesAnswer?.eventID, "series")
    }
}
