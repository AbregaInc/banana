import SwiftSoup
import XCTest

final class MailHTMLPreparerTests: XCTestCase {
    #if canImport(libxml2)
    func testFormattingMatchesTheHTMLParserAcrossLargeBodies() throws {
        let parts = ["<p>  Text  across <strong>bold <em>and italic</em></strong> words  </p>",
                     "<p><b>Separate</b><b>bold</b> and <a href='mailto:team@plan.example'> mail </a>.</p>",
                     "<p>  </p><p>Tabs\t and\nnewlines and nonbreaking\u{00A0}spaces. 🌿</p>",
                     "<p>1. First</p><p>2. Second</p><p>Details:</p><p>Here</p>",
                     "<p>Go <a href='https://plan.example/path'> https://plan.example/a/really/long/path/for/the/link/to/be/shortened </a>.</p>",
                     "<p>Mixed label <span>across</span> a span and <a href='https://plan.example/'>other link</a>.</p>"]
        let body = String(repeating: parts.joined(), count: 180) + "<p>uNsUbScRiBe</p>"
        func run(_ content: String) throws -> (MailPreparedBody, [String]) {
            var phases: [String] = []
            let value = try MailHTMLPreparer.prepare(plain: nil, html: "<html><body>" + content + "</body></html>") {
                key, _ in phases.append(key)
            }
            return (value, phases)
        }
        let original = try run("<!-- use the HTML parser -->" + body)
        let actual = try run(body)
        XCTAssertTrue(actual.1.contains("paragraphParser"))
        XCTAssertFalse(original.1.contains("paragraphParser"))
        XCTAssertEqual(actual.0, original.0)
        for trailing in ["<p><b/>continues</p>", "<p title='hidden'>label</p>", "<p>a &amp; b</p>",
                         "<p>wrong nesting <strong><i>words</strong></i></p>", "<table><tr><td>cell</td></tr></table>",
                         "<p><a href='javascript:void(0)'>label</a></p>"] {
            let fallback = try run(body + trailing)
            XCTAssertFalse(fallback.1.contains("paragraphParser"), trailing)
            XCTAssertEqual(fallback.0, try run("<!-- ordinary -->" + body + trailing).0, trailing)
        }
    }
    #endif

    private func text(_ prepared: MailPreparedBody) -> String { prepared.text.blocks.map { $0.runs.map(\.text).joined() }.joined(separator: "\n") }
    func testDeepFormattingOnBackgroundWorkerPreservesSiblingScopes() async throws {
        let nested = String(repeating: "<div>", count: 39)
            + "<blockquote><p><b>Inside</b></p></blockquote>"
            + String(repeating: "</div>", count: 39)
        let body = try await Task.detached(priority: .utility) {
            try MailHTMLPreparer.prepare(plain: nil, html: nested + "<p>Outside</p>").text
        }.value
        XCTAssertEqual(body.blocks.map(\.kind), [.quote(depth: 1), .paragraph])
        XCTAssertEqual(body.blocks.flatMap(\.runs).map(\.text), ["Inside", "Outside"])
        XCTAssertTrue(body.blocks[0].runs[0].style.contains(.bold))
        XCTAssertFalse(body.blocks[1].runs[0].style.contains(.bold))
    }

    func testPlainTextIsLiteralAndKeepsLineBreaks() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: "Hello\n<script>literal</script>", html: nil)
        XCTAssertEqual(text(prepared), "Hello\n<script>literal</script>")
        XCTAssertFalse(prepared.shownAsText)
    }
    func testAnEditedDraftKeepsTheSpacesItsWriterTypedWhileReadingCollapsesThem() throws {
        let html = "<p>Tuesday works. &nbsp;See you then. &nbsp;&nbsp;&nbsp;Noor</p>"
        let edited = try MailHTMLPreparer.prepare(plain: nil, html: html, preserveBlankLines: true).text
        XCTAssertEqual(MailPlainText.string(edited), "Tuesday works.  See you then.    Noor")
        XCTAssertEqual(MailBodyHTML.html(edited), html)
        let gmail = try MailHTMLPreparer.prepare(plain: nil, html: "<div>Room &nbsp; &nbsp;4</div>", preserveBlankLines: true).text
        XCTAssertEqual(MailPlainText.string(gmail), "Room    4")
        XCTAssertEqual(text(try MailHTMLPreparer.prepare(plain: nil, html: html)), "Tuesday works. See you then. Noor")
        XCTAssertEqual(MailHTMLPreparer.collapse("a \u{00A0} b", keepingFixedSpaces: true), "a   b")
        XCTAssertEqual(MailHTMLPreparer.collapse("a  \n b", keepingFixedSpaces: true), "a b")
    }

    func testRemovesExecutableAndRemoteLoadingContent() throws {
        let input = #"<p onclick="steal()">Hello</p><script>alert(1)</script><style>body{background:url(https://tracker)}</style><img src="https://tracker/pixel"><iframe src="https://evil"></iframe><form action="https://evil"><input name="token"></form><svg onload="steal()"><script>bad()</script></svg>"#
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: input)
        XCTAssertEqual(text(prepared), "Hello")
        XCTAssertTrue(prepared.text.blocks.flatMap(\.runs).allSatisfy { $0.link == nil })
    }
    func testFormattingLinksAndQuotesBecomeNativeRuns() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: #"<h2>Heading</h2><p>Hello <b>bold</b> <a href="https://example.com">link</a></p><blockquote><p>Quoted</p></blockquote>"#)
        XCTAssertEqual(prepared.text.blocks.first?.kind, .heading(level: 2))
        XCTAssertTrue(prepared.text.blocks.flatMap(\.runs).contains { $0.text == "bold" && $0.style.contains(.bold) })
        XCTAssertEqual(prepared.text.blocks.flatMap(\.runs).first { $0.text == "link" }?.link?.absoluteString, "https://example.com")
        XCTAssertTrue(prepared.text.blocks.contains { $0.kind == .quote(depth: 1) })
        XCTAssertTrue(prepared.shownAsText)
    }

    func testCachedHTMLRepairsOnlyReversibleMojibakeInNativeAndOriginal() throws {
        let correct = "<html><head><meta charset='utf-8'></head><body><p>Ângela\u{00A0}·\u{00A0}Updates ©</p></body></html>"
        let damaged = try XCTUnwrap(String(data: Data(correct.utf8), encoding: .isoLatin1))
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: damaged)
        XCTAssertEqual(text(prepared), "Ângela · Updates ©")
        let original = try MailOriginalDocument.prepare(damaged)
        XCTAssertTrue(original.contains("Ângela"))
        XCTAssertFalse(original.contains("Â\u{00A0}"))
        XCTAssertFalse(original.contains("Â·"))
        for input in [
            "<html><head><meta charset='utf-8'></head><body>Â\u{00A0}example</body></html>",
            "<html><body>Â\u{00A0}example Â\u{00A0}rest</body></html>",
            damaged + "雪"
        ] { XCTAssertEqual(MailCharset.recoverUTF8HTML(input), input) }
    }

    func testNearbyExactLinksKeepAnActionAndLetTheDigestReadAsProse() throws {
        let html = """
        <table role="presentation"><tr><td style="border-width:0;border-bottom-width:1px;border-style:solid">
        <p><a href="https://plan.example/profile">Noor</a></p>
        <p><a href="https://plan.example/profile">Program director for community research</a></p>
        <p><a href="https://plan.example/story">New article</a></p>
        <p><a href="https://plan.example/story">The study follows families as they make choices about travel over several years.</a>
        <a href="https://plan.example/story?expand=1">Read more</a></p>
        </td></tr></table><p>Next section</p>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let runs = prepared.text.blocks.flatMap(\.runs)
        XCTAssertEqual(runs.first { $0.text == "Noor" }?.link?.path, "/profile")
        XCTAssertNil(runs.first { $0.text.contains("Program director") }?.link)
        XCTAssertEqual(runs.first { $0.text == "New article" }?.link?.path, "/story")
        XCTAssertNil(runs.first { $0.text.contains("The study") }?.link)
        XCTAssertEqual(runs.first { $0.text == "Read more" }?.link?.query, "expand=1")
        XCTAssertEqual(prepared.text.blocks.dropLast().last?.kind, .rule)
    }

    func testSingleColumnSectionAndTextOverSpacerArtworkUseNativeLayout() throws {
        let alert = "<table><tr><th colspan='2'>Issue</th></tr><tr><td><h3><a href='https://example.com/issue'>New alert</a></h3></td></tr></table>"
        let artwork = "<table><tr><td style='background-image:url(https://example.com/art.png)'><table><tr><td><img width='1' height='50' src='https://example.com/spacer'></td><td>Customer feedback</td></tr></table></td></tr></table>"
        for html in [alert, artwork] {
            let body = try MailHTMLPreparer.prepare(plain: nil, html: html)
            XCTAssertEqual(body.prefersOriginal, false)
        }
        XCTAssertTrue(text(try MailHTMLPreparer.prepare(plain: nil, html: artwork)).contains("Customer feedback"))
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: alert).text.blocks.flatMap(\.runs).compactMap(\.link).first?.path, "/issue")
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: artwork.replacingOccurrences(of: "Customer feedback", with: "")).prefersOriginal, true)
    }

    func testDuplicateBackgroundDoesNotForceOriginalLayout() throws {
        let duplicate = """
        <table role="presentation"><tr><td style="display:block; background-image:url('https://img.example/art.png')">
        <img style="display:none" src="https://img.example/art.png" width="400" height="200" alt="A view of the garden">
        </td></tr></table>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: duplicate)
        XCTAssertFalse(prepared.prefersOriginal == true)
        XCTAssertTrue(prepared.text.blocks.contains { if case .picture = $0.kind { return true }; return false })
        let differentImage = duplicate.replacingOccurrences(of: "src=\"https://img.example/art.png", with: "src=\"https://img.example/other.png")
        XCTAssertTrue(try MailHTMLPreparer.prepare(plain: nil, html: differentImage).prefersOriginal == true)
    }
    func testUnsafeSchemesCannotBecomeNativeLinks() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: #"<a href="javascript:alert(1)">one</a><a href="data:text/html,bad">two</a><a href="ftp://example.com">three</a><a href="jav&#x61;script:alert(1)">four</a>"#)
        XCTAssertTrue(prepared.text.blocks.flatMap(\.runs).allSatisfy { $0.link == nil })
    }
    func testUnlistedWrappersKeepTextAndCheckedLinks() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: #"<center><font color="red">Big <a href="HTTPS://example.com/a">sale</a></font></center><section><p>Next <a href="/relative">rel</a> <a href="mailto:a@example.com">mail</a></p></section><noscript>quiet</noscript>"#)
        let runs = prepared.text.blocks.flatMap(\.runs)
        XCTAssertTrue(text(prepared).contains("Big sale"))
        XCTAssertEqual(runs.first { $0.text == "sale" }?.link?.absoluteString, "HTTPS://example.com/a")
        XCTAssertNil(runs.first { $0.text == "rel" }?.link)
        XCTAssertEqual(runs.first { $0.text == "mail" }?.link?.scheme, "mailto")
        XCTAssertTrue(text(prepared).contains("quiet"))
    }

    func testProtocolRelativeAndUnescapedHrefLinksRemainSafeAndInteractive() throws {
        let html = """
        <p><a href="//plan.example/events/1">Event</a></p>
        <p><a href="https://plan.example/search?q=fall camp|2026">Camp</a></p>
        <p><a href="javascript:alert(1)">Bad</a></p>
        <p><a href="https://plan.example/bad&#10;line">Ctrl</a></p>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let runs = prepared.text.blocks.flatMap(\.runs)
        XCTAssertEqual(runs.first { $0.text == "Event" }?.link?.absoluteString, "https://plan.example/events/1")
        XCTAssertEqual(runs.first { $0.text == "Camp" }?.link?.host, "plan.example")
        XCTAssertNil(runs.first { $0.text == "Bad" }?.link)
        XCTAssertNil(runs.first { $0.text == "Ctrl" }?.link)
    }
    func testDeepNestingIsReadFlat() throws {
        let deep = String(repeating: "<div>", count: 300) + "<p>first <a href=\"https://example.com/a\">link</a></p><p>second<br>Third</p>"
            + String(repeating: "</div>", count: 300)
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: deep)
        XCTAssertEqual(text(prepared), "first link\nsecond\nThird")
        XCTAssertEqual(prepared.text.blocks.flatMap(\.runs).first { $0.text == "link" }?.link?.absoluteString, "https://example.com/a")
        let nested = String(repeating: "<table><tr><td>", count: 20) + "Deep words" + String(repeating: "</td></tr></table>", count: 20)
        XCTAssertEqual(text(try MailHTMLPreparer.prepare(plain: nil, html: nested)), "Deep words")
        XCTAssertEqual(text(try MailHTMLPreparer.prepare(plain: "Plain version", html: nested)), "Deep words")
    }

    func testManySmallTagsAreCountedBeforeParsing() throws {
        let many = String(repeating: "<b>", count: MailHTMLPreparer.maximumTags + 10)
        XCTAssertLessThan(many.utf8.count, MailHTMLPreparer.maximumBytes)
        XCTAssertNotNil(MailHTMLPreparer.cutAtTagLimit(many))
        XCTAssertNil(MailHTMLPreparer.cutAtTagLimit("<p>fine</p>"))
        XCTAssertEqual(text(try MailHTMLPreparer.prepare(plain: "Plain version", html: many)), "Plain version")
        XCTAssertThrowsError(try MailOriginalDocument.prepare(many))
    }

    private func table(_ prepared: MailPreparedBody) -> MailTable? {
        prepared.text.blocks.lazy.compactMap { if case .table(let table) = $0.kind { return table }; return nil }.first
    }

    func testDataCellUsesNativeStatusTextWhenTheImageSuppliesIt() throws {
        let html = "<table><tr><th>Status</th><th>Job</th></tr><tr><td><img src='https://img.example/status.png' width='24' height='24' alt='Failed'></td><td>Build</td></tr><tr><td>Passed</td><td>Tests</td></tr></table>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertNotEqual(prepared.prefersOriginal, true)
        let grid = try XCTUnwrap(table(prepared))
        XCTAssertEqual(grid.rows[1][0].runs.map(\.text).joined(), "Failed")
        let noAlternative = html.replacingOccurrences(of: " alt='Failed'", with: "")
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: noAlternative).prefersOriginal, true)
        let tracker = html.replacingOccurrences(of: "width='24' height='24'", with: "width='1' height='1'")
        let ignored = try MailHTMLPreparer.prepare(plain: nil, html: tracker)
        XCTAssertNotEqual(ignored.prefersOriginal, true)
        XCTAssertFalse(text(ignored).contains("Failed"))
    }

    func testDataTableIsAGrid() throws {
        let html = "<p>Key numbers</p><table><tr><th>Number</th><th>This week</th><th>Last week</th></tr>"
            + "<tr><td>Net cash</td><td><a href=\"https://example.com/c\">$3,261</a></td><td>$8,169</td></tr>"
            + "<tr><td>Purchases</td><td>8</td><td>6 <span>(&#9650; 2)</span></td></tr></table><p>After</p>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let grid = try XCTUnwrap(table(prepared))
        XCTAssertEqual(grid.rows.map { $0.map { $0.runs.map(\.text).joined() } },
                       [["Number", "This week", "Last week"], ["Net cash", "$3,261", "$8,169"], ["Purchases", "8", "6 (\u{25B2} 2)"]])
        XCTAssertEqual(grid.rows[0].map(\.header), [true, true, true])
        XCTAssertEqual(grid.rows[1][1].runs.first?.link?.absoluteString, "https://example.com/c")
        XCTAssertTrue(text(prepared).contains("Net cash\u{2003}\u{2003}$3,261\u{2003}\u{2003}$8,169"))
        XCTAssertEqual(blockTexts(prepared).first, "Key numbers")
        XCTAssertEqual(blockTexts(prepared).last, "After")
    }

    func testHeaderOnlyTableRemainsNativeWithoutInventingDataRows() throws {
        let html = "<h2>Popular pages</h2><table style='width:640px'><thead><tr>"
            + "<th>Page</th><th>Impressions</th><th>Clicks</th></tr></thead></table>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertFalse(prepared.prefersOriginal == true)
        XCTAssertNil(table(prepared))
        for word in ["Popular pages", "Page", "Impressions", "Clicks"] {
            XCTAssertTrue(text(prepared).contains(word))
        }
    }

    func testWideSingleRecordUsesLabelsAndKeepsTheTrailingNote() throws {
        let header = "<tr><th>Date</th><th>Booking</th><th>Arrival Location</th><th>Time</th></tr>"
        let record = "<tr><td>Friday</td><td><a href='https://plan.example/booking'>AB1234</a></td><td>Terminal B<br>Door 3</td><td>6:00 PM</td></tr>"
        let note = "<tr><td colspan='4'>Bring ID to check in.</td></tr>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: "<table>" + header + record + note + "</table>")
        XCTAssertNil(table(prepared))
        XCTAssertEqual(blockTexts(prepared), ["Date\nFriday", "Booking\nAB1234", "Arrival Location\nTerminal B\nDoor 3",
                                              "Time\n6:00 PM", "Bring ID to check in."])
        XCTAssertTrue(try XCTUnwrap(prepared.text.blocks[1].runs.first).style.contains(.bold))
        XCTAssertEqual(prepared.text.blocks[1].runs.last?.link?.absoluteString, "https://plan.example/booking")

        let comparison = try MailHTMLPreparer.prepare(plain: nil, html: "<table>" + header + record + record + "</table>")
        XCTAssertEqual(table(comparison)?.rows.count, 3)
    }

    func testLayoutTablesStayText() throws {
        let row = "<table><tr><th><a href=\"https://example.com/a\">Preferences</a></th><th>Online version</th></tr></table>"
        let column = "<table><tr><td>Hello</td></tr><tr><td>World</td></tr></table>"
        let layout = "<table><tr><td><h2>Title</h2></td><td>x</td></tr><tr><td>a</td><td>b</td></tr></table>"
        let heat = "<table><tr><td>Oct 11</td><td> </td><td> </td><td> </td></tr><tr><td>Oct 18</td><td> </td><td> </td><td> </td></tr></table>"
        for html in [row, column, layout, heat] { XCTAssertNil(table(try MailHTMLPreparer.prepare(plain: nil, html: html)), html) }
    }

    func testNumberedRowsInATableAreAList() throws {
        let html = "<p>Complete these 3 requirements:</p><table><tr><td>1.</td><td>Deposit $5,000</td></tr>"
            + "<tr><td>2.</td><td>Keep a balance</td></tr><tr><td>3.</td><td>Make 5 transactions</td></tr></table>"
        let blocks = try MailHTMLPreparer.prepare(plain: nil, html: html).text.blocks
        XCTAssertEqual(blocks.map(\.kind), [.paragraph, .item(ordered: true, depth: 0, number: 1), .item(ordered: true, depth: 0, number: 2), .item(ordered: true, depth: 0, number: 3)])
        XCTAssertEqual(blocks[1].runs.map(\.text).joined(), "Deposit $5,000")
    }

    func testSemanticListDoesNotDuplicateAuthoredBullets() throws {
        let html = "<ul><li><div>&bull;</div><div><strong>First</strong> item</div></li><li>&bull; Second item</li><li>-5 degrees</li></ul>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(blockTexts(prepared), ["First item", "Second item", "-5 degrees"])
        XCTAssertEqual(prepared.text.blocks.map(\.kind), Array(repeating: .item(ordered: false, depth: 0, number: nil), count: 3))
        XCTAssertEqual(prepared.text.blocks[0].runs.first?.style.contains(.bold), true)
    }

    func testShortReceiptRowsKeepLabelsWithTheirValues() throws {
        let html = "<table role='presentation'><tr><td><table><tr><td><span>Total</span></td><td><strong>$25</strong></td></tr></table>"
            + "<table><tr><td>Receipt</td><td><a href='https://plan.example/receipt'>Download</a></td></tr></table></td></tr></table>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(blockTexts(prepared), ["Total\u{2003}\u{2003}$25", "Receipt\u{2003}\u{2003}Download"])
        XCTAssertEqual(prepared.text.blocks.last?.runs.last?.link?.absoluteString, "https://plan.example/receipt")
        XCTAssertNil(table(prepared))
    }

    func testCompactRowsDoNotDiscardPicturesOrFlattenHeadings() throws {
        let html = "<table><tr><td><h2>Heading</h2><p>Words</p></td><td><img src='cid:picture' width='300' height='200'></td></tr></table>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertTrue(prepared.text.blocks.contains { if case .heading = $0.kind { return true }; return false })
        XCTAssertEqual(pictures(prepared).count, 1)
    }

    func testListsWrittenAsTextBecomeLists() throws {
        let split = try MailHTMLPreparer.prepare(plain: nil, html: "<div>1.</div><div>First thing</div><div>2.</div><div>Second thing</div>")
        XCTAssertEqual(split.text.blocks.map(\.kind), [.item(ordered: true, depth: 0, number: 1), .item(ordered: true, depth: 0, number: 2)])
        XCTAssertEqual(blockTexts(split), ["First thing", "Second thing"])
        let lines = try MailHTMLPreparer.prepare(plain: nil, html: "<p>a. Apples<br>b. Pears</p><p>&bull; One</p><p>&bull; Two</p>")
        XCTAssertEqual(lines.text.blocks.map(\.kind), Array(repeating: .item(ordered: false, depth: 0, number: nil), count: 4))
        XCTAssertEqual(blockTexts(lines), ["Apples", "Pears", "One", "Two"])
        let leadIn = try MailHTMLPreparer.prepare(plain: nil, html: "<p>Pages are not indexed for these reasons:</p>"
            + "<div><p>Alternate page with proper canonical tag</p><p>Duplicate, Google chose a different canonical</p></div>"
            + "<p>If any of these are not intentional, fix them.</p>")
        XCTAssertEqual(leadIn.text.blocks.map(\.kind), [.paragraph, .item(ordered: false, depth: 0, number: nil), .item(ordered: false, depth: 0, number: nil), .paragraph])
        let prose = try MailHTMLPreparer.prepare(plain: nil, html: "<p>1. is the loneliest number.</p><p>Here it is:</p><p>A sentence.</p><p>Another one.</p><p>2026.</p>")
        XCTAssertFalse(prose.text.blocks.contains { if case .item = $0.kind { return true }; return false })
    }

    func testBreakBeforeALowerCaseWordOnlyWrapsTheLine() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: "<h1>Bank with the Power <br>of Membership.</h1><p>Line one<br>Line two<br>and on</p><pre>keep\nlower</pre>")
        XCTAssertEqual(blockTexts(prepared), ["Bank with the Power of Membership.", "Line one\nLine two and on", "keep\nlower"])
    }

    func testLinkedPictureBesideItsOwnLinkHasNoSecondLabel() throws {
        let html = "<a href=\"https://example.com/in/ann?photo=1\"><img src=\"https://img.example.com/a.png\" width=\"96\" height=\"96\" alt=\"Ann Lee\"></a>"
            + "<p><a href=\"https://example.com/in/ann?name=1\">Ann Lee</a></p>"
            + "<a href=\"https://other.example.com/x\"><img src=\"https://img.example.com/b.png\" width=\"48\" height=\"48\" alt=\"Bo Chen\u{2019}s Profile Picture\"></a>"
            + "<p><a href=\"https://example.com/in/bo\">Bo Chen</a></p>"
            + "<a href=\"https://example.com/app\"><img src=\"https://img.example.com/c.png\" width=\"150\" height=\"40\" alt=\"Get the app, opens a new tab\"></a><p>Words</p>"
            + "<a href=\"https://example.com/m\"><img src=\"https://img.example.com/i.png\" height=\"25\" alt=\"Messaging\"></a>"
        let found = pictures(try MailHTMLPreparer.prepare(plain: nil, html: html))
        XCTAssertEqual(found.map(\.alt), ["", "", "Get the app"])
        XCTAssertEqual(found.map { $0.link?.host }, ["example.com", "other.example.com", "example.com"])
    }

    func testBlankLinkedCellsAreNotLinks() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: "<p>Oct 11 <a href=\"https://example.com\">&nbsp; </a> <a href=\"https://example.com/b\">Next</a></p>")
        XCTAssertEqual(prepared.text.blocks.flatMap(\.runs).filter { $0.link != nil }.map(\.text), ["Next"])
    }

    func testInputAndNestingBoundsDegradeToTextInsteadOfFailing() throws {
        let max = MailHTMLPreparer.maximumBytes
        let long = try MailHTMLPreparer.prepare(plain: String(repeating: "é", count: max), html: nil)
        XCTAssertLessThanOrEqual(text(long).utf8.count, max, "cut to the bound, at a character boundary")
        XCTAssertTrue(text(long).hasPrefix("éé"))
        let deep = String(repeating: "<div>", count: 100) + "deep words" + String(repeating: "</div>", count: 100)
        let words = try MailHTMLPreparer.prepare(plain: nil, html: deep)
        XCTAssertTrue(text(words).contains("deep words"))
        XCTAssertTrue(words.shownAsText)
        let many = "<p>" + String(repeating: "<b>w</b> ", count: 60_000) + "</p>"
        let preferPlain = try MailHTMLPreparer.prepare(plain: "Plain\nlines", html: many)
        XCTAssertEqual(text(preferPlain), "Plain\nlines", "too many nodes: the plain part, with its line breaks, when there is one")
        XCTAssertTrue(text(try MailHTMLPreparer.prepare(plain: nil, html: many)).contains("w w w"), "too many nodes: the words")
        let huge = "<p>start</p>" + String(repeating: "<i>x</i>", count: max / 8 + 10)
        XCTAssertTrue(text(try MailHTMLPreparer.prepare(plain: nil, html: huge)).hasPrefix("start"), "too large: as much as is taken")
    }
    func testTablesAndListsRemainReadable() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: "<table><tr><td>Left</td><td>Right</td></tr></table><ol><li>First</li><li>Second</li></ol>")
        XCTAssertTrue(text(prepared).contains("Left\u{2003}\u{2003}Right"))
        XCTAssertEqual(prepared.text.blocks.filter { if case .item = $0.kind { return true }; return false }.count, 2)
    }
    func testOriginalRetainsLayoutAndLinksButRemovesActiveContent() throws {
        let html = #"<html><head><style>.card{color:red}</style><script>steal()</script><meta http-equiv="refresh" content="0;url=https://evil.example"></head><body><table class="card" style="width:600px" cellpadding="12"><tr><td><a href="https://example.com/invite?a=1&amp;b=2" onclick="steal()">Accept</a></td></tr></table><iframe src="https://evil.example"></iframe><form action="https://evil.example"><input name="x"></form><img src="https://example.com/image.png"></body></html>"#
        let fragment = try MailOriginalDocument.prepare(html)
        XCTAssertTrue(fragment.contains(".card{color:red}"))
        XCTAssertTrue(fragment.contains("width:600px"))
        XCTAssertTrue(fragment.contains("cellpadding=\"12\""))
        XCTAssertTrue(fragment.contains("https://example.com/invite?a=1&amp;b=2"))
        for value in ["<script", "onclick", "<iframe", "<form", "<input", "http-equiv"] {
            XCTAssertFalse(fragment.contains(value), value)
        }
        let blocked = MailOriginalDocument.page(fragment)
        XCTAssertTrue(blocked.contains("default-src 'none'"))
        XCTAssertTrue(blocked.contains("img-src 'none'"))
        XCTAssertTrue(blocked.contains("form-action 'none'"))
        XCTAssertTrue(MailOriginalDocument.page(fragment, remoteImages: true).contains("img-src https:"))
    }
    func testOriginalRejectsOversizedAndDeepDocuments() {
        XCTAssertThrowsError(try MailOriginalDocument.prepare(String(repeating: "x", count: MailHTMLPreparer.maximumBytes + 1)))
        XCTAssertThrowsError(try MailOriginalDocument.prepare(String(repeating: "<div>", count: 100) + "body" + String(repeating: "</div>", count: 100)))
    }

    func testShortHeadedPanelsKeepEachLabelWithItsValueAndLinkAsNativeText() throws {
        let html = """
        <table><tr><td><h2>Expected</h2><p><a href="https://example.com/expected">2 packages</a></p></td>
        <td></td><td><h2>Delivered</h2><p>1 today</p></td></tr></table>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(prepared.prefersOriginal, false)
        XCTAssertEqual(blockTexts(prepared), ["Expected 2 packages", "Delivered 1 today"])
        XCTAssertEqual(prepared.text.blocks.map(\.kind),
                       Array(repeating: .item(ordered: false, depth: 0, number: nil), count: 2))
        XCTAssertEqual(prepared.text.blocks[0].runs.compactMap(\.link).map(\.absoluteString), ["https://example.com/expected"])

        let rich = html.replacingOccurrences(of: "<p>1 today</p>", with: "<ul><li>1 today</li></ul>")
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: rich).prefersOriginal, true)
    }

    func testHeadingsWithoutTheirOwnValuesKeepFormattedLayout() throws {
        let headers = "<tr><td><h2>Address</h2></td><td><h2>Time</h2></td></tr>"
        for html in [
            "<table>" + headers + "</table><ul><li>Check in at reception</li></ul>",
            "<table><tr><td><h2>Address</h2><p hidden>Reception</p></td><td><h2>Time</h2><p>Monday</p></td></tr></table>"
        ] {
            let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
            XCTAssertEqual(prepared.prefersOriginal, true)
            XCTAssertTrue(prepared.text.blocks.contains { if case .heading = $0.kind { return true }; return false })
        }
    }

    func testHeadedRecordsPairNativeValuesAndKeepRichContent() throws {
        let header = "<tr><td><h2>Address</h2></td><td><h2>Time<span class='visually-hidden'>Window</span></h2></td></tr>"
        let values = "<tr><td>Reception desk</td><td><a href='https://example.com/window'>Monday at nine</a></td></tr>"
        let tail = "<tr><td>Call on arrival</td></tr>"
        let result = try MailHTMLPreparer.prepare(plain: nil, html: "<table>" + header + values + tail + "</table>")
        XCTAssertEqual(result.prefersOriginal, false)
        XCTAssertEqual(blockTexts(result), ["Address\nReception desk", "Time Window\nMonday at nine", "Call on arrival"])
        XCTAssertEqual(result.text.blocks[1].runs.last?.link?.absoluteString, "https://example.com/window")

        let separated = """
        <table><tr><td></td><td><h3>Description</h3></td><td></td><td><h3>Budget</h3></td></tr></table>
        <table><tr><td></td><td><p>First project</p><ul><li>Draft the outline</li></ul></td><td></td><td>$200</td></tr>
        <tr><td colspan='4'></td></tr>
        <tr><td></td><td>Second project</td><td></td><td>$300</td></tr></table>
        """
        let rich = try MailHTMLPreparer.prepare(plain: nil, html: separated)
        XCTAssertEqual(rich.prefersOriginal, false)
        XCTAssertEqual(blockTexts(rich), ["Description", "First project", "Draft the outline", "Budget\n$200", "Description\nSecond project", "Budget\n$300"])
        XCTAssertEqual(rich.text.blocks[2].kind, .item(ordered: false, depth: 0, number: nil))
    }

    func testFormattedRenderingRequiresUnrepresentedStructureNotStyling() throws {
        let spanning = "<table><tr><th>Item</th><th>Amount</th></tr><tr><td rowspan='2'>Notebook</td><td>$12</td></tr><tr><td>$4</td></tr></table>"
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: spanning).prefersOriginal, true)
        let caption = "<table><caption>Receipt</caption><tr><th>Item</th><th>Amount</th></tr><tr><td>Notebook</td><td>$12</td></tr></table>"
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: caption).prefersOriginal, true)
        for html in ["<p>Hello <b>Noor</b>.</p>", "<p style='color:#123456'>Hello</p>",
                     "<style>p{color:red}</style><p>Hello</p>", "<img src='cid:receipt@message'>",
                     "<table role='presentation'><tr><td>Newsletter</td></tr></table>",
                     "<table><tr><th>Item</th><th>Amount</th></tr><tr><td>Notebook</td><td>$12</td></tr></table>",
                     "<table><tr><td><table><tr><th>Item</th><th>Amount</th></tr><tr><td>Notebook</td><td>$12</td></tr></table></td></tr></table>",
                     "<blockquote>" + spanning + "</blockquote>",
                     "<div hidden>" + spanning + "</div>"] {
            XCTAssertNotEqual(try MailHTMLPreparer.prepare(plain: nil, html: html).prefersOriginal, true, html)
        }
    }

    func testInlineLayoutKeepsCIDImagesOfflineAndRemoteImagesRequireConsent() throws {
        let fragment = try MailOriginalDocument.prepare("<table><tr><td>Receipt</td></tr></table><img src='cid:logo@message'><img src='https://images.example/pixel.png'>")
        XCTAssertTrue(fragment.contains("banana-mail-image://message/logo%40message"))
        let page = MailOriginalDocument.page(fragment, embedded: true)
        XCTAssertTrue(page.contains("img-src banana-mail-image:;"))
        XCTAssertTrue(page.contains("script-src 'none'"))
        XCTAssertTrue(page.contains("connect-src 'none'"))
        XCTAssertTrue(page.contains("color-scheme:light"))
        XCTAssertTrue(page.contains("height:auto!important;min-height:0!important"))
        XCTAssertTrue(page.contains("@media(max-width:360px)"))
        XCTAssertTrue(page.contains("white-space:normal!important;overflow-wrap:anywhere!important"))
        XCTAssertFalse(MailOriginalDocument.page(fragment).contains("height:auto!important;min-height:0!important"))
        XCTAssertTrue(MailOriginalDocument.page(fragment, remoteImages: true, embedded: true)
            .contains("img-src banana-mail-image: https:;"))
    }

    func testABlockedPictureLeavesNoEmptyFrameAndShowsItsWordsInstead() throws {
        let html = #"<table><tr><td height="60"><p><img src="https://images.plan.example/banner.gif" width="564" height="71"></p></td></tr>"#
            + #"<tr><td><a href="https://plan.example/menu"><img src="https://images.plan.example/menu.png" alt="View the menu"></a></td></tr>"#
            + #"<tr><td><img class="avatar round" style="FONT-SIZE: 15px; border:0; Color:#3D3D3D; display:block" src="https://images.plan.example/noor.png" alt="Noor Haddad, who leads the garden walk" width="48" height="48"></td>"#
            + #"<td><img class="narrow-only" style="DISPLAY: none" src="https://images.plan.example/narrow.png" alt="Narrow banner" width="300"></td>"#
            + #"<td><a href="https://plan.example/share"><img src="https://images.plan.example/share.png" title="Share"></a>"#
            + #"<img src="https://images.plan.example/rule.png" alt="" title="Divider"></td>"#
            + #"<td><img src="https://images.plan.example/early.png" alt="Early" width="16"><img src="https://images.plan.example/tick.png" alt="✓" width="22"></td></tr></table>"#
            + #"<img src="http://images.plan.example/plain.png" width="600" height="300"><p><img src="data:image/png;base64,AAAA" alt="Chart"></p>"#
            + #"<p><img alt="Map"></p><img src="cid:logo@plan"><p>Lunch is at noon.</p>"#
        let fragment = try MailOriginalDocument.prepare(html)
        let document = try SwiftSoup.parseBodyFragment(fragment)
        XCTAssertEqual(try document.select("img").array().map { try $0.attr("src") }, [
            "https://images.plan.example/banner.gif", "https://images.plan.example/menu.png", "https://images.plan.example/noor.png",
            "https://images.plan.example/narrow.png", "https://images.plan.example/share.png", "https://images.plan.example/rule.png",
            "https://images.plan.example/early.png", "https://images.plan.example/tick.png", "banana-mail-image://message/logo%40plan",
        ])
        let standIns = try document.select("[\(MailOriginalDocument.standInAttribute)]").array()
        XCTAssertEqual(try standIns.map { try $0.text() }, ["View the menu", "Noor Haddad, who leads the garden walk", "Narrow banner", "Share", "✓"])
        XCTAssertEqual(try standIns.map { try $0.attr("class") }, ["", "avatar round", "narrow-only", "", ""])
        XCTAssertEqual(try standIns.map { try $0.attr("style") }, ["", "font-size:15px;color:#3D3D3D;width:48px", "display:none;width:300px", "", "width:22px"])
        XCTAssertEqual(try standIns.map { try $0.parent()?.tagName() }, ["a", "td", "td", "a", "td"])
        let text = try XCTUnwrap(document.body()).text()
        XCTAssertTrue(text.hasSuffix("Chart Map Lunch is at noon."), text)
        for hidden in ["Divider", "Early"] { XCTAssertFalse(text.contains(hidden), hidden) }

        let gone = "{display:none!important;position:absolute!important;visibility:hidden!important}"
        let hidePictures = #"img[src^="https:" i]"# + gone
        let hideWords = "[\(MailOriginalDocument.standInAttribute)]" + gone
        let hideOffline = #"img[src^="banana-mail-image:" i]"#
        let oneLine = "[\(MailOriginalDocument.standInAttribute)]{display:-webkit-inline-box;-webkit-box-orient:vertical;-webkit-line-clamp:1;max-width:100%;overflow:hidden"
        let blocked = MailOriginalDocument.page(fragment, embedded: true)
        XCTAssertTrue(blocked.contains(hidePictures))
        XCTAssertTrue(blocked.contains(oneLine))
        XCTAssertFalse(blocked.contains(hideWords))
        XCTAssertFalse(blocked.contains(hideOffline))
        let allowed = MailOriginalDocument.page(fragment, remoteImages: true, embedded: true)
        XCTAssertTrue(allowed.contains(hideWords))
        XCTAssertFalse(allowed.contains(#"img[src^="https:" i]"#))
        XCTAssertTrue(MailOriginalDocument.page(fragment).contains(#"img[src^="https:" i],\#(hideOffline)"# + gone))
        XCTAssertTrue(MailOriginalDocument.page(fragment, remoteImages: true)
            .contains("[\(MailOriginalDocument.standInAttribute)],\(hideOffline)" + gone))
    }

    private func blockTexts(_ prepared: MailPreparedBody) -> [String] { prepared.text.blocks.map { $0.runs.map(\.text).joined() } }

    func testPreviewLinePaddingAndHiddenTextAreNotShown() throws {
        let pad = String(repeating: "\u{034F}\u{200B}\u{00A0}\u{00AD}", count: 40)
        let html = "<div style=\"display:none;max-height:0;overflow:hidden\">Secret preview</div><div style=\"font-size:0\">hidden \(pad)</div>"
            + "<span class=\"mcnPreviewText\">Preheader words</span><p>Hello\(pad) there</p><p hidden>attr hidden</p>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(blockTexts(prepared), ["Hello there"])
    }

    func testWhitespaceIsCollapsedAndBlocksAreTrimmed() throws {
        let html = "<table><tr><td>\n   <p>\u{00A0} One \n  two\u{00A0}\u{00A0}three  </p>\n</td></tr></table><div>   </div><p><br><br>Four<br><br><br>Five<br></p>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(blockTexts(prepared), ["One two three", "Four", "Five"])
    }

    func testNormalizedPrefixesKeepTheirUnicodeScalarsAndSpaceBoundary() {
        let prefix = "中文 e\u{0301} العربية"
        for suffix in ["  next", " \u{200B} next", "\u{00A0}\t next", " \u{0000}\nnext"] {
            XCTAssertEqual(Array(MailHTMLPreparer.collapse(prefix + suffix).unicodeScalars),
                           Array((prefix + " next").unicodeScalars))
        }
        XCTAssertEqual(Array(MailHTMLPreparer.collapse(prefix).unicodeScalars), Array(prefix.unicodeScalars))
    }

    func testFloatedLabelAndValueShareALine() throws {
        let html = "<div><span style=\"float:left\">When</span><span style=\"float:right\">Today 10:00</span></div><div><span style=\"display:block\">A</span><span style=\"display:block\">B</span></div>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(blockTexts(prepared), ["When\u{2003}\u{2003}Today 10:00", "A", "B"])
    }

    func testContainerWithZeroFontSizeIsStillShown() throws {
        let html = "<div style=\"font-size:0px\"><table><tr><td style=\"font-size:16px\">Column text</td></tr></table></div>"
        XCTAssertEqual(blockTexts(try MailHTMLPreparer.prepare(plain: nil, html: html)), ["Column text"])
    }

    func testTrackingAddressTextIsShortened() throws {
        let long = "https://click.example.net/track/" + String(repeating: "a1b2", count: 20)
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: "<p><a href=\"\(long)\">\(long)</a></p>")
        let shown = blockTexts(prepared)[0]
        XCTAssertTrue(shown.hasPrefix("click.example.net/track/a1b2"))
        XCTAssertLessThanOrEqual(shown.count, 37)
        XCTAssertEqual(prepared.text.blocks[0].runs.first?.link?.absoluteString, long)
    }

    private func pictures(_ prepared: MailPreparedBody) -> [MailPicture] {
        prepared.text.blocks.compactMap { if case .picture(let picture) = $0.kind { return picture }; return nil }
    }

    func testPicturesStayInReadingOrderWithSizeAltAndLink() throws {
        let html = "<p>Before <img src=\"https://img.example.com/a.png\" width=\"600\" height=\"300\" alt=\"Chart\"> after</p>"
            + "<p><a href=\"https://example.com/go\"><img src=\"https://img.example.com/b.png\" style=\"width: 320px; height:80px\" alt=\"\"></a></p>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(prepared.text.blocks.map(\.kind).map { if case .picture = $0 { return "pic" }; return "text" }, ["text", "pic", "text", "pic"])
        XCTAssertEqual(blockTexts(prepared).filter { !$0.isEmpty }, ["Before", "after"])
        let found = pictures(prepared)
        XCTAssertEqual(found[0], MailPicture(source: .remote(URL(string: "https://img.example.com/a.png")!), width: 600, height: 300, alt: "Chart", link: nil))
        XCTAssertEqual(found[1].width, 320)
        XCTAssertEqual(found[1].height, 80)
        XCTAssertEqual(found[1].link?.absoluteString, "https://example.com/go")
    }

    func testTrackersSpacersAndIconsAreNotPictures() throws {
        let html = "<img src=\"https://t.example.com/x.gif\" width=\"1\" height=\"1\">"
            + "<img src=\"https://t.example.com/y.gif\" style=\"width:2px;height:2px\">"
            + "<img src=\"https://t.example.com/z.png\" style=\"display:none\" width=\"300\" height=\"100\">"
            + "<img src=\"https://t.example.com/wf/open?upn=abc\">"
            + "<img src=\"https://t.example.com/spacer.gif\">"
            + "<img src=\"https://t.example.com/line.png\" width=\"600\" height=\"2\">"
            + "<img src=\"https://t.example.com/icon.png\" width=\"24\" height=\"24\" alt=\"Follow us\">"
            + "<img src=\"data:image/png;base64,AAAA\" width=\"200\" height=\"100\">"
            + "<img src=\"/relative.png\" width=\"200\" height=\"100\">"
            + "<p>Text</p>"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(pictures(prepared), [])
        XCTAssertEqual(blockTexts(prepared), ["Text"])
    }

    func testMessagePartsAreCidPictures() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: "<p><img src=\"cid:part-1@example\" width=\"200\" height=\"100\" alt=\"Photo\"></p>")
        XCTAssertEqual(pictures(prepared).first?.source, .cid("part-1@example"))
    }

    func testQuotedAndFinePrintPicturesAreDropped() throws {
        let html = "<img src=\"https://img.example.com/logo.png\" width=\"120\" height=\"40\" alt=\"Sender\"><p>Hello</p><p>Body</p>"
            + "<img src=\"https://img.example.com/hero.png\" width=\"600\" height=\"300\">"
            + "<blockquote><img src=\"https://img.example.com/sig.png\" width=\"100\" height=\"50\">Old</blockquote>"
            + "<p>Closing words</p><p>Click to unsubscribe</p><img src=\"https://img.example.com/badge.png\" width=\"140\" height=\"40\" alt=\"App\">"
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(pictures(prepared).map(\.alt), ["Sender", ""])
    }

    func testRepeatedAndExcessPicturesAreLimited() throws {
        let same = String(repeating: "<img src=\"https://img.example.com/a.png\" width=\"200\" height=\"100\">", count: 3)
        XCTAssertEqual(pictures(try MailHTMLPreparer.prepare(plain: nil, html: same + "<p>x</p>")).count, 1)
        let many = (0..<60).map { "<p>t\($0)</p><img src=\"https://img.example.com/\($0).png\" width=\"200\" height=\"100\">" }.joined()
        XCTAssertEqual(pictures(try MailHTMLPreparer.prepare(plain: nil, html: many)).count, MailHTMLPreparer.maximumPictures)
    }

    func testListsKeepNumbersAndDepth() throws {
        let html = "<ol start=\"3\"><li>Three<ul><li>Inner</li></ul></li><li>Four</li></ol><ul><li>Dot</li></ul>"
        let kinds = try MailHTMLPreparer.prepare(plain: nil, html: html).text.blocks.map(\.kind)
        XCTAssertEqual(kinds, [.item(ordered: true, depth: 0, number: 3), .item(ordered: false, depth: 1, number: nil),
                               .item(ordered: true, depth: 0, number: 4), .item(ordered: false, depth: 0, number: nil)])
    }

    func testReplyQuotesFromEveryClientAreQuotes() throws {
        let gmail = "<div>Thanks!</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">On Tue, Ann wrote:<br></div><blockquote class=\"gmail_quote\">Original</blockquote></div>"
        let apple = "<div>Yes</div><div>On Nov 3, 2026, at 9:00, Ann &lt;ann@example.com&gt; wrote:</div><blockquote type=\"cite\">Original</blockquote>"
        let outlook = "<div>Fine</div><hr><div id=\"divRplyFwdMsg\"><b>From:</b> Ann<br><b>Sent:</b> Monday</div><div>Original body</div>"
        for html in [gmail, apple, outlook] {
            let blocks = try MailHTMLPreparer.prepare(plain: nil, html: html).text.blocks
            XCTAssertEqual(blocks.first?.kind, .paragraph)
            XCTAssertTrue(blocks.dropFirst().contains { if case .quote = $0.kind { return true }; return false })
            XCTAssertFalse(blocks.dropFirst().contains { $0.kind == .paragraph }, html)
        }
    }

    func testQuoteBeforeSignaturePictureCanFold() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html:
            "<p>Reply</p><blockquote><p>Earlier</p></blockquote><img src='cid:signature' width='200' height='100'>")
        XCTAssertEqual(prepared.quoteStartsAt, 1)
        XCTAssertEqual(pictures(prepared).count, 1)
    }

    func testListsHeadingsPreAndRulesInsideBlockquoteStayContiguousQuotes() throws {
        let html = """
        <p>Latest reply</p>
        <blockquote>
          <p>On Mon, Noor wrote:</p>
          <h3>Next steps</h3>
          <ul><li>First item</li><li>Second item</li></ul>
          <ol><li>Numbered item</li></ol>
          <pre>code line</pre>
          <hr>
          <p>Closing quoted line</p>
        </blockquote>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertEqual(prepared.quoteStartsAt, 1)
        let tail = prepared.text.blocks.dropFirst()
        XCTAssertTrue(tail.allSatisfy { if case .quote = $0.kind { return true }; return false })
        let texts = tail.map { $0.runs.map(\.text).joined() }
        XCTAssertTrue(texts.contains("• First item"))
        XCTAssertTrue(texts.contains("• Second item"))
        XCTAssertTrue(texts.contains("1. Numbered item"))
        XCTAssertTrue(texts.contains("Closing quoted line"))
    }

    func testTrailingSignatureAndConfidentialityNoticeAfterQuoteStillFold() throws {
        let dashSignature = """
        <p>Thanks, sounds good.</p>
        <blockquote><p>On Mon, Noor wrote:</p><p>Can we meet Tuesday?</p></blockquote>
        <p>--</p><p>Sam Lee | Operations</p><p>+1 555-0100</p><p>plan.example</p>
        """
        let gmailSignature = """
        <p>Count me in.</p>
        <blockquote><p>Earlier message</p></blockquote>
        <div class="gmail_signature">Best,<br>Sam</div>
        """
        let exchangeNotice = """
        <p>Approved.</p>
        <blockquote><p>On Mon, Noor wrote:</p><p>Please confirm.</p></blockquote>
        <div><p><b>Confidentiality Notice:</b></p><p>This email is confidential and intended solely for the recipient.</p></div>
        """
        for html in [dashSignature, gmailSignature, exchangeNotice] {
            let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
            XCTAssertEqual(prepared.quoteStartsAt, 1, html)
        }
    }

    func testInlineReplyAfterQuoteIsNotCollapsed() throws {
        let inlineReply = """
        <p>See my answer below:</p>
        <blockquote><p>Can you review the proposal?</p></blockquote>
        <p>Yes, looks great! Let us discuss on Friday.</p>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: inlineReply)
        XCTAssertNil(prepared.quoteStartsAt)
    }

    func testMailReplyRulesQuoteEmitsContiguousQuoteBlocks() throws {
        let person = MailPerson(name: "Noor Haddad", address: "noor@plan.example", isMe: false, isKnown: true, fromTheirMail: false)
        let message = MailMessage(
            id: MailMessageID(account: "me@plan.example", message: "m1"),
            from: person, to: [], cc: [], bcc: [], replyTo: [], deliveredTo: nil, listName: nil,
            date: Date(timeIntervalSince1970: 1_700_000_000), isUnread: false, isMine: false,
            firstLine: "Hi", body: .text, attachments: [])
        let original = MailText(blocks: [
            MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "Morning,")]),
            MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil), runs: [MailTextRun(text: "Agenda item")]),
            MailTextBlock(kind: .quote(depth: 1), runs: [MailTextRun(text: "Prior message")]),
        ])
        let part = MailReplyRules.quote(message: message, body: .text(original, quoteStartsAt: 2, notices: []),
                                        subject: "Plan", forward: false)
        guard case .text(let quoted, let quoteStartsAt, _) = part.body else {
            return XCTFail("Expected text body")
        }
        XCTAssertEqual(quoteStartsAt, 0)
        XCTAssertEqual(quoted.blocks.map(\.kind), [.quote(depth: 1), .quote(depth: 1), .quote(depth: 1), .quote(depth: 2)])
        XCTAssertEqual(quoted.blocks[2].runs.map(\.text).joined(), "• Agenda item")
    }

    func testSingleCellWrappersKeepReceiptLabelAndValueTogether() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html:
            "<table><tr><td></td><td><table><tr><td><span>Total</span></td></tr></table></td>"
            + "<td></td><td><table><tr><td><span>$25.00</span></td></tr></table></td><td></td></tr></table>")
        XCTAssertEqual(prepared.text.blocks.map { $0.runs.map(\.text).joined() }, ["Total\u{2003}\u{2003}$25.00"])
    }

    func testSingleRowTableBulletUsesOneNativeMarker() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html:
            "<table><tr><td><p>•</p></td><td><div>Checklist <a href='https://example.com'>entry</a></div></td></tr></table>")
        XCTAssertEqual(prepared.text.blocks.map(\.kind), [.item(ordered: false, depth: 0, number: nil)])
        XCTAssertEqual(prepared.text.blocks.first?.runs.map(\.text).joined(), "Checklist entry")
        XCTAssertEqual(prepared.text.blocks.first?.runs.last?.link, URL(string: "https://example.com"))
    }

    func testPreparedBodyRecordsWhereTheQuoteStarts() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: "<p>New</p><p>More</p><blockquote>Old</blockquote>")
        XCTAssertEqual(prepared.quoteStartsAt, 2)
        let none = try MailHTMLPreparer.prepare(plain: nil, html: "<p>New</p>")
        XCTAssertNil(none.quoteStartsAt)
    }

    func testDocumentHeadNeverReachesTheText() throws {
        let document = "<!DOCTYPE html><html><head><title>Subject line</title><style>p{color:red}</style><meta charset=utf-8>"
            + "<base href='https://example.com'><link rel=stylesheet href=x.css></head><body><p>Hello <b>there</b></p><p>Bye</p></body></html>"
        let loose = "<title>Subject line</title><style>p{}</style><p>Hello <b>there</b></p><p>Bye</p>"
        for html in [document, loose] {
            let blocks = try MailHTMLPreparer.prepare(plain: nil, html: html).text.blocks
            XCTAssertEqual(blocks.map { $0.runs.map(\.text).joined() }, ["Hello there", "Bye"], html)
        }
    }

    func testPreparationCostForGeneratedHTML() throws {
        let budget = CostBudget(self)
        var samples: [[String: Any]] = []
        let block = "<p>Message text with <b>emphasis</b> and <a href='https://example.com'>a link</a>.</p>"
        for size in [63 * 1024, 261 * 1024] {
            for iteration in 0..<8 {
                let html = "<h2>Message \(iteration)</h2>" + String(repeating: block, count: size / block.utf8.count)
                let start = DispatchTime.now().uptimeNanoseconds
                var phases: [String: Double] = [:]
                let result = try MailHTMLPreparer.prepare(plain: nil, html: html) { phases[$0] = $1 }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                XCTAssertFalse(result.text.blocks.isEmpty)
                samples.append(["inputBytes": html.utf8.count, "iteration": iteration, "milliseconds": elapsed, "phases": phases])
                budget.expect(elapsed, below: 100, orEqual: true, "Background preparation exceeded the component guardrail")
            }
        }
        let data = try JSONSerialization.data(withJSONObject: ["samples": samples,
            "scope": "Generated HTML parse, clean, serialization and native text; not newsletters, UI or body-store timing"], options: [.prettyPrinted, .sortedKeys])
        if let path = ProcessInfo.processInfo.environment["MAIL_HTML_BENCHMARK_OUTPUT"] {
            try data.write(to: URL(filePath: path))
        } else {
            let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            attachment.lifetime = .keepAlways; add(attachment)
        }
        try budget.finish()
    }

    func testWholeBlockTrackedCardProseUnlinksWhenShortTitleOnSameHostIsNearby() throws {
        let html = """
        <p><a href="https://track.plan.example/r/111?id=title"><b>Weekend Schedule Overview</b></a></p>
        <p><a href="https://track.plan.example/r/222?id=sub"><i>Two hours across three sessions starting Friday</i></a></p>
        <p><a href="https://track.plan.example/r/333?id=body">This long multi-sentence summary paragraph is wrapped completely inside its own per-block tracking link rather than sharing the title href, and should still read as normal plain prose rather than a wall of blue underlined text.</a></p>
        <p>Inline <a href="https://track.plan.example/r/444?id=inline">phrase links that span twenty-four characters</a> stay underlined inside mixed prose.</p>
        <p><a href="https://other.plan.example/standalone">This standalone long link has no nearby short title on its host so it remains clickable for the reader.</a></p>
        <p><a href="https://track.plan.example/r/555?id=btn1"><b>Open Weekly Plan</b></a></p>
        <p><a href="https://track.plan.example/r/666?id=btn2"><b>Review Pending Tasks</b></a></p>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let blocks = prepared.text.blocks
        XCTAssertEqual(blocks.count, 7)
        XCTAssertNotNil(blocks[0].runs.first?.link, "Title stays linked")
        XCTAssertNil(blocks[1].runs.first?.link, "Tracked italic subtitle after bold title is unlinked")
        XCTAssertNil(blocks[2].runs.first?.link, "Tracked long description near short title is unlinked")
        XCTAssertEqual(blocks[3].runs.filter { $0.link != nil }.count, 1, "Inline mixed-prose link stays linked")
        XCTAssertNotNil(blocks[4].runs.first?.link, "Standalone long link without nearby title stays linked")
        XCTAssertNotNil(blocks[5].runs.first?.link)
        XCTAssertNotNil(blocks[6].runs.first?.link, "Consecutive short action titles stay linked")
    }

    func testLinkedMetricCardSeriesCompactsIntoLabeledBulletItems() throws {
        let html = """
        <p>Weekly metrics</p>
        <div><a href="https://metrics.plan.example/sessions">Total sessions</a></div>
        <div><a href="https://metrics.plan.example/sessions">14</a></div>
        <div><a href="https://metrics.plan.example/sessions">-12.5%</a></div>
        <div><a href="https://metrics.plan.example/errors">Client errors</a></div>
        <div><a href="https://metrics.plan.example/errors">0%</a><a href="https://metrics.plan.example/errors"> of sessions</a></div>
        <div><a href="https://metrics.plan.example/errors">+0%</a></div>
        <p>Notes</p>
        <p><a href="https://metrics.plan.example/open">View full dashboard</a></p>
        <p><a href="https://metrics.plan.example/open">2026</a></p>
        <p>Click to unsubscribe</p>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let items = prepared.text.blocks.filter { if case .item = $0.kind { return true }; return false }
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].runs.map(\.text).joined(), "Total sessions\u{2003}\u{2003}14\u{2003}-12.5%")
        XCTAssertEqual(items[0].runs.filter { $0.link != nil }.map(\.text), ["Total sessions"])
        XCTAssertEqual(items[1].runs.map(\.text).joined(), "Client errors\u{2003}\u{2003}0% of sessions\u{2003}+0%")
        XCTAssertEqual(items[1].runs.filter { $0.link != nil }.map(\.text), ["Client errors"])
        XCTAssertTrue(prepared.text.blocks.contains { $0.runs.map(\.text).joined() == "View full dashboard" })
    }

    func testSmallUnlinkedRemoteIconsAndFooterBadgeStripAreOmittedWhileCidRemains() throws {
        let html = """
        <p><img src="https://img.example.com/small-logo.png" width="64" height="36" alt="Small Chrome Logo"></p>
        <p>Main article summary paragraph for the reader.</p>
        <p>Additional context paragraph for the reader.</p>
        <p><img src="cid:content-photo@plan.example" width="50" height="34" alt="Inline CID Photo"></p>
        <p><img src="https://img.example.com/banner.png" width="320" height="80" alt="Feature Banner"></p>
        <p>Stay connected</p>
        <p><a href="https://social.example/1"><img src="https://img.example.com/s1.png" width="120" height="38" alt="social"></a></p>
        <p><a href="https://social.example/2"><img src="https://img.example.com/s2.png" width="120" height="38" alt="social"></a></p>
        <p><a href="https://social.example/3"><img src="https://img.example.com/s3.png" width="120" height="38" alt="social"></a></p>
        <p>You are subscribed to weekly updates. <a href="https://plan.example/unsub">Unsubscribe</a></p>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let keptPictures = pictures(prepared)
        XCTAssertEqual(keptPictures.map(\.alt), ["Inline CID Photo", "Feature Banner"])
        XCTAssertFalse(blockTexts(prepared).contains("Small Chrome Logo"))
        XCTAssertEqual(prepared.text.blocks.last?.kind, .fineprint)
        XCTAssertEqual(prepared.text.blocks.dropLast().last?.kind, .fineprint, "Social prompt above stripped footer badges joins fineprint")
    }

    func testBackgroundImageCellsWithVisibleForegroundTextStayNativeWhileImageOnlyCellsStayDesigned() throws {
        let plainTextCell = """
        <table><tr><td style="background-image:url('https://cdn.plan.example/backdrop.png')">
        <h2>Quarterly update from Noor Haddad</h2>
        <p>Write to noor@plan.example for notes.</p>
        </td></tr></table>
        """
        let spacerGridCell = """
        <table><tr><td style="background-image:url('https://cdn.plan.example/grid.png')">
        <img src="https://cdn.plan.example/s.gif" width="1" height="1" alt="">
        <p>Schedule confirmed for Thursday afternoon.</p>
        </td></tr></table>
        """
        let nativePictureCell = """
        <table><tr><td style="background-image:url('https://cdn.plan.example/wrap.png')">
        <img src="https://cdn.plan.example/hero.jpg" width="420" height="200" alt="Schedule cover">
        <p>Session summary from Noor Haddad.</p>
        </td></tr></table>
        """
        for html in [plainTextCell, spacerGridCell, nativePictureCell] {
            let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
            XCTAssertFalse(prepared.prefersOriginal == true, html)
        }

        let imageOnlyCell = """
        <table><tr><td style="background-image:url('https://cdn.plan.example/banner.png')">
        <span style="display:none">Hidden preheader</span>
        <p>&nbsp;</p>
        </td></tr></table>
        """
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: imageOnlyCell).prefersOriginal, true)
    }

    func testStackedSectionTableWithColgroupAndUnitRowspanStaysNativeWhileMultiColumnOrSpanningDoesNot() throws {
        let stacked = """
        <table style="border:1px solid #d0d7de">
        <colgroup><col style="width:100%"></colgroup>
        <thead><tr><th rowspan="1">Weekly brief</th></tr></thead>
        <tbody><tr><td rowspan="1"><p>Noor Haddad shared the agenda at noor@plan.example.</p></td></tr></tbody>
        </table>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: stacked)
        XCTAssertFalse(prepared.prefersOriginal == true)
        XCTAssertTrue(text(prepared).contains("Weekly brief"))
        XCTAssertTrue(text(prepared).contains("Noor Haddad shared the agenda"))

        let spanning = """
        <table style="border:1px solid #d0d7de">
        <tr><th>Summary</th></tr>
        <tr><td rowspan="2"><p>Spans multiple rows</p></td></tr>
        </table>
        """
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: spanning).prefersOriginal, true)

        let irregularMultiColumn = """
        <table style="border:1px solid #d0d7de">
        <tr><th>Summary</th></tr>
        <tr><td>Area</td><td>Noor Haddad</td></tr>
        </table>
        """
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: irregularMultiColumn).prefersOriginal, true)
    }

    func testOutlookDesktopBorderTopReplyDividerSplitsQuotedHistoryAndKeepsNative() throws {
        let html = """
        <div>
        <p class="MsoNormal">Thanks, we can proceed next week.</p>
        <div>
        <div style="border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0in 0in 0in">
        <p class="MsoNormal"><b>From:</b> Noor Haddad &lt;noor@plan.example&gt;<br>
        <b>Sent:</b> Thursday, December 10, 2026 9:13 AM<br>
        <b>To:</b> Alex Rivera &lt;alex@plan.example&gt;<br>
        <b>Subject:</b> RE: Schedule check</p>
        </div>
        </div>
        <p class="MsoNormal">Earlier message body from the thread.</p>
        <div style="border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0in 0in 0in">
        <p class="MsoNormal"><b>From:</b> Alex Rivera &lt;alex@plan.example&gt;<br>
        <b>Sent:</b> Wednesday, December 9, 2026 9:20 PM<br>
        <b>To:</b> Noor Haddad &lt;noor@plan.example&gt;<br>
        <b>Subject:</b> Schedule check</p>
        </div>
        <p class="MsoNormal">Initial question in the thread.</p>
        </div>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertFalse(prepared.prefersOriginal == true)
        XCTAssertEqual(prepared.quoteStartsAt, 1)
        let blocks = prepared.text.blocks
        XCTAssertEqual(blocks.first?.kind, .paragraph)
        XCTAssertTrue(blocks.dropFirst().allSatisfy {
            if case .quote = $0.kind { return true }
            return false
        })

        let leadingReply = """
        <div>
        <div style="border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0in 0in 0in">
        <p class="MsoNormal"><b>From:</b> Noor Haddad &lt;noor@plan.example&gt;<br>
        <b>Sent:</b> Thursday, December 10, 2026 9:13 AM<br>
        <b>To:</b> Alex Rivera &lt;alex@plan.example&gt;<br>
        <b>Subject:</b> Fwd: Schedule check</p>
        </div>
        <p class="MsoNormal">Forwarded message body with no authored preamble.</p>
        </div>
        """
        XCTAssertNil(try MailHTMLPreparer.prepare(plain: nil, html: leadingReply).quoteStartsAt)
    }

    func testQuotedSignatureTableDoesNotForceOriginalWhileAuthoredTableBeforeQuoteDoes() throws {
        let quotedSignature = """
        <div>
        <div>Hi Noor,</div>
        <div>All checks passed. Best regards, Team</div>
        <hr>
        <div id="divRplyFwdMsg" dir="ltr">
        <b>From:</b> Noor Haddad &lt;noor@plan.example&gt;<br>
        <b>Sent:</b> Friday, December 11, 2026 1:32 AM<br>
        <b>To:</b> Team &lt;team@plan.example&gt;<br>
        <b>Subject:</b> Re: Status
        </div>
        <div>
        <p>Thanks for the update.</p>
        <table><tr><td rowspan="6"><img src="https://cdn.plan.example/icon.png" width="24" height="24"></td><td>Team</td></tr><tr><td>Address</td></tr></table>
        </div>
        </div>
        """
        let native = try MailHTMLPreparer.prepare(plain: nil, html: quotedSignature)
        XCTAssertFalse(native.prefersOriginal == true)
        XCTAssertNotNil(native.quoteStartsAt)

        let authoredTableBeforeQuote = """
        <div>
        <p>Summary table:</p>
        <table style="border:1px solid #d0d7de">
        <tr><th>Summary</th></tr>
        <tr><td rowspan="2"><p>Spans multiple rows</p></td></tr>
        </table>
        <div id="divRplyFwdMsg"><b>From:</b> Noor Haddad &lt;noor@plan.example&gt;</div>
        <p>Earlier message.</p>
        </div>
        """
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: authoredTableBeforeQuote).prefersOriginal, true)

        let inlineQuoteBeforeAuthoredTable = """
        <div>
        <p>See below:</p>
        <blockquote><p>Quoted question</p></blockquote>
        <table style="border:1px solid #d0d7de">
        <tr><th>Summary</th></tr>
        <tr><td rowspan="2"><p>Authored spanning table</p></td></tr>
        </table>
        </div>
        """
        XCTAssertEqual(try MailHTMLPreparer.prepare(plain: nil, html: inlineQuoteBeforeAuthoredTable).prefersOriginal, true)
    }

    func testWrapperRowKPIsAndDataTablesRenderAsNativeItemsAndGridsWhileImageCardsStayLayout() throws {
        let html = """
        <table>
        <tr><td><div style="font-size:24px;font-weight:700">Weekly Report</div></td></tr>
        <tr><td><table><tr>
            <td><span style="font-weight:700">Active users</span></td>
            <td><span style="font-weight:700">New users</span></td>
            <td><span style="font-weight:700">Engagement</span></td>
            <td><span style="font-weight:700">Events</span></td>
        </tr></table></td></tr>
        <tr><td><table><tr>
            <td><table><tr><td>40.7K</td></tr><tr><td>57.1%</td></tr></table></td>
            <td><table><tr><td>40.5K</td></tr><tr><td>59.5%</td></tr></table></td>
            <td><table><tr><td>44s</td></tr><tr><td>2.5%</td></tr></table></td>
            <td><table><tr><td>196.1K</td></tr><tr><td>63.2%</td></tr></table></td>
        </tr></table></td></tr>
        <tr><td><div style="font-size:20px;font-weight:700">Page metrics</div></td></tr>
        <tr><td><table><tr>
            <td><span style="font-weight:700">Page</span></td>
            <td><span style="font-weight:700">Views</span></td>
            <td><span style="font-weight:700">Users</span></td>
            <td><span style="font-weight:700">Bounce</span></td>
        </tr></table></td></tr>
        <tr><td><table><tr><td>Guide</td><td>10,814</td><td>6,883</td><td>39.6%</td></tr></table></td></tr>
        <tr><td><table><tr><td>Calculator</td><td>6,801</td><td>4,482</td><td>42.4%</td></tr></table></td></tr>
        </table>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        XCTAssertFalse(prepared.prefersOriginal == true)
        let headings = prepared.text.blocks.filter { if case .heading = $0.kind { return true }; return false }
        XCTAssertEqual(headings.map { $0.runs.map(\.text).joined() }, ["Weekly Report", "Page metrics"])
        let items = prepared.text.blocks.filter { if case .item = $0.kind { return true }; return false }
        XCTAssertEqual(items.count, 4)
        XCTAssertTrue(items[0].runs.map(\.text).joined().contains("Active users"))
        XCTAssertTrue(items[0].runs.map(\.text).joined().contains("40.7K"))
        let grid = try XCTUnwrap(table(prepared))
        XCTAssertEqual(grid.rows.count, 3)
        XCTAssertEqual(grid.rows[0].map(\.header), [true, true, true, true])
        XCTAssertEqual(grid.rows[1].map { $0.runs.map(\.text).joined() }, ["Guide", "10,814", "6,883", "39.6%"])

        let photoGridControl = """
        <table>
        <tr><td><table><tr><td><img src="https://img.example/a.jpg" width="180" height="120" alt="Photo A"></td><td>Caption A</td></tr></table></td></tr>
        <tr><td><table><tr><td><img src="https://img.example/b.jpg" width="180" height="120" alt="Photo B"></td><td>Caption B</td></tr></table></td></tr>
        </table>
        """
        let control = try MailHTMLPreparer.prepare(plain: nil, html: photoGridControl)
        XCTAssertNil(table(control))
    }

    func testCardBordersEmitCleanRulesAndExactURLCardMetadataUnlinksWhileBoldCTAsStayLinked() throws {
        let html = """
        <div style="border-top:1px solid #ddd">
            <p><a href="https://plan.example/p/1" style="font-weight:700">Noor Haddad</a></p>
            <p><a href="https://plan.example/p/1">Principal Designer at Plan Studio</a></p>
            <p><a href="https://plan.example/p/1">9 mutual connections</a></p>
            <p><a href="https://plan.example/p/1" style="font-weight:700">Connect</a></p>
        </div>
        <div style="border-top:1px solid #ddd">
            <p><a href="https://plan.example/p/2" style="font-weight:700">Sam Rivera</a></p>
            <p><a href="https://plan.example/p/2">Systems Engineer</a></p>
            <p><a href="https://plan.example/p/2">4 mutual connections</a></p>
            <p><a href="https://plan.example/p/2" style="font-weight:700">Connect</a></p>
        </div>
        <div style="border:none"><p>Footer note</p></div>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let blocks = prepared.text.blocks
        XCTAssertNotEqual(blocks.first?.kind, .rule)
        XCTAssertNotEqual(blocks.last?.kind, .rule)
        XCTAssertTrue(blocks.contains { $0.kind == .rule })
        let byText = Dictionary(blocks.compactMap { block -> (String, URL?)? in
            let value = block.runs.map(\.text).joined()
            guard !value.isEmpty else { return nil }
            return (value, block.runs.first?.link)
        }, uniquingKeysWith: { _, latest in latest })
        XCTAssertEqual(byText["Noor Haddad"]??.absoluteString, "https://plan.example/p/1")
        XCTAssertNil(byText["Principal Designer at Plan Studio"] ?? nil)
        XCTAssertNil(byText["9 mutual connections"] ?? nil)
        XCTAssertEqual(byText["Connect"]??.absoluteString, "https://plan.example/p/2")
    }

    func testInlineBlockPillsSquareMonogramsAndPlainMojibakeAreHandledCleanly() throws {
        let html = """
        <table><tr>
            <td style="width:36px;height:36px;border-radius:18px;text-align:center">NH</td>
            <td>
                <p><span style="display:inline-block;padding:2px 6px;background:#eee">Rust</span><span style="display:inline-block;padding:2px 6px;background:#eee">Swift</span></p>
            </td>
        </tr></table>
        """
        let prepared = try MailHTMLPreparer.prepare(plain: nil, html: html)
        let shown = text(prepared)
        XCTAssertFalse(shown.contains("NH"))
        XCTAssertTrue(shown.contains("Rust · Swift"), shown)

        let plain = try MailHTMLPreparer.prepare(plain: "Noor\u{00E2}\u{20AC}\u{2122}s notes \u{00E2}\u{20AC}\u{201D} caf\u{00C3}\u{00A9}", html: nil)
        XCTAssertEqual(text(plain), "Noor\u{2019}s notes \u{2014} caf\u{00E9}")
    }
}
