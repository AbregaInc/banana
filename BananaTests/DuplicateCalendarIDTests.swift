import XCTest

final class DuplicateCalendarIDTests: XCTestCase {

    func testBuildingAUniqueKeyedDictionaryFromDuplicatesIsUnsafe() {
        let pairs = [("shared-cal", "from account A"), ("shared-cal", "from account B")]
        let safe = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(safe.count, 1)
        XCTAssertEqual(safe["shared-cal"], "from account A", "first wins; they are the same calendar")
    }

    func testDeduplicationKeepsEveryDistinctCalendar() {
        let ids = ["a@group.calendar.google.com", "holidays", "holidays", "b@group.calendar.google.com"]
        var seen = Set<String>()
        let deduped = ids.filter { seen.insert($0).inserted }
        XCTAssertEqual(deduped, ["a@group.calendar.google.com", "holidays", "b@group.calendar.google.com"])
    }

    func testDeduplicationPreservesOrder() {
        let ids = ["z", "a", "z", "m", "a"]
        var seen = Set<String>()
        XCTAssertEqual(ids.filter { seen.insert($0).inserted }, ["z", "a", "m"])
    }
}
