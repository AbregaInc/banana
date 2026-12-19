#if !BANANA_PUBLIC
import XCTest

final class MailPagerFitTests: XCTestCase {
    func testPagesLeaveAGapAsWideAsTheSidesTheScreenKeepsClear() {
        XCTAssertEqual(MailPagerFit.gap(leadingInset: 62, trailingInset: 62), 124)
        XCTAssertEqual(MailPagerFit.gap(leadingInset: 0, trailingInset: 0), 0)
        XCTAssertEqual(MailPagerFit.gap(leadingInset: -3, trailingInset: 20), 20)
    }
}
#endif
