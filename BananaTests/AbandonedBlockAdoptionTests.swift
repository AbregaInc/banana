import XCTest

final class AbandonedBlockAdoptionTests: XCTestCase {

    func testEveryVariantMarkerIsRecognisedAsAppWritten() {
        XCTAssertTrue(CalendarWriteBackVariant.isAppMarker("banana"))
        XCTAssertTrue(CalendarWriteBackVariant.isAppMarker("banana-beta"))
        XCTAssertTrue(CalendarWriteBackVariant.isAppMarker("quarters"))
    }

    func testAForeignEventIsNeverAppWritten() {
        XCTAssertFalse(CalendarWriteBackVariant.isAppMarker(nil))
        XCTAssertFalse(CalendarWriteBackVariant.isAppMarker("http"))
        XCTAssertFalse(CalendarWriteBackVariant.isAppMarker("webcal"))
        XCTAssertFalse(CalendarWriteBackVariant.isAppMarker("bananas"))
    }

    func testProductionDoesNotClaimBetaBlocksForWriting() {
        XCTAssertFalse(CalendarWriteBackVariant.production.owns(markerScheme: "banana-beta"))
        XCTAssertTrue(CalendarWriteBackVariant.production.owns(markerScheme: "banana"))
    }

    func testBetaOwnsItsOwnMarkerAndLegacyNonMirrors() {
        XCTAssertTrue(CalendarWriteBackVariant.beta.owns(markerScheme: "banana-beta"))
        XCTAssertTrue(CalendarWriteBackVariant.beta.owns(markerScheme: "banana", appItemID: "travel-abc"))
        XCTAssertFalse(CalendarWriteBackVariant.beta.owns(markerScheme: "banana", appItemID: "mirror-abc"))
    }
}
