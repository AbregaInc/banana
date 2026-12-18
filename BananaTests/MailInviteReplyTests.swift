import XCTest

final class MailInviteReplyTests: XCTestCase {
    private let me: Set<String> = ["noor@plan.example"]
    private let stamp = Date(timeIntervalSince1970: 1_797_276_273)

    private func invite(_ change: (inout MailInvite) -> Void = { _ in }) -> MailInvite {
        var invite = MailInvite(method: .request, uid: "call-1@google.com",
                                start: ISO8601DateFormatter().date(from: "2026-12-15T18:00:00Z"),
                                end: ISO8601DateFormatter().date(from: "2026-12-15T18:30:00Z"),
                                summary: "Call: Sam Rivera, Noor Haddad; weekly",
                                organizer: .init(address: "sam@host.example", name: "Sam Rivera"),
                                attendees: [.init(address: "sam@host.example", name: "Sam Rivera", status: "ACCEPTED"),
                                            .init(address: "Noor@Plan.example", name: "Haddad, Noor", status: "NEEDS-ACTION"),
                                            .init(address: "ben@plan.example", status: "TENTATIVE")],
                                sequence: 3, location: "Room 4", notes: "Agenda", timeZone: "America/New_York",
                                detailsRead: true)
        change(&invite)
        return invite
    }

    func testAcceptedReplyIsAnExactRFC5546Reply() throws {
        let reply = try XCTUnwrap(MailInviteReply(invite: invite(), me: me, response: .accepted, at: stamp))
        XCTAssertEqual(reply.calendar, [
            "BEGIN:VCALENDAR",
            "PRODID:-//Banana//Banana//EN",
            "VERSION:2.0",
            "CALSCALE:GREGORIAN",
            "METHOD:REPLY",
            "BEGIN:VEVENT",
            "UID:call-1@google.com",
            "SEQUENCE:3",
            "DTSTAMP:20261214T192433Z",
            "DTSTART:20261215T180000Z",
            "DTEND:20261215T183000Z",
            "SUMMARY:Call: Sam Rivera\\, Noor Haddad\\; weekly",
            "ORGANIZER;CN=Sam Rivera:mailto:sam@host.example",
            "ATTENDEE;CN=\"Haddad, Noor\";PARTSTAT=ACCEPTED:mailto:Noor@Plan.example",
            "END:VEVENT",
            "END:VCALENDAR",
            "",
        ].joined(separator: "\r\n"))
        XCTAssertEqual(reply.subject, "Accepted: Call: Sam Rivera, Noor Haddad; weekly")
        XCTAssertEqual(reply.note, "Haddad, Noor has accepted this invitation.")
        XCTAssertEqual(reply.organizer.address, "sam@host.example")
        XCTAssertEqual(reply.attendee.address, "Noor@Plan.example")
    }

    func testEachAnswerCarriesItsParticipationStatus() throws {
        for (response, status, subject, note) in [
            (GoogleCalendarRSVP.declined, "DECLINED", "Declined: ", "has declined"),
            (.tentative, "TENTATIVE", "Tentative: ", "has tentatively accepted"),
        ] {
            let reply = try XCTUnwrap(MailInviteReply(invite: invite(), me: me, response: response, at: stamp))
            XCTAssertTrue(reply.calendar.contains("\r\nATTENDEE;CN=\"Haddad, Noor\";PARTSTAT=\(status):mailto:Noor@Plan.example\r\n"))
            XCTAssertTrue(reply.subject.hasPrefix(subject))
            XCTAssertTrue(reply.note.contains(note))
        }
    }

    func testAllDayOccurrenceAndLongLinesFollowTheFormat() throws {
        let reply = try XCTUnwrap(MailInviteReply(invite: invite {
            $0.start = Date(timeIntervalSince1970: 0)
            $0.end = Date(timeIntervalSince1970: 86_400)
            $0.startDay = "20261215"
            $0.endDay = "20261216"
            $0.isAllDay = true
            $0.recurrenceID = "RECURRENCE-ID;VALUE=DATE:20261215"
            $0.summary = String(repeating: "é", count: 60)
            $0.organizer?.name = nil
        }, me: me, response: .accepted, at: stamp))
        let lines = reply.calendar.components(separatedBy: "\r\n")
        XCTAssertEqual(lines[6...9], ["UID:call-1@google.com", "RECURRENCE-ID;VALUE=DATE:20261215", "SEQUENCE:3",
                                      "DTSTAMP:20261214T192433Z"])
        XCTAssertTrue(lines.contains("DTSTART;VALUE=DATE:20261215"))
        XCTAssertTrue(lines.contains("DTEND;VALUE=DATE:20261216"))
        XCTAssertTrue(lines.contains("ORGANIZER:mailto:sam@host.example"))
        XCTAssertTrue(lines.allSatisfy { $0.utf8.count <= 75 })
        let summary = lines.drop { !$0.hasPrefix("SUMMARY:") }.prefix { !$0.hasPrefix("ORGANIZER") }
        XCTAssertGreaterThan(summary.count, 1)
        XCTAssertTrue(summary.dropFirst().allSatisfy { $0.hasPrefix(" ") })
        XCTAssertEqual(summary.enumerated().map { $0.offset == 0 ? $0.element : String($0.element.dropFirst()) }.joined(),
                       "SUMMARY:" + String(repeating: "é", count: 60))
    }

    func testOnlyAGuestWhoIsNotTheOrganizerCanReply() {
        XCTAssertNil(MailInviteReply(invite: invite(), me: ["other@plan.example"], response: .accepted, at: stamp))
        XCTAssertNil(MailInviteReply(invite: invite(), me: ["sam@host.example", "noor@plan.example"], response: .accepted, at: stamp))
        XCTAssertNil(MailInviteReply(invite: invite { $0.organizer = nil }, me: me, response: .accepted, at: stamp))
        XCTAssertNil(MailInviteReply(invite: invite { $0.method = .cancel }, me: me, response: .accepted, at: stamp))
        XCTAssertNotNil(MailInviteReply(invite: invite(), me: ["NOOR@plan.EXAMPLE"], response: .accepted, at: stamp))
    }

    func testCalendarCopyKeepsTheInvitationIdentityAndMarksItAsBananas() throws {
        let reply = try XCTUnwrap(MailInviteReply(invite: invite { $0.recurrence = ["RRULE:FREQ=WEEKLY;BYDAY=TU"] },
                                                  me: me, response: .tentative, at: stamp))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(reply.copy)) as? NSDictionary)
        let start: [String: String] = ["dateTime": "2026-12-15T18:00:00Z", "timeZone": "America/New_York"]
        let end: [String: String] = ["dateTime": "2026-12-15T18:30:00Z", "timeZone": "America/New_York"]
        let attendees: [[String: String]] = [
            ["email": "sam@host.example", "displayName": "Sam Rivera", "responseStatus": "accepted"],
            ["email": "Noor@Plan.example", "displayName": "Haddad, Noor", "responseStatus": "tentative"],
            ["email": "ben@plan.example", "responseStatus": "tentative"],
        ]
        let marker: [String: [String: String]] = ["private": [MailInviteEvent.copyMarker: "Noor@Plan.example"]]
        let expected: [String: Any] = [
            "iCalUID": "call-1@google.com",
            "summary": "Call: Sam Rivera, Noor Haddad; weekly",
            "location": "Room 4",
            "description": "Agenda",
            "start": start,
            "end": end,
            "recurrence": ["RRULE:FREQ=WEEKLY;BYDAY=TU"],
            "sequence": 3,
            "organizer": ["email": "sam@host.example", "displayName": "Sam Rivera"],
            "attendees": attendees,
            "extendedProperties": marker,
        ]
        XCTAssertEqual(body, NSDictionary(dictionary: expected))
        XCTAssertNil(MailInviteReply(invite: invite { $0.recurrenceID = "RECURRENCE-ID:20261229T200000Z" },
                                     me: me, response: .accepted, at: stamp)?.copy)
    }

    func testQueuedAnswerCarriesTheReplyForTheAccount() throws {
        let answer = try XCTUnwrap(CalendarChange.Invitation(account: "Noor@plan.example", invite: invite(), me: [],
                                                             response: .declined, at: stamp))
        XCTAssertEqual(answer.account, "noor@plan.example")
        XCTAssertEqual(answer.uid, "call-1@google.com")
        XCTAssertEqual(answer.attendee, "Noor@Plan.example")
        XCTAssertEqual(answer.organizer, "sam@host.example")
        XCTAssertEqual(answer.organizerName, "Sam Rivera")
        XCTAssertEqual(answer.subject, "Declined: Call: Sam Rivera, Noor Haddad; weekly")
        XCTAssertTrue(answer.calendar.contains("PARTSTAT=DECLINED"))
        XCTAssertNotNil(answer.copy)
        XCTAssertNil(answer.recurrenceID)
        XCTAssertEqual(answer.sequence, 3)
        XCTAssertNil(CalendarChange.Invitation(account: "other@plan.example", invite: invite(), me: [],
                                               response: .declined, at: stamp))
        let occurrence = try XCTUnwrap(CalendarChange.Invitation(
            account: "noor@plan.example", invite: invite { $0.recurrenceID = "RECURRENCE-ID:20261229T200000Z" }, me: [],
            response: .accepted, at: stamp))
        XCTAssertEqual(occurrence.recurrenceID, "RECURRENCE-ID:20261229T200000Z")
        XCTAssertNotEqual(occurrence.key, answer.key)
        XCTAssertNil(occurrence.copy)
    }

    func testLineBreaksInNamesCannotReachTheMailHeaders() throws {
        let answer = try XCTUnwrap(CalendarChange.Invitation(account: "noor@plan.example", invite: invite {
            $0.summary = "Quarterly\r\nplanning\t review "
            $0.organizer?.name = "Sam\nRivera"
            $0.attendees[1].name = "Noor\u{2028}Haddad"
        }, me: [], response: .accepted, at: stamp))
        XCTAssertEqual(answer.subject, "Accepted: Quarterly planning review")
        XCTAssertEqual(answer.title, "Quarterly planning review")
        XCTAssertEqual(answer.organizerName, "Sam Rivera")
        XCTAssertEqual(answer.note, "Noor Haddad has accepted this invitation.")
        XCTAssertTrue(answer.calendar.contains("\r\nORGANIZER;CN=Sam Rivera:mailto:sam@host.example\r\n"))
    }

    func testAllDayDatesStayTheDatesTheOrganizerSent() throws {
        let reply = try XCTUnwrap(MailInviteReply(invite: invite {
            $0.start = Date(timeIntervalSince1970: 0)
            $0.end = nil
            $0.startDay = "20261231"
            $0.endDay = nil
            $0.isAllDay = true
            $0.timeZone = nil
        }, me: me, response: .accepted, at: stamp))
        XCTAssertTrue(reply.calendar.contains("\r\nDTSTART;VALUE=DATE:20261231\r\n"))
        XCTAssertFalse(reply.calendar.contains("DTEND"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(reply.copy)) as? [String: Any])
        XCTAssertEqual(body["start"] as? [String: String], ["date": "2026-12-31"])
        XCTAssertEqual(body["end"] as? [String: String], ["date": "2027-01-01"])
    }

    func testTimesInAnUnknownZoneAreLeftOutAndNoCopyIsMade() throws {
        let reply = try XCTUnwrap(MailInviteReply(invite: invite {
            $0.timesUncertain = true
            $0.timeZone = nil
        }, me: me, response: .accepted, at: stamp))
        XCTAssertFalse(reply.calendar.contains("DTSTART"))
        XCTAssertFalse(reply.calendar.contains("DTEND"))
        XCTAssertTrue(reply.calendar.contains("\r\nUID:call-1@google.com\r\n"))
        XCTAssertNil(reply.copy)
        let verbatim = try XCTUnwrap(MailInviteReply(invite: invite {
            $0.timesUncertain = true
            $0.recurrenceID = "RECURRENCE-ID;TZID=Customized Time Zone:20261229T150000"
        }, me: me, response: .accepted, at: stamp))
        XCTAssertTrue(verbatim.calendar.contains("\r\nRECURRENCE-ID;TZID=Customized Time Zone:20261229T150000\r\n"))
    }

    func testASeriesCopyNeedsAZoneGoogleCanRepeatItIn() throws {
        XCTAssertNil(MailInviteReply(invite: invite {
            $0.recurrence = ["RRULE:FREQ=WEEKLY;BYDAY=TU"]
            $0.timeZone = nil
        }, me: me, response: .accepted, at: stamp)?.copy)
        XCTAssertNil(MailInviteReply(invite: invite {
            $0.recurrence = ["RRULE:FREQ=WEEKLY;BYDAY=TU", "EXDATE;TZID=Romance Standard Time:20261222T150000"]
        }, me: me, response: .accepted, at: stamp)?.copy)
        XCTAssertNotNil(MailInviteReply(invite: invite {
            $0.recurrence = ["RRULE:FREQ=WEEKLY;BYDAY=TU", "EXDATE;TZID=America/New_York:20261222T130000"]
        }, me: me, response: .accepted, at: stamp)?.copy)
        XCTAssertNotNil(MailInviteReply(invite: invite { $0.timeZone = nil }, me: me, response: .accepted, at: stamp)?.copy,
                        "a single meeting needs only its instant")
    }
}
