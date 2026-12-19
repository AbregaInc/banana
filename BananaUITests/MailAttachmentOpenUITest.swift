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
            let preview = app.buttons["Done"].exists || app.navigationBars[file].exists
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
        app.buttons["Done"].firstMatch.tap()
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
        XCTAssertFalse(app.buttons["Done"].exists, "no empty preview opens for a file that is not there")
        XCTAssertTrue(app.staticTexts["Q3 numbers before Thursday"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    }
}
