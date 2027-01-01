import XCTest

@MainActor
final class FeedbackSweepJan01Tests: XCTestCase {
    func testDisplayableAccountErrorSuppressesStaleNotConnectedWhenAccountsAreHealthy() {
        let notConnected = GoogleCalendarError.notConnected.errorDescription
        XCTAssertNil(GoogleCalendarError.displayableAccountError(
            notConnected,
            isConnected: true,
            hasCalendars: true,
            hasDegradedAccounts: false
        ))
        XCTAssertEqual(GoogleCalendarError.displayableAccountError(
            notConnected,
            isConnected: false,
            hasCalendars: false,
            hasDegradedAccounts: false
        ), notConnected)
        XCTAssertEqual(GoogleCalendarError.displayableAccountError(
            notConnected,
            isConnected: true,
            hasCalendars: true,
            hasDegradedAccounts: true
        ), notConnected)
        XCTAssertEqual(GoogleCalendarError.displayableAccountError(
            "Calendar list unreadable: 1 account",
            isConnected: true,
            hasCalendars: true,
            hasDegradedAccounts: false
        ), "Calendar list unreadable: 1 account")
    }

    func testComposerSuggestionsStayStableWhileTypingInSameField() async {
        let source = MailFixtureSource()
        let model = MailComposerModel(start: .new, source: source, timers: .live, clock: Date.init,
                                      device: "Mac", requestFocus: false)
        model.toText = "s"
        await model.waitForSuggestions()
        XCTAssertTrue(model.suggestions.contains { $0.address == "sam@lee.example" })

        model.toText = "sa"
        XCTAssertFalse(model.suggestions.isEmpty)
        XCTAssertTrue(model.suggestions.contains { $0.address == "sam@lee.example" })
        await model.waitForSuggestions()

        model.toText = "noor@plan.example"
        XCTAssertTrue(model.suggestions.isEmpty)

        model.toText = ""
        XCTAssertTrue(model.suggestions.isEmpty)
    }

    #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    func testWhatsAppPhotoLightboxRoutesOnlyImageFiles() {
        XCTAssertTrue(MobileWhatsAppPhotoLightbox.isPhotoURL(URL(filePath: "/tmp/IMG_1.JPG")))
        XCTAssertTrue(MobileWhatsAppPhotoLightbox.isPhotoURL(URL(filePath: "/tmp/photo.heic")))
        XCTAssertTrue(MobileWhatsAppPhotoLightbox.isPhotoURL(URL(filePath: "/tmp/sticker.webp")))
        XCTAssertFalse(MobileWhatsAppPhotoLightbox.isPhotoURL(URL(filePath: "/tmp/clip.mp4")))
        XCTAssertFalse(MobileWhatsAppPhotoLightbox.isPhotoURL(URL(filePath: "/tmp/report.pdf")))
    }
    #endif
}
