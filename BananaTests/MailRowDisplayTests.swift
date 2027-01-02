import XCTest

@MainActor
final class MailRowDisplayTests: XCTestCase {

    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let us = Locale(identifier: "en_US")
    private let gb = Locale(identifier: "en_GB")

    private func moment(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9, _ min: Int = 12) -> Date {
        utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private var now: Date { moment(2026, 10, 5, 9, 41) }

    private func person(_ name: String?, _ address: String = "x@example.com", me: Bool = false) -> MailPerson {
        MailPerson(name: name, address: address, isMe: me, isKnown: true, fromTheirMail: false)
    }

    private func row(people: [MailPerson] = [], subject: String = "Subject", snippet: String = "Snippet",
                     messages: Int = 1) -> MailRow {
        var row = TriageHarness.row("A", rank: 0, subject: subject, snippet: snippet)
        row.people = people
        row.peopleTotal = people.count
        row.messageCount = messages
        row.date = moment(2026, 10, 5)
        return row
    }

    private func display(_ row: MailRow) -> MailRowDisplay {
        MailRowDisplay(row, now: now, calendar: utc, locale: us)
    }

    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
    }

    func testOneOtherPersonIsTheirNameOrTheirAddress() {
        XCTAssertEqual(display(row(people: [person("Sam Lee")])).who, "Sam Lee")
        XCTAssertEqual(display(row(people: [person(nil, "no-reply@accounts.example.com")])).who,
                       "no-reply@accounts.example.com",
                       "a name the engine withheld is shown as the address it really came from")
    }

    func testSeveralPeopleAreFirstNamesInOrderWithMeForNoor() {
        let people = [person("Sam Lee"), person("Noor", me: true), person("Jane Park")]
        XCTAssertEqual(display(row(people: people)).who, "Sam, me, Jane")
    }

    func testMoreThanThreeIsTheFirstAnEllipsisAndTheLastTwo() {
        let people = ["Sam Lee", "Jane Park", "Ana Ruiz", "Tom Okafor", "Mei Chen"].map { person($0) }
        XCTAssertEqual(display(row(people: people)).who, "Sam \u{2026} Tom, Mei")
    }

    func testHisOwnConversationAloneIsMe() {
        XCTAssertEqual(display(row(people: [person("Noor", me: true)])).who, "me")
    }

    func testARowWithADraftSaysWhatTheDraftBeginsWithAndOneBeingSentSaysSo() {
        var drafted = row(snippet: "What he was told")
        XCTAssertNil(display(drafted).draft)
        XCTAssertFalse(display(drafted).isSending)
        drafted.reason = .draft(firstLine: "Thanks, I'll look tonight")
        XCTAssertEqual(display(drafted).draft, "Thanks, I'll look tonight")
        XCTAssertEqual(display(drafted).snippet, "What he was told", "the snippet is still there to be replaced")
        drafted.reason = .draft(firstLine: "")
        XCTAssertEqual(display(drafted).draft, "", "a draft with no text yet is still a draft")
        drafted.reason = .held(until: now)
        XCTAssertNil(display(drafted).draft)
        XCTAssertTrue(display(drafted).isSending)
    }

    func testTheCompleteRepeatedSubjectIsTheOnlyOrdinaryPreviewRemoved() {
        XCTAssertEqual(display(row(subject: "Agenda", snippet: " Agenda ")).snippet, "")
        XCTAssertEqual(display(row(subject: "Agenda", snippet: "Agenda today")).snippet, "Agenda today")
        XCTAssertEqual(display(row(subject: "Agenda", snippet: "AGENDA")).snippet, "AGENDA")
        XCTAssertEqual(display(row(subject: "", snippet: "(no subject)")).snippet, "(no subject)")
    }

    func testDraftsKeepsTheFirstLineAndOtherMailboxesIdentifyTheDraft() {
        var message = row(subject: "Agenda", snippet: "Agenda")
        let dates = MailDateText.Rows(now: now, calendar: utc, locale: us)
        for line in ["Agenda", "", "Meet at noon"] {
            message.reason = .draft(firstLine: line)
            let draft = MailRowDisplay(message, dates: dates, inDrafts: true)
            XCTAssertEqual(draft.draft, line)
            XCTAssertFalse(draft.showsDraftPrefix)
            XCTAssertTrue(MailRowDisplay(message, dates: dates, inDrafts: false).showsDraftPrefix)
        }
    }

    func testMissingSenderIsExplicitRatherThanAnEmptyHeading() {
        XCTAssertEqual(display(row()).who, "Unknown sender")
        XCTAssertEqual(display(row(people: [person(nil, "")])).who, "Unknown sender")
    }

    func testTheCountShowsFromTwoMessages() {
        XCTAssertNil(display(row(messages: 1)).count)
        XCTAssertEqual(display(row(messages: 3)).count, 3)
    }

    func testReplyAndForwardPrefixesAreRemovedAndNothingIsNoSubject() {
        XCTAssertEqual(display(row(subject: "Re: Fwd: Q3 numbers")).subject, "Q3 numbers")
        let blank = display(row(subject: ""))
        XCTAssertEqual(blank.subject, "(no subject)")
        XCTAssertTrue(blank.subjectIsPlaceholder)
        XCTAssertFalse(display(row(subject: "Q3")).subjectIsPlaceholder)
    }

    func testTheSnippetHasItsWhiteSpaceCollapsed() {
        XCTAssertEqual(display(row(snippet: "Can you  look\n\n at   this?")).snippet, "Can you look at this?")
    }

    func testRowDatesCanBeReusedAcrossMixedRowsAndRemainLocalToTheirSnapshot() {
        let dayOffsets = [0, -1, -4, -10, -400, 1, -400, -1, 0]
        let dates = dayOffsets.map { utc.date(byAdding: .day, value: $0, to: now)! }
        for zone in ["America/New_York", "Asia/Kolkata"] {
            var calendar = utc
            calendar.timeZone = TimeZone(identifier: zone)!
            for locale in [us, gb, Locale(identifier: "ar_EG")] {
                for anchor in [now, now.addingTimeInterval(86_400)] {
                    let batch = MailDateText.Rows(now: anchor, calendar: calendar, locale: locale)
                    for date in dates {
                        var message = row()
                        message.date = date
                        XCTAssertEqual(MailRowDisplay(message, dates: batch),
                                       MailRowDisplay(message, now: anchor, calendar: calendar, locale: locale))
                    }
                }
            }
        }
    }

    func testTheMarksComeFromTheRow() {
        var marked = row()
        marked.isUnread = true
        marked.isStarred = true
        marked.hasAttachment = true
        marked.isInvitation = true
        let shown = display(marked)
        XCTAssertTrue(shown.isUnread && shown.isStarred && shown.hasAttachment && shown.isInvitation)
        marked.isUnread = false
        marked.isStarred = false
        marked.hasAttachment = false
        marked.isInvitation = false
        let quiet = display(marked)
        XCTAssertFalse(quiet.isUnread || quiet.isStarred || quiet.hasAttachment || quiet.isInvitation)
    }

    func testAccessibilityRowsKeepTheSenderAndUsePortraitSpaceForLargerText() {
        let entry = display(row(people: [person("Noor")], messages: 12))
        XCTAssertNotNil(entry.face)
        XCTAssertNil(entry.listPortrait(accessibilityText: true, isChat: false))
        XCTAssertEqual(entry.listPortrait(accessibilityText: false, isChat: false), entry.face)
        XCTAssertNil(entry.listPortrait(accessibilityText: true, isChat: true))
        XCTAssertEqual(entry.who, "Noor")
        XCTAssertEqual(entry.count, 12)
    }

    func testWhatsAppUnreadCountIsDistinctFromMailThreadCount() {
        var chat = MailRow(id: .whatsApp(account: "fixture", chat: "1@g.us"),
                           key: MailOrderKey(group: 0, sortKey: 1, tie: 0), date: now,
                           people: [person("Study group")], peopleTotal: 1, messageCount: 18,
                           subject: "Study group", snippet: "Bring the notes", isUnread: true,
                           isStarred: false, isImportant: false, hasAttachment: false,
                           isInvitation: false, inInbox: true, isMuted: false,
                           hasPendingChange: false, fromGmailSearch: false, labels: [],
                           reason: nil, chatUnreadCount: 4)
        XCTAssertEqual(display(chat).chatUnreadCount, 4)
        XCTAssertNil(display(chat).count)
        XCTAssertNotNil(display(chat).listPortrait(accessibilityText: false, isChat: true))
        XCTAssertNil(display(chat).listPortrait(accessibilityText: true, isChat: true))
        chat.chatUnreadCount = 1
        XCTAssertNil(display(chat).chatUnreadCount)
        chat.chatUnreadCount = 4
        chat.isUnread = false
        XCTAssertNil(display(chat).chatUnreadCount)
    }

    func testOnlyPresentStatusesTakeSpaceWithoutChangingRowIdentityOrPreview() {
        let subject = "التفاصيل · 会議 · final delivery at the south entrance"
        var item = row(people: [person("Noor")], subject: subject, snippet: subject, messages: 12)
        item.isUnread = true
        let reference = display(item)
        for mask in 0..<8 {
            item.hasAttachment = mask & 1 != 0
            item.isInvitation = mask & 2 != 0
            item.isStarred = mask & 4 != 0
            let shown = display(item)
            XCTAssertEqual(shown.statusCount, mask.nonzeroBitCount)
            XCTAssertEqual(shown.date, reference.date)
            XCTAssertEqual(shown.who, reference.who)
            XCTAssertEqual(shown.count, 12)
            XCTAssertEqual(shown.subject, subject)
            XCTAssertTrue(shown.snippet.isEmpty)
            XCTAssertTrue(shown.isUnread)
        }
    }

    func testEqualRowsMakeEqualDisplays() {
        XCTAssertEqual(display(row(people: [person("Sam Lee")])), display(row(people: [person("Sam Lee")])))
        XCTAssertNotEqual(display(row(subject: "A")), display(row(subject: "B")))
    }

    func testTodayIsTheTime() {
        XCTAssertEqual(plain(MailDateText.row(moment(2026, 10, 5), now: now, calendar: utc, locale: us)), "9:12 AM")
        XCTAssertEqual(MailDateText.row(moment(2026, 10, 5), now: now, calendar: utc, locale: gb), "09:12",
                       "a 24-hour locale gets the 24-hour clock")
    }

    func testYesterdayIsTheLocalesWord() {
        XCTAssertEqual(MailDateText.row(moment(2026, 10, 4, 19, 44), now: now, calendar: utc, locale: us), "Yesterday")
    }

    func testTwoToSixDaysAgoIsTheWeekday() {
        XCTAssertEqual(MailDateText.row(moment(2026, 10, 3), now: now, calendar: utc, locale: us), "Sat")
        XCTAssertEqual(MailDateText.row(moment(2026, 9, 29), now: now, calendar: utc, locale: us), "Tue")
    }

    func testThisYearIsTheDayAndMonthAndEarlierHasTheYear() {
        XCTAssertEqual(MailDateText.row(moment(2026, 9, 28), now: now, calendar: utc, locale: us), "Sep 28")
        XCTAssertEqual(MailDateText.row(moment(2025, 12, 2), now: now, calendar: utc, locale: us), "Dec 2, 2025")
    }

    func testAMessageHeaderHasTheWeekdayTheDateAndTheTime() {
        let full = plain(MailDateText.full(moment(2026, 10, 5), calendar: utc, locale: us))
        XCTAssertTrue(full.contains("Mon") && full.contains("Oct") && full.contains("9:12 AM"), full)
    }

    func testAMessagesShortDateIsTheDayAndMonthWithTheYearOnlyWhenItDiffers() {
        XCTAssertEqual(MailDateText.day(moment(2026, 10, 5), now: now, calendar: utc, locale: us), "Oct 5",
                       "today keeps its day: the short form stands in for a full date, not for a row's time")
        XCTAssertEqual(MailDateText.day(moment(2026, 10, 4), now: now, calendar: utc, locale: us), "Oct 4")
        XCTAssertEqual(MailDateText.day(moment(2026, 9, 28), now: now, calendar: utc, locale: us), "Sep 28")
        XCTAssertEqual(MailDateText.day(moment(2025, 12, 2), now: now, calendar: utc, locale: us), "Dec 2, 2025")
        XCTAssertEqual(MailDateText.day(moment(2026, 10, 5), now: now, calendar: utc, locale: gb), "5 Oct")
        let rows = MailDateText.Rows(now: now, calendar: utc, locale: us)
        XCTAssertEqual(rows.day(for: moment(2026, 10, 5)), "Oct 5")
        XCTAssertEqual(plain(rows.string(for: moment(2026, 10, 5))), "9:12 AM", "row dates are unchanged")
    }

    func testAnOverflowingLineFadesOnlyTheEdgesThatHideSomething() {
        typealias Edges = MailOverflowFade.Edges
        XCTAssertEqual(MailOverflowFade.edges(offset: 0, content: 900, viewport: 300), Edges(leading: false, trailing: true))
        XCTAssertEqual(MailOverflowFade.edges(offset: 200, content: 900, viewport: 300), Edges(leading: true, trailing: true))
        XCTAssertEqual(MailOverflowFade.edges(offset: 600, content: 900, viewport: 300), Edges(leading: true, trailing: false))
        XCTAssertEqual(MailOverflowFade.edges(offset: 0, content: 300, viewport: 300), Edges(leading: false, trailing: false))
        XCTAssertEqual(MailOverflowFade.edges(offset: 0, content: 120, viewport: 300), Edges(leading: false, trailing: false))
        XCTAssertEqual(MailOverflowFade.edges(offset: -40, content: 900, viewport: 300), Edges(leading: false, trailing: true),
                       "a bounce past the start shows no fade there")
        XCTAssertEqual(MailOverflowFade.edges(offset: 600, content: 900, viewport: 300, rightToLeft: true),
                       Edges(leading: false, trailing: true), "right to left starts at the far offset")
        XCTAssertEqual(MailOverflowFade.edges(offset: 0, content: 900, viewport: 300, rightToLeft: true),
                       Edges(leading: true, trailing: false))
    }

    func testStylesBecomeAttributesAndSafeLinksRemainInteractive() {
        let runs = [
            MailTextRun(text: "plain "),
            MailTextRun(text: "bold", style: [.bold]),
            MailTextRun(text: " ital", style: [.italic]),
            MailTextRun(text: " link", link: URL(string: "https://example.com")),
        ]
        let made = MailAttributedText.make(runs)
        XCTAssertEqual(String(made.characters), "plain bold ital link")
        XCTAssertEqual(MailAttributedText.plain(runs), "plain bold ital link")

        var intents: [InlinePresentationIntent] = []
        var links: [URL] = []
        for run in made.runs {
            if let intent = run.inlinePresentationIntent { intents.append(intent) }
            if let link = run.link { links.append(link) }
        }
        XCTAssertEqual(intents, [.stronglyEmphasized, .emphasized])
        XCTAssertEqual(links, [URL(string: "https://example.com")!])
    }

    func testLiveSessionDisplayNowTracksClockWhileRowDatesAdvanceAcrossMidnight() {
        var current = moment(2026, 12, 7, 21, 0)
        let sample = MailSession(source: MailFixtureSource(), now: moment(2026, 10, 5, 9, 0), deviceName: "Test", clock: { current }, isSample: true) { _, _ in }
        let live = MailSession(source: MailFixtureSource(), now: current, deviceName: "Test", clock: { current }, isSample: false) { _, _ in }
        let arrived = moment(2026, 12, 7, 20, 56)

        current = moment(2026, 12, 9, 17, 26)
        XCTAssertEqual(sample.displayNow, sample.now)
        XCTAssertEqual(live.displayNow, moment(2026, 12, 9, 17, 26))

        XCTAssertEqual(plain(MailDateText.row(arrived, now: moment(2026, 12, 7, 21, 0), calendar: utc, locale: us)), "8:56 PM")
        XCTAssertEqual(MailDateText.row(arrived, now: moment(2026, 12, 8, 9, 0), calendar: utc, locale: us), "Yesterday")
        XCTAssertEqual(MailDateText.row(arrived, now: live.displayNow, calendar: utc, locale: us), "Mon")
    }

    func testOvernightAIDraftProvenanceMapsToRowDisplaySeparatelyFromHumanDrafts() {
        var human = row(snippet: "Original message")
        human.reason = .draft(firstLine: "My own reply")
        let humanDisplay = display(human)
        XCTAssertEqual(humanDisplay.draft, "My own reply")
        XCTAssertFalse(humanDisplay.isAIDraft)

        var ai = row(snippet: "Original message")
        ai.reason = .draft(firstLine: "Tuesday at 2 PM works.", isAI: true)
        let aiDisplay = display(ai)
        XCTAssertEqual(aiDisplay.draft, "Tuesday at 2 PM works.")
        XCTAssertTrue(aiDisplay.isAIDraft)

        let conversation = MailConversationID(account: "noor@plan.example", thread: "t1")
        let anchor = MailMessageID(account: "noor@plan.example", message: "m1")
        let overnightID = MailOvernightDrafts.draftID(for: conversation, anchor: anchor)
        XCTAssertTrue(overnightID.isOvernightAI)
        XCTAssertFalse(MailDraftID(raw: "human-draft-1").isOvernightAI)
    }
}
