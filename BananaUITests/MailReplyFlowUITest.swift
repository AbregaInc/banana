import XCTest

final class MailReplyFlowUITest: XCTestCase {
    private var app: XCUIApplication!
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(largeText: Bool = false) {
        app = XCUIApplication()
        app.launchArguments += ["--ui-preview", "--disable-icloud", "--dummy-health", "--no-problem-reports",
                                "-finishSetupDismissed", "YES", "-onboardingCompleted", "YES", "--modules", "everything",
                                "--no-hardware-keyboard", "--tab", "mail", "--mail-fresh",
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
        let whole = try ink(of: element)
        let edges = Set([0, 1, image.width - 2, image.width - 1])
        var edgeDarkest = whole.lightest
        for row in 0..<image.height {
            for column in edges {
                let start = (row * image.width + column) * 4
                let pixel = [Int(bytes[start]), Int(bytes[start + 1]), Int(bytes[start + 2])]
                if Ink.luminance(pixel) < Ink.luminance(edgeDarkest) { edgeDarkest = pixel }
            }
        }
        return Ink(darkest: edgeDarkest, lightest: whole.lightest).contrast < 1.3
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
}
