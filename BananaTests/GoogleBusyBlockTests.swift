import XCTest

final class GoogleBusyBlockTests: XCTestCase {
    private typealias B = GoogleBusyBlocks

    private let start = ISO8601DateFormatter().date(from: "2026-09-22T11:30:00Z")!
    private let end = ISO8601DateFormatter().date(from: "2026-09-22T12:30:00Z")!

    private func body(variant: String = "banana", item: String = "mirror-abc") -> [String: Any] {
        B.body(title: "Busy", start: start, end: end, timeZoneID: "America/New_York",
               appItemID: item, variant: variant)
    }

    func testABlockIsOpaqueAndOnlyATitledOneIsPrivate() {
        let body = self.body()
        XCTAssertEqual(body["transparency"] as? String, "opaque")
        XCTAssertEqual(body["visibility"] as? String, "default")
        let titled = B.body(title: "Travel home", start: start, end: end, timeZoneID: "America/New_York",
                            appItemID: "travel-1", variant: "banana")
        XCTAssertEqual(titled["visibility"] as? String, "private")
        XCTAssertNil((body["extendedProperties"] as? [String: Any])?["shared"], "no sources, no shared properties")
    }

    func testABlockCarriesNoReminders() {
        let reminders = body()["reminders"] as? [String: Any]
        XCTAssertEqual(reminders?["useDefault"] as? Bool, false)
        XCTAssertTrue((reminders?["overrides"] as? [Any])?.isEmpty ?? false)
    }

    func testOwnershipTravelsInPrivateExtendedProperties() {
        let properties = (body()["extendedProperties"] as? [String: Any])?["private"] as? [String: String]
        XCTAssertEqual(properties?[B.itemIDKey], "mirror-abc")
        XCTAssertEqual(properties?[B.variantKey], "banana")
    }

    func testOwnershipIsReadBackOnlyForTheSameBuild() {
        let mine = [B.itemIDKey: "mirror-abc", B.variantKey: "banana"]
        XCTAssertEqual(B.appItemID(fromPrivateProperties: mine, variant: "banana"), "mirror-abc")
        XCTAssertNil(B.appItemID(fromPrivateProperties: mine, variant: "banana-beta"))
    }

    func testAForeignOrEmptyEventIsNeverClaimed() {
        XCTAssertNil(B.appItemID(fromPrivateProperties: nil, variant: "banana"))
        XCTAssertNil(B.appItemID(fromPrivateProperties: [:], variant: "banana"))
        XCTAssertNil(B.appItemID(fromPrivateProperties: [B.variantKey: "banana"], variant: "banana"))
        XCTAssertNil(B.appItemID(
            fromPrivateProperties: [B.itemIDKey: "", B.variantKey: "banana"], variant: "banana"))
    }

    func testTheServerSideFiltersAreKeyEqualsValue() {
        XCTAssertEqual(B.ownershipFilter(variant: "banana"), "bananaVariant=banana")
        XCTAssertEqual(B.itemFilter(appItemID: "mirror-abc"), "bananaItemID=mirror-abc")
    }

    func testTheTimeZoneTravelsWithTheTimes() {
        let body = self.body()
        let startValue = body["start"] as? [String: String]
        XCTAssertEqual(startValue?["timeZone"], "America/New_York")
        XCTAssertEqual(startValue?["dateTime"], "2026-09-22T11:30:00Z")
    }
}

final class SharedCalendarOptInSettingTests: XCTestCase {

    func testNothingSharedIsOnByDefault() {
        XCTAssertTrue(SmartScheduleSettings().writeBackSharedCalendarIDs.isEmpty,
                      "writing to someone else's calendar must be chosen, calendar by calendar")
    }

    func testTheChoiceSurvivesTheSyncedEncoding() throws {
        var settings = SmartScheduleSettings()
        settings.writeBackSharedCalendarIDs = ["google-calendar:dGVhbQ=="]
        let decoded = try JSONDecoder().decode(
            SmartScheduleSettings.self, from: try JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.writeBackSharedCalendarIDs, ["google-calendar:dGVhbQ=="])
    }

    func testSettingsFromAnOlderBuildStillDecode() throws {
        let legacy = Data(#"{"enabled":true,"reserveTaskTime":false,"writeBackThroughGoogleAPI":true}"#.utf8)
        let decoded = try JSONDecoder().decode(SmartScheduleSettings.self, from: legacy)
        XCTAssertTrue(decoded.enabled)
        XCTAssertFalse(decoded.reserveTaskTime)
        XCTAssertTrue(decoded.writeBackSharedCalendarIDs.isEmpty)
    }
}
