import XCTest

final class CarriedTravelTests: XCTestCase {
    private struct Row: Equatable {
        let id: String
        var local = true
        let start: Date
        let end: Date
        var answer = ""
    }

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

    private func carried(_ previous: [Row], blocks: Set<String> = [], meetings: [(start: Date, end: Date)] = []) -> [String] {
        CarriedTravel.rows(from: previous, isLocalTravel: \.local, id: \.id, span: { ($0.start, $0.end) },
                           blockIDs: blocks, meetings: meetings, after: now).map(\.id)
    }

    func testTravelStaysWhileItsMeetingOrItsBlockIsStillThere() {
        let there = Row(id: "there", start: at(30), end: at(60))
        let home = Row(id: "home", start: at(120), end: at(150))
        XCTAssertEqual(carried([there, home], meetings: [(at(60), at(120))]), ["there", "home"])
        XCTAssertEqual(carried([there, home], blocks: ["home"]), ["home"])
    }

    func testTravelOfAMovedOrDeletedMeetingIsNotCarried() {
        let there = Row(id: "there", start: at(30), end: at(60))
        XCTAssertEqual(carried([there]), [])
        XCTAssertEqual(carried([there], meetings: [(at(75), at(135))]), [])
        XCTAssertEqual(carried([there], meetings: [(at(59), at(90)), (at(61), at(90))]), [], "a minute away is another time")
        XCTAssertEqual(carried([there], meetings: [(at(59.5), at(90))]), ["there"])
    }

    func testPastTravelAndOtherRowsAreNotCarried() {
        XCTAssertEqual(carried([Row(id: "past", start: at(-60), end: at(-30))], blocks: ["past"]), [])
        XCTAssertEqual(carried([Row(id: "block", local: false, start: at(30), end: at(60))], blocks: ["block"]), [])
    }

    func testUnchangedTravelMakesTheFirstAndLastListsEqual() {
        let travel = Row(id: "t", start: at(30), end: at(60))
        let base = [Row(id: "meeting", local: false, start: at(60), end: at(120)), Row(id: "t", local: false, start: at(30), end: at(60))]
        let first = CarriedTravel.replacing(base, with: [travel], id: \.id)
        XCTAssertEqual(first, CarriedTravel.replacing(base, with: [travel], id: \.id))
        XCTAssertEqual(first.filter { $0.id == "t" }, [travel])
        XCTAssertEqual(CarriedTravel.replacing(base, with: [], id: \.id), base)
    }

    func testTheRecheckReplacesWhatWasCarried() {
        let meeting = Row(id: "meeting", local: false, start: at(60), end: at(120))
        let copy = Row(id: "there", local: false, start: at(35), end: at(60))
        let base = [meeting, copy]
        let carried = [Row(id: "there", start: at(35), end: at(60), answer: "car · 48 Mill Lane"),
                       Row(id: "home", start: at(120), end: at(145), answer: "car · home")]
        let shown = CarriedTravel.replacing(base, with: carried, id: \.id)
        XCTAssertEqual(shown.filter { $0.local }, carried)

        let fresh = Row(id: "there", start: at(30), end: at(60), answer: "walk · Studio")
        let finished = CarriedTravel.rechecked(base, travel: [fresh], carried: true, id: \.id)
        XCTAssertEqual(finished, [meeting, fresh])

        XCTAssertEqual(CarriedTravel.rechecked(base, travel: [], carried: true, id: \.id), base,
                       "with no rows rechecked, the carried ones go and Google's copies come back")
        XCTAssertNil(CarriedTravel.rechecked(base, travel: [], carried: false, id: \.id))
    }
}
