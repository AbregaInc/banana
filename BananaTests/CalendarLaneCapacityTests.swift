import XCTest

final class CalendarLaneCapacityTests: XCTestCase {
    func testTwoOverlappingEventsAlwaysSitSideBySide() {
        for width in stride(from: CGFloat(20), through: 1_200, by: 0.5) {
            XCTAssertGreaterThanOrEqual(CalendarLanePlan.desktopCapacity(width: width), 2)
            XCTAssertGreaterThanOrEqual(CalendarLanePlan.visibleMobileLanes(width: width), 2)
            XCTAssertGreaterThanOrEqual(CalendarLanePlan.visibleMobileLanes(width: width, minimumTileWidth: 110), 2)
        }
    }

    func testNarrowColumnsKeepBothEventsInsideTheDay() {
        for width in [CGFloat(48), 72, 100, 123, 125.5] {
            let lanes = CalendarLanePlan.desktopCapacity(width: width)
            let spans = (0..<lanes).map {
                CalendarLanePlan.horizontalSpan(width: width, inset: CalendarLanePlan.desktopInset, lane: $0, lanes: lanes, span: 1)
            }
            XCTAssertEqual(lanes, 2)
            XCTAssertLessThan(spans[0].upperBound, spans[1].lowerBound)
            XCTAssertLessThanOrEqual(spans[1].upperBound, width)
        }
    }

    func testTheOverflowBadgeNeverSqueezesNarrowEvents() {
        XCTAssertFalse(CalendarLanePlan.hasRoomForBadge(width: 123, badge: 38))
        XCTAssertFalse(CalendarLanePlan.hasRoomForBadge(width: 126, badge: 38))
        XCTAssertTrue(CalendarLanePlan.hasRoomForBadge(width: 164, badge: 38))
        XCTAssertTrue(CalendarLanePlan.hasRoomForBadge(width: 224, badge: 38))
    }
}
