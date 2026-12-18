import XCTest

final class ICSTimeZonesTests: XCTestCase {
    private func zones(_ lines: [String]) -> [String: ICSZoneRules] {
        ICSZoneRules.definitions(in: lines.map { Substring($0) })
    }

    private func wall(_ text: String) throws -> Date { try XCTUnwrap(ICSTime.wall(text)) }
    private func utc(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text)) }

    func testYearlyRulesPickTheRightSunday() throws {
        let start = try wall("16010101T020000")
        let last = try XCTUnwrap(ICSZoneRules.Rule("FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10", start: start))
        XCTAssertEqual(last.day(year: 2026), 25)
        let second = try XCTUnwrap(ICSZoneRules.Rule("FREQ=YEARLY;BYMONTH=3;BYDAY=2SU", start: start))
        XCTAssertEqual(second.day(year: 2026), 8)
        let first = try XCTUnwrap(ICSZoneRules.Rule("FREQ=YEARLY;BYMONTH=11;BYDAY=1SU", start: start))
        XCTAssertEqual(first.day(year: 2026), 1)
        let byDays = try XCTUnwrap(ICSZoneRules.Rule("FREQ=YEARLY;BYMONTH=4;BYDAY=SU;BYMONTHDAY=8,9,10,11,12,13,14", start: start))
        XCTAssertEqual(byDays.day(year: 2026), 12)
        XCTAssertNil(ICSZoneRules.Rule("FREQ=MONTHLY;BYDAY=1SU", start: start))
        XCTAssertNil(ICSZoneRules.Rule("FREQ=YEARLY;BYMONTH=3;BYDAY=2SU;COUNT=4", start: start))
    }

    func testASouthernZoneChangesInBothDirections() throws {
        let sydney = try XCTUnwrap(zones([
            "BEGIN:VTIMEZONE", "TZID:AUS Eastern Standard Time",
            "BEGIN:STANDARD", "DTSTART:16010101T030000", "TZOFFSETFROM:+1100", "TZOFFSETTO:+1000",
            "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=1SU;BYMONTH=4", "END:STANDARD",
            "BEGIN:DAYLIGHT", "DTSTART:16010101T020000", "TZOFFSETFROM:+1000", "TZOFFSETTO:+1100",
            "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=1SU;BYMONTH=10", "END:DAYLIGHT", "END:VTIMEZONE",
        ])["AUS Eastern Standard Time"])
        XCTAssertEqual(sydney.instant(wall: try wall("20260701T100000")), try utc("2026-07-01T00:00:00Z"))
        XCTAssertEqual(sydney.instant(wall: try wall("20261201T100000")), try utc("2026-11-30T23:00:00Z"))
        XCTAssertEqual(sydney.instant(wall: try wall("20260104T100000")), try utc("2026-01-03T23:00:00Z"))
        let name = try XCTUnwrap(sydney.equivalentIdentifier(near: try utc("2026-07-01T00:00:00Z")))
        let zone = try XCTUnwrap(TimeZone(identifier: name))
        XCTAssertEqual(zone.secondsFromGMT(for: try utc("2026-07-01T00:00:00Z")), 36_000)
        XCTAssertEqual(zone.secondsFromGMT(for: try utc("2026-12-01T00:00:00Z")), 39_600)
    }

    func testRulesThatEndGiveWayToTheirSuccessors() throws {
        let eastern = try XCTUnwrap(zones([
            "BEGIN:VTIMEZONE", "TZID:US-Eastern",
            "BEGIN:DAYLIGHT", "DTSTART:19870405T020000", "TZOFFSETFROM:-0500", "TZOFFSETTO:-0400",
            "RRULE:FREQ=YEARLY;BYMONTH=4;BYDAY=1SU;UNTIL=20060402T070000Z", "END:DAYLIGHT",
            "BEGIN:DAYLIGHT", "DTSTART:20070311T020000", "TZOFFSETFROM:-0500", "TZOFFSETTO:-0400",
            "RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU", "END:DAYLIGHT",
            "BEGIN:STANDARD", "DTSTART:19671029T020000", "TZOFFSETFROM:-0400", "TZOFFSETTO:-0500",
            "RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;UNTIL=20061029T060000Z", "END:STANDARD",
            "BEGIN:STANDARD", "DTSTART:20071104T020000", "TZOFFSETFROM:-0400", "TZOFFSETTO:-0500",
            "RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU", "END:STANDARD",
            "END:VTIMEZONE",
        ])["US-Eastern"])
        XCTAssertEqual(eastern.instant(wall: try wall("20260310T120000")), try utc("2026-03-10T16:00:00Z"))
        XCTAssertEqual(eastern.instant(wall: try wall("20260305T120000")), try utc("2026-03-05T17:00:00Z"))
        XCTAssertEqual(eastern.instant(wall: try wall("20261030T120000")), try utc("2026-10-30T16:00:00Z"))
        XCTAssertEqual(eastern.instant(wall: try wall("20261102T120000")), try utc("2026-11-02T17:00:00Z"))
        XCTAssertEqual(eastern.offset(at: try utc("2026-03-08T06:59:00Z")), -18_000)
        XCTAssertEqual(eastern.offset(at: try utc("2026-03-08T07:01:00Z")), -14_400)
    }

    func testABrokenDefinitionIsIgnoredRatherThanGuessed() {
        XCTAssertTrue(zones([
            "BEGIN:VTIMEZONE", "TZID:Half",
            "BEGIN:STANDARD", "DTSTART:16010101T000000", "TZOFFSETTO:+0100", "END:STANDARD",
            "END:VTIMEZONE",
        ]).isEmpty)
    }

    func testNamedZonesIgnorePublisherPrefixes() {
        XCTAssertEqual(ICSTime.namedZone("/mozilla.org/20070129_1/Europe/Paris")?.identifier, "Europe/Paris")
        XCTAssertEqual(ICSTime.namedZone("America/New_York")?.identifier, "America/New_York")
        XCTAssertNil(ICSTime.namedZone("Romance Standard Time"))
    }

    func testOffsetsAndWallClockValuesAreStrict() throws {
        XCTAssertEqual(ICSTime.offset("+0530"), 19_800)
        XCTAssertEqual(ICSTime.offset("-0345"), -13_500)
        XCTAssertEqual(ICSTime.offset("+013045"), 5_445)
        XCTAssertNil(ICSTime.offset("0100"))
        XCTAssertNil(ICSTime.wall("20261315T000000"))
        XCTAssertNil(ICSTime.wall("20261215"))
        XCTAssertEqual(ICSTime.wall("20261215T093000"), try utc("2026-12-15T09:30:00Z"))
    }
}
