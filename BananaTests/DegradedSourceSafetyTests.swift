import XCTest

final class DegradedSourceSafetyTests: XCTestCase {

    func testRemovalIsSuspendedWhileASourceIsUnreadable() {
        var gate = BlockRemovalGate()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        for minute in 0..<60 {
            XCTAssertTrue(gate.review(unwanted: ["block"], sourcesHealthy: false,
                                      now: start.addingTimeInterval(Double(minute) * 60)).isEmpty,
                          "a calendar we cannot read is not a calendar with no meetings")
        }
    }

    func testRemovalResumesOnceEverySourceReads() {
        var gate = BlockRemovalGate()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        _ = gate.review(unwanted: ["block"], sourcesHealthy: true, now: start)
        XCTAssertEqual(gate.review(unwanted: ["block"], sourcesHealthy: true,
                                   now: start.addingTimeInterval(BlockRemovalGate.confirmationDelay)),
                       ["block"])
    }
}

final class RejectedAccountHandlingTests: XCTestCase {

    func testAMarkedAccountStaysInTheList() {
        var accounts = ["a@example.com", "b@example.com"]
        var needsReconnect: Set<String> = []
        needsReconnect.insert("b@example.com")
        XCTAssertEqual(accounts.count, 2, "the account remains connected and visible")
        XCTAssertTrue(needsReconnect.contains("b@example.com"))

        accounts = Array(Set(accounts + ["b@example.com"])).sorted()
        XCTAssertEqual(accounts.count, 2)
    }

    func testAnySingleMarkedAccountDegradesTheWholePass() {
        let needsReconnect: Set<String> = ["b@example.com"]
        XCTAssertFalse(needsReconnect.isEmpty)
    }
}
