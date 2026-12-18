import XCTest

final class AlertClearOutboxTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("alert-clears-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private final class Record: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var targets: [AlertClear.Target] = []
        var said: [String] { lock.withLock { lines } }
        var sent: [AlertClear.Target] { lock.withLock { targets } }
        func say(_ line: String) { lock.withLock { lines.append(line) } }
        func send(_ target: AlertClear.Target) { lock.withLock { targets.append(target) } }
    }

    private func outbox(_ record: Record) -> AlertClearOutbox {
        AlertClearOutbox(file: folder.appendingPathComponent("alert-clears.json"), journal: { record.say($0) })
    }

    private let event = AlertClear.Target.event(id: "noor@plan.example|e1|lead")
    private let mail = AlertClear.Target.mail(account: "noor@plan.example", thread: "t1", message: nil)

    func testAClearIsOnDiskBeforeAnyoneSendsIt() {
        let record = Record()
        outbox(record).add(event)
        XCTAssertEqual(outbox(Record()).waiting().map(\.target), [event], "a relaunch finds it")
        XCTAssertTrue(record.said.contains("saved event alert, 1 waiting"), "\(record.said)")
    }

    func testAClearThatCannotBeSentNowIsKeptAndSentLater() async {
        let record = Record()
        let outbox = outbox(record)
        outbox.add(event)
        outbox.add(mail)
        let offline = await outbox.flush { _ in .later }
        XCTAssertFalse(offline)
        XCTAssertEqual(outbox.waiting().map(\.target), [event, mail])
        let online = await outbox.flush { target in record.send(target); return .done }
        XCTAssertTrue(online)
        XCTAssertEqual(record.sent, [event, mail])
        XCTAssertTrue(outbox.waiting().isEmpty)
        XCTAssertTrue(record.said.contains { $0.hasPrefix("failed event alert") })
        XCTAssertTrue(record.said.contains("sent mail alert (thread)"))
    }

    func testARefusedClearIsDroppedWithAJournalLine() async {
        let record = Record()
        let outbox = outbox(record)
        outbox.add(event)
        outbox.add(mail)
        let done = await outbox.flush { target in target == self.event ? .refused(400) : .done }
        XCTAssertTrue(done)
        XCTAssertTrue(outbox.waiting().isEmpty)
        XCTAssertTrue(record.said.contains("dropped event alert: the service answered 400"), "\(record.said)")
    }

    func testAClearUnsentForAWeekIsDroppedWithAJournalLine() async {
        let record = Record()
        let outbox = outbox(record)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        outbox.add(event, at: start)
        outbox.add(mail, at: start.addingTimeInterval(AlertClearOutbox.longest))
        let done = await outbox.flush(now: start.addingTimeInterval(AlertClearOutbox.longest + 1)) { target in
            record.send(target)
            return .done
        }
        XCTAssertTrue(done)
        XCTAssertEqual(record.sent, [mail])
        XCTAssertTrue(record.said.contains("dropped event alert: unsent for over a week"), "\(record.said)")
    }

    func testTheSameClearIsKeptOnceAndTheQueueStaysSmall() {
        let record = Record()
        let outbox = outbox(record)
        outbox.add(event)
        outbox.add(event)
        XCTAssertEqual(outbox.waiting().count, 1)
        for index in 0...AlertClearOutbox.mostWaiting { outbox.add(.event(id: "noor@plan.example|e\(index)|lead")) }
        XCTAssertEqual(outbox.waiting().count, AlertClearOutbox.mostWaiting)
        XCTAssertTrue(record.said.contains { $0.hasPrefix("dropped 1 oldest") }, "\(record.said)")
    }

    func testTheServicesAnswerDecidesBetweenTryingAgainAndDropping() {
        XCTAssertEqual(AlertClearOutbox.answer(status: 200), .done)
        XCTAssertEqual(AlertClearOutbox.answer(status: 204), .done)
        XCTAssertEqual(AlertClearOutbox.answer(status: nil), .later)
        for status in [401, 403, 408, 429, 500, 503] { XCTAssertEqual(AlertClearOutbox.answer(status: status), .later, "\(status)") }
        for status in [400, 404, 413] { XCTAssertEqual(AlertClearOutbox.answer(status: status), .refused(status), "\(status)") }
    }
}
