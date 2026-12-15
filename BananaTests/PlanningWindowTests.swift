import XCTest

final class PlanningWindowTests: XCTestCase {
    private typealias Window = PlanningWindow<String, String>
    private let monday = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var tuesday: Date { monday.addingTimeInterval(86_400) }
    private var wednesday: Date { monday.addingTimeInterval(2 * 86_400) }

    private var full: Window {
        Window(start: monday, end: tuesday, base: ["routine"], localMeetings: ["local"], googleMeetings: ["meeting"],
               localExtras: ["reminder"], googleExtras: ["travel"], googleAllDay: ["all day"],
               localUpdatedAt: monday, googleUpdatedAt: tuesday, googleReadSequence: 7)
    }

    func testOpeningAWindowAgainShowsEverythingItShowedBefore() {
        let again = Window.opening(from: monday, to: tuesday, base: ["routine"], keeping: full)
        XCTAssertTrue(again.hasSameContent(as: full), "a refresh with nothing new publishes nothing")
        XCTAssertEqual(again.googleAllDay, ["all day"])
        XCTAssertEqual(again.googleReadSequence, 7)
        XCTAssertEqual(again.mostRecentUpdate, tuesday)
    }

    func testANeighbouringWindowStartsFromWhatIsKnownAndItsOwnDates() {
        let next = Window.opening(from: tuesday, to: wednesday, base: ["other routine"], keeping: full)
        XCTAssertEqual(next.start, tuesday)
        XCTAssertEqual(next.end, wednesday)
        XCTAssertEqual(next.base, ["other routine"])
        XCTAssertEqual(next.googleMeetings, ["meeting"])
        XCTAssertEqual(next.googleAllDay, ["all day"])
    }

    func testAFirstWindowHasOnlyItsBase() {
        let first = Window.opening(from: monday, to: tuesday, base: ["routine"], keeping: nil)
        XCTAssertTrue(first.hasSameContent(as: Window(start: monday, end: tuesday, base: ["routine"])))
        XCTAssertNil(first.googleUpdatedAt)
    }

    func testChangedAllDayEventsAreNewContent() {
        var changed = full
        changed.googleAllDay = []
        XCTAssertFalse(changed.hasSameContent(as: full))
        var missing = full
        missing.googleAllDay = nil
        XCTAssertTrue(missing.hasSameContent(as: changed), "never read and read as empty look the same")
    }
}
