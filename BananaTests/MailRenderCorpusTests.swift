import XCTest

final class MailRenderCorpusTests: XCTestCase {
    private struct Expect: Decodable {
        var formattedContains: [String]?
        var prefersOriginal: Bool?
        var quoteStartsAt: Int?
        var contains: [String]?
        var absent: [String]?
        var blocksAtMost: Int?
        var tables: Int?
        var itemsAtLeast: Int?
        var picturesAtMost: Int?
        var describedLinkedPicturesAtMost: Int?
        var blankLinksAtMost: Int?
    }

    private static let root = SourceTree.root

    private func cases(in folder: URL) -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return found.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("input.html").path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func testSyntheticCases() throws {
        let found = cases(in: Self.root.appendingPathComponent("tools/reports/mail-cases"))
        XCTAssertFalse(found.isEmpty, "the public cases are part of the tree")
        for folder in found { try check(folder) }
    }

    func testPrivateCorpusWhenPresent() throws {
        let found = cases(in: Self.root.appendingPathComponent("private/mail-render-corpus"))
        try XCTSkipIf(found.isEmpty, "no private corpus on this machine")
        for folder in found { try check(folder) }
    }

    private func check(_ folder: URL) throws {
        let name = folder.lastPathComponent
        let html = try String(contentsOf: folder.appendingPathComponent("input.html"), encoding: .utf8)
        let plain = try? String(contentsOf: folder.appendingPathComponent("input.txt"), encoding: .utf8)
        let prepared: MailPreparedBody
        do { prepared = try MailHTMLPreparer.prepare(plain: plain, html: html) }
        catch { return XCTFail("\(name): couldn't prepare (\(error))") }
        let baseline = folder.appendingPathComponent("baseline-native.json")
        if FileManager.default.fileExists(atPath: baseline.path) {
            let expected = try JSONDecoder().decode(MailPreparedBody.self, from: Data(contentsOf: baseline))
            XCTAssertTrue(prepared.text == expected.text, "\(name): native content, styles or links changed")
            XCTAssertEqual(prepared.quoteStartsAt, expected.quoteStartsAt, name)
            XCTAssertEqual(prepared.shownAsText, expected.shownAsText, name)
            XCTAssertEqual(prepared.prefersOriginal, expected.prefersOriginal, name)
        }
        let blocks = prepared.text.blocks.map { $0.runs.map(\.text).joined() }
        let shown = blocks.joined(separator: "\n")
        let out = Self.root.appendingPathComponent(".build/mail-render-out")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? shown.write(to: out.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)

        guard let data = try? Data(contentsOf: folder.appendingPathComponent("expect.json")) else { return }
        let expect = try JSONDecoder().decode(Expect.self, from: data)
        if let markers = expect.formattedContains {
            XCTAssertEqual(prepared.prefersOriginal, expect.prefersOriginal ?? true, "\(name): selects the expected reader")
            let fragment = try MailOriginalDocument.prepare(html)
            for marker in markers {
                XCTAssertTrue(fragment.contains(marker), "\(name): formatted HTML retains \(marker)")
            }
            let page = MailOriginalDocument.page(fragment, embedded: true)
            XCTAssertTrue(page.contains("img-src banana-mail-image:;"), "\(name): remote images require consent")
        } else if let prefersOriginal = expect.prefersOriginal {
            XCTAssertEqual(prepared.prefersOriginal, prefersOriginal, "\(name): selects the expected reader")
        }
        if let start = expect.quoteStartsAt { XCTAssertEqual(prepared.quoteStartsAt, start, "\(name): folds quoted history") }
        for text in expect.contains ?? [] { XCTAssertTrue(shown.contains(text), "\(name): shows \(text.debugDescription)") }
        for text in expect.absent ?? [] { XCTAssertFalse(shown.contains(text), "\(name): hides \(text.debugDescription)") }
        if let most = expect.blocksAtMost { XCTAssertLessThanOrEqual(blocks.count, most, "\(name): at most \(most) blocks") }
        let kinds = prepared.text.blocks.map(\.kind)
        let pictures = kinds.compactMap { if case .picture(let picture) = $0 { return picture }; return nil }
        if let tables = expect.tables {
            XCTAssertEqual(kinds.filter { if case .table = $0 { return true }; return false }.count, tables, "\(name): tables")
        }
        if let least = expect.itemsAtLeast {
            XCTAssertGreaterThanOrEqual(kinds.filter { if case .item = $0 { return true }; return false }.count, least, "\(name): list items")
        }
        if let most = expect.picturesAtMost { XCTAssertLessThanOrEqual(pictures.count, most, "\(name): pictures") }
        if let most = expect.describedLinkedPicturesAtMost {
            XCTAssertLessThanOrEqual(pictures.filter { $0.link != nil && !$0.alt.isEmpty }.count, most, "\(name): described linked pictures")
        }
        if let most = expect.blankLinksAtMost {
            let blank = prepared.text.blocks.flatMap(\.runs).filter { $0.link != nil && $0.text.allSatisfy(\.isWhitespace) }
            XCTAssertLessThanOrEqual(blank.count, most, "\(name): blank links")
        }
    }
}
