import XCTest

final class MailBodyRulesTests: XCTestCase {

    private func repositoryRoot() throws -> URL {
        let root = SourceTree.root
        try XCTSkipUnless(FileManager.default.fileExists(atPath: root.appending(path: "Banana/Model/Mail/MailContract.swift").path(percentEncoded: false)),
                          "the source tree is not on this machine")
        return root
    }

    private func mailUISources() throws -> [(name: String, text: String)] {
        let root = try repositoryRoot()
        var found: [(String, String)] = []
        for folder in ["Banana/Model/MailUI", "Banana/Views/Mail", "Banana/Model/Mail"] {
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(
                at: root.appending(path: folder), includingPropertiesForKeys: [.isRegularFileKey]))
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                found.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
            }
        }
        XCTAssertGreaterThan(found.count, 50)
        return found
    }

    private func code(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    func testNothingInMailConvertsHTMLThroughTheSystemsTextConversion() throws {
        let forbidden = [".documentType", "NSAttributedString.DocumentType", "NSHTMLTextDocumentType",
                         "NSAttributedString(data:", "NSAttributedString(html", "AttributedString(markdown",
                         "AttributedString(html"]
        for (name, text) in try mailUISources() {
            let body = code(text)
            for call in forbidden {
                XCTAssertFalse(body.contains(call), "\(name) uses \(call)")
            }
        }
    }

    func testNothingInMailOpensAFileInAnotherApp() throws {
        let forbidden = ["NSWorkspace.shared.open", "NSWorkspace.shared.openFile", "NSWorkspace.shared.activateFileViewer",
                         "UIApplication.shared.open", "UIDocumentInteractionController", "openInPlace"]
        for (name, text) in try mailUISources() {
            let body = code(text)
            for call in forbidden {
                XCTAssertFalse(body.contains(call), "\(name) uses \(call)")
            }
            if body.contains("openURL") {
                XCTAssertTrue(body.contains("MailBodyHTML.safeLink(") || body.contains("LinkPolicy.allowed(")
                                || body.contains("LinkPolicy.whatsAppChat("),
                              "\(name) opens a URL that safeLink has not passed")
            }
        }
        for url in ["file:///private/var/mobile/Mail/a.pdf", "FILE:///tmp/a", "data:text/html,a", "javascript:alert(1)",
                    "x-apple-reminderkit://a", "shortcuts://run-shortcut?name=a"] {
            XCTAssertNil(MailBodyHTML.safeLink(URL(string: url)), url)
            XCTAssertNil(LinkPolicy.allowed(URL(string: url)), url)
        }
    }

    func testOnlyAPlainPhoneChatOpensWhatsApp() {
        let chat = URL(string: "whatsapp://send?phone=15550100123")
        XCTAssertEqual(LinkPolicy.whatsAppChat(chat), chat)
        XCTAssertNil(LinkPolicy.allowed(chat))
        for url in ["whatsapp://send?phone=", "whatsapp://send?phone=1555010012345678", "whatsapp://send?phone=1555&text=a",
                    "whatsapp://send?text=a", "whatsapp://chat?code=a", "https://send?phone=1555", "file:///tmp/a",
                    "shortcuts://run-shortcut?name=a"] {
            XCTAssertNil(LinkPolicy.whatsAppChat(URL(string: url)), url)
        }
        XCTAssertNil(LinkPolicy.whatsAppChat(nil))
    }

    private func attachmentPathArguments(_ source: String) -> [Substring] {
        let body = code(source)
        let join = #/\.(?:appendingPathComponent\s*\(|appending\s*\(\s*(?:path|component)\s*:)\s*/#
        return body.matches(of: join).map { match in
            body[match.range.upperBound...].prefix { !$0.isNewline }
        }
    }

    func testAttachmentPathInspectionFindsEveryJoinAcrossURLAPIs() {
        let source = """
        base.appendingPathComponent(name)
        base.appending(path: name).appending(component: other)
        base.appending(
            path: MailFileName.safe(name))
        """
        let arguments = attachmentPathArguments(source)
        XCTAssertEqual(arguments, ["name)", "name).appending(component: other)", "other)", "MailFileName.safe(name))"])
    }

    func testTheAttachmentCodeBuildsNoPathFromAStringASenderWrote() throws {
        let root = try repositoryRoot()
        for file in ["Banana/Model/MailUI/Pure/Testing/MailSampleFiles.swift", "Banana/Model/MailUI/Pure/MailIntake.swift"] {
            let text = try String(contentsOf: root.appending(path: file), encoding: .utf8)
            XCTAssertTrue(text.contains("MailFileName.safe("), file)
            let joins = attachmentPathArguments(text)
            XCTAssertFalse(joins.isEmpty, file)
            let allowed = ["UUID().uuidString", "launchID", "\"BananaMail", "\"draft-\"", "\"message-\"",
                           "MailFileName.safe(", "name)"]
            for argument in joins {
                XCTAssertTrue(allowed.contains { argument.hasPrefix($0) }, "\(file): \(argument)")
            }
        }
    }

    func testTheEditorIsTheSystemsAndNoTextViewIsWrappedByHand() throws {
        let root = try repositoryRoot()
        let area = try String(contentsOf: root.appending(path: "Banana/Views/Mail/MailComposerBodyArea.swift"), encoding: .utf8)
        XCTAssertTrue(area.contains("TextEditor(text: text, selection:"))
        XCTAssertTrue(area.contains("Binding(get: { model.rich }, set: { new in if new != model.rich { model.rich = new } })"))
        let composer: Set<String> = ["MailComposerView.swift", "MailComposerBodyArea.swift", "MailBodyFormatting.swift",
                                     "MailAttachmentChips.swift", "MailAttachmentIntake.swift", "MailComposerTools.swift"]
        let sources = try mailUISources().filter { composer.contains($0.name) }
        XCTAssertEqual(sources.count, composer.count)
        for (name, text) in sources {
            let body = code(text)
            let platformLines = body.components(separatedBy: .newlines).filter { line in
                ["UIViewRepresentable", "NSViewRepresentable", "UITextView", "NSTextView"].contains { line.contains($0) }
            }
            if name == "MailBodyFormatting.swift" {
                XCTAssertEqual(platformLines, [
                    "private typealias MailListEditorView = UITextView",
                    "private typealias MailListEditorView = NSTextView",
                    "extension MailListLayout: UIViewRepresentable {",
                    "extension MailListLayout: NSViewRepresentable {"
                ])
                XCTAssertTrue(body.contains("final class Anchor: MailLayoutView"))
                XCTAssertTrue(body.contains("func makeUIView(context: Context) -> Anchor { Anchor() }"))
                XCTAssertTrue(body.contains("func makeNSView(context: Context) -> Anchor { Anchor() }"))
                XCTAssertTrue(body.contains("container.exclusionPaths ="))
                for forbidden in [".delegate =", ".text =", ".string =", ".attributedText =", ".textStorage =",
                                  ".replaceCharacters(", ".selectedRange =", ".setAttributedString("] {
                    XCTAssertFalse(body.contains(forbidden), forbidden)
                }
            } else {
                XCTAssertTrue(platformLines.isEmpty, name)
            }
            XCTAssertNil(body.firstMatch(of: #/MailListEditorView\s*(?:\(|\.init|\.self)/#), name)
        }
    }
}
