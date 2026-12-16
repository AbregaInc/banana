import XCTest

final class TravelBandsTests: XCTestCase {
    private struct Row: Equatable {
        enum Kind { case there, home, meeting }
        let id: String
        let kind: Kind
        let start: Date
        let end: Date
        var answer = ""
    }

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

    private func bands(_ rows: [Row]) -> TravelBands<Row> {
        TravelBands(rows, isOutbound: { $0.kind == .there }, isReturn: { $0.kind == .home }, span: { ($0.start, $0.end) })
    }

    private var day: [Row] {
        [Row(id: "there", kind: .there, start: at(35), end: at(60), answer: "car · 48 Mill Lane"),
         Row(id: "class", kind: .meeting, start: at(60), end: at(150)),
         Row(id: "home", kind: .home, start: at(150), end: at(175), answer: "car · home")]
    }

    func testTravelIsFoundByTheMeetingItLeadsToOrLeaves() {
        let found = bands(day)
        XCTAssertEqual(found.outbound(endingAt: at(60.5))?.id, "there")
        XCTAssertEqual(found.returning(startingAt: at(149.5))?.id, "home")
        XCTAssertNil(found.outbound(endingAt: at(62)))
        XCTAssertNil(found.returning(startingAt: at(60)))
    }

    func testARecheckedAnswerChangesTheBandsAndOtherRowsDoNot() {
        var rechecked = day
        rechecked[0].answer = "walk · Studio"
        XCTAssertNotEqual(bands(day), bands(rechecked))
        XCTAssertEqual(bands(rechecked).outbound(endingAt: at(60))?.answer, "walk · Studio")

        var moved = day
        moved[1] = Row(id: "class", kind: .meeting, start: at(60), end: at(140), answer: "renamed")
        XCTAssertEqual(bands(day), bands(moved))
        XCTAssertEqual(bands(day), bands(day))
        XCTAssertEqual(TravelBands<Row>(), bands([day[1]]))
    }

    func testOnlyTravelInTheShownDaysCounts() {
        let farAway = Row(id: "far", kind: .there, start: at(30 * 24 * 60), end: at(30 * 24 * 60 + 10), answer: "car")
        var moved = farAway
        moved.answer = "walk"
        let shown = (start: at(-60), end: at(24 * 60))
        XCTAssertEqual(bands(day + [farAway]).rows(from: shown.start, to: shown.end).map(\.id), ["there", "home"])
        XCTAssertFalse(bands(day + [moved]).differs(from: bands(day + [farAway]), from: shown.start, to: shown.end))

        var rechecked = day
        rechecked[2].answer = "walk · home"
        XCTAssertTrue(bands(rechecked).differs(from: bands(day), from: shown.start, to: shown.end))
        XCTAssertFalse(bands(rechecked).differs(from: bands(day), from: at(200), to: at(300)))
    }
}
