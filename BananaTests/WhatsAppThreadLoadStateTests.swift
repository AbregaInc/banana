import XCTest

final class WhatsAppThreadLoadStateTests: XCTestCase {
    private struct OpaqueError: Error {}

    private struct DescribedError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func testInitialLoadTransitionsToLoadedAndEmpty() {
        var state = WhatsAppThreadLoadState()
        XCTAssertTrue(state.isInitialLoading)
        XCTAssertFalse(state.isEmpty)
        XCTAssertFalse(state.hasLoadedHistory)
        XCTAssertNil(state.activeErrorMessage)

        state.finishLoad(hasMessages: false)
        XCTAssertEqual(state.phase, .empty)
        XCTAssertTrue(state.isEmpty)
        XCTAssertTrue(state.hasLoadedHistory)
        XCTAssertNil(state.refreshError)

        state.finishLoad(hasMessages: true)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertFalse(state.isEmpty)
        XCTAssertTrue(state.hasLoadedHistory)
        XCTAssertNil(state.refreshError)
    }

    func testInitialLoadFailureRetryAndDismiss() {
        var state = WhatsAppThreadLoadState()
        state.failLoad(URLError(.notConnectedToInternet), kind: .initial, hasExistingMessages: false)
        XCTAssertEqual(state.initialFailureMessage, "You\u{2019}re offline. Check your connection and try again.")
        XCTAssertEqual(state.activeErrorMessage, "You\u{2019}re offline. Check your connection and try again.")
        XCTAssertNil(state.refreshError)

        state.retry(hasExistingMessages: false)
        XCTAssertTrue(state.isInitialLoading)
        XCTAssertNil(state.initialFailureMessage)
        XCTAssertNil(state.activeErrorMessage)

        state.failLoad(OpaqueError(), kind: .initial, hasExistingMessages: false)
        XCTAssertEqual(state.initialFailureMessage, "Couldn\u{2019}t load this conversation.")

        state.dismissError(hasExistingMessages: false)
        XCTAssertEqual(state.phase, .empty)
        XCTAssertNil(state.initialFailureMessage)
        XCTAssertNil(state.activeErrorMessage)
    }

    func testRefreshFailurePreservesLoadedMessagesAndSupportsRetryAndDismiss() {
        var state = WhatsAppThreadLoadState()
        state.finishLoad(hasMessages: true)

        state.failLoad(URLError(.timedOut), kind: .refresh, hasExistingMessages: true)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertNil(state.initialFailureMessage)
        XCTAssertEqual(state.refreshError, "Loading took too long. Try again.")
        XCTAssertEqual(state.activeErrorMessage, "Loading took too long. Try again.")

        state.retry(hasExistingMessages: true)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertNil(state.refreshError)

        state.failLoad(OpaqueError(), kind: .refresh, hasExistingMessages: true)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertEqual(state.refreshError, "Couldn\u{2019}t refresh this conversation.")

        state.dismissError(hasExistingMessages: true)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertNil(state.refreshError)
    }

    func testEarlierPageFailurePreservesLoadedMessagesAndUsesPlainLanguage() {
        var state = WhatsAppThreadLoadState()
        state.finishLoad(hasMessages: true)

        state.failLoad(OpaqueError(), kind: .earlierPage, hasExistingMessages: true)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertEqual(state.refreshError, "History changed. Reopen the latest messages to continue.")

        state.finishLoad(hasMessages: true)
        XCTAssertEqual(state.phase, .loaded)
        XCTAssertNil(state.refreshError)
    }

    func testCancellationErrorsAreIgnored() {
        var state = WhatsAppThreadLoadState()
        state.failLoad(CancellationError(), kind: .initial, hasExistingMessages: false)
        XCTAssertTrue(state.isInitialLoading)
        XCTAssertNil(state.activeErrorMessage)

        state.failLoad(URLError(.cancelled), kind: .initial, hasExistingMessages: false)
        XCTAssertTrue(state.isInitialLoading)
        XCTAssertNil(state.activeErrorMessage)

        state.failLoad(OpaqueError(), kind: .initial, hasExistingMessages: false, isCancelled: true)
        XCTAssertTrue(state.isInitialLoading)
        XCTAssertNil(state.activeErrorMessage)
    }

    func testErrorCopySanitizationMapsTechnicalErrorsToPlainLanguage() {
        XCTAssertEqual(
            WhatsAppThreadLoadState.userMessage(for: URLError(.cannotConnectToHost), kind: .initial),
            "Couldn\u{2019}t reach WhatsApp right now. Try again."
        )
        XCTAssertEqual(
            WhatsAppThreadLoadState.userMessage(for: CocoaError(.fileReadCorruptFile), kind: .initial),
            "Couldn\u{2019}t load this conversation."
        )
        XCTAssertEqual(
            WhatsAppThreadLoadState.userMessage(
                for: DescribedError(message: "The operation couldn\u{2019}t be completed. (Banana.Failure error 0.)"),
                kind: .initial
            ),
            "Couldn\u{2019}t load this conversation."
        )
        XCTAssertEqual(
            WhatsAppThreadLoadState.userMessage(
                for: DescribedError(message: "SQLITE_BUSY on /var/mobile/chat 12345@s.whatsapp.net"),
                kind: .refresh
            ),
            "Couldn\u{2019}t refresh this conversation."
        )
        XCTAssertEqual(
            WhatsAppThreadLoadState.userMessage(
                for: DescribedError(message: "Link WhatsApp on your paired Mac to use WhatsApp here."),
                kind: .initial
            ),
            "Link WhatsApp on your paired Mac to use WhatsApp here."
        )
    }
}
