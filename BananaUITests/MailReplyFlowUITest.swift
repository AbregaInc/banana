import XCTest

final class MailReplyFlowUITest: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(largeText: Bool = false, remembering: Bool = false) {
        app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--disable-icloud", "--dummy-health", "--no-problem-reports",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--no-hardware-keyboard", "--tab", "mail", remembering ? "--mail-fixtures" : "--mail-fresh",
                                isPad ? "--mail-cursor" : "--mail-open", "q3"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        }
        app.withoutSpaceSync()
        app.launch()
        let title = any(MailID.conversationTitle)
        if !title.waitForExistence(timeout: 10) { any(MailID.list + ".row.q3").tap() }
        XCTAssertTrue(title.waitForExistence(timeout: 30), app.debugDescription)
    }

    private func any(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private var replyControls: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mail.message.reply."))
    }

    private func keep(_ name: String) {
        let picture = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let folder = ProcessInfo.processInfo.environment["READING_SHOTS"] else { return }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? picture.pngRepresentation.write(to: url.appendingPathComponent((isPad ? "ipad-" : "") + name + ".png"))
    }

    private struct Ink {
        let darkest: [Int]
        let lightest: [Int]
        var contrast: Double { (Self.luminance(lightest) + 0.05) / (Self.luminance(darkest) + 0.05) }
        var darkestIsNeutral: Bool { (darkest.max() ?? 0) - (darkest.min() ?? 0) <= 24 }

        static func luminance(_ rgb: [Int]) -> Double {
            let linear = rgb.map { value -> Double in
                let share = Double(value) / 255
                return share <= 0.03928 ? share / 12.92 : pow((share + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
    }

    private func ink(of element: XCUIElement) throws -> Ink {
        let image = try XCTUnwrap(element.screenshot().image.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var darkest = [255, 255, 255], lightest = [0, 0, 0]
        for start in stride(from: 0, to: bytes.count, by: 4) {
            let pixel = [Int(bytes[start]), Int(bytes[start + 1]), Int(bytes[start + 2])]
            if Ink.luminance(pixel) < Ink.luminance(darkest) { darkest = pixel }
            if Ink.luminance(pixel) > Ink.luminance(lightest) { lightest = pixel }
        }
        return Ink(darkest: darkest, lightest: lightest)
    }

    private func keepsItsGlyphInside(_ element: XCUIElement) throws -> Bool {
        let image = try XCTUnwrap(element.screenshot().image.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var counts = [[Int]: Int]()
        for start in stride(from: 0, to: bytes.count, by: 4) {
            counts[[Int(bytes[start]), Int(bytes[start + 1]), Int(bytes[start + 2])], default: 0] += 1
        }
        let background = try XCTUnwrap(counts.max { $0.value < $1.value }?.key)
        let edges = Set([0, 1, image.width - 2, image.width - 1])
        for row in 0..<image.height {
            for column in edges {
                let start = (row * image.width + column) * 4
                let pixel = [Int(bytes[start]), Int(bytes[start + 1]), Int(bytes[start + 2])]
                let ratio = Ink(darkest: pixel, lightest: background).contrast
                if max(ratio, 1 / ratio) >= 1.3 { return false }
            }
        }
        return true
    }

    private func openReplyToTheNewestMessage() {
        let control = replyControls.firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
        control.tap()
        let item = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Reply", "shell.reply")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
        XCTAssertTrue(any(MailID.composerBody).waitForExistence(timeout: 10), app.debugDescription)
    }

    func testAReplyWithNothingWrittenCannotBeSentAndSendSaysItArchives() throws {
        launch()
        openReplyToTheNewestMessage()
        let send = any(MailID.send)
        let archive = any(MailID.archiveOnSend)
        XCTAssertTrue(send.waitForExistence(timeout: 5), app.debugDescription)
        keep("reply-compact-blank")
        XCTAssertFalse(send.isEnabled, "Send waits until something is written")
        let waiting = try ink(of: send)
        print("disabled send ink \(waiting.darkest) on \(waiting.lightest): \(waiting.contrast)")
        XCTAssertGreaterThanOrEqual(waiting.contrast, 4.5, "a Send that waits still reads")
        XCTAssertEqual(send.label, "Send and archive", "VoiceOver names what Send will do, and reads it as dimmed")
        XCTAssertEqual(archive.value as? String, "1", "the archive-on-send preference is kept as it was")
        let expand = any(MailID.composerExpand)
        if expand.exists && expand.isHittable {
            expand.tap()
            Thread.sleep(forTimeInterval: 1)
            keep("reply-expanded-blank")
            XCTAssertFalse(send.isEnabled, "a signature alone is not something to send")
        }
        let body = any(MailID.composerBody)
        body.tap()
        body.typeText("Thanks, I will look before eleven.")
        XCTAssertTrue(send.isEnabled, "Send is ready once there are words")
        XCTAssertEqual(send.label, "Send and archive", "Send names the archive it will do")
        keep("reply-typed-archiving")
        if archive.exists && archive.isHittable {
            archive.switches.firstMatch.exists ? archive.switches.firstMatch.tap() : archive.tap()
            XCTAssertEqual(archive.value as? String, "0")
            XCTAssertEqual(send.label, "Send", "with Archive off, Send only sends")
            keep("reply-typed-not-archiving")
            archive.switches.firstMatch.exists ? archive.switches.firstMatch.tap() : archive.tap()
            XCTAssertEqual(archive.value as? String, "1", "the preference is back as it was")
        }
    }

    func testTheReplyFieldSaysWhoItAnswersAndKeepsADraft() throws {
        try XCTSkipIf(isPad, "the iPad answers from the pane")
        launch()
        let field = app.buttons["shell.reply"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        keep("reply-field")
        XCTAssertEqual(field.label, "Reply all", "the field names the audience it opens")
        field.tap()
        XCTAssertTrue(any(MailID.composerBody).waitForExistence(timeout: 10), app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        keep("reply-field-open")
        let style = any(MailID.composerReplyStyle).label
        XCTAssertTrue(style.localizedCaseInsensitiveContains("all"), "the composer shows it answers everyone: \(style)")
        any(MailID.composerBody).typeText("Test draft")
        let answered = app.textViews.matching(NSPredicate(format: "label CONTAINS %@", "Good catch, Jane")).firstMatch
        let grip = answered.exists ? answered : any(MailID.conversationTitle)
        let from = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 420)))
        let marker = any(MailID.draftMarker)
        let folded = any(MailID.composerFolded)
        XCTAssertTrue(marker.waitForExistence(timeout: 5) || folded.exists, app.debugDescription)
        Thread.sleep(forTimeInterval: 1)
        keep("reply-field-draft-kept")
    }

    private func checkReplyTargets(largeText: Bool) throws {
        launch(largeText: largeText)
        let controls = replyControls
        XCTAssertTrue(controls.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        keep("reply-targets-" + (largeText ? "large" : "default"))
        let visible = controls.allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertFalse(visible.isEmpty)
        for control in visible {
            print("reply target \(control.identifier): \(control.frame.width.rounded()) x \(control.frame.height.rounded()) label \(control.label)")
            XCTAssertGreaterThanOrEqual((control.frame.width * 100).rounded() / 100, 44, control.identifier)
            XCTAssertGreaterThanOrEqual((control.frame.height * 100).rounded() / 100, 44, control.identifier)
            XCTAssertEqual(control.label, "Reply to this message")
        }
        guard let first = visible.first else { return }
        let senderLine = app.descendants(matching: .any).matching(identifier: "mail.sender." + String(first.identifier.dropFirst("mail.message.reply.".count))).firstMatch
        XCTAssertEqual(first.frame.midY, senderLine.frame.midY, accuracy: 2, "the reply control sits on the sender's line")
        let actions = app.descendants(matching: .any).matching(identifier: "mail.message.actions." + String(first.identifier.dropFirst("mail.message.reply.".count))).firstMatch
        let row = actions.descendants(matching: .button).allElementsBoundByIndex.filter(\.isHittable).sorted { $0.frame.minX < $1.frame.minX }
        for (left, right) in zip(row, row.dropFirst()) {
            XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX + 0.5, "\(left.identifier) and \(right.identifier) do not share touch area")
        }
        for control in row {
            print("action \(control.identifier) \(control.frame)")
            XCTAssertTrue(try keepsItsGlyphInside(control), "\(control.identifier) draws inside its own target")
        }
        let icon = try ink(of: first)
        print("reply icon ink \(icon.darkest)")
        XCTAssertTrue(icon.darkestIsNeutral, "per-message actions use neutral ink, leaving the accent to selection")
        let message = String(first.identifier.dropFirst("mail.message.reply.".count))
        let ids = app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier)
        let sender = ids.firstIndex(of: "mail.sender." + message)
        let reply = ids.firstIndex(of: first.identifier)
        print("reply order: sender \(String(describing: sender)) reply \(String(describing: reply))")
        if let sender, let reply { XCTAssertLessThan(sender, reply, "VoiceOver meets the sender before the reply control") }
    }

    func testEachMessagesReplyControlIsAFullSizeLabelledTarget() throws {
        try checkReplyTargets(largeText: false)
    }

    func testWithLargeTextEachMessagesReplyControlIsAFullSizeLabelledTarget() throws {
        try checkReplyTargets(largeText: true)
    }

    private func whiteShapes(in element: XCUIElement) throws -> (shapes: [(columns: ClosedRange<Int>, rows: ClosedRange<Int>)], height: Int, scale: CGFloat) {
        let image = try XCTUnwrap(element.screenshot().image.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        func pixel(_ column: Int, _ row: Int) -> [Int] {
            let start = (row * image.width + column) * 4
            return [Int(bytes[start]), Int(bytes[start + 1]), Int(bytes[start + 2])]
        }
        func isFill(_ value: [Int]) -> Bool { value[2] > 180 && value[0] < 120 }
        func isMark(_ value: [Int]) -> Bool { value.allSatisfy { $0 > 215 } }
        var rowsByColumn = [Int: ClosedRange<Int>]()
        for row in 0..<image.height {
            let filled = (0..<image.width).filter { isFill(pixel($0, row)) }
            guard let first = filled.first, let last = filled.last else { continue }
            for column in first...last where isMark(pixel(column, row)) {
                let span = rowsByColumn[column]
                rowsByColumn[column] = min(span?.lowerBound ?? row, row)...max(span?.upperBound ?? row, row)
            }
        }
        let scale = CGFloat(image.width) / element.frame.width
        let gap = Int((5 * scale).rounded())
        var shapes: [(columns: ClosedRange<Int>, rows: ClosedRange<Int>)] = []
        for column in rowsByColumn.keys.sorted() {
            guard let span = rowsByColumn[column] else { continue }
            if let last = shapes.last, column - last.columns.upperBound <= gap {
                shapes[shapes.count - 1] = (last.columns.lowerBound...column,
                                            min(last.rows.lowerBound, span.lowerBound)...max(last.rows.upperBound, span.upperBound))
            } else {
                shapes.append((column...column, span))
            }
        }
        return (shapes, image.height, scale)
    }

    private func checkTheArchiveSymbolSitsOnSendsWord(largeText: Bool) throws {
        launch(largeText: largeText)
        openReplyToTheNewestMessage()
        let send = any(MailID.send)
        let body = any(MailID.composerBody)
        body.tap()
        body.typeText("Thanks, I will look before eleven.")
        XCTAssertTrue(send.isEnabled, "Send is ready once there are words")
        XCTAssertEqual(send.label, "Send and archive")
        var settled = send.frame
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.15)
            if send.frame == settled { break }
            settled = send.frame
        }
        keep("send-archive-" + (largeText ? "large" : "default"))
        var found = try whiteShapes(in: send)
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.3)
            let again = try whiteShapes(in: send)
            let steady = again.shapes.map(\.rows) == found.shapes.map(\.rows)
            found = again
            if steady, found.shapes.count == 2 { break }
        }
        print("send shapes \(found.shapes) height \(found.height) scale \(found.scale)")
        XCTAssertEqual(found.shapes.count, 2, "Send's word and its archive symbol")
        guard found.shapes.count == 2 else { return }
        let word = found.shapes[0].rows
        let symbol = found.shapes[1].rows
        let point = Int(found.scale.rounded())
        let middle = { (range: ClosedRange<Int>) in Double(range.lowerBound + range.upperBound) / 2 }
        XCTAssertGreaterThanOrEqual(symbol.lowerBound, word.lowerBound - point, "the symbol stays within the word's height: \(symbol) against \(word)")
        XCTAssertLessThanOrEqual(symbol.upperBound, word.upperBound + point, "the symbol stays within the word's height: \(symbol) against \(word)")
        XCTAssertEqual(middle(symbol), middle(word), accuracy: Double(point), "the symbol is centred on the word")
        XCTAssertEqual(middle(word), Double(found.height - 1) / 2, accuracy: Double(point), "the label is centred in the button")
    }

    func testTheArchiveSymbolSitsOnSendsWord() throws {
        try checkTheArchiveSymbolSitsOnSendsWord(largeText: false)
    }

    func testWithLargeTextTheArchiveSymbolSitsOnSendsWord() throws {
        try checkTheArchiveSymbolSitsOnSendsWord(largeText: true)
    }

    private func flip(_ archive: XCUIElement) {
        archive.switches.firstMatch.exists ? archive.switches.firstMatch.tap() : archive.tap()
    }

    func testTheArchiveSwitchIsALastingPreferenceNotAChoiceForOneMessage() throws {
        launch(remembering: true)
        openReplyToTheNewestMessage()
        let archive = any(MailID.archiveOnSend)
        XCTAssertTrue(archive.waitForExistence(timeout: 5), app.debugDescription)
        let kept = try XCTUnwrap(archive.value as? String)
        let flipped = kept == "1" ? "0" : "1"
        flip(archive)
        XCTAssertEqual(archive.value as? String, flipped)
        app.terminate()
        launch(remembering: true)
        openReplyToTheNewestMessage()
        let again = any(MailID.archiveOnSend)
        XCTAssertTrue(again.waitForExistence(timeout: 5), app.debugDescription)
        keep("archive-switch-after-relaunch")
        XCTAssertEqual(again.value as? String, flipped, "the switch is remembered for the next reply and launch")
        flip(again)
        XCTAssertEqual(again.value as? String, kept, "the preference is back as it was")
    }

    func testSendsMenuOnlySchedulesAndASchedulePutsTheArchiveSwitchAway() throws {
        launch()
        openReplyToTheNewestMessage()
        let body = any(MailID.composerBody)
        body.tap()
        body.typeText("Later")
        let later = any(MailID.composerSendLater)
        XCTAssertTrue(later.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(later.label, "Send later")
        later.tap()
        XCTAssertTrue(any(MailID.timePicker).waitForExistence(timeout: 5), app.debugDescription)
        keep("send-menu-open")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", MailID.timePickerRow(""))).allElementsBoundByIndex
        print("send menu rows \(rows.map(\.identifier)) labels \(rows.map(\.label))")
        XCTAssertFalse(rows.isEmpty, "the menu lists times")
        XCTAssertFalse(rows.contains { $0.label.localizedCaseInsensitiveContains("archive") }, "the menu offers times, not archiving")
        let tomorrow = any(MailID.timePickerRow("tomorrow"))
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5), app.debugDescription)
        tomorrow.tap()
        let send = any(MailID.send)
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(send.label, "Schedule")
        XCTAssertFalse(any(MailID.archiveOnSend).exists, "a scheduled reply is not archived, so the switch steps away")
        keep("send-scheduled")
        any(MailID.composerScheduleClear).tap()
        XCTAssertTrue(any(MailID.archiveOnSend).waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(send.label, "Send and archive")
    }
}
