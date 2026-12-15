import XCTest

final class MailHeadersTests: XCTestCase {

    private func headers(_ pairs: [(String, String)], complete: Bool = true) -> MessageHeaders {
        MessageHeaders(pairs, isComplete: complete)
    }

    func testAutomaticReplyHeadersDistinguishHumanMachineAndUnknown() {
        let from = ("From", "editor@plan.example")
        XCTAssertEqual(headers([from, ("Auto-Submitted", "no")]).isAutomaticallyDistributed, false)
        XCTAssertEqual(headers([from, ("Auto-Submitted", "no"), ("Auto-Submitted", "auto-replied; owner=test")]).isAutomaticallyDistributed, true)
        XCTAssertEqual(headers([from, ("Precedence", "Bulk")]).isAutomaticallyDistributed, true)
        XCTAssertEqual(headers([from, ("List-Id", "<group.plan.example>")]).isAutomaticallyDistributed, true)
        XCTAssertNil(headers([from, from]).isAutomaticallyDistributed)
        XCTAssertNil(MessageHeaders.unread.isAutomaticallyDistributed)
    }

    func testHeadersAreFoundByNameWithoutRegardToCase() {
        let h = headers([("From", "a@x.com"), ("SUBJECT", "Hi"), ("message-id", "<1@x.com>")])
        XCTAssertEqual(h.value("from"), "a@x.com")
        XCTAssertEqual(h.value("Subject"), "Hi")
        XCTAssertEqual(h.value("MESSAGE-ID"), "<1@x.com>")
        XCTAssertTrue(h.contains("sUbJeCt"))
        XCTAssertNil(h.value("Cc"))
        XCTAssertFalse(h.contains("Cc"))
    }

    func testHeadersKeepTheOrderTheMessageHasThem() {
        let h = headers([("Received", "1"), ("From", "a@x.com"), ("Received", "2"), ("Subject", "S"), ("Received", "3")])
        XCTAssertEqual(h.fields.map(\.name), ["Received", "From", "Received", "Subject", "Received"])
        XCTAssertEqual(h.values("received"), ["1", "2", "3"])
        XCTAssertEqual(h.pairs.map { $0.0 }, ["Received", "From", "Received", "Subject", "Received"])
        XCTAssertEqual(h.pairs.map { $0.1 }, ["1", "a@x.com", "2", "S", "3"])
    }

    func testAHeaderWrittenTwiceKeepsBothAndALookupGivesTheFirstAndThereIsNoSender() {
        let h = headers([("From", "Real <real@example.com>"), ("From", "Fake <fake@evil.example>")])
        XCTAssertEqual(h.value("From"), "Real <real@example.com>")
        XCTAssertEqual(h.values("From"), ["Real <real@example.com>", "Fake <fake@evil.example>"])
        XCTAssertEqual(h.addresses("From").mailboxes.map(\.address), ["real@example.com", "fake@evil.example"],
                       "both are read; neither is believed")
        XCTAssertEqual(h.fromHeaderCount, 2)
        XCTAssertNil(h.sender)
    }

    func testNamesAreFoldedAsASCIIOnly() {
        let h = headers([("X-Ban\u{212A}", "kelvin"), ("X-BANK", "ascii")])
        XCTAssertEqual(h.value("x-bank"), "ascii")
        XCTAssertEqual(h.values("x-bank"), ["ascii"])
        XCTAssertEqual(h.value("X-Ban\u{212A}"), "kelvin")
    }

    func testAPayloadWithNoHeadersKeyIsUnknownAndOneWithAnEmptyListIsNot() {
        let none = MessageHeaders(payload: GmailPart(partId: "0"))
        XCTAssertTrue(none.fields.isEmpty)
        XCTAssertFalse(none.isComplete, "no headers were sent, which says nothing of whether there are any")
        let empty = MessageHeaders(payload: GmailPart(headers: []))
        XCTAssertTrue(empty.fields.isEmpty)
        XCTAssertTrue(empty.isComplete, "an empty list was sent: the message has no headers")
        XCTAssertFalse(MessageHeaders(payload: nil).isComplete)
        XCTAssertFalse(MessageHeaders.unread.isComplete)
        XCTAssertNil(MessageHeaders.unread.sender)
    }

    func testAHeaderWithNoNameIsDroppedAndOneWithNoValueHoldsItsPlaceAndIsNotRead() {
        let part = GmailPart(headers: [GmailHeader(name: "From", value: "a@x.com"),
                                       GmailHeader(name: nil, value: "orphan"),
                                       GmailHeader(name: "Subject", value: nil),
                                       GmailHeader(name: "To", value: "b@x.com")])
        let h = MessageHeaders(payload: part)
        XCTAssertEqual(h.fields.map(\.name), ["From", "Subject", "To"], "the nameless one cannot be looked up; the other keeps its place")
        XCTAssertFalse(h.isComplete)
        XCTAssertEqual(h.field("Subject")?.wasCut, true, "its value is unknown, and says so")
        XCTAssertEqual(h.value("Subject"), "")
    }

    func testAnAuthenticationHeaderWithNoValueKeepsItsPlaceSoASecondIsNotTheFirst() {
        let part = GmailPart(headers: [GmailHeader(name: "Authentication-Results", value: nil),
                                       GmailHeader(name: "Authentication-Results",
                                                   value: "mx.google.com; dkim=pass header.d=example.com")])
        let h = MessageHeaders(payload: part)
        XCTAssertEqual(h.field("Authentication-Results")?.wasCut, true)
        XCTAssertNil(MailAuthRules.authenticatedDomain(headers: h, fromDomain: "example.com"))
    }

    func testAHeaderSetRestoredAsIncompleteStaysIncomplete() {
        XCTAssertFalse(headers([("From", "a@x.com")], complete: false).isComplete)
        XCTAssertTrue(headers([("From", "a@x.com")]).isComplete)
    }

    func testAThousandHeadersAreKeptAndTheThousandAndFirstIsCutAndSaid() {
        let thousand = (0..<1_000).map { ("X-\($0)", "v") }
        let kept = headers(thousand)
        XCTAssertEqual(kept.fields.count, 1_000)
        XCTAssertTrue(kept.isComplete, "exactly at the limit nothing was cut")

        let over = headers(thousand + [("X-1000", "v")])
        XCTAssertEqual(over.fields.count, 1_000, "a header nobody reads by name is cut at the limit")
        XCTAssertNil(over.value("X-1000"))
        XCTAssertFalse(over.isComplete)
    }

    func testAHeaderReadByNameIsFoundPastTheLineLimit() {
        let padding = (0..<1_000).map { ("Received", "hop \($0)") }
        let h = headers(padding + [("From", "Sam <sam@plan.example>"), ("Subject", "Hi"), ("X-Other", "v")])
        XCTAssertEqual(h.value("From"), "Sam <sam@plan.example>")
        XCTAssertEqual(h.subject, "Hi")
        XCTAssertNil(h.value("X-Other"), "not one of the named headers")
        XCTAssertEqual(h.sender?.address, "sam@plan.example")
        XCTAssertFalse(h.isComplete, "and the set still says it is not the whole")
        XCTAssertEqual(h.fields.count, 1_002)
    }

    func testEveryNamedHeaderIsFoundPastTheCutAndOnlyTheFirstOfEach() {
        let padding = (0..<1_000).map { ("Received", "hop \($0)") }
        let names = ["From", "Sender", "To", "Cc", "Bcc", "Reply-To", "Subject", "Date", "Message-ID",
                     "In-Reply-To", "References", "List-Id", "List-Unsubscribe", "List-Unsubscribe-Post", "DKIM-Signature",
                     "Content-Type", "Delivered-To", "Auto-Submitted", "Precedence", "X-Google-Original-Message-ID",
                     "X-Banana-Send-At", "X-Banana-Send-Owner"]
        XCTAssertEqual(Set(names.map { $0.lowercased() }), MessageHeaders.namedHeaders)
        let tail = names.flatMap { [($0.uppercased(), "first"), ($0, "second")] }
        let h = headers(padding + tail)
        for name in names {
            XCTAssertEqual(h.values(name), ["first"], name)
        }
        XCTAssertEqual(h.fields.count, 1_000 + names.count)
    }

    func testANamedHeaderPastTheCutIsNotAddedWhenTheKeptPartHasOne() {
        let padding = (0..<999).map { ("Received", "hop \($0)") }
        let h = headers([("Subject", "kept")] + padding + [("Subject", "past the cut"), ("To", "a@x.com")])
        XCTAssertEqual(h.values("Subject"), ["kept"])
        XCTAssertEqual(h.value("To"), "a@x.com")
    }

    func testASecondFromPastTheCutIsStillCountedAndThereIsNoSender() {
        let padding = (0..<1_000).map { ("Received", "hop \($0)") }
        let h = headers(padding + [("From", "Sam <sam@plan.example>"), ("From", "Other <other@evil.example>")])
        XCTAssertEqual(h.fromHeaderCount, 2)
        XCTAssertEqual(h.values("From"), ["Sam <sam@plan.example>"], "the first of each is kept")
        XCTAssertNil(h.sender, "but there were two")
        let one = headers((0..<1_000).map { ("Received", "hop \($0)") } + [("From", "Sam <sam@plan.example>")])
        XCTAssertEqual(one.fromHeaderCount, 1)
        XCTAssertEqual(one.sender?.address, "sam@plan.example")
        let kept = headers([("From", "a@x.com")] + (0..<1_000).map { ("Received", "hop \($0)") } + [("From", "b@x.com")])
        XCTAssertEqual(kept.fromHeaderCount, 2, "one kept and one past the cut")
        XCTAssertNil(kept.sender)
    }

    func testAnAuthenticationResultsHeaderPastTheCutIsNotKept() {
        let padding = (0..<1_000).map { ("Received", "hop \($0)") }
        let h = headers(padding + [("Authentication-Results", "mx.google.com; dmarc=pass header.from=example.com")])
        XCTAssertNil(h.field("Authentication-Results"))
        XCTAssertNil(h.value("ARC-Authentication-Results"))
    }

    func testAValueOfExactly16KBIsKeptWhole() {
        let value = String(repeating: "a", count: 16 * 1_024)
        let h = headers([("Subject", value)])
        XCTAssertEqual(h.value("Subject")?.utf8.count, 16 * 1_024)
        XCTAssertEqual(h.fields.first?.wasCut, false)
        XCTAssertTrue(h.isComplete)
    }

    func testAValueOverTheLimitIsCutAtTheLimitAndSaid() {
        let h = headers([("Subject", String(repeating: "a", count: 16 * 1_024 + 1)), ("To", "b@x.com")])
        XCTAssertEqual(h.value("Subject")?.utf8.count, 16 * 1_024)
        XCTAssertEqual(h.fields.first?.wasCut, true)
        XCTAssertEqual(h.value("To"), "b@x.com", "what follows a cut value is still read")
        XCTAssertFalse(h.isComplete)
    }

    func testAValueIsNeverCutInTheMiddleOfACharacter() {
        for character in ["é", "€", "😀"] {
            let value = String(repeating: character, count: 20_000)
            let h = headers([("Subject", value)])
            let kept = h.value("Subject") ?? ""
            XCTAssertLessThanOrEqual(kept.utf8.count, 16 * 1_024, character)
            XCTAssertGreaterThan(kept.utf8.count, 16 * 1_024 - character.utf8.count, character)
            XCTAssertFalse(kept.unicodeScalars.contains("\u{FFFD}"), "\(character) was split")
            XCTAssertEqual(Set(kept), [Character(character)], "\(character): only whole characters remain")
        }
    }

    func testHeadersAreKeptUntilTheirNamesAndValuesFill256KBAndNoFurther() {
        let big = String(repeating: "v", count: 15 * 1_024)
        let pairs = (0..<20).map { ("X-\($0)", big) } + [("From", "a@x.com"), ("X-Late", "v")]
        let h = headers(pairs)
        let prefix = h.fields.filter { $0.name.hasPrefix("X-") }
        let bytes = prefix.reduce(0) { $0 + $1.name.utf8.count + $1.value.utf8.count }
        XCTAssertLessThanOrEqual(bytes, 256 * 1_024)
        XCTAssertGreaterThan(bytes, 256 * 1_024 - 16 * 1_024 - 8)
        XCTAssertEqual(prefix.count, 17)
        XCTAssertNil(h.value("X-Late"))
        XCTAssertEqual(h.value("From"), "a@x.com", "found past the cut")
        XCTAssertFalse(h.isComplete)
    }

    func testAHeaderNameTooLongToBeAnyHeaderIsDroppedAndSaid() {
        let h = headers([(String(repeating: "N", count: 17_000), "v"), ("From", "a@x.com")])
        XCTAssertEqual(h.fields.map(\.name), ["From"])
        XCTAssertFalse(h.isComplete)
    }

    func testTheHeader1MBFixtureIsCutAtTheLimitsAndItsSenderIsStillFound() throws {
        let json = MailHostileMessages.header1MB()
        XCTAssertGreaterThan(json.utf8.count, 1_048_576 + 5_000 * 60, "it is a megabyte of subject and the lines")
        let message = try MailHostileMessages.decode(json)
        let h = MessageHeaders(payload: message.payload)

        XCTAssertEqual(h.fields.first?.name, "Authentication-Results")
        XCTAssertEqual(h.values("Received").count, MessageHeaders.maxLines - 1)
        XCTAssertEqual(h.fields.count, MessageHeaders.maxLines + 5, "the five named headers found past the cut")
        XCTAssertEqual(h.sender?.address, "sender@example.com", "its From came after the five thousand lines")
        XCTAssertEqual(h.subject?.utf8.count, MessageHeaders.maxValueBytes)
        XCTAssertEqual(h.field("Subject")?.wasCut, true)
        XCTAssertEqual(h.value("Date"), "Tue, 06 Oct 2026 09:18:00 +0000")
        XCTAssertFalse(h.isComplete, "and it still says that what Gmail sent was cut")
        let prefix = h.fields.prefix(MessageHeaders.maxLines)
        XCTAssertLessThanOrEqual(prefix.reduce(0) { $0 + $1.name.utf8.count + $1.value.utf8.count }, MessageHeaders.maxBytes)
    }

    func testTwoFromsPastTheCutAreTwoFromsAndThereIsNoSender() throws {
        let message = try MailHostileMessages.decode(MailHostileMessages.header1MB(twoFroms: true))
        let h = MessageHeaders(payload: message.payload)
        XCTAssertEqual(h.fromHeaderCount, 2)
        XCTAssertNil(h.sender)
    }

    func testAOneMegabyteSubjectNearTheTopIsCutTo16KBAndTheRestIsRead() {
        let h = headers([("From", "Sender <sender@example.com>"),
                         ("Subject", String(repeating: "S", count: 1_048_576)),
                         ("Date", "Tue, 06 Oct 2026 09:18:00 +0000")])
        XCTAssertEqual(h.subject?.utf8.count, 16 * 1_024)
        XCTAssertEqual(h.sender?.address, "sender@example.com")
        XCTAssertEqual(h.value("Date"), "Tue, 06 Oct 2026 09:18:00 +0000")
        XCTAssertFalse(h.isComplete)
    }

    func testTheAddressReadersCoverEveryAddressHeader() {
        let h = headers([("From", "Ann <ann@x.com>"), ("Sender", "sec@x.com"), ("Reply-To", "Ann <ann.r@x.com>"),
                         ("To", "b@x.com, c@x.com"), ("Cc", "d@x.com"), ("Bcc", "e@x.com"),
                         ("Delivered-To", "me@plan.example")])
        XCTAssertEqual(h.sender?.address, "ann@x.com")
        XCTAssertEqual(h.sender?.name, "Ann")
        XCTAssertEqual(h.addresses("Sender").mailboxes.map(\.address), ["sec@x.com"])
        XCTAssertEqual(h.replyTo.mailboxes.map(\.address), ["ann.r@x.com"])
        XCTAssertEqual(h.to.mailboxes.map(\.address), ["b@x.com", "c@x.com"])
        XCTAssertEqual(h.cc.mailboxes.map(\.address), ["d@x.com"])
        XCTAssertEqual(h.bcc.mailboxes.map(\.address), ["e@x.com"])
        XCTAssertEqual(h.deliveredTo.mailboxes.map(\.address), ["me@plan.example"])
        XCTAssertNil(headers([]).sender)
        XCTAssertTrue(headers([]).to.items.isEmpty)
    }

    func testACutAddressListLeavesOutItsLastPieceAndSaysItIsIncomplete() {
        let entry = "person@example.com, "
        let count = (16 * 1_024) / entry.utf8.count + 50
        let h = headers([("To", String(repeating: entry, count: count))])
        XCTAssertEqual(h.fields.first?.wasCut, true)
        let list = h.to
        XCTAssertFalse(list.isComplete)
        XCTAssertFalse(list.hasUnreadable)
        XCTAssertTrue(list.mailboxes.allSatisfy { $0.address == "person@example.com" },
                      "no half address was read as an address")
        let whole = MailAddressList.parse(h.value("To") ?? "")
        XCTAssertEqual(list.items.count, whole.items.count - 1, "exactly the last piece is left out")
    }

    func testAGroupInTheListIsCarriedThroughTheAddressReader() {
        let h = headers([("To", "Team: a@x.com, b@x.com;")])
        XCTAssertTrue(h.to.hasGroup)
        XCTAssertEqual(h.to.mailboxes.map(\.address), ["a@x.com", "b@x.com"])
        XCTAssertFalse(headers([("To", "a@x.com")]).to.hasGroup)
    }

    func testSubjectIsDecodedAndCleanedWhetherOrNotGmailAlreadyDidIt() {
        let encoded = headers([("Subject", "=?UTF-8?B?Q2Fmw6k=?=")])
        let plain = headers([("Subject", "Café")])
        XCTAssertEqual(encoded.subject, "Café")
        XCTAssertEqual(plain.subject, "Café", "the same words come out either way: only an encoded word is touched")
        XCTAssertNil(headers([]).subject)
    }

    func testParsedSenderRecoversDMARCFailingSenderWhileKeepingSenderAuthenticated() {
        let dmarcFail = headers([
            ("From", "Noor Haddad <noor@plan.example>"),
            ("Authentication-Results", "mx.google.com; dmarc=fail header.from=other.example")
        ])
        XCTAssertNil(dmarcFail.sender)
        XCTAssertFalse(dmarcFail.isSenderAuthenticated)
        XCTAssertEqual(dmarcFail.parsedSender?.address, "noor@plan.example")
        XCTAssertEqual(dmarcFail.parsedSender?.name, "Noor Haddad")

        let twoFroms = headers([
            ("From", "One <one@plan.example>"),
            ("From", "Two <two@plan.example>")
        ])
        XCTAssertNil(twoFroms.parsedSender)
        XCTAssertNil(twoFroms.sender)
        XCTAssertFalse(twoFroms.isSenderAuthenticated)
    }

    func testReceivedDateParsesRFC5322AndComputesEffectiveInternalDate() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func ms(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ s: Int) -> Int64 {
            Int64(utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!.timeIntervalSince1970 * 1_000)
        }

        let mon = ms(2026, 12, 7, 11, 17, 5)
        let wed = ms(2026, 12, 9, 18, 32, 56)
        XCTAssertEqual(MessageHeaders.parseRFC5322DateMS("Wed, 9 Dec 2026 10:32:56 -0800 (PST)"), wed)
        XCTAssertEqual(MessageHeaders.parseRFC5322DateMS("Mon, 7 Dec 2026 11:17:05 -0000"), mon)
        XCTAssertEqual(MessageHeaders.parseRFC5322DateMS("9 Dec 26 18:32 GMT"), ms(2026, 12, 9, 18, 32, 0))
        XCTAssertEqual(MessageHeaders.parseRFC5322DateMS("Thu, 09 Jan 2026 09:05:03 -05:00 (EST)"), ms(2026, 1, 9, 14, 5, 3))
        XCTAssertNil(MessageHeaders.parseRFC5322DateMS("Mon, 30 Feb 2026 12:00:00 +0000"))
        XCTAssertNil(MessageHeaders.parseRFC5322DateMS("not a date"))

        let delayed = headers([
            ("Received", "by 2002:a05:7022:1 with SMTP id x; Wed, 9 Dec 2026 10:32:56 -0800 (PST)"),
            ("Received", "from relay.example.net; Mon, 7 Dec 2026 03:17:13 -0800 (PST)"),
            ("Date", "Mon, 7 Dec 2026 11:17:05 -0000"),
        ])
        XCTAssertEqual(delayed.receivedDateMS, wed)
        XCTAssertEqual(MessageHeaders.effectiveInternalDateMS(wireDate: mon, headers: delayed, nowMS: wed + 60_000), wed)
        XCTAssertEqual(MessageHeaders.effectiveInternalDateMS(wireDate: nil, headers: delayed, nowMS: wed + 60_000), wed)
        XCTAssertEqual(MessageHeaders.effectiveInternalDateMS(wireDate: mon, headers: delayed, nowMS: mon), mon)

        let olderHop = headers([
            ("Received", "by mx.plan.example; Sun, 6 Dec 2026 12:00:00 +0000"),
        ])
        XCTAssertEqual(MessageHeaders.effectiveInternalDateMS(wireDate: mon, headers: olderHop, nowMS: wed), mon)
    }
}
