import XCTest

final class MacSidebarSelectionTests: XCTestCase {
    func testARowsIdChoosesItsSection() {
        for section in AppSection.macSidebar {
            XCTAssertEqual(AppSection.chosen(section.id, current: .settings), section)
        }
    }

    func testMailIsARowOfItsOwnAndSecond() {
        XCTAssertEqual(AppSection.macSidebar.map(\.id).prefix(3), ["plan", "mail", "workouts"])
        XCTAssertEqual(AppSection.chosen("mail", current: .plan), .mail)
    }

    func testNoRowOrAnUnknownIdKeepsTheSection() {
        XCTAssertEqual(AppSection.chosen(nil, current: .nutrition), .nutrition)
        XCTAssertEqual(AppSection.chosen("rhythm", current: .plan), .plan)
    }
}
