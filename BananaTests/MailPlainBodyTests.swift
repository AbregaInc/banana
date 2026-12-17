import XCTest

final class MailPlainBodyTests: XCTestCase {
    private let opening = "I'm Noor from Plan Example, which makes scheduling and booking tools for tutors and small teams. I liked your post \"How to Run Your Tutoring Week: A Complete Planning Guide\", especially the section \"Booking Links\"."
    private let request = "Would you be open to a simple blog-to-blog link swap? No money involved, just one link each way."
    private let firstItem = "You: in \"How to Run Your Tutoring Week: A Complete Planning Guide\", under \"Booking Links\", link \"a 30-day booking plan for small studios\" to our guide \"Booking Strategy for Small Studios: Your First 30 Days\": https://plan.example/blog/booking-strategy-small-studios"
    private let secondItem = "Us: in \"Pricing Lessons: Psychology-Backed Strategies\", under \"Set your rate in five steps\", link \"tutoring rates that hold up\" to your post \"Pricing Your Tutoring Sessions\": https://tutor.example/blog/pricing-tutoring-sessions"
    private let closing = "Happy to adjust anchors or placement if something else fits your readers better. If you're up for it, reply and I'll add the link this week."

    private func wrapped(_ paragraph: String, at width: Int, lead: String = "", continuation: String = "") -> [String] {
        var lines: [String] = []
        var current = lead
        for word in paragraph.split(separator: " ") {
            let prefix = lines.isEmpty ? lead : continuation
            if current.count > prefix.count, current.count + 1 + word.count > width {
                lines.append(current)
                current = continuation + word
            } else {
                current += (current.count > prefix.count ? " " : "") + word
            }
        }
        lines.append(current)
        return lines
    }

    private func letter(at width: Int, continuation: String = "") -> String {
        let parts: [[String]] = [
            ["Hi Planner team,"],
            wrapped(opening, at: width),
            wrapped(request, at: width),
            wrapped(firstItem, at: width, lead: "- ", continuation: continuation)
                + wrapped(secondItem, at: width, lead: "- ", continuation: continuation),
            wrapped(closing, at: width),
            ["Noor / plan.example"],
        ]
        return parts.map { $0.joined(separator: "\r\n") }.joined(separator: "\r\n\r\n") + "\r\n"
    }

    private func shown(_ blocks: [MailTextBlock]) -> [String] { blocks.map { $0.runs.map(\.text).joined() } }

    func testAParagraphWrappedBySenderReadsAsOneParagraphAtEveryCommonWidth() {
        for width in [64, 66, 70, 72, 76, 78, 90, 100] {
            for continuation in ["", "  "] {
                let blocks = MailPlainBody.blocks(letter(at: width, continuation: continuation))
                XCTAssertEqual(shown(blocks), ["Hi Planner team,", opening, request, firstItem, secondItem, closing, "Noor / plan.example"],
                               "wrapped at \(width) with continuation \(continuation.debugDescription)")
                XCTAssertEqual(blocks.map(\.kind), [.paragraph, .paragraph, .paragraph,
                                                    .item(ordered: false, depth: 0, number: nil), .item(ordered: false, depth: 0, number: nil),
                                                    .paragraph, .paragraph], "wrapped at \(width)")
            }
        }
    }

    func testPlainMailNoLongerReadsAsATypewriterBlock() throws {
        let prepared = try MailHTMLPreparer.prepare(plain: letter(at: 70), html: nil)
        XCTAssertFalse(prepared.text.blocks.contains { $0.kind == .preformatted })
        XCTAssertEqual(shown(prepared.text.blocks).first, "Hi Planner team,")
    }

    func testABodyPreparedForEditingKeepsTheWritersTextExactly() throws {
        for text in [letter(at: 72), "First line\n\nSecond line", "- one\n- two\n\n> quoted\n> history"] {
            let edited = try MailHTMLPreparer.prepare(plain: text, html: nil, preserveBlankLines: true).text
            XCTAssertEqual(shown(edited.blocks).joined(), text)
        }
        let read = try MailHTMLPreparer.prepare(plain: letter(at: 72), html: nil).text
        XCTAssertGreaterThan(read.blocks.count, 1, "reading still reflows")
    }

    func testShortLinesTheSenderBrokeOnPurposeStay() {
        let text = wrapped(closing, at: 72).joined(separator: "\n")
            + "\n\nThanks,\nNoor Haddad\nPlan Example\n+1 555 0100\n\nTalk soon\n- Noor"
        XCTAssertEqual(shown(MailPlainBody.blocks(text)), [closing, "Thanks,\nNoor Haddad\nPlan Example\n+1 555 0100", "Talk soon\n- Noor"])
    }

    func testColumnsKeepTheirAlignment() {
        let receipt = "Item            Qty   Price\nCoffee beans      2  $18.00\nFilters           1   $4.50"
        let text = wrapped(closing, at: 72).joined(separator: "\n") + "\n\n" + receipt
        let blocks = MailPlainBody.blocks(text)
        XCTAssertEqual(blocks.last?.kind, .preformatted)
        XCTAssertEqual(shown(blocks).last, receipt)
    }

    func testQuotedHistoryReflowsInsideItsQuote() {
        let quoted = wrapped(opening, at: 72).map { "> " + $0 } + [">"] + wrapped(request, at: 72).map { "> " + $0 }
        let text = (["Sounds good, let's do it.", "", "On Mon, Dec 14, 2026 at 9:02 AM Noor Haddad <noor@plan.example> wrote:"] + quoted)
            .joined(separator: "\n")
        let blocks = MailPlainBody.blocks(text)
        XCTAssertEqual(blocks.map(\.kind), [.paragraph, .paragraph, .quote(depth: 1), .quote(depth: 1)])
        XCTAssertEqual(shown(blocks).suffix(2), [opening, request])
    }

    func testForwardedHeadersKeepOneFieldPerLine() {
        let header = ["---------- Forwarded message ---------", "From: Noor Haddad <noor@plan.example>",
                      "Date: Mon, Dec 14, 2026 at 9:02 AM", "Subject: Booking strategy for small studios and the link swap we discussed",
                      "To: Planner team <team@plan.example>"]
        let text = wrapped(closing, at: 72).joined(separator: "\n") + "\n\n" + header.joined(separator: "\n")
        XCTAssertEqual(shown(MailPlainBody.blocks(text)).last, header.joined(separator: "\n"))
    }

    func testLabelledLinesLinksAndRulesStayOnTheirOwnLines() {
        let footer = ["The studio plan includes unlimited bookings, reminders and waitlists,", "Price: $18.00 a month",
                      "Your booking guide is ready to download from the link below, with notes",
                      "https://plan.example/guides/booking-strategy-for-small-studios-2026",
                      "https://plan.example/guides/pricing-for-tutors",
                      "Unsubscribe: https://plan.example/unsubscribe/7f3a9c", "https://plan.example/terms",
                      "------------------------------"]
        let text = wrapped(closing, at: 72).joined(separator: "\n") + "\n\n" + footer.joined(separator: "\n")
        XCTAssertEqual(shown(MailPlainBody.blocks(text)), [closing, ([footer[0], footer[1], footer[2] + " " + footer[3]]
                                                                    + footer[4...]).joined(separator: "\n")])
    }

    func testQuotedColumnsKeepTheirLines() {
        let log = ["2026-12-14 09:02:11   booking.created      studio-7   noor@plan.example",
                   "2026-12-14 09:02:15   reminder.scheduled   studio-7   noor@plan.example",
                   "2026-12-14 09:03:40   reminder.sent        studio-7   noor@plan.example"]
        let text = "Here is what the log showed:\n\n" + log.map { "> " + $0 }.joined(separator: "\n")
        let blocks = MailPlainBody.blocks(text)
        XCTAssertEqual(blocks.last?.kind, .quote(depth: 1))
        XCTAssertEqual(shown(blocks).last, log.joined(separator: "\n"))
    }

    func testLongUnwrappedLinesAreNotJoinedToWhatFollows() {
        let long = String(repeating: opening + " ", count: 2).trimmingCharacters(in: .whitespaces)
        let text = long + "\nThanks,\nNoor"
        XCTAssertEqual(shown(MailPlainBody.blocks(text)), [long + "\nThanks,\nNoor"])
    }

    func testNarrowMessagesAreLeftAsWritten() {
        let text = "Hi,\nthe room is booked for Tuesday\nand the projector works now.\nSee you there"
        XCTAssertEqual(shown(MailPlainBody.blocks(text)), [text])
    }

    func testAnEmptyBodyStillHasOneBlock() {
        XCTAssertEqual(shown(MailPlainBody.blocks("")), [""])
        XCTAssertEqual(shown(MailPlainBody.blocks("\r\n \r\n")), [""])
    }

    func testTheLargestBodyIsReflowedWithinItsBudget() throws {
        let paragraph = wrapped(opening + " " + closing, at: 72).joined(separator: "\r\n")
        var body = ""
        while body.utf8.count < MailHTMLPreparer.maximumBytes { body += paragraph + "\r\n\r\n> " + request + "\r\n\r\n" }
        let started = DispatchTime.now().uptimeNanoseconds
        let blocks = MailPlainBody.blocks(body)
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
        XCTAssertEqual(blocks.first.map { $0.runs.map(\.text).joined() }, opening + " " + closing)
        let budget = CostBudget(self)
        budget.expect(milliseconds, below: 400, "reflowing a 2 MB plain body")
        try budget.finish()
    }

    func testPrivatePlainReplayKeepsEveryWordWhenPresent() throws {
        let input = SourceTree.root.appendingPathComponent("private/mail-review/plain-replay/input")
        let found = ((try? FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        try XCTSkipIf(found.isEmpty, "no private plain-text replay on this machine")
        let out = SourceTree.root.appendingPathComponent("private/mail-review/plain-replay/after")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        func words(_ text: String) -> [Substring] {
            text.split(whereSeparator: \.isWhitespace).filter { word in
                !word.allSatisfy { ">-*\u{2022}".contains($0) } && MailHTMLPreparer.listMarker(String(word))?.length != word.unicodeScalars.count
            }
        }
        for file in found {
            let text = try String(contentsOf: file, encoding: .utf8)
            let blocks = MailPlainBody.blocks(text)
            let shown = blocks.map { block in
                let words = block.runs.map(\.text).joined()
                switch block.kind {
                case .paragraph: return words
                case .preformatted: return "[pre]\n" + words
                case .quote(let depth): return "[quote \(depth)]\n" + words
                case .item(_, _, let number): return "[item \(number.map(String.init) ?? "-")] " + words
                default: return "[other] " + words
                }
            }.joined(separator: "\n\n")
            try shown.write(to: out.appendingPathComponent(file.lastPathComponent), atomically: true, encoding: .utf8)
            let quoteless = text.replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in line.drop { $0 == ">" || $0 == " " } }.joined(separator: "\n")
            XCTAssertEqual(words(blocks.map { $0.runs.map(\.text).joined() }.joined(separator: "\n")), words(quoteless), file.lastPathComponent)
        }
    }
}
