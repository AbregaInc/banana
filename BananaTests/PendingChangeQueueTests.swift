import XCTest

@MainActor
final class PendingChangeQueueTests: XCTestCase {
    private struct Note: Codable, Sendable, Equatable {
        var key: String
        var text: String
    }

    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private var folder: URL!
    private let clock = Clock()
    private var sent: [Note] = []
    private var answers: [PendingChangeResult] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var file: URL { folder.appendingPathComponent("changes.json") }

    private func queue(starting: Bool = true) -> PendingChangeQueue<Note> {
        let queue = PendingChangeQueue<Note>(file: file, now: { [clock] in clock.now }, jitter: { 1 })
        if starting {
            queue.start { [weak self] entry in
                guard let self else { return .done }
                sent.append(entry.change)
                return answers.isEmpty ? .done : answers.removeFirst()
            }
        }
        return queue
    }

    func testSavingAChangeFitsInsideOneFrameEvenWithABacklog() throws {
        let queue = queue(starting: false)
        let request = String(repeating: "x", count: 2_000)
        for index in 0..<20 {
            try queue.enqueue(Note(key: "old-\(index)", text: request), holdUntil: clock.now.addingTimeInterval(3_600))
        }
        var durations: [Double] = []
        for index in 0..<200 {
            let started = DispatchTime.now().uptimeNanoseconds
            let id = try queue.enqueue(Note(key: "tap-\(index)", text: request), holdUntil: clock.now.addingTimeInterval(8))
            durations.append(Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
            queue.discard(id)
        }
        durations.sort()
        let median = durations[durations.count / 2], p95 = durations[durations.count * 95 / 100]
        print("PENDING-CHANGE-SAVE ms median=\(String(format: "%.2f", median)) p95=\(String(format: "%.2f", p95)) max=\(String(format: "%.2f", durations.last ?? 0))")
        let budget = CostBudget(self)
        budget.expect(p95, below: 8.3, "p95 save")
        try budget.finish()
    }

    func testAChangeIsOnDiskBeforeItIsShownAndSurvivesARelaunch() throws {
        let first = queue(starting: false)
        let id = try first.enqueue(Note(key: "a", text: "Lunch with Noor"))
        XCTAssertEqual(first.changes.map(\.id), [id])
        let relaunched = queue(starting: false)
        XCTAssertEqual(relaunched.entry(id)?.change.text, "Lunch with Noor")
        XCTAssertEqual(relaunched.entry(id)?.state, .waiting)
    }

    func testAChangeLeftSendingIsSentAgainAfterARelaunch() async throws {
        var interrupted = PendingChange(id: UUID(), change: Note(key: "a", text: "Delete"), createdAt: clock.now)
        interrupted.state = .sending
        interrupted.attempts = 1
        try JSONEncoder().encode([interrupted]).write(to: file)
        let relaunched = queue(starting: false)
        XCTAssertEqual(relaunched.changes.first?.state, .waiting)
        XCTAssertEqual(relaunched.changes.first?.attempts, 2, "the interrupted send counts, so the next one checks first")
        relaunched.start { [weak self] entry in
            self?.sent.append(entry.change)
            return .done
        }
        await relaunched.drain()
        XCTAssertEqual(sent, [Note(key: "a", text: "Delete")])
        XCTAssertTrue(relaunched.changes.isEmpty)
    }

    func testAnOfflineFailureWaitsThenRetriesOnItsOwn() async throws {
        answers = [.temporary("The Internet connection appears to be offline.")]
        let queue = queue()
        let id = try queue.enqueue(Note(key: "a", text: "Reply"))
        await queue.drain()
        let waiting = try XCTUnwrap(queue.entry(id))
        XCTAssertEqual(waiting.state, .waiting)
        XCTAssertEqual(waiting.attempts, 1)
        XCTAssertEqual(waiting.retryAt, clock.now.addingTimeInterval(RetryPause.delay(streak: 1)))
        XCTAssertTrue(waiting.isRetrying)

        await queue.drain()
        XCTAssertEqual(sent.count, 1, "nothing is resent before the pause ends")

        clock.now = try XCTUnwrap(waiting.retryAt)
        await queue.drain()
        XCTAssertEqual(sent.count, 2)
        XCTAssertNil(queue.entry(id))
        XCTAssertTrue(self.queue(starting: false).changes.isEmpty, "the confirmed change leaves the disk too")
    }

    func testARefusalStaysVisibleUntilTheyRetryOrDiscard() async throws {
        answers = [.refused("Forbidden"), .refused("Forbidden")]
        let queue = queue()
        let id = try queue.enqueue(Note(key: "a", text: "Edit"))
        await queue.drain()
        XCTAssertEqual(queue.entry(id)?.state, .failed)
        XCTAssertEqual(queue.entry(id)?.lastError, "Forbidden")

        clock.now = clock.now.addingTimeInterval(3_600)
        await queue.drain()
        XCTAssertEqual(sent.count, 1, "a refusal is never resent by itself")
        XCTAssertEqual(self.queue(starting: false).entry(id)?.state, .failed, "the refusal survives a relaunch")

        queue.retry(id)
        await queue.drain()
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(queue.entry(id)?.state, .failed)

        queue.discard(id)
        XCTAssertNil(queue.entry(id))
        XCTAssertTrue(self.queue(starting: false).changes.isEmpty)
    }

    func testAHeldChangeWaitsForItsUndoWindow() async throws {
        let queue = queue()
        let kept = try queue.enqueue(Note(key: "a", text: "Delete"), holdUntil: clock.now.addingTimeInterval(8))
        let undone = try queue.enqueue(Note(key: "b", text: "Delete"), holdUntil: clock.now.addingTimeInterval(8))
        await queue.drain()
        XCTAssertTrue(sent.isEmpty)

        queue.discard(undone)
        queue.release(kept)
        await queue.drain()
        XCTAssertEqual(sent, [Note(key: "a", text: "Delete")])
        XCTAssertTrue(queue.changes.isEmpty)
    }

    func testAHeldChangeGoesOutAfterARelaunchOnceItsWindowHasPassed() async throws {
        let first = queue(starting: false)
        try first.enqueue(Note(key: "a", text: "Delete"), holdUntil: clock.now.addingTimeInterval(8))
        clock.now = clock.now.addingTimeInterval(60)
        let relaunched = queue(starting: false)
        XCTAssertEqual(relaunched.changes.first?.state, .waiting)
        XCTAssertEqual(relaunched.changes.first?.attempts, 0, "a held change was never sent")
        relaunched.start { [weak self] entry in
            self?.sent.append(entry.change)
            return .done
        }
        await relaunched.drain()
        XCTAssertEqual(sent, [Note(key: "a", text: "Delete")])
    }

    func testANewerChangeReplacesAnUnsentOne() throws {
        let queue = queue(starting: false)
        try queue.enqueue(Note(key: "a", text: "Yes"))
        try queue.enqueue(Note(key: "b", text: "Yes"))
        try queue.enqueue(Note(key: "a", text: "Maybe"), replacing: { $0.key == "a" })
        XCTAssertEqual(queue.changes.map(\.change), [Note(key: "b", text: "Yes"), Note(key: "a", text: "Maybe")])
    }

    func testAChangeReplacedWhileSendingIsNeverRetriedAfterTheNewerOne() async throws {
        let queue = queue(starting: false)
        var replacement: UUID?
        queue.start { [weak self] entry in
            self?.sent.append(entry.change)
            guard replacement == nil else { return .done }
            replacement = try? queue.enqueue(Note(key: "a", text: "No"), replacing: { $0.key == "a" })
            XCTAssertEqual(queue.entry(entry.id)?.supersededBy, replacement)
            return .temporary("timed out")
        }
        try queue.enqueue(Note(key: "a", text: "Yes"))
        await queue.drain()
        clock.now = clock.now.addingTimeInterval(3_600)
        await queue.drain()
        XCTAssertEqual(sent.map(\.text), ["Yes", "No"])
        XCTAssertTrue(queue.changes.isEmpty)
    }

    func testAReplacedChangeCutOffMidSendIsDroppedAfterARelaunch() async throws {
        let newer = PendingChange(id: UUID(), change: Note(key: "a", text: "No"), createdAt: clock.now)
        var older = PendingChange(id: UUID(), change: Note(key: "a", text: "Yes"), createdAt: clock.now)
        older.state = .sending
        older.supersededBy = newer.id
        try JSONEncoder().encode([older, newer]).write(to: file)
        let relaunched = queue()
        XCTAssertEqual(relaunched.changes.map(\.id), [newer.id])
        await relaunched.drain()
        XCTAssertEqual(sent, [Note(key: "a", text: "No")])
    }

    func testUndoingTheNewerChangeKeepsTheOneStillSending() async throws {
        let queue = queue(starting: false)
        var undone = false
        queue.start { [weak self, clock] entry in
            self?.sent.append(entry.change)
            guard !undone else { return .done }
            undone = true
            if let held = try? queue.enqueue(Note(key: "a", text: "No"), holdUntil: clock.now.addingTimeInterval(8),
                                             replacing: { $0.key == "a" }) {
                XCTAssertEqual(queue.entry(entry.id)?.supersededBy, held)
                queue.discard(held)
            }
            XCTAssertNil(queue.entry(entry.id)?.supersededBy)
            return .temporary("timed out")
        }
        try queue.enqueue(Note(key: "a", text: "Yes"))
        await queue.drain()
        XCTAssertEqual(queue.changes.map(\.change.text), ["Yes"])
        clock.now = clock.now.addingTimeInterval(3_600)
        await queue.drain()
        XCTAssertEqual(sent.map(\.text), ["Yes", "Yes"])
        XCTAssertTrue(queue.changes.isEmpty)
    }

    func testAChangeWhoseReplacementIsGoneIsSentAfterARelaunch() async throws {
        var older = PendingChange(id: UUID(), change: Note(key: "a", text: "Yes"), createdAt: clock.now)
        older.state = .sending
        older.supersededBy = UUID()
        try JSONEncoder().encode([older]).write(to: file)
        let relaunched = queue()
        XCTAssertEqual(relaunched.changes.map(\.id), [older.id])
        XCTAssertNil(relaunched.changes.first?.supersededBy)
        await relaunched.drain()
        XCTAssertEqual(sent, [Note(key: "a", text: "Yes")])
    }

    func testAChangeThatCannotBeSavedIsRefusedAndNotShown() throws {
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let queue = queue(starting: false)
        XCTAssertThrowsError(try queue.enqueue(Note(key: "a", text: "Edit")))
        XCTAssertTrue(queue.changes.isEmpty)
    }

    func testAnUnreadableFileIsSetAsideAndReported() throws {
        try Data("not json".utf8).write(to: file)
        let queue = queue(starting: false)
        XCTAssertTrue(queue.changes.isEmpty)
        XCTAssertNotNil(queue.restoreProblem)
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".corrupt-") }
        XCTAssertEqual(kept.count, 1, "the unreadable file is kept for recovery")
    }

    func testEachAnswerIsReportedOnceItIsSaved() async throws {
        answers = [.temporary("offline"), .refused("no")]
        let queue = queue()
        var settled: [(String, PendingChangeResult, PendingChangeState?)] = []
        queue.onSettled = { entry, result in settled.append((entry.change.key, result, queue.entry(entry.id)?.state)) }
        try queue.enqueue(Note(key: "a", text: "Read"))
        await queue.drain()
        clock.now = clock.now.addingTimeInterval(10)
        await queue.drain()
        try queue.enqueue(Note(key: "b", text: "Read"))
        await queue.drain()
        XCTAssertEqual(settled.map(\.0), ["a", "a", "b"])
        XCTAssertEqual(settled.map(\.1), [.temporary("offline"), .refused("no"), .done])
        XCTAssertEqual(settled.map(\.2), [.waiting, .failed, nil])
    }

    func testOnlyConnectionProblemsCountAsTemporary() {
        XCTAssertTrue(PendingChangeRules.isTemporary(URLError(.notConnectedToInternet)))
        XCTAssertTrue(PendingChangeRules.isTemporary(URLError(.timedOut)))
        XCTAssertTrue(PendingChangeRules.isTemporary(CancellationError()))
        XCTAssertFalse(PendingChangeRules.isTemporary(URLError(.badURL)))
        XCTAssertFalse(PendingChangeRules.isTemporary(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertEqual(PendingChangeRules.result(of: URLError(.badURL)),
                       .refused(URLError(.badURL).localizedDescription))
    }
}
