import XCTest

@MainActor
final class PendingCalendarWriteStoreTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testMissingCalendarRecoveryIdentifiesTheWriteProvider() {
        let message = CalendarEventCreationError.noDefaultCalendar.localizedDescription
        XCTAssertTrue(message.contains("Google"))
        XCTAssertFalse(message.contains("Apple Calendar"))
    }

    func testEventAlertMenusKeepTheirOwnOptionsAndLabels() {
        XCTAssertEqual(EventAlertPresentation.newFirstChoices, [-1, 0, 5, 10, 15, 30, 60])
        XCTAssertEqual(EventAlertPresentation.secondChoices, [-1, 0, 5, 10, 15, 30, 60, 1_440])
        XCTAssertEqual(EventAlertPresentation.editFirstChoices, [-2, -1, 0, 5, 10, 15, 30, 60, 1_440])
        XCTAssertEqual(EventAlertPresentation.editFirstChoices.map { EventAlertPresentation.title(for: $0) },
                       ["Calendar default", "None", "At start", "5 minutes before", "10 minutes before",
                        "15 minutes before", "30 minutes before", "1 hour before", "1 day before"])
        for second in EventAlertPresentation.secondChoices {
            let alerts = EventAlertPresentation(first: -1, second: second)
            XCTAssertEqual(EventAlertPresentation.title(for: -1, empty: alerts.emptyFirstChoice),
                           second < 0 ? "Calendar default" : "None")
        }
    }

    func testEventAlertLabelsReflectOverrides() {
        XCTAssertEqual(EventAlertPresentation(first: -1, second: -1).emptyFirstChoice, "Calendar default")
        XCTAssertEqual(EventAlertPresentation(first: -1, second: 15).emptyFirstChoice, "None")
        XCTAssertFalse(EventAlertPresentation(first: -1, second: -1).hasMatchingTimes)
        XCTAssertFalse(EventAlertPresentation(first: 15, second: 30).hasMatchingTimes)
        XCTAssertTrue(EventAlertPresentation(first: 0, second: 0).hasMatchingTimes)
        XCTAssertTrue(EventAlertPresentation(first: 15, second: 15).hasMatchingTimes)
    }

    func testEventEditorKeepsActiveSecondAlertVisible() {
        let matching = EventAlertPresentation(first: 15, second: 15)
        XCTAssertEqual(matching.notice, "Matching times count as one alert.")
        XCTAssertTrue(matching.showsSecondInEditor)
        let distinct = EventAlertPresentation(first: 15, second: 30)
        XCTAssertNil(distinct.notice)
        XCTAssertTrue(distinct.showsSecondInEditor)
        let secondOnly = EventAlertPresentation(first: -1, second: 30)
        XCTAssertTrue(secondOnly.showsSecondInEditor)
        XCTAssertEqual(secondOnly.notice, "Only the second alert is set.")
        let calendarDefault = EventAlertPresentation(first: -2, second: 30)
        XCTAssertFalse(calendarDefault.showsSecondInEditor)
        XCTAssertNil(calendarDefault.notice)
        XCTAssertFalse(EventAlertPresentation(first: -1, second: -1).showsSecondInEditor)
    }

    private var input: CalendarEventInput {
        CalendarEventInput(title: "Durable draft", start: now, end: now.addingTimeInterval(1800),
            isAllDay: false, location: "Test room", notes: "Keep this draft", url: nil,
            availability: .busy, alertMinutesBefore: 10)
    }

    func testAssistantReceiptSurvivesReadBackAndRelaunch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let operation = UUID()
        var event = input
        event.assistantOperationID = operation
        let store = PendingCalendarWriteStore(directory: root, now: now)
        let ticket = try store.enqueue(input: event, calendarID: "test-calendar", now: now)
        XCTAssertFalse(store.hasAssistantReceipt(operation))
        store.markWritten(ticket, remoteID: "provider-event")
        store.reconcile(confirmedRemoteIDs: ["provider-event"], confirmedSignatures: [], now: now)
        XCTAssertNil(store.entry(ticket))
        XCTAssertTrue(PendingCalendarWriteStore(directory: root, now: now).hasAssistantReceipt(operation))
    }

    func testFailedLocalEnqueueDoesNotAcknowledgeOrPublishIntent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let notDirectory = root.appendingPathComponent("not-a-directory")
        try Data("preserve me".utf8).write(to: notDirectory)
        let store = PendingCalendarWriteStore(directory: notDirectory, now: now)
        XCTAssertThrowsError(try store.enqueue(input: input, calendarID: "test-calendar", now: now))
        XCTAssertTrue(store.pending.isEmpty, "A nondurable intent must remain in the composer")
        XCTAssertEqual(try Data(contentsOf: notDirectory), Data("preserve me".utf8))
    }

    func testImmediateRelaunchSendsAnInterruptedWriteAgainOnItsOwn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = PendingCalendarWriteStore(directory: root, now: now)
        let id = try first.enqueue(input: input, calendarID: "test-calendar", now: now)
        let relaunched = PendingCalendarWriteStore(directory: root, now: now.addingTimeInterval(1))
        let restored = try XCTUnwrap(relaunched.entry(id))
        XCTAssertEqual(restored.state, .writing)
        XCTAssertNil(restored.retryAt)
        XCTAssertEqual(restored.input.title, input.title)
        XCTAssertEqual(restored.input.notes, input.notes)
        XCTAssertEqual(restored.calendarID, "test-calendar")
    }

    func testLostAcknowledgementRetryKeepsEventIdentityAndPayloadReceipt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = PendingCalendarWriteStore(directory: root, now: now)
        let ticket = try first.enqueue(input: input, calendarID: "test-calendar", now: now)
        let original = try XCTUnwrap(first.entry(ticket)?.input.clientOperationID)
        var providerBody: [String: Any] = ["summary": input.title]
        let accepted = try AssistantCalendarIdentity.attach(to: &providerBody, operation: original)
        let relaunched = PendingCalendarWriteStore(directory: root, now: now.addingTimeInterval(1))
        relaunched.markRetrying(ticket)
        let retry = try XCTUnwrap(relaunched.entry(ticket)?.input.clientOperationID)
        var retryBody: [String: Any] = ["summary": input.title]
        let receipt = try AssistantCalendarIdentity.attach(to: &retryBody, operation: retry)
        XCTAssertEqual(providerBody["id"] as? String, retryBody["id"] as? String)
        XCTAssertTrue(AssistantCalendarIdentity.matches(accepted, receipt: receipt))
        let anotherTicket = try relaunched.enqueue(input: input, calendarID: "test-calendar", now: now)
        XCTAssertNotEqual(relaunched.entry(anotherTicket)?.input.clientOperationID, original,
                          "Intentionally creating an identical event must remain a distinct operation")
    }

    func testLegacyDraftDoesNotReceiveAnIdentityAfterAnUnknownProviderOutcome() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = PendingCalendarWrite(input: input, calendarID: "test-calendar", createdAt: now)
        let data = try JSONEncoder().encode([legacy])
        try data.write(to: root.appendingPathComponent("pending-calendar-writes.json"))
        let store = PendingCalendarWriteStore(directory: root, now: now)
        XCTAssertNil(store.entry(legacy.id)?.input.clientOperationID)
        XCTAssertEqual(store.entry(legacy.id)?.state, .failed)
    }

    func testEnqueueComponentCostAtRetainedBacklogSizes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var results: [[String: Any]] = []
        for count in [0, 10, 100, 1000] {
            let seed = (0..<count).map { _ in
                PendingCalendarWrite(input: input, calendarID: "test-calendar", createdAt: now,
                                     state: .failed, lastError: "Offline")
            }
            let data = try JSONEncoder().encode(seed)
            var samples: [Double] = []
            for trial in 0..<7 {
                let directory = root.appendingPathComponent("\(count)-\(trial)")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let file = directory.appendingPathComponent("pending-calendar-writes.json")
                try data.write(to: file, options: .atomic)
                let store = PendingCalendarWriteStore(directory: directory, now: now)
                let began = DispatchTime.now().uptimeNanoseconds
                let id = try store.enqueue(input: input, calendarID: "test-calendar", now: now)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000)
                let disk = try JSONDecoder().decode([PendingCalendarWrite].self, from: Data(contentsOf: file))
                XCTAssertEqual(disk.count, count + 1)
                XCTAssertTrue(disk.contains { $0.id == id && $0.input.notes == input.notes })
            }
            results.append(["pendingCount": count, "samplesMS": samples,
                            "medianMS": samples.sorted()[3], "maxMS": samples.max()!])
        }
        let json = try JSONSerialization.data(withJSONObject: [
            "scope": "Synchronous durable enqueue component; not input-to-visible latency",
            "cases": results], options: [.sortedKeys, .prettyPrinted])
        let evidence = XCTAttachment(data: json, uniformTypeIdentifier: "public.json")
        evidence.name = "pending-calendar-enqueue-component"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testRecurringMasterRetiresWhenExpandedInstanceComesBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cal = "primary@example.com"
        let calInfoID = GoogleCalendarIDs.calendarInfoID(cal)
        let masterID = GoogleCalendarIDs.eventInfoID(calendarID: cal, eventID: "series123")
        let instanceID = GoogleCalendarIDs.eventInfoID(calendarID: cal, eventID: "series123_20261128T150000Z")

        let store = PendingCalendarWriteStore(directory: root, now: now)
        let ticket = try store.enqueue(input: input, calendarID: calInfoID, now: now)
        store.markWritten(ticket, remoteID: masterID)
        let retired = store.reconcile(
            confirmedRemoteIDs: [instanceID],
            confirmedSignatures: [],
            coveredRange: (start: now.addingTimeInterval(-60), end: now.addingTimeInterval(3600)),
            coveredCalendarIDs: [calInfoID],
            readWasComplete: true,
            now: now)
        XCTAssertTrue(retired)
        XCTAssertNil(store.entry(ticket))
    }

    func testFailedOrOutOfRangeReadNeverExpiresAwaitingPlaceholder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let calInfoID = GoogleCalendarIDs.calendarInfoID("primary@example.com")
        let remoteID = GoogleCalendarIDs.eventInfoID(calendarID: "primary@example.com", eventID: "ev1")

        let store = PendingCalendarWriteStore(directory: root, now: now)
        let ticket = try store.enqueue(input: input, calendarID: calInfoID, now: now)
        store.markWritten(ticket, remoteID: remoteID)

        let later = now.addingTimeInterval(PendingCalendarWriteRules.readBackGraceInterval + 60)
        XCTAssertFalse(store.reconcile(
            confirmedRemoteIDs: [],
            confirmedSignatures: [],
            coveredRange: (start: now.addingTimeInterval(-60), end: now.addingTimeInterval(3600)),
            coveredCalendarIDs: [],
            readWasComplete: false,
            now: later))
        XCTAssertNotNil(store.entry(ticket))

        XCTAssertFalse(store.reconcile(
            confirmedRemoteIDs: [],
            confirmedSignatures: [],
            coveredRange: (start: now.addingTimeInterval(3600), end: now.addingTimeInterval(7200)),
            coveredCalendarIDs: [calInfoID],
            readWasComplete: true,
            now: later))
        XCTAssertNotNil(store.entry(ticket))

        XCTAssertTrue(store.reconcile(
            confirmedRemoteIDs: [],
            confirmedSignatures: [],
            coveredRange: (start: now.addingTimeInterval(-60), end: now.addingTimeInterval(3600)),
            coveredCalendarIDs: [calInfoID],
            readWasComplete: true,
            now: later))
        XCTAssertNil(store.entry(ticket))
    }
}
