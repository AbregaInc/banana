import XCTest

@MainActor
final class LatestWorkLaneTests: XCTestCase {
    @MainActor
    private final class Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func pass() async { await withCheckedContinuation { waiting.append($0) } }
        func open() { let all = waiting; waiting = []; all.forEach { $0.resume() } }
    }

    private func turn() async { for _ in 0..<10 { await Task.yield() } }

    private func until(_ condition: @autoclosure () -> Bool) async {
        for _ in 0..<100_000 where !condition() { await Task.yield() }
    }

    func testSubmittingDoesNotWaitAndOnlyTheNewestWaitingWorkRuns() async {
        let gate = Gate()
        var started: [Int] = [], finished: [Int] = [], dropped: [Int] = []
        let lane = LatestWorkLane<Int>(run: { work in
            started.append(work)
            await gate.pass()
            finished.append(work)
        }, superseded: { dropped.append($0) })
        lane.submit(1)
        await until(started == [1])
        XCTAssertEqual(started, [1])
        lane.submit(2)
        lane.submit(3)
        lane.submit(4)
        await turn()
        XCTAssertEqual(started, [1], "started work is never overlapped")
        XCTAssertEqual(dropped, [2, 3])
        gate.open()
        await until(started == [1, 4])
        XCTAssertEqual(finished, [1])
        XCTAssertEqual(started, [1, 4], "the newest work always runs")
        gate.open()
        await lane.idle()
        XCTAssertEqual(finished, [1, 4])
        XCTAssertFalse(lane.isBusy)
    }

    func testTheLaneCanBeUsedAgainOnceIdle() async {
        var ran: [Int] = []
        let lane = LatestWorkLane<Int>(run: { ran.append($0) })
        lane.submit(1)
        await lane.idle()
        lane.submit(2)
        await lane.idle()
        XCTAssertEqual(ran, [1, 2])
    }
}
