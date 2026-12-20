import XCTest

final class MailClaimsTests: XCTestCase {

    private let allFlags: [MailClaims] = [
        .starred,
        .draft,
        .bananaLabel,
        .unfinishedSend,
        .pendingChange,
        .question,
        .keptAfterRemoval
    ]

    func testSevenOptionFlagsHaveDistinctSingleBitValues() {
        XCTAssertEqual(allFlags.count, 7)
        XCTAssertEqual(allFlags.map(\.rawValue), [1, 2, 4, 8, 16, 32, 64])
        XCTAssertEqual(Set(allFlags.map(\.rawValue)).count, 7)
    }

    func testEmptyAndCombinedClaimsBehaveAsAnOptionSet() {
        let empty: MailClaims = []
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.rawValue, 0)

        var combined: MailClaims = []
        for flag in allFlags {
            XCTAssertFalse(combined.contains(flag))
            combined.insert(flag)
            XCTAssertTrue(combined.contains(flag))
        }
        XCTAssertEqual(combined.rawValue, 127)

        for raw in 1..<128 {
            let claims = MailClaims(rawValue: raw)
            XCTAssertFalse(claims.isEmpty)
            XCTAssertEqual(claims.intersection(combined), claims)
        }
    }
}
