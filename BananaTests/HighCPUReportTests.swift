import XCTest

final class HighCPUReportTests: XCTestCase {
    private func report(main: Double? = nil, work: [PowerTrace.Work] = [],
                        counters: [(view: String, count: Int)] = []) -> HighCPUReport {
        HighCPUReport(windowSeconds: 15, mainPercent: main, work: work, counters: counters, stormRate: 2)
    }

    func testNamesTheWorkInFlight() {
        let line = report(work: [.init(name: "whatsappArchive", count: 3), .init(name: "mailSync", count: 1)]).detail
        XCTAssertEqual(line, "over 15s — work: whatsappArchive×3, mailSync×1")
    }

    func testSaysWhenNoWorkWasRecorded() {
        XCTAssertEqual(report().detail, "over 15s — work: none recorded")
    }

    func testShowsTheMainThreadShare() {
        XCTAssertEqual(report(main: 4.6).detail, "over 15s, main 4% — work: none recorded")
        XCTAssertEqual(report(main: 0).detail, "over 15s, main 0% — work: none recorded")
    }

    func testLeavesOutCountersBelowTheStormRate() {
        let quiet = report(counters: [("ShellBottomBar", 8), ("toast↻", 5), ("RootView", 29)])
        XCTAssertEqual(quiet.detail, "over 15s — work: none recorded")
        XCTAssertEqual(quiet.stormText, "")
    }

    func testShowsCountersAtOrAboveTheStormRate() {
        let loud = report(main: 22, work: [.init(name: "recompute", count: 2)],
                          counters: [("toast↻", 45), ("RootView", 30), ("ShellBottomBar", 29)])
        XCTAssertEqual(loud.detail, "over 15s, main 22% — work: recompute×2 — redraws: toast↻×45 RootView×30")
    }

    func testMainThreadPercentIsTheDeltaOverTheWindow() throws {
        XCTAssertEqual(try XCTUnwrap(HighCPUReport.percent(from: 10, to: 10.6, over: 15)), 4, accuracy: 0.001)
        XCTAssertEqual(HighCPUReport.percent(from: 10, to: 9, over: 15), 0)
        XCTAssertNil(HighCPUReport.percent(from: nil, to: 10, over: 15))
        XCTAssertNil(HighCPUReport.percent(from: 10, to: nil, over: 15))
        XCTAssertNil(HighCPUReport.percent(from: 10, to: 11, over: 0))
    }

    func testAWindowCountsFinishedAndRunningSpansOnce() {
        let name = "test-\(UUID().uuidString)"
        let count = { PowerTrace.drainWindow().first { $0.name == name }?.count }
        PowerTrace.end(PowerTrace.begin(name))
        PowerTrace.end(PowerTrace.begin(name))
        let running = PowerTrace.begin(name)
        XCTAssertEqual(count(), 3)
        XCTAssertEqual(count(), 1)
        PowerTrace.end(running)
        XCTAssertEqual(count(), 1)
        XCTAssertNil(count())
    }

    func testDrainingAWindowLeavesThePowerSummaryItsOwnCounts() {
        let name = "test-\(UUID().uuidString)"
        PowerTrace.end(PowerTrace.begin(name))
        _ = PowerTrace.drainWindow()
        XCTAssertTrue(PowerTrace.drainSummary().contains("\(name)×1/"))
    }

    func testWindowOrdersByCountThenName() {
        let prefix = "test-\(UUID().uuidString)"
        PowerTrace.end(PowerTrace.begin(prefix + "-b"))
        PowerTrace.end(PowerTrace.begin(prefix + "-a"))
        PowerTrace.end(PowerTrace.begin(prefix + "-c"))
        PowerTrace.end(PowerTrace.begin(prefix + "-c"))
        let mine = PowerTrace.drainWindow().filter { $0.name.hasPrefix(prefix) }
        XCTAssertEqual(mine, [.init(name: prefix + "-c", count: 2), .init(name: prefix + "-a", count: 1),
                              .init(name: prefix + "-b", count: 1)])
    }
}
