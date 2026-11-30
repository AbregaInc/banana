import XCTest

/// The Mac's Report a Problem sheet is a window of its own. A hand-built window sheet shows no
/// navigation bar and no toolbar, so a sheet that kept its title, Cancel and Send there drew a plain
/// grey row and no buttons: nothing said it was a text field, and nothing could send it. The Mac
/// layout carries its own title and buttons; these tests read the source because the window is the Mac's.
final class ProblemReportSheetTests: XCTestCase {
    private func text(_ path: String) throws -> String {
        let url = SourceTree.root.appendingPathComponent(path)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "the source tree is not on this machine")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The Mac layout: from `macSheet` to the `#endif` that closes its block.
    private func macSheet() throws -> String {
        let source = try text("Banana/Views/ProblemReports/ProblemReportSheet.swift")
        let start = try XCTUnwrap(source.range(of: "private var macSheet"), "the Mac layout is gone")
        let end = try XCTUnwrap(source.range(of: "#endif", range: start.upperBound..<source.endIndex))
        return String(source[start.lowerBound..<end.lowerBound])
    }

    func testTheMacSheetCarriesItsOwnCancelAndSend() throws {
        let mac = try macSheet()
        XCTAssertTrue(mac.contains("Button(\"Cancel\""), "no Cancel in the Mac layout")
        XCTAssertTrue(mac.contains("Button(\"Send\""), "no Send in the Mac layout")
        XCTAssertTrue(mac.contains(".keyboardShortcut(.cancelAction)"), "Escape should cancel")
        XCTAssertTrue(mac.contains(".keyboardShortcut(.defaultAction)"), "Return should send")
        XCTAssertTrue(mac.contains("Text(\"Report a Problem\")"), "a window sheet has no navigation title to carry the name")
    }

    func testTheMacSheetDoesNotDependOnABarAWindowSheetDoesNotShow() throws {
        let mac = try macSheet()
        for bar in ["NavigationStack", ".toolbar", ".navigationTitle", "ToolbarItem"] {
            XCTAssertFalse(mac.contains(bar), "\(bar) is not drawn in a hand-built window sheet")
        }
    }

    func testTheMacFieldIsPlainlyAFieldAndTakesTheCaret() throws {
        let mac = try macSheet()
        XCTAssertTrue(mac.contains(".textFieldStyle(.roundedBorder)"), "a bare grouped-form row reads as a label, not an input")
        XCTAssertTrue(mac.contains(".focused($noteFocused)"))
        XCTAssertTrue(mac.contains("noteFocused = true"), "the caret should be in the field when the sheet opens")
        XCTAssertTrue(mac.contains("report.note"))
    }

    func testTheMacSheetSizesItselfToItsContent() throws {
        let mac = try macSheet()
        XCTAssertTrue(mac.contains(".fixedSize(horizontal: false, vertical: true)"), "without it the window takes a form's height, which is too short")
        XCTAssertTrue(mac.contains(".frame(width: 440)"))
    }

    func testBothPlatformsShowTheSameRows() throws {
        let source = try text("Banana/Views/ProblemReports/ProblemReportSheet.swift")
        XCTAssertEqual(source.components(separatedBy: "attachmentRows").count - 1, 3, "defined once, used by the iPhone and the Mac layouts")
        for identifier in ["report.screenshot", "report.page", "report.cancel", "report.send", "report.note"] {
            XCTAssertTrue(source.contains(identifier), "\(identifier) is what the UI tests look for")
        }
    }

    func testTheIPhoneKeepsItsNavigationBar() throws {
        let source = try text("Banana/Views/ProblemReports/ProblemReportSheet.swift")
        let start = try XCTUnwrap(source.range(of: "private var iosSheet"))
        let ios = String(source[start.lowerBound...])
        XCTAssertTrue(ios.contains("NavigationStack"))
        XCTAssertTrue(ios.contains("ToolbarItem(placement: .confirmationAction)"))
    }

    func testTheReportStillOpensWhenNoWindowIsInFront() throws {
        let center = try text("Banana/Views/ProblemReports/ProblemReportCenter.swift")
        XCTAssertTrue(center.contains("makeKeyAndOrderFront"), "with no window to attach to, the Mac report opens as a window of its own")
        XCTAssertFalse(center.contains("NSApp.windows.first(where: \\.isVisible) else { return }"),
                       "a silent return left Report a Problem doing nothing")
        XCTAssertFalse(center.contains("sheet.frame(width: 440)"), "the sheet sizes itself")
    }
}
