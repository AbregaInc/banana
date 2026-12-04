import XCTest

final class MailRowHeightTests: XCTestCase {

    func testTheDefaultSizeIsTheToken() {
        XCTAssertEqual(MailRowHeight.scaled(76, standard: 20, current: 20), 76)
        XCTAssertEqual(MailRowHeight.scaled(44, standard: 22, current: 22), 44)
    }

    func testALargerSizeGrowsTheRowByTheTextsFactor() {
        XCTAssertEqual(MailRowHeight.scaled(76, standard: 20, current: 58), 220)
        XCTAssertEqual(MailRowHeight.scaled(76, standard: 20, current: 30), 114)
    }

    func testASmallerSizeNeverShrinksTheRow() {
        XCTAssertEqual(MailRowHeight.scaled(76, standard: 20, current: 17), 76)
        XCTAssertEqual(MailRowHeight.scaled(44, standard: 22, current: 19), 44)
    }

    func testAMissingStandardLeavesTheToken() {
        XCTAssertEqual(MailRowHeight.scaled(76, standard: 0, current: 58), 76)
    }

    func testThreeLinesAtTheLargestSizeFitInTheRow() {
        let grown = MailRowHeight.scaled(76, standard: 20, current: 58)
        let lines: CGFloat = 61 + 58 + 58
        XCTAssertGreaterThanOrEqual(grown, lines + 16)
    }
}
