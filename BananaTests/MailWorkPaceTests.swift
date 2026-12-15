import XCTest

final class MailWorkPaceTests: XCTestCase {

    private let fifth = MailWorkPace.paced(share: 0.2)

    private func pace(_ role: MailDeviceRole,
                      onMains: Bool = false,
                      lowPower: Bool = false,
                      hot: Bool = false,
                      overnight: Bool = false,
                      mailVisible: Bool = true,
                      appActive: Bool = true) -> MailWorkPace {
        MailWorkPace.current(
            role: role,
            power: MailPower(onMains: onMains, lowPowerMode: lowPower, thermalFairOrWorse: hot),
            insideOvernightTask: overnight, mailVisible: mailVisible, appActive: appActive)
    }

    func testInsideTheOvernightTaskAPhoneRunsFull() {
        XCTAssertEqual(pace(.phone, onMains: true, overnight: true, mailVisible: false, appActive: false), .full)
        XCTAssertEqual(pace(.pad, onMains: true, overnight: true, mailVisible: false, appActive: false), .full)
    }

    func testInsideTheOvernightTaskItRunsFullOnBatteryToo() {
        XCTAssertEqual(pace(.phone, onMains: false, overnight: true, mailVisible: false, appActive: false), .full)
    }

    func testAMacOnMainsRunsFull() {
        XCTAssertEqual(pace(.mac, onMains: true), .full)
        XCTAssertEqual(pace(.mac, onMains: true, mailVisible: false, appActive: false), .full)
    }

    func testAMacOnBatteryRunsAtAFifthOfACore() {
        XCTAssertEqual(pace(.mac, onMains: false), fifth)
        XCTAssertEqual(pace(.mac, onMains: false, mailVisible: false, appActive: false), fifth)
    }

    func testAPhoneOrPadWithMailOnScreenRunsAtAFifthOfACore() {
        for role in [MailDeviceRole.phone, .pad] {
            XCTAssertEqual(pace(role, onMains: false), fifth, "\(role) on battery")
            XCTAssertEqual(pace(role, onMains: true), fifth, "\(role) charging: only a Mac on mains runs full")
        }
    }

    func testAWarmDeviceDoesNoLocalWork() {
        for role in [MailDeviceRole.phone, .pad, .mac] {
            XCTAssertEqual(pace(role, onMains: true, hot: true), .stopped, "\(role) on mains")
            XCTAssertEqual(pace(role, onMains: false, hot: true), .stopped, "\(role) on battery")
        }
    }

    func testLowPowerModeDoesNoLocalWork() {
        for role in [MailDeviceRole.phone, .pad, .mac] {
            XCTAssertEqual(pace(role, onMains: true, lowPower: true), .stopped, "\(role) on mains")
            XCTAssertEqual(pace(role, onMains: false, lowPower: true), .stopped, "\(role) on battery")
        }
    }

    func testAPhoneOrPadWithMailNotOnScreenDoesNoLocalWork() {
        for role in [MailDeviceRole.phone, .pad] {
            XCTAssertEqual(pace(role, mailVisible: false), .stopped, "\(role)")
            XCTAssertEqual(pace(role, onMains: true, mailVisible: false), .stopped, "\(role) charging")
        }
    }

    func testAPhoneOrPadWhoseAppIsNotActiveDoesNoLocalWork() {
        for role in [MailDeviceRole.phone, .pad] {
            XCTAssertEqual(pace(role, appActive: false), .stopped, "\(role)")
            XCTAssertEqual(pace(role, mailVisible: true, appActive: false), .stopped)
        }
    }

    func testAMacIsNotStoppedByAnInactiveAppOrMailBeingOffScreen() {
        XCTAssertNotEqual(pace(.mac, mailVisible: false, appActive: false), .stopped)
        XCTAssertNotEqual(pace(.mac, onMains: true, mailVisible: false, appActive: false), .stopped)
    }

    func testInvariant31StopsTheOvernightTaskToo_WhenTheDeviceIsWarmOrInLowPowerMode() {
        XCTAssertEqual(pace(.phone, onMains: true, hot: true, overnight: true, mailVisible: false, appActive: false), .stopped)
        XCTAssertEqual(pace(.phone, onMains: true, lowPower: true, overnight: true, mailVisible: false, appActive: false), .stopped)
    }

    func testAPacedPassSleepsFourTimesAsLongAsItWorked() {
        XCTAssertEqual(try XCTUnwrap(fifth.pause(afterWorking: 0.05)), 0.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(fifth.pause(afterWorking: 0.01)), 0.04, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(fifth.pause(afterWorking: 0)), 0, accuracy: 1e-9)
    }

    func testThePauseLeavesWorkAsTheShareOfTheTimeElapsed() {
        for share in [0.1, 0.2, 0.25, 0.5] {
            let work = 0.05
            let pause = MailWorkPace.paced(share: share).pause(afterWorking: work)
            XCTAssertEqual(work / (work + (pause ?? 0)), share, accuracy: 1e-9, "share \(share)")
        }
    }

    func testAFullPassNeverPausesAndAStoppedOneDoesNoWork() {
        XCTAssertEqual(MailWorkPace.full.pause(afterWorking: 10), 0)
        XCTAssertNil(MailWorkPace.stopped.pause(afterWorking: 0.05))
    }

    func testAPaceThatIsNotASensibleShareIsReadSafely() {
        XCTAssertNil(MailWorkPace.paced(share: 0).pause(afterWorking: 0.05), "a share of nothing does no work")
        XCTAssertNil(MailWorkPace.paced(share: -1).pause(afterWorking: 0.05))
        XCTAssertEqual(MailWorkPace.paced(share: 1).pause(afterWorking: 0.05), 0)
        XCTAssertEqual(MailWorkPace.paced(share: 2).pause(afterWorking: 0.05), 0)
    }

    func testTheNumbersOf4_12AreTheDocuments() {
        XCTAssertEqual(MailKnobs.syncBatchMessages, 20)
        XCTAssertEqual(MailKnobs.groupCommitChanges, 50)
        XCTAssertEqual(MailKnobs.checkpointOverBytes, 8 * 1_048_576)
        XCTAssertEqual(MailKnobs.backgroundReadRows, 500)
        XCTAssertEqual(MailKnobs.indexerBatchMessages, 50)
        XCTAssertEqual(MailKnobs.deliveryDebounce, 1.5)
        XCTAssertEqual(MailKnobs.deliveryDebounceCeiling, 5)
        XCTAssertEqual(MailKnobs.pollInterval, 60)
        XCTAssertEqual(MailKnobs.verifyBatchMessages, 50)
        XCTAssertEqual(MailKnobs.maxInFlight, 4)
        XCTAssertEqual(MailKnobs.pacedShare, 0.2)
        XCTAssertEqual(MailKnobs.pacedPiece, 0.050)
    }

    func testSharedGaugeCoordinatesConcurrentPacedCallersAndChecksMains() throws {
        final class FakeClock: @unchecked Sendable {
            var now = ContinuousClock.now
        }
        let clock = FakeClock()
        let gauge = MailPaceGauge(clock: { clock.now })
        gauge.setVisible(true)
        gauge.setOnMains { false }

        let p1 = try XCTUnwrap(gauge.pause(afterWorking: 0.05))
        XCTAssertEqual(p1, 0.20, accuracy: 1e-9)

        let p2 = try XCTUnwrap(gauge.pause(afterWorking: 0.05))
        XCTAssertEqual(p2, 0.45, accuracy: 1e-9)

        clock.now += .milliseconds(250)
        let p3 = try XCTUnwrap(gauge.pause(afterWorking: 0.05))
        XCTAssertEqual(p3, 0.45, accuracy: 1e-9)

        gauge.setOnMains { true }
        #if os(macOS)
        XCTAssertEqual(gauge.pace(), .full)
        XCTAssertEqual(try XCTUnwrap(gauge.pause(afterWorking: 0.5)), 0, accuracy: 1e-9)
        #else
        XCTAssertEqual(gauge.pace(), fifth)
        XCTAssertEqual(try XCTUnwrap(gauge.pause(afterWorking: 0.5)), 2.95, accuracy: 1e-9)
        gauge.setVisible(false)
        XCTAssertEqual(gauge.pace(), .stopped)
        XCTAssertNil(gauge.pause(afterWorking: 0.05))
        #endif
    }
}
