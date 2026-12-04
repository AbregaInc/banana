import XCTest

final class PlanModeTests: XCTestCase {
    func testThereAreTwoModesNamedTheSameEverywhere() {
        XCTAssertEqual(PlanMode.allCases.map(\.title), ["Day", "Week"])
    }

    func testAStoredListIsNotAModeAnyMore() {
        XCTAssertNil(PlanMode(rawValue: "list"))
    }

    func testWeekThatShowedTheAgendaIsDay() {
        XCTAssertEqual(PlanMode.week.retiringAgendaLayout(true), .day)
    }

    func testWeekOnTheCalendarStaysWeek() {
        XCTAssertEqual(PlanMode.week.retiringAgendaLayout(false), .week)
    }

    func testDayWasNeverTheAgendaSetting() {
        XCTAssertEqual(PlanMode.day.retiringAgendaLayout(true), .day)
    }
}
