import XCTest

final class PendingCalendarWriteTests: XCTestCase {

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func signature(_ title: String, _ date: Date) -> String {
        PendingCalendarWriteRules.signature(title: title, start: date)
    }

    func testAnAcceptedWriteIsRetiredWhenItsIdentifierComesBack() {
        XCTAssertTrue(PendingCalendarWriteRules.shouldRetire(
            state: .awaitingReadBack, remoteID: "EK-1", signature: signature("Standup", start),
            confirmedRemoteIDs: ["EK-1"], confirmedSignatures: []))
    }

    func testAnAcceptedWriteWithoutAnIdentifierFallsBackToTitleAndTime() {
        XCTAssertTrue(PendingCalendarWriteRules.shouldRetire(
            state: .awaitingReadBack, remoteID: nil, signature: signature("Standup", start),
            confirmedRemoteIDs: [], confirmedSignatures: [signature("Standup", start)]))
    }

    func testAnUnrelatedReadDoesNotRetireAPlaceholder() {
        XCTAssertFalse(PendingCalendarWriteRules.shouldRetire(
            state: .awaitingReadBack, remoteID: "EK-1", signature: signature("Standup", start),
            confirmedRemoteIDs: ["EK-9"], confirmedSignatures: [signature("Other", start)]))
    }

    func testAnIdentifiedWriteIgnoresACoincidentalTitleMatch() {
        XCTAssertFalse(PendingCalendarWriteRules.shouldRetire(
            state: .awaitingReadBack, remoteID: "EK-1", signature: signature("Standup", start),
            confirmedRemoteIDs: [], confirmedSignatures: [signature("Standup", start)]))
    }

    func testAWriteStillInFlightIsNeverRetiredByARead() {
        XCTAssertFalse(PendingCalendarWriteRules.shouldRetire(
            state: .writing, remoteID: nil, signature: signature("Standup", start),
            confirmedRemoteIDs: [], confirmedSignatures: [signature("Standup", start)]))
    }

    func testAFailedWriteIsNeverRetiredByARead() {
        XCTAssertFalse(PendingCalendarWriteRules.shouldRetire(
            state: .failed, remoteID: "EK-1", signature: signature("Standup", start),
            confirmedRemoteIDs: ["EK-1"], confirmedSignatures: []),
            "a failed write is the user's to retry or discard, never something a read clears")
    }

    func testSignatureIgnoresSecondsAndSurroundingWhitespace() {
        XCTAssertEqual(signature("  Standup  ", start),
                       signature("standup", start.addingTimeInterval(31)))
    }

    func testSignatureSeparatesDifferentMinutes() {
        XCTAssertNotEqual(signature("Standup", start), signature("Standup", start.addingTimeInterval(120)))
    }

    func testAnInterruptedWriteWithAStableIdentityIsSentAgainOnItsOwn() {
        XCTAssertEqual(
            PendingCalendarWriteRules.stateAfterRelaunch(state: .writing, retriesSafely: true),
            .writing)
    }

    func testAnInterruptedWriteWithoutAStableIdentityWaitsForTheirRetry() {
        XCTAssertEqual(
            PendingCalendarWriteRules.stateAfterRelaunch(state: .writing, retriesSafely: false),
            .failed)
    }

    func testAFailedWriteRemainsRetryableAfterRelaunch() {
        XCTAssertEqual(
            PendingCalendarWriteRules.stateAfterRelaunch(state: .failed, retriesSafely: true),
            .failed)
    }

    func testAnAcceptedWriteIsNotDowngradedByAge() {
        XCTAssertEqual(
            PendingCalendarWriteRules.stateAfterRelaunch(state: .awaitingReadBack, retriesSafely: true),
            .awaitingReadBack,
            "it reached the calendar; it is only waiting to be read back")
    }

    func testAnAdoptedEventIsAlreadyAwaitingReadBack() {
        XCTAssertTrue(PendingCalendarWriteRules.shouldRetire(
            state: .awaitingReadBack, remoteID: "EK-77", signature: signature("Dinner", start),
            confirmedRemoteIDs: ["EK-77"], confirmedSignatures: []))
    }

    func testAnAdoptedEventIsNotDowngradedOnRelaunch() {
        XCTAssertEqual(
            PendingCalendarWriteRules.stateAfterRelaunch(state: .awaitingReadBack, retriesSafely: false),
            .awaitingReadBack)
    }

    func testAPlaceholderNeverSeenOnAReadIsGivenUpOn() {
        let later = start.addingTimeInterval(PendingCalendarWriteRules.readBackGraceInterval + 1)
        XCTAssertTrue(PendingCalendarWriteRules.hasOutlivedReadBack(
            state: .awaitingReadBack, createdAt: start, now: later))
    }

    func testAFreshPlaceholderIsNotGivenUpOn() {
        XCTAssertFalse(PendingCalendarWriteRules.hasOutlivedReadBack(
            state: .awaitingReadBack, createdAt: start, now: start.addingTimeInterval(5)))
    }

    func testAFailedWriteIsNeverGivenUpOn() {
        let later = start.addingTimeInterval(PendingCalendarWriteRules.readBackGraceInterval * 100)
        XCTAssertFalse(PendingCalendarWriteRules.hasOutlivedReadBack(
            state: .failed, createdAt: start, now: later))
    }

    func testAnInFlightWriteIsNeverGivenUpOn() {
        let later = start.addingTimeInterval(PendingCalendarWriteRules.readBackGraceInterval * 100)
        XCTAssertFalse(PendingCalendarWriteRules.hasOutlivedReadBack(
            state: .writing, createdAt: start, now: later))
    }

    func testSyncIndicatorShowsOnlyWhileWriting() {
        XCTAssertTrue(PendingCalendarWriteRules.showsSyncIndicator(state: .writing))
        XCTAssertFalse(PendingCalendarWriteRules.showsSyncIndicator(state: .awaitingReadBack))
        XCTAssertFalse(PendingCalendarWriteRules.showsSyncIndicator(state: .failed))
    }

    func testPlaceholderNeverExpiresWhenReadWasIncompleteOrUncovered() {
        let later = start.addingTimeInterval(PendingCalendarWriteRules.readBackGraceInterval + 1)
        let calA = GoogleCalendarIDs.calendarInfoID("primary@example.com")
        let coveredRange = (start: start.addingTimeInterval(-3600), end: start.addingTimeInterval(3600))
        let outOfRange = (start: start.addingTimeInterval(7200), end: start.addingTimeInterval(10_800))

        XCTAssertFalse(PendingCalendarWriteRules.shouldExpire(
            state: .awaitingReadBack, createdAt: start, eventStart: start, calendarID: calA,
            coveredRange: coveredRange, coveredCalendarIDs: [], readWasComplete: false, now: later))

        XCTAssertFalse(PendingCalendarWriteRules.shouldExpire(
            state: .awaitingReadBack, createdAt: start, eventStart: start, calendarID: nil,
            coveredRange: coveredRange, coveredCalendarIDs: [calA], readWasComplete: false, now: later))

        XCTAssertFalse(PendingCalendarWriteRules.shouldExpire(
            state: .awaitingReadBack, createdAt: start, eventStart: start, calendarID: calA,
            coveredRange: outOfRange, coveredCalendarIDs: [calA], readWasComplete: true, now: later))

        XCTAssertTrue(PendingCalendarWriteRules.shouldExpire(
            state: .awaitingReadBack, createdAt: start, eventStart: start, calendarID: calA,
            coveredRange: coveredRange, coveredCalendarIDs: [calA], readWasComplete: true, now: later))
    }

    func testRecurringInstanceIDMatchesMasterEventID() {
        let cal = "primary@example.com"
        let masterID = GoogleCalendarIDs.eventInfoID(calendarID: cal, eventID: "abc123")
        let timed = GoogleCalendarIDs.eventInfoID(calendarID: cal, eventID: "abc123_20261128T150000Z")
        let allDay = GoogleCalendarIDs.eventInfoID(calendarID: cal, eventID: "abc123_20261128")
        let split = GoogleCalendarIDs.eventInfoID(calendarID: cal, eventID: "abc123_R20261128T150000Z")
        let nonInstance = GoogleCalendarIDs.eventInfoID(calendarID: cal, eventID: "custom_event_id")

        XCTAssertEqual(GoogleCalendarIDs.recurringMasterEventInfoID(from: timed), masterID)
        XCTAssertEqual(GoogleCalendarIDs.recurringMasterEventInfoID(from: allDay), masterID)
        XCTAssertEqual(GoogleCalendarIDs.recurringMasterEventInfoID(from: split), masterID)
        XCTAssertNil(GoogleCalendarIDs.recurringMasterEventInfoID(from: nonInstance))
        XCTAssertNil(GoogleCalendarIDs.recurringMasterEventInfoID(from: "EK-123_20261128"))
    }
}
