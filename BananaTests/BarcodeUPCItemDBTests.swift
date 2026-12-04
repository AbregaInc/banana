import XCTest

final class BarcodeUPCItemDBTests: XCTestCase {
    private func fixture(_ key: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "UPCItemDBFixtures", withExtension: "json"))
        let all = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        return Data(try XCTUnwrap(all[key]).utf8)
    }

    func testRealSuccessResponseParses() throws {
        guard case .found(let fields) = BarcodeProductLookup.parseUPCItemDBResponse(try fixture("natureMadeD3")) else {
            return XCTFail("expected .found")
        }
        XCTAssertEqual(fields.source, .upcItemDB)
        XCTAssertTrue(fields.name.contains("Vitamin D3"), fields.name)
        XCTAssertEqual(fields.brand, "Nature Made")
    }

    func testRealNotFoundResponseParsesAsNotFound() throws {
        XCTAssertEqual(BarcodeProductLookup.parseUPCItemDBResponse(try fixture("notFound")), .notFound)
    }

    func testQuotaExceededResponseMapsToItsOwnOutcomeDistinctFromNotFound() throws {
        XCTAssertEqual(BarcodeProductLookup.parseUPCItemDBResponse(try fixture("rateLimitedQuota")), .rateLimited)
    }

    func testMalformedResponseParsesAsNotFoundRatherThanCrashing() {
        XCTAssertEqual(BarcodeProductLookup.parseUPCItemDBResponse(Data("not json".utf8)), .notFound)
        XCTAssertEqual(BarcodeProductLookup.parseUPCItemDBResponse(Data()), .notFound)
    }

    func testAcquireAllowedWhenBudgetRemainsAndNoPriorRequest() {
        XCTAssertTrue(UPCItemDBRateLimiter.canAcquire(remaining: 100, lastRequestAt: nil, now: Date()))
    }

    func testAcquireDeniedWhenDailyBudgetExhausted() {
        XCTAssertFalse(UPCItemDBRateLimiter.canAcquire(remaining: 0, lastRequestAt: nil, now: Date()))
    }

    func testAcquireDeniedWithinTheSustainedPacingWindow() {
        let now = Date()
        let justRequested = now.addingTimeInterval(-3)
        XCTAssertFalse(UPCItemDBRateLimiter.canAcquire(remaining: 50, lastRequestAt: justRequested, now: now, minInterval: 11))
    }

    func testAcquireAllowedOncePacingWindowHasElapsed() {
        let now = Date()
        let longAgo = now.addingTimeInterval(-12)
        XCTAssertTrue(UPCItemDBRateLimiter.canAcquire(remaining: 50, lastRequestAt: longAgo, now: now, minInterval: 11))
    }

    func testPacingWindowNeverExceedsTheDocumentedBurstBucket() {
        XCTAssertGreaterThanOrEqual(UPCItemDBRateLimiter.minInterval, 60.0 / 6.0)
    }
}
