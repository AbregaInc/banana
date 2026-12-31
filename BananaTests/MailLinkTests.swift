import XCTest

final class MailLinkTests: XCTestCase {
    func testReceivedLinksAreInteractiveAndKeepTheirDestination() {
        let url = URL(string: "https://example.com/invite?a=1&b=2")!
        let text = MailAttributedText.make([MailTextRun(text: "Accept invite", link: url)])
        XCTAssertEqual(text.runs.first?.link, url)
        XCTAssertEqual(String(text.characters), "Accept invite")
    }
    func testReceivedUnsafeLinksDoNotBecomeInteractive() {
        for value in ["javascript:alert(1)", "file:///private/test", "data:text/html,test", "https:"] {
            let text = MailAttributedText.make([MailTextRun(text: "Link", link: URL(string: value))])
            XCTAssertNil(text.runs.first?.link)
        }
    }

    func testBareWebLinksInPlainAndHTMLRunsBecomeInteractive() {
        let plain = "Agenda\n\nNoor Haddad\nhttps://plan.example/in/noor-haddad-1\n\nSee www.example.com/guide, portal.example.com/pay, and http://legacy.example.com/old"
        let text = MailAttributedText.make([MailTextRun(text: plain, link: nil)], detectLinks: true)
        let links = text.runs.compactMap { $0.link?.absoluteString }
        XCTAssertEqual(links, [
            "https://plan.example/in/noor-haddad-1",
            "https://www.example.com/guide",
            "https://portal.example.com/pay",
            "http://legacy.example.com/old",
        ])
    }

    func testLongPlainTextRunsAreChunkedSoLaterLinksRemainClickable() {
        let padding = String(repeating: "Line of ordinary meeting notes without any links.\n", count: 140)
        XCTAssertGreaterThan(padding.utf8.count, 5_000)
        let tailURL = "https://plan.example/final-agenda"
        let text = MailAttributedText.make([MailTextRun(text: padding + "\n" + tailURL, link: nil)], detectLinks: true)
        XCTAssertEqual(text.runs.compactMap { $0.link?.absoluteString }, [tailURL])
    }

    func testFilenamesVersionNumbersAndUnsafePlainTextStayNonInteractive() {
        let body = "Attached invoice.pdf (version 1.0.8) and invite.ics.\nDo not run javascript:alert(1) or file:///private/secret."
        let text = MailAttributedText.make([MailTextRun(text: body, link: nil)], detectLinks: true)
        XCTAssertTrue(text.runs.allSatisfy { $0.link == nil }, "Unexpected links: \(text.runs.compactMap(\.link))")
    }

    func testMailtoLinkParsingExtractsRecipientsAndFieldsAndRejectsOtherSchemes() throws {
        let url = try XCTUnwrap(URL(string: "mailto:noor@plan.example,alex@plan.example?cc=sam@plan.example&bcc=ops@plan.example&subject=Project%20Check&body=Line%20one%0ALine%20two"))
        let parsed = try XCTUnwrap(MailtoLink.parse(url))
        XCTAssertEqual(parsed.to.map(\.address), ["noor@plan.example", "alex@plan.example"])
        XCTAssertEqual(parsed.cc.map(\.address), ["sam@plan.example"])
        XCTAssertEqual(parsed.bcc.map(\.address), ["ops@plan.example"])
        XCTAssertEqual(parsed.subject, "Project Check")
        XCTAssertEqual(parsed.body, "Line one\nLine two")

        let queryTo = try XCTUnwrap(URL(string: "MAILTO:?to=team@plan.example&subject=Hello"))
        let parsedQuery = try XCTUnwrap(MailtoLink.parse(queryTo))
        XCTAssertEqual(parsedQuery.to.map(\.address), ["team@plan.example"])
        XCTAssertEqual(parsedQuery.subject, "Hello")

        XCTAssertNil(MailtoLink.parse(try XCTUnwrap(URL(string: "https://plan.example/contact"))))
        let empty = try XCTUnwrap(MailtoLink.parse(try XCTUnwrap(URL(string: "mailto:"))))
        XCTAssertTrue(empty.to.isEmpty && empty.subject.isEmpty && empty.body.isEmpty)
    }
}
