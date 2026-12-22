import XCTest

final class WorkoutStartGateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    private func decide(
        recording: Bool = false,
        recovering: Bool = false,
        session: Bool = false,
        builder: Bool = false,
        endRequestedAt: Date? = nil
    ) -> WorkoutStartDecision {
        WorkoutStartGate.decision(
            isRecording: recording, isRecovering: recovering, hasSession: session, hasBuilder: builder,
            healthKitEndRequestedAt: endRequestedAt, now: now)
    }

    func testWatchRequiresAnUnexpiredPhoneGrantWithinPolicyLifetime() {
        for invalid in [nil, 0, 999, 1000, 1901, Double.infinity, Double.nan] {
            XCTAssertNil(WorkoutStartGate.remainingAccess(expiresAt: invalid, now: now))
        }
        XCTAssertEqual(WorkoutStartGate.remainingAccess(expiresAt: 1900, now: now), 900)
        XCTAssertEqual(WorkoutStartGate.remainingAccess(expiresAt: 1001, now: now), 1)
    }

    func testAnIdleRecorderStarts() {
        XCTAssertEqual(decide(), .proceed)
    }

    func testAWorkoutAlreadyRunningIsRefusedQuietly() {
        XCTAssertEqual(decide(recording: true), .refuse(message: nil))
    }

    func testEveryOtherRefusalSaysWhy() {
        guard case .refuse(let recovering) = decide(recovering: true) else { return XCTFail("recovering must refuse") }
        XCTAssertNotNil(recovering)
        guard case .refuse(let closing) = decide(endRequestedAt: now.addingTimeInterval(-2)) else {
            return XCTFail("a HealthKit end in flight must refuse")
        }
        XCTAssertNotNil(closing)
    }

    func testAHealthKitEndThatNeverReturnsStopsBlockingStart() {
        let stuck = now.addingTimeInterval(-(WorkoutStartGate.healthKitEndTimeout + 1))
        XCTAssertEqual(decide(endRequestedAt: stuck), .proceed)
        XCTAssertEqual(decide(session: true, endRequestedAt: stuck), .endStaleSessionThenProceed)
    }

    func testALeftoverSessionIsEndedInsteadOfBlockingStartForever() {
        XCTAssertEqual(decide(session: true), .endStaleSessionThenProceed)
        XCTAssertEqual(decide(builder: true), .endStaleSessionThenProceed)
    }
}
