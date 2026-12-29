import XCTest

@MainActor
final class SharedReadTests: XCTestCase {
    @MainActor
    private final class Source {
        var reads = 0
        var inFlight = 0
        var mostAtOnce = 0
        var fresh = false

        func read() async {
            reads += 1
            inFlight += 1
            mostAtOnce = max(mostAtOnce, inFlight)
            for _ in 0..<5 { await Task.yield() }
            fresh = true
            inFlight -= 1
        }
    }

    private static func pause() async {
        for _ in 0..<3 { await Task.yield() }
    }

    func testCallersThatWakeTogetherShareOneRead() async {
        let shared = SharedRead()
        let source = Source()
        let callers = (0..<4).map { _ in
            Task { @MainActor in
                await shared.run(after: { await Self.pause() }, if: { !source.fresh }) { await source.read() }
            }
        }
        for caller in callers { await caller.value }
        XCTAssertEqual(source.reads, 1)
        XCTAssertTrue(source.fresh)
        XCTAssertFalse(shared.isReading)
    }

    func testReadsThatMustHappenNeverOverlap() async {
        let shared = SharedRead()
        let source = Source()
        let callers = (0..<3).map { _ in
            Task { @MainActor in
                await shared.run(after: { await Self.pause() }, if: { true }) { await source.read() }
            }
        }
        for caller in callers { await caller.value }
        XCTAssertEqual(source.reads, 3)
        XCTAssertEqual(source.mostAtOnce, 1)
    }

    func testACallerArrivingDuringAReadWaitsForItAndSkipsWhenItLeftThingsFresh() async {
        let shared = SharedRead()
        let source = Source()
        let reading = expectation(description: "the first read is under way")
        let arrived = expectation(description: "the second caller arrived")
        var finishRead: CheckedContinuation<Void, Never>?
        let first = Task { @MainActor in
            await shared.run(after: {}, if: { !source.fresh }) {
                await withCheckedContinuation { finishRead = $0; reading.fulfill() }
                await source.read()
            }
        }
        await fulfillment(of: [reading], timeout: 10)
        XCTAssertTrue(shared.isReading)
        let second = Task { @MainActor in
            arrived.fulfill()
            await shared.run(after: {}, if: { !source.fresh }) { await source.read() }
        }
        await fulfillment(of: [arrived], timeout: 10)
        XCTAssertEqual(source.reads, 0)
        finishRead?.resume()
        await first.value
        await second.value
        XCTAssertEqual(source.reads, 1)
    }

    func testAFreshSourceIsNotReadAgainButAStaleOneIs() async {
        let shared = SharedRead()
        let source = Source()
        await shared.run(after: {}, if: { !source.fresh }) { await source.read() }
        await shared.run(after: {}, if: { !source.fresh }) { await source.read() }
        XCTAssertEqual(source.reads, 1)
        source.fresh = false
        await shared.run(after: {}, if: { !source.fresh }) { await source.read() }
        XCTAssertEqual(source.reads, 2)
    }
}
