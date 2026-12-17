import XCTest

final class PowerSamplingTests: XCTestCase {
    func testABackgroundLaunchIsSampledWithinSixSecondsOfWaking() {
        let interval = PowerSampling.interval(perfTrace: false, visible: false, playing: false, suspendable: true)
        XCTAssertLessThanOrEqual(interval + PowerSampling.tolerance(for: interval), 6)
    }

    func testVisibleScreensPlaybackAndTheMacKeepTheirCadence() {
        XCTAssertEqual(PowerSampling.interval(perfTrace: false, visible: true, playing: false, suspendable: true), 15)
        XCTAssertEqual(PowerSampling.interval(perfTrace: false, visible: false, playing: true, suspendable: true), 30)
        XCTAssertEqual(PowerSampling.interval(perfTrace: false, visible: true, playing: false, suspendable: false), 20)
        XCTAssertEqual(PowerSampling.interval(perfTrace: true, visible: false, playing: true, suspendable: true), 5)
    }

    func testToleranceNeverExceedsFiveSeconds() {
        XCTAssertEqual(PowerSampling.tolerance(for: 5), 1)
        XCTAssertEqual(PowerSampling.tolerance(for: 60), 5)
    }

    func testABurstThenASuspensionAveragesTheSameHoweverOftenItWasSampled() {
        var often = PowerWindow()
        often.add(cpuSeconds: 20, over: 5)
        often.add(cpuSeconds: 20, over: 5)
        often.add(cpuSeconds: 0.4, over: 463)
        var once = PowerWindow()
        once.add(cpuSeconds: 40.4, over: 473)

        XCTAssertEqual(often.averagePercent, once.averagePercent, accuracy: 0.0001)
        XCTAssertEqual(often.averagePercent, 40.4 / 473 * 100, accuracy: 0.0001)
        XCTAssertEqual(often.maxPercent, 400, accuracy: 0.0001)
    }

    func testEvenWindowsAverageLikeTheirSamples() {
        var window = PowerWindow()
        for used in [1.5, 4.5, 3.0, 3.0] { window.add(cpuSeconds: used, over: 15) }
        XCTAssertEqual(window.averagePercent, 20, accuracy: 0.0001)
        XCTAssertEqual(window.maxPercent, 30, accuracy: 0.0001)
    }

    func testAnEmptyWindowReadsZero() {
        XCTAssertEqual(PowerWindow().averagePercent, 0)
    }
}
