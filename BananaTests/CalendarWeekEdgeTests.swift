import XCTest

final class CalendarWeekEdgeTests: XCTestCase {
    func testOnlyADeliberatePullStartingAtTheEdgePages() {
        XCTAssertEqual(CalendarWeekEdge.page(start: 400, offset: 475, maximum: 400, width: 400,
                                            translation: CGPoint(x: -200, y: 2)), 1)
        XCTAssertEqual(CalendarWeekEdge.page(start: 0, offset: -75, maximum: 400, width: 400,
                                            translation: CGPoint(x: 200, y: 2)), -1)
        XCTAssertNil(CalendarWeekEdge.page(start: 300, offset: 475, maximum: 400, width: 400,
                                          translation: CGPoint(x: -200, y: 2)))
        XCTAssertNil(CalendarWeekEdge.page(start: 400, offset: 420, maximum: 400, width: 400,
                                          translation: CGPoint(x: -40, y: 0)))
        XCTAssertNil(CalendarWeekEdge.page(start: 400, offset: 400, maximum: 400, width: 400,
                                          translation: CGPoint(x: -300, y: 0)))
    }

    func testFullWidthIPadWeekSupportsBothEdges() {
        XCTAssertEqual(CalendarWeekEdge.page(start: 0, offset: 80, maximum: 0, width: 1000,
                                            translation: CGPoint(x: -200, y: 0)), 1)
        XCTAssertEqual(CalendarWeekEdge.page(start: 0, offset: -80, maximum: 0, width: 1000,
                                            translation: CGPoint(x: 200, y: 0)), -1)
    }

    func testVerticalDiagonalReversedAndInvalidPullsDoNotPage() {
        for translation in [CGPoint(x: -100, y: 200), CGPoint(x: -100, y: 100), CGPoint(x: 200, y: 0)] {
            XCTAssertNil(CalendarWeekEdge.page(start: 400, offset: 480, maximum: 400, width: 400,
                                              translation: translation))
        }
        XCTAssertNil(CalendarWeekEdge.page(start: 0, offset: -.infinity, maximum: 0, width: 400,
                                          translation: CGPoint(x: 200, y: 0)))
        XCTAssertNil(CalendarWeekEdge.page(start: 0, offset: -100, maximum: 0, width: 0,
                                          translation: CGPoint(x: 200, y: 0)))
    }

    func testMacWeekTimedLayoutCacheReusesUnchangedDaysOnly() {
        struct Day: Equatable { let date: Date; let items: [String] }
        let d1 = Date(timeIntervalSinceReferenceDate: 0)
        let d2 = Date(timeIntervalSinceReferenceDate: 86_400)
        let day1 = Day(date: d1, items: ["A"])
        let day2 = Day(date: d2, items: ["B"])
        var built: [Date] = []
        let initial: [Date: String] = MacWeekTimedLayoutCache.rebuild(
            days: [day1, day2], date: \.date, previousDays: [:], previousLayouts: [:]
        ) { day in
            built.append(day.date)
            return day.items.joined(separator: ",")
        }
        XCTAssertEqual(built, [d1, d2])
        XCTAssertEqual(initial[d1], "A")
        XCTAssertEqual(initial[d2], "B")

        built.removeAll()
        let updatedDay2 = Day(date: d2, items: ["B", "C"])
        let second: [Date: String] = MacWeekTimedLayoutCache.rebuild(
            days: [day1, updatedDay2],
            date: \.date,
            previousDays: [d1: day1, d2: day2],
            previousLayouts: initial
        ) { day in
            built.append(day.date)
            return day.items.joined(separator: ",")
        }
        XCTAssertEqual(built, [d2], "unchanged day must reuse cached layout without recomputing")
        XCTAssertEqual(second[d1], "A")
        XCTAssertEqual(second[d2], "B,C")
    }

    @MainActor
    func testCalendarMountSnapshotCachesInitialValueUntilCleared() {
        let snapshot = CalendarMountSnapshot<[String: Int]>()
        var builds = 0
        let first = snapshot.resolve {
            builds += 1
            return ["day": 1]
        }
        let second = snapshot.resolve {
            builds += 1
            return ["day": 2]
        }
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(first, ["day": 1])
        XCTAssertEqual(second, ["day": 1])
        XCTAssertEqual(snapshot.current, ["day": 1])

        snapshot.clear()
        XCTAssertNil(snapshot.current)
        let third = snapshot.resolve {
            builds += 1
            return ["day": 3]
        }
        XCTAssertEqual(builds, 2)
        XCTAssertEqual(third, ["day": 3])
    }
}
