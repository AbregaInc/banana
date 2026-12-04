import XCTest

final class MailSenderImagesUITest: MailUITestCase {

    private func rowFrames() -> [String: CGRect] {
        let prefix = MailID.list + ".row."
        guard let list = try? element(MailID.list).snapshot() else { return [:] }
        var found: [String: CGRect] = [:]
        func visit(_ seen: XCUIElementSnapshot) {
            if seen.identifier.hasPrefix(prefix), seen.frame.height > 0,
               seen.frame.minY >= list.frame.minY - 1, seen.frame.maxY <= list.frame.maxY + 1 {
                found[String(seen.identifier.dropFirst(prefix.count))] = seen.frame
            }
            for child in seen.children { visit(child) }
        }
        visit(list)
        return found
    }

    func testPicturesComeInWithoutMovingARow() {
        launch()
        let without = rowFrames()
        XCTAssertFalse(without.isEmpty)
        app.terminate()

        launch(extra: ["--mail-sender-images"])
        snap("inbox")
        let with = rowFrames()
        XCTAssertEqual(Set(with.keys), Set(without.keys), "the same rows on screen")
        for (key, frame) in with {
            XCTAssertEqual(frame.minY, without[key]?.minY ?? -1, accuracy: 0.5, "\(key) did not move")
            XCTAssertEqual(frame.height, without[key]?.height ?? -1, accuracy: 0.5, "\(key) kept its height")
        }
        element(MailID.list).swipeUp()
        snap("inbox-scrolled")
        guard let first = visibleRowKeys().first else { return XCTFail("rows after the scroll") }
        row(first).tap()
        if !hasPane {
            XCTAssertTrue(element(MailID.conversation).waitForExistence(timeout: 10))
        }
        snap("open")
    }
}
