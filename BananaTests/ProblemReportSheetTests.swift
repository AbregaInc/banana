import XCTest

final class ProblemReportSheetTests: XCTestCase {
    private func text(_ path: String) throws -> String {
        let url = SourceTree.root.appending(path: path)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)), "the source tree is not on this machine")
        return try String(contentsOf: url, encoding: .utf8)
    }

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

    func testSendSaysWhatHappenedToTheReport() throws {
        let center = try text("Banana/Views/ProblemReports/ProblemReportCenter.swift")
        let start = try XCTUnwrap(center.range(of: "func send(_ draft: ProblemReportDraft) -> Bool"))
        let end = try XCTUnwrap(center.range(of: "func dismiss()", range: start.upperBound..<center.endIndex))
        let send = String(center[start.upperBound..<end.lowerBound])
        let saved = try XCTUnwrap(send.range(of: "let delivery = ProblemReporter.shared.send(report, preparing: parts)"))
        let closed = try XCTUnwrap(send.range(of: "dismiss()"))
        let sending = try XCTUnwrap(send.range(of: "ToastCenter.shared.notify(\"Sending report…\")"))
        let answered = try XCTUnwrap(send.range(of: "await delivery.value"))
        XCTAssertLessThan(saved.lowerBound, closed.lowerBound, "the sheet closes once the report is on disk")
        XCTAssertLessThan(sending.lowerBound, answered.lowerBound)
        XCTAssertTrue(send.contains("await self.present(delivery: result)"))
        XCTAssertTrue(send.contains("ToastCenter.shared.notify(result.toastMessage)"))
        XCTAssertTrue(send.contains("ToastCenter.shared.offerRetry(result.toastMessage)"))
        XCTAssertTrue(send.contains("ProblemReporter.shared.retry(id: id)"))

        let open = try XCTUnwrap(center.range(of: "private func openNow"))
        let opening = String(center[open.lowerBound..<start.lowerBound])
        XCTAssertTrue(opening.contains("ProblemReportPreparation.start("), "the slow parts are made while the person types")

        let sheet = try text("Banana/Views/ProblemReports/ProblemReportSheet.swift")
        XCTAssertEqual(sheet.components(separatedBy: "unsaved = !send(draft)").count - 1, 2, "both layouts")
        XCTAssertTrue(sheet.contains(".alert(\"Report Not Saved\", isPresented: $unsaved)"))
        XCTAssertTrue(sheet.contains("Button(\"Retry\")"))
        XCTAssertTrue(sheet.contains("} message: {"))
    }

    func testSettingsDiagnosticsShowsUnsentReportsOnlyWhenPresent() throws {
        let settings = try text("Banana/Views/SettingsView.swift")
        let start = try XCTUnwrap(settings.range(of: "private var diagnosticsSection"))
        let end = try XCTUnwrap(settings.range(of: "private var privacySection", range: start.upperBound..<settings.endIndex))
        let diagnostics = String(settings[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(diagnostics.contains("!problemReporter.pendingUserReports.isEmpty"))
        XCTAssertTrue(diagnostics.contains("PendingProblemReportsView()"))
        XCTAssertTrue(diagnostics.contains("settings.unsentReports"))
        XCTAssertTrue(settings.contains("settings.unsentReports.retry"))
        XCTAssertTrue(settings.contains("settings.unsentReports.delete"))
    }

    func testTheReportStillOpensWhenNoWindowIsInFront() throws {
        let center = try text("Banana/Views/ProblemReports/ProblemReportCenter.swift")
        XCTAssertTrue(center.contains("makeKeyAndOrderFront"), "with no window to attach to, the Mac report opens as a window of its own")
        XCTAssertFalse(center.contains("NSApp.windows.first(where: \\.isVisible) else { return }"),
                       "a silent return left Report a Problem doing nothing")
        XCTAssertFalse(center.contains("sheet.frame(width: 440)"), "the sheet sizes itself")
    }
}
