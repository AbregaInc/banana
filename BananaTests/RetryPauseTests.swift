import XCTest

final class RetryPauseTests: XCTestCase {
    func testThePauseStartsShortDoublesAndStopsAtTheCap() {
        XCTAssertEqual(RetryPause.delay(streak: 1), 5)
        XCTAssertEqual(RetryPause.delay(streak: 2), 10)
        XCTAssertEqual(RetryPause.delay(streak: 3), 20)
        XCTAssertEqual(RetryPause.delay(streak: 6), 160)
        XCTAssertEqual(RetryPause.delay(streak: 7), 300)
        XCTAssertEqual(RetryPause.delay(streak: 500), 300)
        XCTAssertEqual(RetryPause.delay(streak: 0), 5)
        XCTAssertEqual(RetryPause.delay(streak: -3), 5)
    }

    func testTheServicesOwnWaitCountsOnlyWhenItIsLonger() {
        XCTAssertEqual(RetryPause.delay(streak: 1, hint: 60), 60)
        XCTAssertEqual(RetryPause.delay(streak: 3, hint: 2), 20)
        for bad in [-5, 0, .infinity, .nan] as [TimeInterval] {
            XCTAssertEqual(RetryPause.delay(streak: 2, hint: bad), 10, "\(bad)")
        }
        XCTAssertEqual(RetryPause.delay(streak: 1, hint: 86_400), 300)
    }

    func testJitterSpreadsDevicesApartAndNeverPastACapAndAQuarter() {
        XCTAssertEqual(RetryPause.delay(streak: 1, jitter: 1.25), 6.25)
        XCTAssertEqual(RetryPause.delay(streak: 99, jitter: 1.25), 375)
        XCTAssertEqual(RetryPause.delay(streak: 1, jitter: 0.1), 5, "jitter only ever adds")
        for _ in 0..<200 { XCTAssertTrue((1...1.25).contains(RetryPause.jitter())) }
    }

    func testOneRefusalPausesEveryChangeAndAnAcceptedOneEndsIt() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var gate = OperationBackoff()
        XCTAssertNil(gate.remaining(at: t))
        gate.refused(at: t)
        XCTAssertEqual(gate.remaining(at: t), 5)
        XCTAssertEqual(gate.remaining(at: t.addingTimeInterval(4.5)) ?? 0, 0.5, accuracy: 0.001)
        XCTAssertNil(gate.remaining(at: t.addingTimeInterval(5)))
        gate.refused(at: t.addingTimeInterval(5))
        XCTAssertEqual(gate.remaining(at: t.addingTimeInterval(5)), 10)
        gate.accepted()
        XCTAssertNil(gate.remaining(at: t.addingTimeInterval(5)))
        gate.refused(at: t.addingTimeInterval(6))
        XCTAssertEqual(gate.remaining(at: t.addingTimeInterval(6)), 5, "the streak started over")
    }

    func testAnUnsettledOperationKeepsBackingOffUpToHalfAnHour() {
        let held = PendingChangeResult.held("still running", seconds: 65)
        let waits = (1...12).map { held.retryDelay(streak: $0, jitter: 1) }
        XCTAssertEqual(waits, [65, 65, 65, 65, 80, 160, 320, 640, 1_280, 1_800, 1_800, 1_800])
        XCTAssertEqual(held.retryDelay(streak: 99, jitter: 1.25), 2_250)
        XCTAssertEqual(PendingChangeResult.temporary("offline").retryDelay(streak: 12, jitter: 1), 300,
                       "other temporary failures keep the five-minute cap")
        XCTAssertEqual(RetryPause.delay(streak: 9, cap: RetryPause.heldCap), 1_280)
    }
}

