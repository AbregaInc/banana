import XCTest
import HealthKit

@MainActor
final class HealthAuthorizationTests: XCTestCase {
    func testBlockedHealthServiceLeavesTheMainActorAvailable() async {
        let began = expectation(description: "permission read started")
        let release = DispatchSemaphore(value: 0)
        let reading = Task { @MainActor in
            await HealthAuthorization.read {
                began.fulfill()
                let offMain = !Thread.isMainThread
                let released = release.wait(timeout: .now() + 2) == .success
                return offMain && released
            }
        }
        await fulfillment(of: [began], timeout: 1)
        release.signal()
        let completedOffMain = await reading.value
        XCTAssertTrue(completedOffMain)
    }

    func testPermissionAnswerIsPreserved() async {
        for answer in [HKAuthorizationStatus.notDetermined, .sharingDenied, .sharingAuthorized] {
            let read = await HealthAuthorization.read { answer }
            XCTAssertEqual(read, answer)
        }
    }
}
