import XCTest

final class MailAttachmentOpenUITest: MailUITestCase {
    private let file = "Q3-revenue.xlsx"

    func testAFileGivesFeedbackAtOnceOpensAndReturnsToTheThread() throws {
        _ = launch(open: "q3")
        let chip = element(MailID.receivedAttachment(file))
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription)
        let tapped = Date()
        chip.tap()
        var marks: [String] = []
        var shown: TimeInterval?
        var answeredAtOnce = false
        for mark in [0.25, 0.5, 1, 2, 4, 8] {
            while Date().timeIntervalSince(tapped) < mark { usleep(20_000) }
            let elapsed = Date().timeIntervalSince(tapped)
            let waiting = (chip.value as? String) == "Downloading"
            let preview = app.otherElements["QLPreviewControllerView"].exists
            if preview, shown == nil { shown = elapsed }
            if mark <= 0.5, waiting || preview { answeredAtOnce = true }
            marks.append(String(format: "%.2fs waiting=%@ preview=%@", elapsed, waiting ? "yes" : "no", preview ? "yes" : "no"))
            _ = snap(String(format: "attachment-open-%04dms", Int(mark * 1000)))
        }
        let note = XCTAttachment(string: marks.joined(separator: "\n"))
        note.name = "Attachment open timeline"
        note.lifetime = .keepAlways
        add(note)
        XCTAssertNotNil(shown, marks.joined(separator: "\n"))
        XCTAssertTrue(answeredAtOnce, "within half a second the chip shows it is downloading or the file is open\n" + marks.joined(separator: "\n"))
        app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].firstMatch.tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "closing the preview returns to the thread")
        XCTAssertTrue(app.staticTexts["Q3 numbers before Thursday"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testAFileThatCannotBeFetchedSaysSoAloudAndCanBeTriedAgain() throws {
        _ = launch(open: "q3", extra: ["--mail-attachment-missing"])
        let chip = element(MailID.receivedAttachment(file))
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription)
        chip.tap()
        let failure = element(MailID.attachmentFailure)
        XCTAssertTrue(failure.waitForExistence(timeout: 3), app.debugDescription)
        XCTAssertEqual(chip.value as? String, "Couldn\u{2019}t download, retry")
        _ = snap("attachment-failed")
        chip.tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 3), "trying again shows the same truthful failure")
        XCTAssertFalse(app.otherElements["QLPreviewControllerView"].exists, "no empty preview opens for a file that is not there")
        XCTAssertTrue(app.staticTexts["Q3 numbers before Thursday"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testWithLargeTextEachChipKeepsItsGlyphBesideItsName() throws {
        _ = launch(open: "q3", extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        let chip = element(MailID.receivedAttachment(file))
        let window = app.windows.firstMatch
        XCTAssertTrue(element(MailID.conversation).waitForExistence(timeout: 10), app.debugDescription)
        let stepper = element("mail.thread.stepper")
        func whollyInView() -> Bool {
            guard chip.exists else { return false }
            let floor = stepper.exists ? stepper.frame.minY : window.frame.maxY
            return chip.frame.minY >= window.frame.minY && chip.frame.maxY <= floor
        }
        for _ in 0..<24 where !whollyInView() {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(whollyInView(), app.debugDescription)
        let save = app.buttons["mail.attachment.save." + file].firstMatch
        XCTAssertTrue(save.isHittable, app.debugDescription)
        XCTAssertTrue(save.label.contains(file))
        XCTAssertFalse(chip.frame.intersects(save.frame))
        XCTAssertTrue(window.frame.contains(save.frame))
        let name = chip.staticTexts[file].firstMatch
        XCTAssertTrue(name.exists, app.debugDescription)
        _ = snap("attachment-chip-large")
        let image = try XCTUnwrap(chip.screenshot().image.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        func pixel(_ column: Int, _ row: Int) -> [Int] {
            let start = (row * image.width + column) * 4
            return [Int(bytes[start]), Int(bytes[start + 1]), Int(bytes[start + 2])]
        }
        var counts = [[Int]: Int]()
        for row in 0..<image.height { for column in 0..<image.width { counts[pixel(column, row), default: 0] += 1 } }
        let fill = try XCTUnwrap(counts.max { $0.value < $1.value }?.key)
        func marked(_ value: [Int]) -> Bool { zip(value, fill).map { abs($0 - $1) }.max() ?? 0 > 60 }
        let scale = CGFloat(image.width) / chip.frame.width
        let inset = Int((scale * 6).rounded())
        let columns = (0..<image.width).map { column in (inset..<(image.height - inset)).contains { marked(pixel(column, $0)) } }
        let nameStart = Int(((name.frame.minX - chip.frame.minX) * scale).rounded())
        let gap = Int((scale * 2).rounded())
        guard let glyphStart = columns.firstIndex(of: true) else { return XCTFail("no glyph") }
        var glyphEnd = glyphStart
        var empty = 0
        for column in glyphStart..<image.width {
            if columns[column] { glyphEnd = column; empty = 0 } else { empty += 1; if empty >= gap { break } }
        }
        print("chip glyph \(glyphStart)...\(glyphEnd) name starts \(nameStart) scale \(scale)")
        XCTAssertLessThan(glyphEnd, nameStart, "the file-type glyph ends before the file name begins")
    }
}
