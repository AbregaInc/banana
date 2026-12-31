import CoreLocation
import XCTest

final class TravelPlacesTests: XCTestCase {

    private func settings(_ change: (inout SmartScheduleSettings) -> Void = { _ in }) -> SmartScheduleSettings {
        var s = SmartScheduleSettings()
        s.transitMode = .transit
        change(&s)
        return s
    }

    func testLocationsAreIndependentOfWakeAndCommuteSwitches() {
        var value = settings()
        XCTAssertNil(value.travelStart)
        XCTAssertNil(value.initialTravelOrigin())
        value.workLatitude = 4
        value.workLabel = "Workshop"
        XCTAssertNil(value.locationLabel(for: .work))
        XCTAssertNil(value.travelStart)

        value.workLongitude = 5
        XCTAssertEqual(value.locationLabel(for: .work), "Workshop")
        XCTAssertEqual(value.travelStart, .work)
        XCTAssertEqual(value.initialTravelOrigin()?.longitude, 5)

        value.homeLatitude = 1
        value.homeLongitude = 2
        XCTAssertEqual(value.locationLabel(for: .home), "Saved location")
        XCTAssertEqual(value.travelStart, .home)
        XCTAssertEqual(value.initialTravelOrigin()?.latitude, 1)
        value.defaultTravelStart = .work
        XCTAssertEqual(value.initialTravelOrigin()?.latitude, 4)
        XCTAssertFalse(value.enabled)
        XCTAssertFalse(value.commuteAlerts)
        XCTAssertFalse(value.accountForTravel)
    }

    func testClearingAnAddressKeepsTheOtherOneAndResetsAClearedPreference() {
        var value = settings {
            $0.homeLatitude = 1
            $0.homeLongitude = 2
            $0.homeLabel = "House"
            $0.workLatitude = 4
            $0.workLongitude = 5
            $0.workLabel = "Workshop"
            $0.defaultTravelStart = .work
            $0.accountForTravel = true
            $0.commuteAlerts = true
        }
        var workOnly = value
        workOnly.clearLocation(.home)
        XCTAssertNil(workOnly.homeLatitude)
        XCTAssertNil(workOnly.homeLongitude)
        XCTAssertNil(workOnly.homeLabel)
        XCTAssertNil(workOnly.wakeTravelOrigin)
        XCTAssertEqual(workOnly.travelStart, .work)
        XCTAssertEqual(workOnly.locationLabel(for: .work), "Workshop")
        XCTAssertEqual(workOnly.initialTravelOrigin()?.longitude, 5)

        value.clearLocation(.work)
        XCTAssertNil(value.workLatitude)
        XCTAssertNil(value.workLongitude)
        XCTAssertNil(value.workLabel)
        XCTAssertEqual(value.locationLabel(for: .home), "House")
        XCTAssertEqual(value.defaultTravelStart, .home)
        XCTAssertEqual(value.initialTravelOrigin()?.longitude, 2)
        XCTAssertTrue(value.accountForTravel)
        XCTAssertTrue(value.commuteAlerts)
        value.clearLocation(.home)
        XCTAssertNil(value.initialTravelOrigin())
    }

    func testFirstTripRespectsArrivalAndLodgingWhileWakeAlwaysUsesHome() {
        var value = settings {
            $0.enabled = true
            $0.homeLatitude = 1
            $0.homeLongitude = 2
            $0.workLatitude = 4
            $0.workLongitude = 5
            $0.defaultTravelStart = .work
        }
        XCTAssertNil(value.wakeTravelOrigin)
        let arrival = CLLocationCoordinate2D(latitude: 6, longitude: 7)
        let lodging = CLLocationCoordinate2D(latitude: 8, longitude: 9)
        XCTAssertEqual(value.initialTravelOrigin(arrival: arrival, lodging: lodging)?.latitude, 6)
        XCTAssertEqual(value.initialTravelOrigin(lodging: lodging)?.latitude, 8)
        XCTAssertEqual(value.initialTravelOrigin()?.latitude, 4)
        value.accountForTravel = true
        XCTAssertEqual(value.wakeTravelOrigin?.latitude, 1)
        XCTAssertTrue(value.offersLeaveByAlerts)
        value.commuteAlerts = true
        XCTAssertFalse(value.offersLeaveByAlerts)
        XCTAssertTrue(value.leaveByAlerts)
        value.commuteAlerts = false
        XCTAssertTrue(value.offersLeaveByAlerts)
        value.clearLocation(.home)
        XCTAssertFalse(value.offersLeaveByAlerts)
        XCTAssertNil(value.wakeTravelOrigin)
        XCTAssertEqual(value.initialTravelOrigin()?.latitude, 4)
    }

    func testDefaultOriginSurvivesSettingsRoundTripAndOlderSettingsKeepHomeFirst() throws {
        let old = Data(#"{"homeLatitude":1,"homeLongitude":2,"workLatitude":4,"workLongitude":5,"enabled":true}"#.utf8)
        var value = try JSONDecoder().decode(SmartScheduleSettings.self, from: old)
        XCTAssertEqual(value.travelStart, .home)
        value.defaultTravelStart = .work
        let encoded = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(SmartScheduleSettings.self, from: encoded)
        XCTAssertEqual(decoded, value)
        XCTAssertEqual(decoded.travelStart, .work)

        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        payload["defaultTravelStart"] = "unknown"
        let newer = try JSONDecoder().decode(SmartScheduleSettings.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(newer.travelStart, .home)
        XCTAssertTrue(newer.enabled)
        XCTAssertEqual(newer.workLongitude, 5)
    }

    func testDaysOffChoicesRetainTheirStoredModesAndDescribeTheAlarm() throws {
        let options: [(String, String)] = [("hold", "Usual time"), ("sleepIn", "No alarm"), ("later", "Later")]
        for (mode, label) in options {
            let data = try JSONSerialization.data(withJSONObject: ["weekendMode": mode])
            let value = try JSONDecoder().decode(SmartScheduleSettings.self, from: data)
            XCTAssertEqual(value.weekendMode.rawValue, mode)
            XCTAssertEqual(value.weekendMode.label, label)
        }
        XCTAssertEqual(WeekendMode.allCases.count, options.count)
    }

    func testPhoneLocationsNeverCreateDirectionsOrTravelLegs() {
        for text in ["202-555-0142", " +1 (202) 555-0142 ", "tel:+442079460123", "Dial-in: 020 7946 0123",
                     "Phone: 555-0142 ext. 12", "2025550142", "+1 202 555 0142,,123#"] {
            var meeting = MeetingInfo(start: Date(), address: text, isVirtual: false)
            XCTAssertTrue(meeting.hasDialInLocation, text)
            XCTAssertFalse(meeting.hasPhysicalLocation, text)
            XCTAssertEqual(meeting.address, text)
            meeting.coordinate = CLLocationCoordinate2D(latitude: 1, longitude: 2)
            XCTAssertTrue(meeting.hasPhysicalLocation, text)
            XCTAssertFalse(meeting.hasDialInLocation, text)
        }
    }

    func testAddressesVenueNamesAndPostalCodesRemainRoutable() {
        for text in ["12 Main St", "Studio 54", "12345-6789", "10011", "12345 6789", "40.7128 -74.0060",
                     "40.7128 74.0060", "Library, 202-555-0142", "Office\n12 Main Street"] {
            let meeting = MeetingInfo(start: Date(), address: text, isVirtual: false)
            XCTAssertTrue(meeting.hasPhysicalLocation, text)
            XCTAssertFalse(meeting.hasDialInLocation, text)
        }
        XCTAssertFalse(MeetingInfo(start: Date(), address: "  ", isVirtual: false).hasPhysicalLocation)
        XCTAssertFalse(MeetingInfo(start: Date(), address: "Studio 54", isVirtual: true).hasPhysicalLocation)
    }

    func testANameIsAGuessAndAnAddressIsNot() {
        XCTAssertFalse(PlaceQuery.looksLikeAddress("Chelsea"))
        XCTAssertFalse(PlaceQuery.looksLikeAddress("Equinox Hudson Yards"))
        XCTAssertTrue(PlaceQuery.looksLikeAddress("62 Chelsea Piers, New York, NY 10011"))
        XCTAssertEqual(PlaceQuery.shortName("Chelsea Piers Fitness, 62 Chelsea Piers, New York"), "Chelsea Piers Fitness")
    }

    func testAStreetAddressNeedsAHouseNumberOrPostcodeNotJustADigit() {
        for address in ["Main Street Dental, 12 Main St, Springfield, IL 62701, USA", "1221 Lexington Ave",
                        "Bluestone Lane\n62 Chelsea Piers", "Somewhere, London EC1A 1BB", "Office, NY 10011"] {
            XCTAssertTrue(PlaceQuery.isStreetAddress(address), address)
        }
        for name in ["Office-10th Floor-CR B (6)", "Google Meet (instructions in description)",
                     "Microsoft Teams Meeting", "Chelsea", "Room 4B", ""] {
            XCTAssertFalse(PlaceQuery.isStreetAddress(name), name)
        }
    }

    func testAConfirmedPlaceAnswersTheSameTextHoweverItIsTyped() {
        var places: [SavedPlace] = []
        places.remember(SavedPlace(query: "Chelsea", name: "Chelsea Piers Fitness", latitude: 40.74, longitude: -74.01))
        XCTAssertEqual(places.place(for: "  chelsea. ")?.name, "Chelsea Piers Fitness")
        XCTAssertNil(places.place(for: "Chelsea Market"))

        places.remember(SavedPlace(query: "CHELSEA", name: "Chelsea Recreation Center", latitude: 40.75, longitude: -74.0))
        XCTAssertEqual(places.count, 1, "a new answer replaces the old one")
        XCTAssertEqual(places.place(for: "Chelsea")?.name, "Chelsea Recreation Center")
    }

    func testShortHopsAreWalksUnlessThePlaceSaysOtherwise() {
        let s = settings()
        XCTAssertEqual(TravelModePolicy.mode(savedMode: nil, distanceMeters: 800, settings: s), .walk)
        XCTAssertEqual(TravelModePolicy.mode(savedMode: nil, distanceMeters: 4_000, settings: s), .transit)
        XCTAssertEqual(TravelModePolicy.mode(savedMode: .drive, distanceMeters: 800, settings: s), .drive)
        XCTAssertEqual(TravelModePolicy.mode(savedMode: .walk, distanceMeters: 4_000, settings: s), .walk)
        let off = settings { $0.walkShortTrips = false }
        XCTAssertEqual(TravelModePolicy.mode(savedMode: nil, distanceMeters: 800, settings: off), .transit)
    }

    func testTheBlockSaysWhereAndAsksWhenItIsAGuess() {
        let guess = TravelLegDetail(mode: .walk, minutes: 7, placeName: "Chelsea", query: "Chelsea", confidence: .guessed)
        XCTAssertTrue(guess.needsConfirming)
        XCTAssertEqual(guess.summary, "7 min · Chelsea?")
        let sure = TravelLegDetail(mode: .walk, minutes: 24, placeName: "Chelsea Piers Fitness", query: "Chelsea", confidence: .saved)
        XCTAssertFalse(sure.needsConfirming)
        XCTAssertEqual(sure.summary, "24 min · Chelsea Piers Fitness")
        XCTAssertEqual(TravelLegDetail(mode: .transit, minutes: 12, placeName: nil, query: nil, confidence: .exact).summary, "12 min")
    }

    func testPlacesSyncWithTheSettingsAndSurviveAnUnknownMode() throws {
        var s = settings()
        s.savedPlaces = [SavedPlace(query: "Chelsea", name: "Chelsea Piers Fitness", latitude: 40.74, longitude: -74.01, mode: .walk)]
        let back = try JSONDecoder().decode(SmartScheduleSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.savedPlaces, s.savedPlaces)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        var places = try XCTUnwrap(json["savedPlaces"] as? [[String: Any]])
        places[0]["mode"] = "cycle"
        json["savedPlaces"] = places
        let newer = try JSONDecoder().decode(SmartScheduleSettings.self,
                                             from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(newer.savedPlaces.first?.name, "Chelsea Piers Fitness")
        XCTAssertNil(newer.savedPlaces.first?.mode)
        XCTAssertEqual(newer.transitMode, .transit)
    }

    func testSettingsFromBeforePlacesExistedKeepTheirValues() throws {
        let old = Data(#"{"enabled":true,"transitMode":"transit"}"#.utf8)
        let s = try JSONDecoder().decode(SmartScheduleSettings.self, from: old)
        XCTAssertTrue(s.enabled)
        XCTAssertEqual(s.savedPlaces, [])
        XCTAssertTrue(s.walkShortTrips)
    }

    func testTheEventTitleSaysWhatKindOfPlaceToLookFor() {
        XCTAssertEqual(PlaceQuery.activityHints(forTitle: "Lap Swim: Up to 3 Per Lane (Circle Swimming)"), ["pool"])
        XCTAssertEqual(PlaceQuery.activityHints(forTitle: "Strength training"), ["gym", "fitness"])
        XCTAssertEqual(PlaceQuery.activityHints(forTitle: "Lunch w/ Sam"), ["restaurant"])
        XCTAssertEqual(PlaceQuery.activityHints(forTitle: "Quarterly review"), [])
    }

    func testBusinessesNamedForThePlaceComeFirstAndTheBareAreaLast() {
        let area = PlaceCandidate(name: "Chelsea", subtitle: "Chelsea, Manhattan", latitude: 40.746, longitude: -74.001,
                                  distanceMeters: 300, isPointOfInterest: false)
        let bar = PlaceCandidate(name: "Somewhere Nowhere", subtitle: "112 W 25th St", latitude: 40.744, longitude: -73.992,
                                 distanceMeters: 450)
        let rec = PlaceCandidate(name: "Chelsea Recreation Center", subtitle: "430 W 25th St", latitude: 40.748, longitude: -74.003,
                                 distanceMeters: 700, isPointOfInterest: false)
        let piers = PlaceCandidate(name: "Chelsea Piers Fitness", subtitle: "60 Chelsea Piers", latitude: 40.746, longitude: -74.009,
                                   distanceMeters: 1_200)
        let ranked = PlaceCandidate.ranked([area, bar, piers, rec, rec], for: "Chelsea")
        XCTAssertEqual(ranked.map(\.name), ["Chelsea Recreation Center", "Chelsea Piers Fitness", "Somewhere Nowhere", "Chelsea"])
    }

    func testDistancesAreOneDecimalInTheLocalUnit() {
        XCTAssertEqual(PlaceDistance.text(517, locale: Locale(identifier: "en_US")), "0.3 mi")
        XCTAssertEqual(PlaceDistance.text(1_000, locale: Locale(identifier: "en_GB")), "0.6 mi")
        XCTAssertEqual(PlaceDistance.text(1_000, locale: Locale(identifier: "fr_FR")), "1,0 km")
        XCTAssertEqual(PlaceDistance.text(25_000, locale: Locale(identifier: "de_DE")), "25 km")
    }

    func testALineBreakEndsTheShortName() {
        XCTAssertEqual(PlaceQuery.shortName("Bluestone Lane\n62 Chelsea Piers"), "Bluestone Lane")
    }

    func testOnlyShortKindsOfPlaceReachTheSearch() {
        XCTAssertEqual(PlaceSearchHints.sanitize(["Swimming pool", "recreation center", "Chelsea",
                                                  "a place where people swim laps every day", "pool!"],
                                                 location: "Chelsea"),
                       ["swimming pool", "recreation center", "pool"])
        XCTAssertEqual(PlaceSearchHints.sanitize(["gym", "GYM", " gym "], location: "Chelsea"), ["gym"])
    }

    func testTheModelLeadsAndTheKeywordsFillIn() {
        XCTAssertEqual(PlaceSearchHints.merge(model: ["recreation center", "swimming pool"], keywords: ["pool"],
                                              location: "Chelsea"),
                       ["recreation center", "swimming pool", "pool"])
        XCTAssertEqual(PlaceSearchHints.merge(model: nil, keywords: ["gym", "fitness"], location: "Chelsea"),
                       ["gym", "fitness"], "no model: the keyword table, as before")
    }

    func testNonPhysicalLocationPlaceholdersNeverTriggerTravelWhileRealPlacesDo() {
        for placeholder in ["TBD", "tba", "Zoom", "Google Meet", "Microsoft Teams", "Online", "Remote", "Virtual",
                            "Call Alex", "Phone call", "Room 4B", "Conf Room A", "Desk 12", "N/A", "None", "?"] {
            XCTAssertTrue(MeetingInfo.isNonPhysicalPlaceholder(placeholder), placeholder)
            let meeting = MeetingInfo(start: Date(), address: placeholder, isVirtual: false)
            XCTAssertFalse(meeting.hasPhysicalLocation, placeholder)
        }
        for venue in ["500 Howard St", "Blue Bottle, 66 Mint St", "Chelsea", "1600 Amphitheatre Parkway", "Central Park"] {
            XCTAssertFalse(MeetingInfo.isNonPhysicalPlaceholder(venue), venue)
            let meeting = MeetingInfo(start: Date(), address: venue, isVirtual: false)
            XCTAssertTrue(meeting.hasPhysicalLocation, venue)
        }
    }
}
