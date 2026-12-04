import SwiftUI
import XCTest

final class ForegroundCascadeRulesTests: XCTestCase {

    private func settled() -> ForegroundCascadeRules {
        var rules = ForegroundCascadeRules()
        _ = rules.phaseChanged(from: .inactive, to: .active)
        return rules
    }

    func testTheFirstActivationOfAProcessRunsEverything() {
        var rules = ForegroundCascadeRules()
        let plan = rules.phaseChanged(from: .inactive, to: .active)
        XCTAssertEqual(plan, .fullReturn)
        XCTAssertTrue(plan.runsNetworkAndSync)
        XCTAssertTrue(plan.rereadsPermissions)
    }

    func testAProcessLaunchedInTheBackgroundStillRunsEverythingWhenFirstShown() {
        var rules = ForegroundCascadeRules()
        _ = rules.phaseChanged(from: .inactive, to: .background)
        XCTAssertEqual(rules.phaseChanged(from: .background, to: .active), .fullReturn)
    }

    func testAGlanceReReadsPermissionsButLeavesTheNetworkAlone() {
        var rules = settled()
        _ = rules.phaseChanged(from: .active, to: .inactive)
        let plan = rules.phaseChanged(from: .inactive, to: .active)
        XCTAssertEqual(plan, .glance)
        XCTAssertFalse(plan.runsNetworkAndSync, "Control Center must not spend CloudKit")
        XCTAssertTrue(plan.rereadsPermissions,
                      "a permission alert returns through inactive → active; the grant must be noticed")
    }

    func testEveryGlanceInARowIsStillAGlance() {
        var rules = settled()
        for _ in 0..<5 {
            _ = rules.phaseChanged(from: .active, to: .inactive)
            XCTAssertEqual(rules.phaseChanged(from: .inactive, to: .active), .glance)
        }
    }

    func testLeavingTheForegroundForAGlanceDoesNotCountAsLeavingTheApp() {
        var rules = settled()
        XCTAssertEqual(rules.phaseChanged(from: .active, to: .inactive), .none)
        XCTAssertFalse(rules.cameFromBackground)
    }

    func testReturningFromTheBackgroundRunsEverything() {
        var rules = settled()
        _ = rules.phaseChanged(from: .active, to: .inactive)
        _ = rules.phaseChanged(from: .inactive, to: .background)
        _ = rules.phaseChanged(from: .background, to: .inactive)
        let plan = rules.phaseChanged(from: .inactive, to: .active)
        XCTAssertEqual(plan, .fullReturn)
        XCTAssertTrue(plan.runsNetworkAndSync)
        XCTAssertTrue(plan.rereadsPermissions)
    }

    func testTheInactiveStepOnTheWayBackDoesNotForgetTheBackground() {
        var rules = settled()
        _ = rules.phaseChanged(from: .inactive, to: .background)
        XCTAssertTrue(rules.cameFromBackground)
        _ = rules.phaseChanged(from: .background, to: .inactive)
        XCTAssertTrue(rules.cameFromBackground)
    }

    func testAGlanceAfterARealReturnIsAGlanceAgain() {
        var rules = settled()
        _ = rules.phaseChanged(from: .inactive, to: .background)
        XCTAssertEqual(rules.phaseChanged(from: .inactive, to: .active), .fullReturn)
        _ = rules.phaseChanged(from: .active, to: .inactive)
        XCTAssertEqual(rules.phaseChanged(from: .inactive, to: .active), .glance,
                       "the return is paid for once, not on every activation after it")
    }

    func testEveryBackgroundTripIsItsOwnReturn() {
        var rules = settled()
        for _ in 0..<3 {
            _ = rules.phaseChanged(from: .inactive, to: .background)
            XCTAssertEqual(rules.phaseChanged(from: .inactive, to: .active), .fullReturn)
        }
    }

    func testComingStraightFromTheBackgroundIsAReturnEvenIfTheDepartureWasNotSeen() {
        var rules = settled()
        XCTAssertEqual(rules.phaseChanged(from: .background, to: .active), .fullReturn)
    }

    func testOnlyAnActivationRunsAnything() {
        var rules = settled()
        let inactive = rules.phaseChanged(from: .active, to: .inactive)
        let background = rules.phaseChanged(from: .inactive, to: .background)
        XCTAssertEqual(inactive, .none)
        XCTAssertEqual(background, .background)
        for plan in [inactive, background] {
            XCTAssertFalse(plan.rereadsPermissions)
            XCTAssertFalse(plan.runsNetworkAndSync)
        }
    }

    func testTheBackgroundStopsThePollAndNothingElseDoes() {
        var rules = settled()
        XCTAssertFalse(rules.phaseChanged(from: .active, to: .inactive).stopsPolling,
                       "a glance is still on screen")
        XCTAssertTrue(rules.phaseChanged(from: .inactive, to: .background).stopsPolling)
        XCTAssertFalse(rules.phaseChanged(from: .background, to: .inactive).stopsPolling)
        XCTAssertFalse(rules.phaseChanged(from: .inactive, to: .active).stopsPolling)
        XCTAssertFalse(rules.phaseChanged(from: .active, to: .inactive).stopsPolling)
    }

    func testEveryBackgroundTripStopsThePoll() {
        var rules = ForegroundCascadeRules()
        _ = rules.phaseChanged(from: .inactive, to: .active)
        for _ in 0..<3 {
            XCTAssertTrue(rules.phaseChanged(from: .active, to: .background).stopsPolling)
            _ = rules.phaseChanged(from: .background, to: .active)
        }
    }
}
