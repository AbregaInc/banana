import XCTest

final class MailTextSegmentsTests: XCTestCase {
    private func para(_ text: String) -> MailTextBlock {
        MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: text, link: nil)])
    }

    private func quote(_ text: String, depth: Int = 1) -> MailTextBlock {
        MailTextBlock(kind: .quote(depth: depth), runs: [MailTextRun(text: text, link: nil)])
    }

    func testGroupsContiguousProseBlocksForCrossParagraphSelection() {
        let blocks: [MailTextBlock] = [
            MailTextBlock(kind: .heading(level: 1), runs: [MailTextRun(text: "Agenda", link: nil)]),
            para("First paragraph"),
            MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil), runs: [MailTextRun(text: "Item one", link: nil)]),
            MailTextBlock(kind: .preformatted, runs: [MailTextRun(text: "code()", link: nil)]),
            MailTextBlock(kind: .fineprint, runs: [MailTextRun(text: "Footer", link: nil)]),
        ]
        XCTAssertEqual(MailTextSegments.partition(blocks: blocks, hidden: nil), [.prose(0..<5)])
    }

    func testSplitsAroundNonProseAndQuoteFoldWhileKeepingTrailingTextSelectable() {
        let pic = MailPicture(source: .cid("logo"), width: 40, height: 40, alt: "Logo", link: nil)
        let blocks: [MailTextBlock] = [
            para("Intro"),
            MailTextBlock(kind: .picture(pic), runs: []),
            para("Call +1 555 0100"),
            quote("Previous reply line 1"),
            quote("Previous reply line 2"),
            MailTextBlock(kind: .rule, runs: []),
            para("Noor Haddad"),
        ]
        let segments = MailTextSegments.partition(blocks: blocks, hidden: 3..<5)
        XCTAssertEqual(segments, [
            .prose(0..<1),
            .nonProse(1),
            .prose(2..<3),
            .quoteFoldButton(3),
            .nonProse(5),
            .prose(6..<7),
        ])
    }

    func testBoundsLargeProseSegmentsForLazyVirtualization() {
        let blocks = (0..<130).map { para("Paragraph \($0)") }
        let segments = MailTextSegments.partition(blocks: blocks, hidden: nil, maxProseBlocks: 60)
        XCTAssertEqual(segments, [
            .prose(0..<60),
            .prose(60..<120),
            .prose(120..<130),
        ])
    }

    func testLocalBadgeFormatsWhenTimezoneDiffers() throws {
        let date = Date(timeIntervalSince1970: 1_764_586_800)
        let note = MailReaderTime.Note(end: 5, date: date, sourceZone: try XCTUnwrap(TimeZone(identifier: "UTC")))
        let eastern = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let badge = MailReaderTime.localBadge(for: note, zone: eastern, locale: Locale(identifier: "en_US_POSIX"))
        XCTAssertNotNil(badge)
        XCTAssertFalse(badge?.display.isEmpty ?? true)
        XCTAssertNil(MailReaderTime.localBadge(for: note, zone: note.sourceZone, locale: Locale(identifier: "en_US_POSIX")))
    }
}
