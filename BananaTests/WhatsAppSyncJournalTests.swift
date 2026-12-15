import XCTest

final class WhatsAppSyncJournalTests: XCTestCase {
    private typealias Journal = WhatsAppSyncJournal

    func testAChatTitledByItsNumberIsCountedApartFromANamedOne() {
        XCTAssertTrue(Journal.titledByNumber("+1 (555) 000-2222"))
        XCTAssertTrue(Journal.titledByNumber("15550002222"))
        XCTAssertTrue(Journal.titledByNumber(""))
        XCTAssertFalse(Journal.titledByNumber("Noor Haddad"))
        XCTAssertFalse(Journal.titledByNumber("Study group 2"))

        let census = Journal.census(titles: [("Noor Haddad", true), ("+1 555 000 2222", false), ("Study group", true), ("", false)])
        XCTAssertEqual(census, Journal.Census(chats: 4, named: 2, unread: 2))
        XCTAssertEqual(census.numbered, 2)
    }

    func testEveryLineCarriesCountsAndMillisecondsOnly() {
        let census = Journal.census(titles: [("Noor Haddad", true), ("+1 555 000 2222", false)])
        let lines = [
            Journal.state(census),
            Journal.thread(messages: 50, duration: .milliseconds(312), waited: true),
            Journal.thread(messages: 75, duration: .milliseconds(90), waited: false),
            Journal.threadFailed(duration: .seconds(15)),
            Journal.portrait(outcome: "image", duration: .milliseconds(412), saved: 97),
            Journal.pace(delivered: 480, duration: .milliseconds(3_200)),
            Journal.recentPass(chats: 8, messages: 600, requests: 2, left: 29, duration: .milliseconds(1_200)),
            Journal.recentComplete(chats: 37, messages: 2_775, sinceState: .milliseconds(6_200), sinceStart: .milliseconds(7_900)),
            Journal.recentComplete(chats: 0, messages: 0, sinceState: nil, sinceStart: nil)
        ]
        XCTAssertEqual(lines, [
            "state adopted: 2 chats, 1 named, 1 by number, 1 unread",
            "thread fetched: 50 messages in 312 ms",
            "thread topped up: 75 messages in 90 ms",
            "thread fetch failed after 15000 ms",
            "portrait request: image in 412 ms, 97 saved",
            "150 messages/s over 3200 ms",
            "recent: 600 messages for 8 chats in 2 requests, 29 chats left, 500 messages/s over 1200 ms",
            "recent complete: 37 chats, 2775 messages, 6200 ms since state, 7900 ms since start",
            "recent complete: 0 chats, 0 messages"
        ])
        for line in lines {
            XCTAssertFalse(line.contains("Noor"), line)
            XCTAssertFalse(line.contains("555"), line)
            XCTAssertFalse(line.contains("@"), line)
        }
    }

    func testARateNeedsMessagesAndTime() {
        XCTAssertEqual(Journal.rate(0, over: .seconds(2)), 0)
        XCTAssertEqual(Journal.rate(24, over: .zero), 0)
        XCTAssertEqual(Journal.rate(24, over: .milliseconds(500)), 48)
        XCTAssertEqual(Journal.milliseconds(.microseconds(1_499_600)), 1_499)
    }
}
