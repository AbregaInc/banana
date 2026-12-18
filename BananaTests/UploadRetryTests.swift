import XCTest

@MainActor
final class UploadRetryTests: XCTestCase {
    func testAFailedAttemptIsTriedAgainAfterAGrowingWait() async {
        var attempts = 0
        var waits: [TimeInterval] = []
        let retry = UploadRetry(delay: { TimeInterval($0) }, sleep: { _ in }) {
            attempts += 1
            return attempts == 3
        }
        let recorder = UploadRetry(delay: { failures in waits.append(TimeInterval(failures)); return 0 }, sleep: { _ in }) {
            waits.count == 2
        }
        retry.now()
        await retry.settled()
        recorder.now()
        await recorder.settled()
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(retry.failures, 0, "a success ends the streak")
        XCTAssertEqual(waits, [1, 2], "each failure waits longer than the one before")
        XCTAssertTrue(retry.isIdle)
    }

    func testATriggerDuringAnAttemptRunsItOnceMoreAfterIt() async {
        var attempts = 0
        var release: CheckedContinuation<Void, Never>?
        var started: CheckedContinuation<Void, Never>?
        let retry = UploadRetry(sleep: { _ in }) {
            attempts += 1
            if attempts == 1 {
                await withCheckedContinuation { continuation in
                    release = continuation
                    started?.resume()
                    started = nil
                }
            }
            return true
        }
        retry.now()
        if release == nil { await withCheckedContinuation { started = $0 } }
        retry.now()
        retry.now()
        release?.resume()
        await retry.settled()
        XCTAssertEqual(attempts, 2, "triggers that arrive mid-attempt fold into one more attempt")
    }

    func testATriggerCutsAWaitShort() async {
        var attempts = 0
        let retry = UploadRetry(delay: { _ in 300 }, sleep: { _ in try? await Task.sleep(for: .seconds(300)) }) {
            attempts += 1
            return attempts > 1
        }
        retry.now()
        while retry.nextWait == nil { await Task.yield() }
        XCTAssertEqual(retry.nextWait, 300)
        retry.now()
        await retry.settled()
        XCTAssertEqual(attempts, 2, "the network coming back or the app coming forward tries at once")
    }
}
