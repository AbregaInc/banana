import XCTest

final class MailMIMETests: XCTestCase {
    private func part(_ id: String, _ mime: String, _ text: String, filename: String? = nil) -> GmailPart {
        GmailPart(partId: id, mimeType: mime, filename: filename,
            body: GmailPartBody(size: text.utf8.count, data: Data(text.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")))
    }
    func testAlternativeBodiesAndAttachedTextStaySeparate() {
        let payload = GmailPart(partId: "root", mimeType: "multipart/mixed", parts: [
            GmailPart(partId: "body", mimeType: "multipart/alternative", parts: [
                part("plain", "text/plain", "Hello"), part("html", "text/html", "<p>Hello</p>")]),
            part("file", "text/plain", "An attachment", filename: "notes.txt")])
        let result = MIMEStructure.extract(payload)
        XCTAssertEqual(result.plain, "Hello")
        XCTAssertEqual(result.html, "<p>Hello</p>")
        XCTAssertEqual(result.structure.attachments.map(\.partID), ["file"])
        XCTAssertEqual(result.structure.plainPartID, "plain")
    }
    private func image(_ id: String, name: String, contentID: String?, inline: Bool, size: Int = 900,
                       mime: String = "image/png") -> GmailPart {
        var headers = [GmailHeader(name: "Content-Disposition", value: (inline ? "inline" : "attachment") + "; filename=\"\(name)\"")]
        if let contentID { headers.append(GmailHeader(name: "Content-ID", value: "<\(contentID)>")) }
        return GmailPart(partId: id, mimeType: mime, filename: name, headers: headers, body: GmailPartBody(attachmentId: "file-" + id, size: size))
    }
    func testOnlyFilesTheBodyDoesNotShowAreDocuments() throws {
        let html = "<p>Thanks</p><img src=\"cid:logo@sig\" width=120><img src='CID:banner%40news'>"
        let payload = GmailPart(partId: "root", mimeType: "multipart/mixed", parts: [
            GmailPart(partId: "related", mimeType: "multipart/related", parts: [
                GmailPart(partId: "alternative", mimeType: "multipart/alternative", parts: [
                    part("plain", "text/plain", "Thanks"), part("html", "text/html", html)]),
                image("logo", name: "image001.png", contentID: "logo@sig", inline: false),
                image("banner", name: "banner.png", contentID: "banner@news", inline: true),
                image("icon", name: "icon.gif", contentID: "unused@template", inline: true, mime: "image/gif"),
                image("guide", name: "guide.pdf", contentID: "guide@template", inline: true, mime: "application/pdf"),
                image("disguised", name: "viewer.exe", contentID: "viewer@template", inline: true)]),
            image("photo", name: "IMG_0001.jpg", contentID: "f_photo", inline: false, size: 2_000_000, mime: "image/jpeg"),
            part("receipt", "application/pdf", "%PDF", filename: "receipt.pdf")])
        let structure = MIMEStructure.extract(payload).structure
        XCTAssertEqual(structure.attachments.filter { $0.isBodyImage == true }.map(\.partID), ["logo", "banner", "icon"])
        XCTAssertEqual(structure.documents.map(\.partID), ["guide", "disguised", "photo", "receipt"])

        var stored = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(structure)) as? [String: Any])
        let files = try XCTUnwrap(stored["attachments"] as? [[String: Any]])
        stored["attachments"] = files.map { $0.filter { $0.key != "isBodyImage" } }
        let older = try JSONDecoder().decode(MIMEStructure.self, from: JSONSerialization.data(withJSONObject: stored))
        XCTAssertTrue(older.attachments.allSatisfy { $0.isBodyImage == nil })
        XCTAssertEqual(older.documents.map(\.partID), ["guide", "disguised", "photo", "receipt"],
                       "A structure stored before the classification still keeps the HTML's own resources out of the files")
    }
    func testAPictureTheMessagePlacesBetweenItsSectionsStaysInTheBody() {
        let placed = GmailPart(partId: "root", mimeType: "multipart/mixed", parts: [
            part("intro", "text/html", "<p>Look at this</p><img src=\"cid:picture-1\">"),
            image("picture", name: "IMG_0002.jpeg", contentID: "picture-1", inline: true, size: 3_000_000, mime: "image/jpeg"),
            part("outro", "text/html", "<p>See you</p>")])
        XCTAssertTrue(MIMEStructure.extract(placed).structure.documents.isEmpty)

        let sentAlongside = GmailPart(partId: "root", mimeType: "multipart/mixed", parts: [
            part("text", "text/plain", "Photo attached"),
            image("picture", name: "IMG_0003.jpeg", contentID: "picture-2", inline: true, size: 3_000_000, mime: "image/jpeg")])
        XCTAssertEqual(MIMEStructure.extract(sentAlongside).structure.documents.map(\.partID), ["picture"])
    }
    func testCharsetAndNulHandling() {
        let payload = GmailPart(partId: "latin", mimeType: "text/plain",
            headers: [GmailHeader(name: "Content-Type", value: "text/plain; charset=\"iso-8859-1\"")],
            body: GmailPartBody(data: Data([0x43, 0x61, 0x66, 0xe9, 0]).base64EncodedString()))
        XCTAssertEqual(MIMEStructure.extract(payload).plain, "Café")
        XCTAssertEqual(MIMEStructure.extract(part("utf", "text/plain", "雪🙂")).plain, "雪🙂")
    }
    func testNormalizedHTMLWithAnOldMIMECharsetKeepsItsPunctuation() throws {
        let html = "<html><head><meta charset='utf-8'></head><body>Start\u{00A0}·\u{00A0}End ©</body></html>"
        for bytes in [Data(html.utf8), try XCTUnwrap(html.data(using: .isoLatin1))] {
            let payload = GmailPart(partId: "html", mimeType: "text/html",
                headers: [GmailHeader(name: "Content-Type", value: "text/html; charset=iso-8859-1")],
                body: GmailPartBody(data: bytes.base64EncodedString()))
            XCTAssertEqual(MIMEStructure.extract(payload).html, html)
        }
    }
    func testMissingBodyAndMalformedDataAreNotEmptySuccess() {
        let absent = MIMEStructure.extract(GmailPart(partId: "p", mimeType: "text/plain", body: GmailPartBody(attachmentId: "remote", size: 100)))
        XCTAssertNil(absent.plain)
        XCTAssertEqual(absent.missingBodyPartIDs, ["p"])
        let malformed = MIMEStructure.extract(GmailPart(partId: "p", mimeType: "text/plain", body: GmailPartBody(data: "%%%")))
        XCTAssertTrue(malformed.malformedBody)
        XCTAssertNil(malformed.plain)
        let empty = MIMEStructure.extract(GmailPart(partId: "p", mimeType: "text/plain", body: GmailPartBody(size: 0)))
        XCTAssertEqual(empty.plain, "")
        XCTAssertTrue(empty.missingBodyPartIDs.isEmpty)
    }
    func testTreeAndDecodedByteLimitsDiscardPartialBodies() {
        let body = part("plain", "text/plain", "Hello")
        let wide = GmailPart(mimeType: "multipart/mixed", parts: [body, body, body])
        let width = MIMEStructure.extract(wide, limits: MIMELimits(parts: 2))
        XCTAssertEqual(width.structure.cut, .parts)
        XCTAssertNil(width.plain)
        let depth = MIMEStructure.extract(wide, limits: MIMELimits(depth: 0))
        XCTAssertEqual(depth.structure.cut, .depth)
        XCTAssertNil(depth.plain)
        let bytes = MIMEStructure.extract(body, limits: MIMELimits(bodyBytes: 4))
        XCTAssertTrue(bytes.bodyTooLarge)
        XCTAssertNil(bytes.plain)
    }
    func testInviteMetadataAndAttachment() {
        let result = MIMEStructure.extract(part("invite", "text/calendar", "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:unique\r\nEND:VEVENT\r\nEND:VCALENDAR", filename: "invite.ics"))
        XCTAssertEqual(result.structure.invite?.method, "REQUEST")
        XCTAssertEqual(result.structure.invite?.uid, "unique")
        XCTAssertEqual(result.structure.attachments.first?.isInvite, true)
        XCTAssertNil(result.plain)
    }
    func testAttachedICSWithoutTextCalendarMIMEBecomesAnInvitation() {
        let content = "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:folded-\r\n identifier\r\nEND:VEVENT\r\nEND:VCALENDAR"
        let result = MIMEStructure.extract(part("file", "application/octet-stream", content, filename: "invite.ics"))
        XCTAssertEqual(result.structure.invite?.uid, "folded-identifier")
        XCTAssertEqual(result.structure.invite?.method, "REQUEST")
        XCTAssertEqual(result.structure.attachments.count, 1)
    }
    func testInlineCalendarCopiesCompareBytesWithoutDroppingOriginalMIMEParts() {
        let content = "BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:unique\r\nEND:VEVENT\r\nEND:VCALENDAR"
        let root = GmailPart(mimeType: "multipart/mixed", parts: [
            part("calendar", "text/calendar", content, filename: "invite.ics"),
            part("file", "application/ics", content, filename: "invite.ics")])
        let same = MIMEStructure.extract(root).structure
        XCTAssertEqual(same.attachments.count, 2)
        XCTAssertEqual(same.displayAttachments.map(\.partID), ["calendar"])
        XCTAssertTrue(same.uncheckedCalendarCopies.isEmpty)
        var distinct = root
        distinct.parts?[1] = part("file", "application/ics", content.replacingOccurrences(of: "unique", with: "other!"), filename: "invite.ics")
        XCTAssertEqual(MIMEStructure.extract(distinct).structure.displayAttachments.count, 2)
        XCTAssertNil(MIMEStructure.calendarFingerprint(GmailPartBody(size: 5, data: "%%%%"), expectedSize: 5))
        XCTAssertNil(MIMEStructure.calendarFingerprint(GmailPartBody(size: 1, data: "SGVsbG8"), expectedSize: 1))
    }

    func testDepthCutStopsWideTraversal() {
        let root = GmailPart(mimeType: "multipart/mixed", parts: Array(repeating: part("p", "text/plain", "a"), count: 2000))
        let result = MIMEStructure.extract(root, limits: MIMELimits(depth: 0))
        XCTAssertEqual(result.structure.cut, .depth)
        XCTAssertEqual(result.structure.root.children.count, 1)
    }
    func testLargeInvitationDoesNotDiscardOrdinaryBody() {
        let root = GmailPart(mimeType: "multipart/mixed", parts: [part("body", "text/plain", "Hello"),
            part("invite", "text/calendar", String(repeating: "x", count: 300 * 1024), filename: "large.ics")])
        let result = MIMEStructure.extract(root)
        XCTAssertEqual(result.plain, "Hello")
        XCTAssertFalse(result.bodyTooLarge)
        XCTAssertEqual(result.structure.invite?.partID, "invite")
        XCTAssertNil(result.structure.invite?.uid)
    }
    func testExtractionCostAtBodySizes() throws {
        let budget = CostBudget(self)
        var samples: [[String: Any]] = []
        for size in [63 * 1024, 261 * 1024, 2 * 1024 * 1024] {
            let input = part("body", "text/plain", String(repeating: "x", count: size))
            for iteration in 0..<8 {
                let start = DispatchTime.now().uptimeNanoseconds
                let result = MIMEStructure.extract(input)
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                XCTAssertEqual(result.plain?.utf8.count, size)
                XCTAssertFalse(result.bodyTooLarge)
                samples.append(["bodyBytes": size, "iteration": iteration, "milliseconds": elapsed])
                budget.expect(elapsed, below: 100, orEqual: true, "Extraction alone exceeded the entire UI budget")
            }
        }
        let report: [String: Any] = ["samples": samples, "processID": ProcessInfo.processInfo.processIdentifier,
            "scope": "Release component extraction, no HTML parse, disk I/O, UI or device latency; no cache used"]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        if let path = ProcessInfo.processInfo.environment["MAIL_MIME_BENCHMARK_OUTPUT"] {
            try data.write(to: URL(filePath: path))
        } else {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        try budget.finish()
    }
    func testMixedInlineSectionsPreserveBothSidesOfAlternative() {
        let root = GmailPart(mimeType: "multipart/mixed", parts: [part("intro", "text/plain", "Intro"),
            GmailPart(mimeType: "multipart/alternative", parts: [part("old", "text/plain", "Old"),
                part("chosen", "text/plain", "Chosen"), part("html", "text/html", "<p>Chosen</p>")]),
            part("footer", "text/plain", "Footer")])
        let result = MIMEStructure.extract(root)
        XCTAssertEqual(result.plain, "Intro\n\nChosen\n\nFooter")
        XCTAssertEqual(result.html, "<pre>Intro</pre>\n<p>Chosen</p>\n<pre>Footer</pre>")
    }
    func testRelatedStartSelectsRootInsteadOfLaterTextResource() {
        var body = part("body", "text/html", "<p>Body</p>")
        body.headers = [GmailHeader(name: "Content-ID", value: "<root@example>")]
        let root = GmailPart(mimeType: "multipart/related",
            headers: [GmailHeader(name: "Content-Type", value: "multipart/related; start=\"<root@example>\"")],
            parts: [part("resource", "text/html", "Resource"), body, part("other", "text/html", "Other")])
        let result = MIMEStructure.extract(root)
        XCTAssertEqual(result.html, "<p>Body</p>")
        XCTAssertEqual(result.structure.htmlPartID, "body")
    }
    func testMissingRelatedRootIsNotReplacedWithUnrelatedContent() {
        let root = GmailPart(mimeType: "multipart/related",
            headers: [GmailHeader(name: "Content-Type", value: "multipart/related; start=\"<absent>\"")],
            parts: [part("resource", "text/html", "Wrong content")])
        let result = MIMEStructure.extract(root)
        XCTAssertNil(result.html)
        XCTAssertTrue(result.malformedBody)
    }
    func testPlainSectionCannotBecomeMarkupInCombinedHTML() {
        let root = GmailPart(mimeType: "multipart/mixed", parts: [part("p", "text/plain", "<script>&hello</script>"),
            part("h", "text/html", "<p>Content</p>")])
        let result = MIMEStructure.extract(root)
        XCTAssertEqual(result.html, "<pre>&lt;script&gt;&amp;hello&lt;/script&gt;</pre>\n<p>Content</p>")
    }

    func testCounterProposalExtractsProposedTimesSummaryAndCommentAcrossTZIDs() throws {
        let googleICS = [
            "BEGIN:VCALENDAR",
            "METHOD:COUNTER",
            "BEGIN:VEVENT",
            "DTSTART:20261221T200000Z",
            "DTEND:20261221T203000Z",
            "UID:counter-uid-1@plan.example",
            "SUMMARY:Design Sync",
            "COMMENT:Works better at 3pm",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let expectedStart = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T20:00:00Z"))
        let expectedEnd = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T20:30:00Z"))
        let parsedGoogle = try XCTUnwrap(MIMEStructure.calendarInvitation(Data(googleICS.utf8), partID: "1"))
        XCTAssertEqual(parsedGoogle.method, "COUNTER")
        XCTAssertEqual(parsedGoogle.uid, "counter-uid-1@plan.example")
        XCTAssertEqual(parsedGoogle.summary, "Design Sync")
        XCTAssertEqual(parsedGoogle.comment, "Works better at 3pm")
        XCTAssertEqual(parsedGoogle.proposedStart, expectedStart)
        XCTAssertEqual(parsedGoogle.proposedEnd, expectedEnd)

        let exchangeICS = [
            "BEGIN:VCALENDAR",
            "METHOD:COUNTER",
            "BEGIN:VEVENT",
            "UID:exchange-uid-2",
            "DTSTART;TZID=Eastern Standard Time:20261221T150000",
            "DTEND;TZID=\"Eastern Standard Time\":20261221T153000",
            "SUMMARY:New Time Proposed\\, Noor \\& Ben",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\n")
        let parsedExchange = try XCTUnwrap(MIMEStructure.calendarInvitation(Data(exchangeICS.utf8), partID: "2"))
        XCTAssertEqual(parsedExchange.method, "COUNTER")
        XCTAssertEqual(parsedExchange.summary, "New Time Proposed, Noor \\& Ben")
        XCTAssertEqual(parsedExchange.proposedStart, expectedStart)
        XCTAssertEqual(parsedExchange.proposedEnd, expectedEnd)
        XCTAssertEqual(parsedExchange.start, expectedStart)
        XCTAssertEqual(parsedExchange.end, expectedEnd)
        XCTAssertEqual(parsedExchange.isAllDay, false)
    }

    func testRequestInvitePreservesEventTimesAndAllDayFlag() throws {
        let timedICS = [
            "BEGIN:VCALENDAR",
            "METHOD:REQUEST",
            "BEGIN:VEVENT",
            "UID:request-uid-1@plan.example",
            "DTSTART;TZID=America/New_York:20261215T130000",
            "DTEND;TZID=America/New_York:20261215T133000",
            "SUMMARY:Call: Noor Haddad",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let expectedStart = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T18:00:00Z"))
        let expectedEnd = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-15T18:30:00Z"))
        let timed = try XCTUnwrap(MIMEStructure.calendarInvitation(Data(timedICS.utf8), partID: "1"))
        XCTAssertEqual(timed.method, "REQUEST")
        XCTAssertEqual(timed.summary, "Call: Noor Haddad")
        XCTAssertEqual(timed.start, expectedStart)
        XCTAssertEqual(timed.end, expectedEnd)
        XCTAssertEqual(timed.isAllDay, false)
        XCTAssertNil(timed.proposedStart)
        XCTAssertNil(timed.proposedEnd)

        let allDayICS = [
            "BEGIN:VCALENDAR",
            "METHOD:REQUEST",
            "BEGIN:VEVENT",
            "UID:allday-uid-1@plan.example",
            "DTSTART;VALUE=DATE:20261215",
            "DTEND;VALUE=DATE:20261216",
            "SUMMARY:Offsite",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let allDay = try XCTUnwrap(MIMEStructure.calendarInvitation(Data(allDayICS.utf8), partID: "2"))
        XCTAssertEqual(allDay.method, "REQUEST")
        XCTAssertEqual(allDay.summary, "Offsite")
        XCTAssertNotNil(allDay.start)
        XCTAssertNotNil(allDay.end)
        XCTAssertEqual(allDay.isAllDay, true)
        XCTAssertNil(allDay.proposedStart)
    }

    func testGoogleSentInvitationKeepsWhatAReplyNeeds() throws {
        let ics = [
            "BEGIN:VCALENDAR",
            "PRODID:-//Google Inc//Google Calendar 70.9054//EN",
            "VERSION:2.0",
            "CALSCALE:GREGORIAN",
            "METHOD:REQUEST",
            "BEGIN:VTIMEZONE",
            "TZID:America/New_York",
            "BEGIN:STANDARD",
            "DTSTART:19701101T020000",
            "TZOFFSETFROM:-0400",
            "TZOFFSETTO:-0500",
            "END:STANDARD",
            "END:VTIMEZONE",
            "BEGIN:VEVENT",
            "DTSTART;TZID=America/New_York:20261215T130000",
            "DTEND;TZID=America/New_York:20261215T133000",
            "DTSTAMP:20261212T150412Z",
            "ORGANIZER;CN=Sam Rivera:mailto:sam@host.example",
            "UID:call-1@google.com",
            "ATTENDEE;CUTYPE=INDIVIDUAL;ROLE=REQ-PARTICIPANT;PARTSTAT=ACCEPTED;RSVP=TRUE",
            " ;CN=Sam Rivera;X-NUM-GUESTS=0:mailto:sam@host.example",
            "ATTENDEE;CUTYPE=INDIVIDUAL;ROLE=REQ-PARTICIPANT;PARTSTAT=NEEDS-ACTION;RSVP=",
            " TRUE;CN=noor@plan.example;X-NUM-GUESTS=0:mailto:noor@plan.example",
            "X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij",
            "CREATED:20261212T150411Z",
            "DESCRIPTION:Join with Google Meet: https://meet.google.com/abc-defg-hij\\n\\nAgenda\\, notes",
            "LAST-MODIFIED:20261212T150411Z",
            "LOCATION:Room 4\\, North",
            "SEQUENCE:0",
            "STATUS:CONFIRMED",
            "SUMMARY:Call: Sam Rivera and Noor Haddad",
            "TRANSP:OPAQUE",
            "BEGIN:VALARM",
            "ACTION:DISPLAY",
            "TRIGGER:-P0DT0H30M0S",
            "END:VALARM",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let invite = try XCTUnwrap(MIMEStructure.calendarInvitation(Data(ics.utf8), partID: "1"))
        XCTAssertEqual(invite.uid, "call-1@google.com")
        XCTAssertEqual(invite.organizer, .init(address: "sam@host.example", name: "Sam Rivera"))
        XCTAssertEqual(invite.attendees, [
            .init(address: "sam@host.example", name: "Sam Rivera", status: "ACCEPTED", role: "REQ-PARTICIPANT"),
            .init(address: "noor@plan.example", name: "noor@plan.example", status: "NEEDS-ACTION", role: "REQ-PARTICIPANT"),
        ])
        XCTAssertEqual(invite.sequence, 0)
        XCTAssertEqual(invite.stamp, "20261212T150412Z")
        XCTAssertEqual(invite.location, "Room 4, North")
        XCTAssertEqual(invite.notes, "Join with Google Meet: https://meet.google.com/abc-defg-hij\n\nAgenda, notes")
        XCTAssertEqual(invite.timeZone, "America/New_York")
        XCTAssertNil(invite.recurrenceID)
        XCTAssertNil(invite.recurrence)
        XCTAssertEqual(invite.detailsVersion, MIMEStructure.Invite.currentDetailsVersion)
        XCTAssertFalse(invite.needsDetails)
        let event = try XCTUnwrap(invite.event)
        XCTAssertTrue(event.hasPrefix("BEGIN:VEVENT\r\nDTSTART;TZID=America/New_York:20261215T130000\r\n"))
        XCTAssertTrue(event.hasSuffix("END:VALARM\r\nEND:VEVENT"))
        XCTAssertFalse(event.contains("VTIMEZONE"))
        XCTAssertTrue(event.contains("RSVP=TRUE;CN=noor@plan.example"), "folded lines are kept unfolded")
    }

    func testExchangeInvitationReadsQuotedNamesSeriesAndOnlyTheFirstEvent() throws {
        let ics = [
            "BEGIN:VCALENDAR",
            "METHOD:REQUEST",
            "PRODID:Microsoft Exchange Server 2010",
            "VERSION:2.0",
            "BEGIN:VTIMEZONE",
            "TZID:Eastern Standard Time",
            "END:VTIMEZONE",
            "BEGIN:VEVENT",
            "ORGANIZER;CN=\"Rivera, Sam\":mailto:Sam.Rivera@host.example",
            "ATTENDEE;ROLE=REQ-PARTICIPANT;PARTSTAT=NEEDS-ACTION;RSVP=TRUE;CN=\"Haddad: Noor\":MAILTO:Noor@Plan.example",
            "ATTENDEE;ROLE=OPT-PARTICIPANT;PARTSTAT=NEEDS-ACTION;RSVP=TRUE;CN=Ben Ode:mailto:ben@plan.example",
            "ATTENDEE;CUTYPE=RESOURCE;ROLE=NON-PARTICIPANT;CN=Room 4:invalid:nomail",
            "DESCRIPTION;LANGUAGE=en-US:Weekly review\\n",
            "RRULE:FREQ=WEEKLY;UNTIL=20270302T200000Z;INTERVAL=1;BYDAY=TU;WKST=SU",
            "EXDATE;TZID=Eastern Standard Time:20261222T150000",
            "UID:040000008200E00074C5B7101A82E00800000000",
            "SUMMARY;LANGUAGE=en-US:Weekly review",
            "DTSTART;TZID=Eastern Standard Time:20261215T150000",
            "DTEND;TZID=Eastern Standard Time:20261215T153000",
            "SEQUENCE:2",
            "DTSTAMP:20261212T161500Z",
            "END:VEVENT",
            "BEGIN:VEVENT",
            "UID:040000008200E00074C5B7101A82E00800000000",
            "RECURRENCE-ID;TZID=Eastern Standard Time:20261229T150000",
            "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:late@plan.example",
            "SUMMARY:Moved review",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\n")
        let invite = try XCTUnwrap(MIMEStructure.calendarInvitation(Data(ics.utf8), partID: "1"))
        XCTAssertEqual(invite.organizer, .init(address: "Sam.Rivera@host.example", name: "Rivera, Sam"))
        XCTAssertEqual(invite.attendees?.map(\.address), ["Noor@Plan.example", "ben@plan.example"])
        XCTAssertEqual(invite.attendees?.first?.name, "Haddad: Noor")
        XCTAssertEqual(invite.attendees?.last?.role, "OPT-PARTICIPANT")
        XCTAssertEqual(invite.summary, "Weekly review")
        XCTAssertEqual(invite.sequence, 2)
        XCTAssertEqual(invite.timeZone, "America/New_York")
        XCTAssertEqual(invite.recurrence, [
            "RRULE:FREQ=WEEKLY;UNTIL=20270302T200000Z;INTERVAL=1;BYDAY=TU;WKST=SU",
            "EXDATE;TZID=America/New_York:20261222T150000",
        ])
        XCTAssertNil(invite.recurrenceID, "the exception after the series is not this invitation")
        XCTAssertEqual(invite.start, ISO8601DateFormatter().date(from: "2026-12-15T20:00:00Z"))
        XCTAssertFalse(try XCTUnwrap(invite.event).contains("Moved review"))
    }

    func testSingleOccurrenceInvitationNamesItsOccurrenceInUTC() throws {
        let ics = [
            "BEGIN:VCALENDAR",
            "METHOD:REQUEST",
            "BEGIN:VEVENT",
            "UID:series@plan.example",
            "RECURRENCE-ID;TZID=America/New_York:20261229T150000",
            "DTSTART;TZID=America/New_York:20261229T160000",
            "ORGANIZER:mailto:sam@host.example",
            "ATTENDEE:mailto:noor@plan.example",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n")
        let invite = try XCTUnwrap(MIMEStructure.calendarInvitation(Data(ics.utf8), partID: "1"))
        XCTAssertEqual(invite.recurrenceID, "RECURRENCE-ID:20261229T200000Z")
        XCTAssertEqual(invite.attendees, [.init(address: "noor@plan.example")])
        XCTAssertNil(invite.sequence)
    }

    private func outlookInvitation(_ event: [String], zone: [String] = MailMIMETests.romance) throws -> MIMEStructure.Invite {
        let ics = ["BEGIN:VCALENDAR", "METHOD:REQUEST"] + zone + ["BEGIN:VEVENT", "UID:outlook-1",
            "ORGANIZER;CN=Sam Rivera:mailto:sam@host.example", "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:noor@plan.example"]
            + event + ["END:VEVENT", "END:VCALENDAR"]
        return try XCTUnwrap(MIMEStructure.calendarInvitation(Data(ics.joined(separator: "\r\n").utf8), partID: "1"))
    }

    private static let romance = [
        "BEGIN:VTIMEZONE", "TZID:Romance Standard Time",
        "BEGIN:STANDARD", "DTSTART:16010101T030000", "TZOFFSETFROM:+0200", "TZOFFSETTO:+0100",
        "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10", "END:STANDARD",
        "BEGIN:DAYLIGHT", "DTSTART:16010101T020000", "TZOFFSETFROM:+0100", "TZOFFSETTO:+0200",
        "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3", "END:DAYLIGHT", "END:VTIMEZONE",
    ]

    private func utc(_ text: String) -> Date? { ISO8601DateFormatter().date(from: text) }

    func testAnOutlookZoneIsReadFromTheInvitationsOwnDefinition() throws {
        let invite = try outlookInvitation([
            "RRULE:FREQ=WEEKLY;BYDAY=TU",
            "EXDATE;TZID=Romance Standard Time:20261222T100000",
            "DTSTART;TZID=Romance Standard Time:20261215T100000",
            "DTEND;TZID=Romance Standard Time:20261215T110000",
        ])
        XCTAssertEqual(invite.start, utc("2026-12-15T09:00:00Z"))
        XCTAssertEqual(invite.end, utc("2026-12-15T10:00:00Z"))
        XCTAssertNil(invite.timesUncertain)
        let name = try XCTUnwrap(invite.timeZone)
        let zone = try XCTUnwrap(TimeZone(identifier: name))
        for (moment, offset) in [("2026-12-15T09:00:00Z", 3_600), ("2026-07-07T08:00:00Z", 7_200),
                                 ("2026-03-29T00:59:00Z", 3_600), ("2026-03-29T01:01:00Z", 7_200),
                                 ("2026-10-25T00:59:00Z", 7_200), ("2026-10-25T01:01:00Z", 3_600)] {
            XCTAssertEqual(zone.secondsFromGMT(for: try XCTUnwrap(utc(moment))), offset, "\(name) at \(moment)")
        }
        XCTAssertEqual(invite.recurrence, ["RRULE:FREQ=WEEKLY;BYDAY=TU", "EXDATE;TZID=\(name):20261222T100000"])
    }

    func testAnOccurrenceInAnOutlookZoneIsNamedInUTCWithSummerTime() throws {
        let invite = try outlookInvitation([
            "RECURRENCE-ID;TZID=Romance Standard Time:20260707T100000",
            "DTSTART;TZID=Romance Standard Time:20260707T110000",
        ])
        XCTAssertEqual(invite.recurrenceID, "RECURRENCE-ID:20260707T080000Z")
        XCTAssertEqual(invite.start, utc("2026-07-07T09:00:00Z"))
    }

    func testACustomizedZoneWithOneOffsetResolves() throws {
        let invite = try outlookInvitation(["DTSTART;TZID=Customized Time Zone:20261215T100000"], zone: [
            "BEGIN:VTIMEZONE", "TZID:Customized Time Zone",
            "BEGIN:STANDARD", "DTSTART:16010101T000000", "TZOFFSETFROM:+0800", "TZOFFSETTO:+0800", "END:STANDARD",
            "BEGIN:DAYLIGHT", "DTSTART:16010101T000000", "TZOFFSETFROM:+0800", "TZOFFSETTO:+0800", "END:DAYLIGHT",
            "END:VTIMEZONE",
        ])
        XCTAssertEqual(invite.start, utc("2026-12-15T02:00:00Z"))
        let zone = try XCTUnwrap(invite.timeZone.flatMap(TimeZone.init(identifier:)))
        XCTAssertEqual(zone.secondsFromGMT(for: try XCTUnwrap(utc("2026-12-15T02:00:00Z"))), 28_800)
        XCTAssertEqual(zone.secondsFromGMT(for: try XCTUnwrap(utc("2026-07-15T02:00:00Z"))), 28_800)
    }

    func testAZoneNobodyDefinesLeavesTheTimesUncertain() throws {
        let unknown = try outlookInvitation([
            "RECURRENCE-ID;TZID=Mars Standard Time:20261229T150000",
            "DTSTART;TZID=Mars Standard Time:20261229T160000",
        ], zone: [])
        XCTAssertEqual(unknown.timesUncertain, true)
        XCTAssertNil(unknown.timeZone)
        XCTAssertEqual(unknown.recurrenceID, "RECURRENCE-ID;TZID=Mars Standard Time:20261229T150000")
        let floating = try outlookInvitation(["DTSTART:20261229T160000"], zone: [])
        XCTAssertEqual(floating.timesUncertain, true)
        let unsupported = try outlookInvitation(["DTSTART;TZID=Lunar:20261229T160000"], zone: [
            "BEGIN:VTIMEZONE", "TZID:Lunar",
            "BEGIN:STANDARD", "DTSTART:16010101T000000", "TZOFFSETFROM:+0100", "TZOFFSETTO:+0100",
            "RRULE:FREQ=MONTHLY;BYDAY=1SU", "END:STANDARD", "END:VTIMEZONE",
        ])
        XCTAssertEqual(unsupported.timesUncertain, true)
    }

    func testAnAllDayInvitationKeepsItsDates() throws {
        let invite = try outlookInvitation(["DTSTART;VALUE=DATE:20261231", "DTEND;VALUE=DATE:20270101"], zone: [])
        XCTAssertEqual(invite.isAllDay, true)
        XCTAssertEqual(invite.startDay, "20261231")
        XCTAssertEqual(invite.endDay, "20270101")
        XCTAssertNil(invite.timesUncertain)
        XCTAssertNil(invite.timeZone)
    }

    func testInlineImageWithoutContentIDIsTreatedAsBodyImageNotDownloadAttachment() {
        var inlineLogo = part("2", "image/png", "")
        inlineLogo.filename = "signature-logo.png"
        inlineLogo.headers = [GmailHeader(name: "Content-Disposition", value: "inline; filename=\"signature-logo.png\"")]
        inlineLogo.body = GmailPartBody(attachmentId: "att-inline", size: 4_096, data: nil)

        var pdf = part("3", "application/pdf", "")
        pdf.filename = "agenda.pdf"
        pdf.headers = [GmailHeader(name: "Content-Disposition", value: "attachment; filename=\"agenda.pdf\"")]
        pdf.body = GmailPartBody(attachmentId: "att-pdf", size: 12_000, data: nil)

        let root = GmailPart(mimeType: "multipart/mixed", parts: [
            part("1", "text/html", "<p>Thanks, Noor</p>"),
            inlineLogo,
            pdf,
        ])
        let extracted = MIMEStructure.extract(root)
        XCTAssertEqual(extracted.structure.documents.map(\.name), ["agenda.pdf"])
        XCTAssertEqual(extracted.structure.attachments.first(where: { $0.partID == "2" })?.isBodyImage, true)
        XCTAssertEqual(extracted.structure.attachments.first(where: { $0.partID == "3" })?.isBodyImage, false)
    }
}
