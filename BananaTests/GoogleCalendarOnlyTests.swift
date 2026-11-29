import XCTest

// The Google-only calendar layer, tested against real Calendar API payload shapes.
//
// These are the decisions that, when wrong, cost real availability: whether a block Banana wrote
// reads back as a meeting (and gets mirrored again), whether an unreadable calendar can justify a
// removal, whether a colleague's calendar receives blocks, and whether an Apple Calendar exclusion
// survives the move to Google.

// MARK: - Fixtures

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

/// One Google event, built as the API would send it and decoded through the real model.
private func googleEvent(
    id: String,
    summary: String? = "Meeting",
    start: String = "2026-10-05T15:00:00Z",
    end: String = "2026-10-05T16:00:00Z",
    allDay: (start: String, end: String)? = nil,
    location: String? = nil,
    description: String? = nil,
    hangoutLink: String? = nil,
    transparency: String? = nil,
    status: String? = "confirmed",
    declined: Bool = false,
    myResponse: String? = nil,
    attendees: Int = 0,
    ownedBy variant: String? = nil,
    itemID: String? = nil,
    sources: [String] = [],
    creator: String? = nil,
    writer: String? = nil,
    iCalUID: String? = nil,
    originalStart: String? = nil,
    privateProperties extraPrivateProperties: [String: String] = [:]
) -> GoogleEvent {
    var json: [String: Any] = ["id": id]
    if let summary { json["summary"] = summary }
    if let allDay {
        json["start"] = ["date": allDay.start]
        json["end"] = ["date": allDay.end]
    } else {
        json["start"] = ["dateTime": start, "timeZone": "America/New_York"]
        json["end"] = ["dateTime": end, "timeZone": "America/New_York"]
    }
    if let location { json["location"] = location }
    if let description { json["description"] = description }
    if let hangoutLink { json["hangoutLink"] = hangoutLink }
    if let transparency { json["transparency"] = transparency }
    if let status { json["status"] = status }
    if let creator { json["creator"] = ["email": creator] }
    if let iCalUID { json["iCalUID"] = iCalUID }
    if let originalStart {
        json["originalStartTime"] = ["dateTime": originalStart]
        json["recurringEventId"] = "series-id"
    }
    var people: [[String: Any]] = (0..<attendees).map { ["email": "guest\($0)@example.com"] }
    if declined { people.append(["email": "me@example.com", "self": true, "responseStatus": "declined"]) }
    if let myResponse { people.append(["email": "me@example.com", "self": true, "responseStatus": myResponse]) }
    if !people.isEmpty { json["attendees"] = people }
    if variant != nil || !sources.isEmpty || !extraPrivateProperties.isEmpty {
        var privateProperties = extraPrivateProperties
        if let variant {
            privateProperties[GoogleBusyBlocks.variantKey] = variant
            privateProperties[GoogleBusyBlocks.itemIDKey] = itemID ?? "item-\(id)"
        }
        if let writer { privateProperties[GoogleBusyBlocks.writerKey] = writer }
        if !sources.isEmpty { privateProperties[GoogleBusyBlocks.sourceKeyName] = sources.joined(separator: ",") }
        var extended: [String: Any] = ["private": privateProperties]
        if !sources.isEmpty { extended["shared"] = [GoogleBusyBlocks.sourceKeyName: sources.joined(separator: ",")] }
        json["extendedProperties"] = extended
    }
    let data = try! JSONSerialization.data(withJSONObject: json)
    return try! JSONDecoder().decode(GoogleEvent.self, from: data)
}

private func window(_ events: [(calendar: String, event: GoogleEvent)]) -> CalendarEventWindow {
    GoogleEventWindowBuilder.window(
        from: events.map { GoogleFetchedEvent(calendarID: $0.calendar, event: $0.event) },
        calendar: utc)
}

// MARK: - What a Google event means

final class GoogleEventWindowTests: XCTestCase {
    func testHidingPrivateBusyEntriesPreservesAvailabilityAndDetailedEvents() {
        let opaque = googleEvent(id: "opaque", summary: "Busy", description: "Hidden appointment")
        let detailed = googleEvent(id: "detailed", summary: "Planning", description: "Quarterly agenda", attendees: 1)
        let fetched = [opaque, detailed].map { GoogleFetchedEvent(calendarID: "shared", event: $0) }
        let visible = GoogleEventWindowBuilder.window(from: fetched, ownedCalendarIDs: [], blockingCalendarIDs: ["shared"])
        let hidden = GoogleEventWindowBuilder.window(from: fetched, ownedCalendarIDs: [], blockingCalendarIDs: ["shared"], hiddenSharedAvailabilityCalendarIDs: ["shared"])
        XCTAssertNil(visible.meetings.first(where: { $0.isAvailabilityOnly })?.searchDetails)
        let searchable = visible.meetings.first(where: { $0.title == "Planning" })?.searchDetails
        XCTAssertTrue(searchable?.contains("Quarterly agenda") == true)
        XCTAssertTrue(searchable?.contains("guest0@example.com") == true)
        XCTAssertEqual(visible.meetings.count, 2)
        XCTAssertEqual(hidden.meetings.map(\.title), ["Planning"])
        XCTAssertEqual(hidden.busyIntervals.count, visible.busyIntervals.count)
        XCTAssertEqual(hidden.busyIntervals.count, 2)
    }

    func testVisibleNonBlockingCalendarDoesNotSupplyBusyTimeOrMirrors() {
        let event = googleEvent(id: "shared", summary: "Planning")
        let result = GoogleEventWindowBuilder.window(
            from: [.init(calendarID: "shared", event: event)],
            ownedCalendarIDs: [], blockingCalendarIDs: [])
        XCTAssertEqual(result.meetings.count, 1)
        XCTAssertTrue(result.busyIntervals.isEmpty)
        XCTAssertFalse(result.meetings[0].shouldMirrorBusyTime)
        XCTAssertFalse(result.meetings[0].showsAsFree, "Keep the provider's transparency unchanged")
        XCTAssertTrue(result.travelEvents.isEmpty)
        XCTAssertTrue(CalendarAgenda.firstMeetings(result.meetings, now: .distantPast).isEmpty)
        let optedIn = GoogleEventWindowBuilder.window(
            from: [.init(calendarID: "shared", event: event)],
            ownedCalendarIDs: [], blockingCalendarIDs: ["shared"])
        XCTAssertEqual(optedIn.busyIntervals.count, 1)
        XCTAssertTrue(optedIn.meetings[0].shouldMirrorBusyTime)
    }

    func testReconciliationReportPreservesLinkageWithoutPersonalDetails() throws {
        let calendars = try JSONDecoder().decode([GoogleCalendar].self, from: Data("""
        [{"id":"private-calendar-id","summary":"Private calendar name","accessRole":"reader","dataOwner":"owner@example.com"},
         {"id":"mirror-calendar-id","accessRole":"reader","dataOwner":"owner@example.com"}]
        """.utf8))
        let original = googleEvent(id: "secret-event-id", summary: "Dinner", location: "Secret restaurant", description: "Secret notes", iCalUID: "secret-uid")
        let events = [GoogleFetchedEvent(calendarID: "private-calendar-id", event: original),
                      GoogleFetchedEvent(calendarID: "mirror-calendar-id", event: googleEvent(id: "secret-mirror-id", summary: "Busy", ownedBy: "banana", itemID: dinnerMirror))]
        let report = GoogleEventWindowBuilder.reconciliationReport(events, calendars: calendars)
        let rows = report.components(separatedBy: "\n").filter { $0.contains("calendar=") }
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.contains("owner=p1") && $0.contains("mirror=m1") })
        for secret in ["Dinner", "Secret restaurant", "Secret notes", "owner@example.com", "secret-uid", "secret-event-id", "private-calendar-id", dinnerMirror] {
            XCTAssertFalse(report.contains(secret), "support text must omit \(secret)")
        }
    }

    func testReconciliationReportDistinguishesRedactionUnknownOwnerAndUnrelatedIntervals() throws {
        let calendars = try JSONDecoder().decode([GoogleCalendar].self, from: Data("""
        [{"id":"shared-calendar","accessRole":"reader"}]
        """.utf8))
        let report = GoogleEventWindowBuilder.reconciliationReport([
            .init(calendarID: "shared-calendar", event: googleEvent(id: "redacted", summary: "Busy")),
            .init(calendarID: "shared-calendar", event: googleEvent(id: "unrelated", summary: "PRIVATE FUTURE TITLE", start: "2026-10-06T15:00:00Z", end: "2026-10-06T16:00:00Z"))
        ], calendars: calendars)
        XCTAssertTrue(report.contains("owner=missing availability=true free=false uid=missing mirror=missing marker=false"))
        XCTAssertFalse(report.contains("2026-10-06"))
        XCTAssertFalse(report.contains("PRIVATE FUTURE TITLE"))
    }

    private func sharedWindow(_ events: [(String, GoogleEvent)], owners: [String: String]) -> CalendarEventWindow {
        GoogleEventWindowBuilder.window(from: events.map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) },
                                        calendar: utc, ownedCalendarIDs: ["me"], calendarOwners: owners)
    }

    private var dinnerMirror: String {
        let dinner = GoogleEventWindowBuilder.normalize(.init(calendarID: "personal", event: googleEvent(id: "d", summary: "Dinner")))!
        return GoogleBusyBlocks.mirrorID(title: dinner.title, start: dinner.start, end: dinner.end)
    }

    func testSharedScheduledCopiesFoldAcrossVariantsAndCalendars() {
        let events = [
            ("fitness", googleEvent(id: "stable", summary: "Busy", ownedBy: "banana", itemID: "travel-item",
                                    creator: "noor@plan.example", writer: "stable-install")),
            ("fitness", googleEvent(id: "beta", summary: "Busy", ownedBy: "banana-beta", itemID: "travel-item",
                                    creator: "noor@plan.example", writer: "beta-install")),
            ("personal", googleEvent(id: "personal", summary: "Busy", ownedBy: "banana", itemID: "travel-item",
                                     creator: "noor-personal@plan.example", writer: "stable-install")),
        ]
        let result = sharedWindow(events, owners: [:])
        XCTAssertEqual(result.meetings.map(\.title), ["Busy"])
        XCTAssertEqual(result.meetings.first?.alsoOnCalendarIDs, [GoogleCalendarIDs.calendarInfoID("personal")])
        XCTAssertEqual(result.busyIntervals.count, 3)
        // If the calendar is hidden, its copies cannot stand in for a visible one.
        let hidden = GoogleEventWindowBuilder.window(
            from: events.map { .init(calendarID: $0.0, event: $0.1) }, calendar: utc, ownedCalendarIDs: [],
            hiddenSharedAvailabilityCalendarIDs: ["fitness"])
        XCTAssertEqual(hidden.meetings.first?.calendarID, GoogleCalendarIDs.calendarInfoID("personal"))
        XCTAssertEqual(hidden.busyIntervals.count, 3)
    }

    func testSameTimeWithDifferentOrMissingProvenanceStaysVisible() {
        let events = [
            ("fitness", googleEvent(id: "one", summary: "Busy", ownedBy: "banana", itemID: "travel-item",
                                    creator: "noor@plan.example", writer: "first-install")),
            ("personal", googleEvent(id: "two", summary: "Busy", ownedBy: "banana", itemID: "travel-item",
                                     creator: "another@plan.example", writer: "other-install")),
            ("work", googleEvent(id: "three", summary: "Busy")),
            ("work", googleEvent(id: "four", summary: "Busy", end: "2026-10-05T16:05:00Z",
                                 ownedBy: "banana", itemID: "travel-item", writer: "first-install")),
        ]
        XCTAssertEqual(sharedWindow(events, owners: [:]).meetings.count, 4)
    }

    func testSharedMirrorFoldsIntoVisibleDinnerKeepingEveryCalendarAndRawCoverage() {
        let events = [("me", googleEvent(id: "invite", summary: "Dinner", location: "Restaurant", iCalUID: "dinner-uid")),
                      ("personal", googleEvent(id: "dinner", summary: "Dinner", iCalUID: "dinner-uid")),
                      ("fitness", googleEvent(id: "busy", summary: "Busy", ownedBy: "banana", itemID: dinnerMirror)),
                      ("work", googleEvent(id: "busy-2", summary: "Busy", ownedBy: "banana-beta", itemID: dinnerMirror))]
        let result = sharedWindow(events, owners: ["me": "viewer@example.com", "personal": "owner@example.com", "fitness": "owner@example.com", "work": "owner@example.com"])
        XCTAssertEqual(result.meetings.count, 1)
        XCTAssertEqual(result.meetings.first?.title, "Dinner")
        XCTAssertEqual(result.meetings.first?.address, "Restaurant")
        XCTAssertEqual(Set(result.meetings.first!.alsoOnCalendarIDs), Set(["personal", "fitness", "work"].map(GoogleCalendarIDs.calendarInfoID)))
        XCTAssertEqual(result.busyIntervals.count, 4, "display reconciliation must never remove raw booking coverage")
        let hidden = sharedWindow(Array(events.dropFirst(2)), owners: ["fitness": "owner@example.com", "work": "owner@example.com"])
        XCTAssertEqual(hidden.meetings.count, 1)
        XCTAssertEqual(hidden.meetings.first?.title, "Busy")
        XCTAssertEqual(hidden.meetings.first?.isAvailabilityOnly, true)
        XCTAssertEqual(hidden.meetings.first?.shouldMirrorBusyTime, false)
        XCTAssertEqual(hidden.meetings.first?.alsoOnCalendarIDs.count, 1)
        XCTAssertEqual(hidden.busyIntervals.count, 2)
    }

    func testMirrorFoldsIntoItsOneVisibleSourceWhoeverOwnsEitherCalendar() {
        let dinner = ("personal", googleEvent(id: "dinner", summary: "Dinner", iCalUID: "uid"))
        let mirror = ("fitness", googleEvent(id: "busy", summary: "Busy", ownedBy: "banana", itemID: dinnerMirror))
        // A writer copies what it can see, calendars shared with it included: the copy's owner
        // need not own the original's calendar.
        for owners in [["personal": "one", "fitness": "two"], ["personal": "one"], ["fitness": "one"], [:]] {
            let result = sharedWindow([dinner, mirror], owners: owners)
            XCTAssertEqual(result.meetings.map(\.title), ["Dinner"], "\(owners)")
            XCTAssertEqual(result.meetings.first?.alsoOnCalendarIDs, [GoogleCalendarIDs.calendarInfoID("fitness")])
            XCTAssertEqual(result.busyIntervals.count, 2, "display reconciliation never removes raw coverage")
        }
    }

    func testMirrorRequiresFingerprintAndKeepsOtherPeoplesBusy() {
        let dinner = ("personal", googleEvent(id: "dinner", summary: "Dinner", iCalUID: "uid"))
        let unknown = ("fitness", googleEvent(id: "busy", summary: "Busy"))
        XCTAssertEqual(sharedWindow([dinner, unknown], owners: ["personal": "one", "fitness": "one"]).meetings.count, 2)
        let other = ("fitness", googleEvent(id: "busy", summary: "Busy", ownedBy: "banana", itemID: "travel-123"))
        XCTAssertEqual(sharedWindow([dinner, other], owners: ["personal": "one", "fitness": "one"]).meetings.count, 2)
    }

    func testAmbiguousIdenticalTitlesWithDifferentUIDsDoNotAbsorbMirror() {
        let result = sharedWindow([
            ("personal", googleEvent(id: "dinner", summary: "Dinner", iCalUID: "uid-one")),
            ("work", googleEvent(id: "other", summary: "Dinner", iCalUID: "uid-two")),
            ("fitness", googleEvent(id: "busy", summary: "Busy", ownedBy: "banana", itemID: dinnerMirror))
        ], owners: ["personal": "one", "work": "one", "fitness": "one"])
        XCTAssertEqual(result.meetings.count, 3)
    }

    func testExtendedOrStaleMirrorAndFreeOriginalStaySeparate() {
        let owners = ["personal": "one", "fitness": "one"]
        let dinner = ("personal", googleEvent(id: "dinner", summary: "Dinner"))
        let longer = ("fitness", googleEvent(id: "busy", summary: "Busy", end: "2026-10-05T17:00:00Z", ownedBy: "banana", itemID: dinnerMirror))
        XCTAssertEqual(sharedWindow([dinner, longer], owners: owners).meetings.count, 2)
        let mirror = ("fitness", googleEvent(id: "busy", summary: "Busy", ownedBy: "banana", itemID: dinnerMirror))
        let free = ("personal", googleEvent(id: "dinner", summary: "Dinner", transparency: "transparent"))
        XCTAssertEqual(sharedWindow([free, mirror], owners: owners).meetings.count, 2)
        let renamed = ("personal", googleEvent(id: "dinner", summary: "Supper"))
        XCTAssertEqual(sharedWindow([renamed, mirror], owners: owners).meetings.count, 2)
    }

    func testRedactedCopyWithSameUIDUsesIndependentlyVisibleDetails() {
        let result = sharedWindow([
            ("me", googleEvent(id: "invite", summary: "Dinner", iCalUID: "same-instance")),
            ("personal", googleEvent(id: "private", summary: "Busy", iCalUID: "same-instance"))
        ], owners: [:])
        XCTAssertEqual(result.meetings.count, 1)
        XCTAssertEqual(result.meetings.first?.title, "Dinner")
        XCTAssertEqual(result.meetings.first?.alsoOnCalendarIDs, [GoogleCalendarIDs.calendarInfoID("personal")])
    }

    func testMirrorFingerprintRemainsCompatibleWithExistingDinnerWrites() {
        let start = ISO8601DateFormatter().date(from: "2026-10-23T22:00:00Z")!
        let end = ISO8601DateFormatter().date(from: "2026-10-24T01:00:00Z")!
        XCTAssertEqual(GoogleBusyBlocks.mirrorID(title: "Dinner", start: start, end: end), "mirror-acf52a72cdfbcbc5")
    }

    func testFlightCopiesKeepTheirExistingRouteReconciliationWithDifferentUIDs() {
        let result = window([("work", googleEvent(id: "airline", summary: "UA 123 EWR → MIA", iCalUID: "airline")),
                             ("personal", googleEvent(id: "google", summary: "United flight to Miami", iCalUID: "google"))])
        XCTAssertEqual(result.meetings.count, 1)
    }

    func testMovedRecurringOccurrencesWithSameUIDAndDisplayedTimeRemainDistinct() {
        let result = sharedWindow([
            ("personal", googleEvent(id: "instance-one", summary: "Dinner", iCalUID: "series-uid", originalStart: "2026-10-04T15:00:00Z")),
            ("work", googleEvent(id: "instance-two", summary: "Dinner", iCalUID: "series-uid", originalStart: "2026-10-05T15:00:00Z")),
            ("fitness", googleEvent(id: "mirror", summary: "Busy", ownedBy: "banana", itemID: dinnerMirror))
        ], owners: ["personal": "owner", "work": "owner", "fitness": "owner"])
        XCTAssertEqual(result.meetings.count, 3, "series UID and displayed time alone do not identify a moved occurrence")
        let copies = sharedWindow([
            ("personal", googleEvent(id: "a", summary: "Dinner", iCalUID: "series-uid", originalStart: "2026-10-04T15:00:00Z")),
            ("work", googleEvent(id: "b", summary: "Dinner", iCalUID: "series-uid", originalStart: "2026-10-04T11:00:00-04:00"))
        ], owners: ["personal": "owner", "work": "owner"])
        XCTAssertEqual(copies.meetings.count, 1, "offset spelling does not change occurrence identity")
    }

    func testCalendarManagerPermissionDoesNotMakeAnotherPersonsCalendarOurs() throws {
        let bytes = Data(#"{"id":"secondary@group.calendar.google.com","accessRole":"owner","dataOwner":"person-one@gmail.com"}"#.utf8)
        var calendar = try JSONDecoder().decode(GoogleCalendar.self, from: bytes)
        calendar.accountEmail = "person-two@gmail.com"
        XCTAssertFalse(calendar.isOwnedByAccount, "shared manager permission must retain the owner's Busy blocks")
        calendar.accountEmail = "PERSON-ONE@gmail.com"
        XCTAssertTrue(calendar.isOwnedByAccount)
        var primary = try JSONDecoder().decode(GoogleCalendar.self, from: Data(#"{"id":"person-one@gmail.com","accessRole":"owner","primary":true}"#.utf8))
        primary.accountEmail = "person-one@gmail.com"
        XCTAssertTrue(primary.isOwnedByAccount)
    }

    /// The account's own calendar is its primary, or one Google names it the data owner of.
    /// Nothing else, whatever the role: owner is also what manage-sharing access grants, and a
    /// group calendar (a household's or family's) has no data owner.
    func testOwnershipIsThePrimaryOrTheDataOwnerNeverTheRoleAlone() throws {
        func calendar(_ json: String) throws -> GoogleCalendar {
            var calendar = try JSONDecoder().decode(GoogleCalendar.self, from: Data(json.utf8))
            calendar.accountEmail = "noor@plan.example"
            return calendar
        }
        let primary = try calendar(#"{"id":"noor@plan.example","accessRole":"owner","primary":true}"#)
        let secondary = try calendar(#"{"id":"noor-fitness@group.calendar.google.com","accessRole":"owner","dataOwner":" Noor@Plan.example "}"#)
        let group = try calendar(#"{"id":"household@group.calendar.google.com","accessRole":"owner"}"#)
        let managed = try calendar(#"{"id":"partner-work@group.calendar.google.com","accessRole":"owner","dataOwner":"partner@plan.example"}"#)
        let looksLikeHers = try calendar(#"{"id":"noor@plan.example","accessRole":"owner"}"#)
        let readable = try calendar(#"{"id":"partner@plan.example","accessRole":"reader"}"#)
        XCTAssertTrue(primary.isOwnedByAccount)
        XCTAssertTrue(secondary.isOwnedByAccount)
        XCTAssertFalse(group.isOwnedByAccount, "owner role with no data owner")
        XCTAssertFalse(managed.isOwnedByAccount, "someone else's calendar shared with manage sharing")
        XCTAssertFalse(looksLikeHers.isOwnedByAccount, "an id shaped like her address is not the primary flag")
        XCTAssertFalse(readable.isOwnedByAccount)
        for shared in [group, managed] {
            XCTAssertFalse(shared.blocksTime(overrides: [:]), "not hers: blocks her time only when she says so")
            XCTAssertTrue(shared.blocksTime(overrides: [shared.id: true]))
        }
        XCTAssertFalse(primary.blocksTime(overrides: [primary.id: false]))
    }

    func testOneEntryPerCalendarKeepsTheOwningAccountsEntry() throws {
        func entry(_ account: String, _ json: String) throws -> GoogleCalendar {
            var calendar = try JSONDecoder().decode(GoogleCalendar.self, from: Data(json.utf8))
            calendar.accountEmail = account
            return calendar
        }
        let fitness = #"{"id":"fitness@group.calendar.google.com","accessRole":"owner","dataOwner":"noor@plan.example"}"#
        let kept = GoogleCalendar.onePerCalendar([try entry("noor.work@plan.example", fitness),
                                                  try entry("noor@plan.example", fitness),
                                                  try entry("noor@plan.example", #"{"id":"noor@plan.example","accessRole":"owner","primary":true}"#)])
        XCTAssertEqual(kept.map(\.id), ["fitness@group.calendar.google.com", "noor@plan.example"])
        XCTAssertEqual(kept.first?.accountEmail, "noor@plan.example", "listed by both accounts, owned by one")
        XCTAssertTrue(kept.first?.isOwnedByAccount == true)
    }

    func testAdoptionAsksOnlyWhenAYesWouldChangeSomething() {
        var preview = LegacyAdoptionReport()
        preview.dryRun = true
        preview.examined = 227
        preview.notFoundInGoogle = 227
        XCTAssertTrue(LegacyAdoptionDecision.isNothingToConfirm(preview), "nothing to tag: finish without asking")
        preview.adopted = 1
        XCTAssertFalse(LegacyAdoptionDecision.isNothingToConfirm(preview))
        preview.adopted = 0
        preview.errors = ["a calendar could not be read"]
        XCTAssertFalse(LegacyAdoptionDecision.isNothingToConfirm(preview))
    }

    func testEventCreatorIsDecoded() throws {
        let event = try JSONDecoder().decode(GoogleEvent.self, from: Data(#"{"id":"a","creator":{"email":"noor@plan.example","self":true}}"#.utf8))
        XCTAssertEqual(event.creator?.email, "noor@plan.example")
    }

    func testAnotherPersonsSharedBusyMirrorStaysVisibleEvenWithOurAppMarker() {
        let block = googleEvent(id: "shared-busy", summary: "Busy", location: "Private work address", hangoutLink: "https://meet.google.com/private", ownedBy: "banana", itemID: "travel-other-person")
        let result = GoogleEventWindowBuilder.window(from: [GoogleFetchedEvent(calendarID: "person-one@gmail.com", event: block)], calendar: utc, ownedCalendarIDs: ["person-two@gmail.com"])
        XCTAssertEqual(result.meetings.map(\.title), ["Busy"])
        XCTAssertEqual(result.meetings.first?.calendarID, GoogleCalendarIDs.calendarInfoID("person-one@gmail.com"))
        XCTAssertNil(result.meetings.first?.address)
        XCTAssertNil(result.meetings.first?.joinURL)
        XCTAssertTrue(result.meetings.first?.isAvailabilityOnly == true)
        XCTAssertFalse(result.meetings.first?.shouldMirrorBusyTime == true, "viewing another person's availability must not copy it into our calendars")
        let bytes = try! JSONEncoder().encode(result.meetings)
        XCTAssertEqual(try! JSONDecoder().decode([MeetingInfo].self, from: bytes), result.meetings, "availability classification survives the cached window")
        XCTAssertEqual(result.busyIntervals.count, 1)
        XCTAssertFalse(result.busyIntervals[0].isAppWritten)
        XCTAssertNil(result.busyIntervals[0].appMarkerScheme)
        XCTAssertTrue(result.travelEvents.isEmpty)
        XCTAssertTrue(result.syncedTravelBlocks.isEmpty, "someone else's travel is not our travel")
        let owner = GoogleEventWindowBuilder.window(from: [GoogleFetchedEvent(calendarID: "person-one@gmail.com", event: block)], calendar: utc, ownedCalendarIDs: ["person-one@gmail.com"])
        XCTAssertTrue(owner.meetings.isEmpty, "the owner's own mirrored copy stays hidden")
    }

    func testSharedBusyBlocksAreNotLostToUnrelatedMeetingsAtTheSameTime() {
        let events = [GoogleFetchedEvent(calendarID: "me", event: googleEvent(id: "mine", summary: "Dentist")),
                      GoogleFetchedEvent(calendarID: "wife", event: googleEvent(id: "hers", summary: "Busy")),
                      GoogleFetchedEvent(calendarID: "coach", event: googleEvent(id: "theirs", summary: nil))]
        let result = GoogleEventWindowBuilder.window(from: events, calendar: utc, ownedCalendarIDs: ["me"])
        XCTAssertEqual(result.meetings.count, 3)
        XCTAssertEqual(result.meetings.filter { $0.title == "Busy" }.count, 2)
        XCTAssertEqual(Set(result.meetings.map(\.id)).count, 3, "simultaneous private blocks have distinct UI identities")
        XCTAssertEqual(result.busyIntervals.count, 3)
        let first = CalendarAgenda.firstMeetings(result.meetings, now: Date(timeIntervalSince1970: 0), calendar: utc)
        XCTAssertEqual(first.values.map(\.title), ["Dentist"], "someone else's availability must not set our wake time")
    }


    func testBusyMirroringKeepsRealAppointmentsAndExcludesFreeEvents() {
        let busy = window([("me@example.com", googleEvent(id: "real", summary: "Dentist"))])
        XCTAssertTrue(busy.meetings.first?.shouldMirrorBusyTime == true)
        let free = window([("me@example.com", googleEvent(id: "free", summary: "Lunch", transparency: "transparent"))])
        XCTAssertFalse(free.meetings.first?.shouldMirrorBusyTime == true)
    }

    func testAnOrdinaryMeetingIsAMeetingAndBusy() {
        let result = window([("work@example.com", googleEvent(id: "a", summary: "Design review"))])
        XCTAssertEqual(result.meetings.map(\.title), ["Design review"])
        XCTAssertEqual(result.busyIntervals.count, 1)
        XCTAssertFalse(result.busyIntervals[0].isAppWritten)
        XCTAssertEqual(result.meetings[0].calendarID, GoogleCalendarIDs.calendarInfoID("work@example.com"))
        XCTAssertEqual(GoogleCalendarIDs.rawEventRoute(from: result.meetings[0].eventID!)?.eventID, "a")
    }

    /// The loop behind duplicate stacking: a block Banana wrote, read back as someone's meeting,
    /// gets mirrored to every other calendar. A titled block ("Travel home", a task name on the
    /// task calendar) is exactly what the placeholder filter does not catch — only the ownership
    /// marker does.
    func testBananasOwnTitledBlockIsNeverAMeeting() {
        let block = googleEvent(id: "b", summary: "Travel home", ownedBy: "banana", itemID: "travel-42")
        let result = window([("me@example.com", block)])
        XCTAssertTrue(result.meetings.isEmpty, "our own block must not come back as a meeting")
        XCTAssertTrue(result.travelEvents.isEmpty)
        XCTAssertEqual(result.busyIntervals.count, 1)
        XCTAssertTrue(result.busyIntervals[0].isAppWritten)
        XCTAssertEqual(result.busyIntervals[0].appMarkerScheme, "banana")
        XCTAssertEqual(result.busyIntervals[0].appItemID, "travel-42")
    }

    /// Our own block is never reused as "someone else already covers this" — that would stop
    /// write-back from ever updating it.
    func testOwnBlocksAreNotReusableCoverageButForeignOnesAre() {
        let result = window([
            ("me@example.com", googleEvent(id: "own", summary: "Busy", ownedBy: "banana")),
            ("me@example.com", googleEvent(id: "reclaim", summary: "Busy",
                                           start: "2026-10-05T17:00:00Z", end: "2026-10-05T18:00:00Z")),
        ])
        let reusable = result.busyIntervals.filter {
            CalendarWriteBackVariant.production.reusesCoverage(
                markerScheme: $0.appMarkerScheme, appItemID: $0.appItemID)
        }
        XCTAssertEqual(reusable.count, 1)
        XCTAssertFalse(reusable[0].isAppWritten)
    }

    func testStandaloneOwnedBusyPrivateAndReservedBlockersShowAndMirrorWithoutLoops() {
        let fetched = [
            ("me@example.com", googleEvent(id: "b1", summary: "Busy",
                                           start: "2026-10-05T15:00:00Z", end: "2026-10-05T16:00:00Z")),
            ("me@example.com", googleEvent(id: "b2", summary: "Private",
                                           start: "2026-10-05T16:00:00Z", end: "2026-10-05T17:00:00Z")),
            ("me@example.com", googleEvent(id: "b3", summary: "Reserved",
                                           start: "2026-10-05T17:00:00Z", end: "2026-10-05T18:00:00Z")),
        ]
        let result = GoogleEventWindowBuilder.window(
            from: fetched.map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) },
            calendar: utc,
            ownedCalendarIDs: ["me@example.com"],
            blockingCalendarIDs: ["me@example.com"])
        XCTAssertEqual(result.meetings.map(\.title), ["Busy", "Private", "Reserved"])
        XCTAssertTrue(result.meetings.allSatisfy { !$0.isAvailabilityOnly && $0.shouldMirrorBusyTime })
        XCTAssertEqual(result.busyIntervals.count, 3)

        let expectedMirrors = Set(fetched.map { pair in
            let norm = GoogleEventWindowBuilder.normalize(.init(calendarID: pair.0, event: pair.1))!
            return GoogleBusyBlocks.mirrorID(title: norm.title, start: norm.start, end: norm.end)
        })
        XCTAssertEqual(MirrorSources.qualifying(meetings: result.meetings, allDay: [], calendar: utc), expectedMirrors)

        let busySource = result.meetings[0]
        let mirrorCopy = googleEvent(
            id: "mirror-1", summary: "Busy",
            start: "2026-10-05T15:00:00Z", end: "2026-10-05T16:00:00Z",
            ownedBy: "banana",
            itemID: GoogleBusyBlocks.mirrorID(title: "Busy", start: busySource.start, end: busySource.end!),
            sources: busySource.copySources)
        let withMirror = GoogleEventWindowBuilder.window(
            from: [
                .init(calendarID: "me@example.com", event: fetched[0].1),
                .init(calendarID: "work@example.com", event: mirrorCopy),
            ],
            calendar: utc,
            ownedCalendarIDs: ["me@example.com", "work@example.com"],
            blockingCalendarIDs: ["me@example.com", "work@example.com"])
        XCTAssertEqual(withMirror.meetings.map(\.title), ["Busy"])
        XCTAssertEqual(withMirror.meetings.first?.blockingCalendarIDs,
                       [GoogleCalendarIDs.calendarInfoID("work@example.com")])
        XCTAssertEqual(withMirror.busyIntervals.count, 2)
    }

    func testForeignBusyCopyCollapsesBehindSameSlotRealMeetingKeepingCoverage() {
        let dinner = ("me@example.com", googleEvent(id: "real", summary: "Dinner", iCalUID: "dinner-uid"))
        let reclaimCopy = ("work@example.com", googleEvent(id: "reclaim", summary: "Busy", iCalUID: "reclaim-uid"))
        let result = GoogleEventWindowBuilder.window(
            from: [dinner, reclaimCopy].map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) },
            calendar: utc,
            ownedCalendarIDs: ["me@example.com", "work@example.com"],
            blockingCalendarIDs: ["me@example.com", "work@example.com"])
        XCTAssertEqual(result.meetings.map(\.title), ["Dinner"])
        XCTAssertEqual(result.busyIntervals.count, 2)
    }

    func testOwnedStandaloneBusyCoexistsWithSharedCalendarBusyInSameSlot() {
        let ownBlocker = ("me@example.com", googleEvent(id: "own-busy", summary: "Busy"))
        let sharedBusy = ("teammate@example.com", googleEvent(id: "shared-busy", summary: "Busy"))
        let result = GoogleEventWindowBuilder.window(
            from: [ownBlocker, sharedBusy].map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) },
            calendar: utc,
            ownedCalendarIDs: ["me@example.com"],
            blockingCalendarIDs: ["me@example.com"])
        XCTAssertEqual(result.meetings.count, 2)
        XCTAssertEqual(result.meetings.filter { !$0.isAvailabilityOnly }.count, 1)
        XCTAssertEqual(result.meetings.filter { $0.isAvailabilityOnly }.count, 1)
    }

    func testDuplicateOwnedBusyBlocksInSameSlotCollapseIntoOneKeepingBothCalendars() {
        let primary = ("me@example.com", googleEvent(id: "b1", summary: "Busy", iCalUID: "uid-1"))
        let secondary = ("work@example.com", googleEvent(id: "b2", summary: "Busy", iCalUID: "uid-2"))
        let result = GoogleEventWindowBuilder.window(
            from: [primary, secondary].map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) },
            calendar: utc,
            ownedCalendarIDs: ["me@example.com", "work@example.com"],
            blockingCalendarIDs: ["me@example.com", "work@example.com"])
        XCTAssertEqual(result.meetings.map(\.title), ["Busy"])
        XCTAssertEqual(result.meetings.first?.alsoOnCalendarIDs, [GoogleCalendarIDs.calendarInfoID("work@example.com")])
        XCTAssertEqual(result.busyIntervals.count, 2)
    }

    func testUntitledOwnedSoloEventStaysHiddenWhileGuestInviteShows() {
        let soloNil = GoogleEventWindowBuilder.window(
            from: [.init(calendarID: "me@example.com", event: googleEvent(id: "nil", summary: nil))],
            calendar: utc,
            ownedCalendarIDs: ["me@example.com"])
        XCTAssertTrue(soloNil.meetings.isEmpty)
        XCTAssertEqual(soloNil.busyIntervals.count, 1)

        let soloEmpty = GoogleEventWindowBuilder.window(
            from: [.init(calendarID: "me@example.com", event: googleEvent(id: "empty", summary: "  "))],
            calendar: utc,
            ownedCalendarIDs: ["me@example.com"])
        XCTAssertTrue(soloEmpty.meetings.isEmpty)
        XCTAssertEqual(soloEmpty.busyIntervals.count, 1)

        let invitedEmpty = GoogleEventWindowBuilder.window(
            from: [.init(calendarID: "me@example.com", event: googleEvent(id: "invite", summary: "", attendees: 1))],
            calendar: utc,
            ownedCalendarIDs: ["me@example.com"])
        XCTAssertEqual(invitedEmpty.meetings.map(\.title), ["your meeting"])
    }

    func testReclaimSyncCopyWithConnectedSourceFoldsIntoSourceAndKeepsReusableCoverage() {
        let source = ("personal@plan.example", googleEvent(id: "dentist-1", summary: "Dentist"))
        let copyProperties = [
            "reclaim_entry_source": "RECLAIM_SYNC",
            "reclaim.personalSync": "true",
            "reclaim.personalSync.calendarId": "personal@plan.example",
            "reclaim.personalSync.eventId": "dentist-1",
            "reclaim.personalSync.reclaimCalendarId": "2773209",
        ]
        for (title, end) in [("Busy", "2026-10-05T16:00:00Z"), ("Personal Commitment", "2026-10-05T16:05:00Z")] {
            let syncCopy = ("work@plan.example", googleEvent(
                id: "reclaim-copy-\(title)", summary: title,
                end: end,
                privateProperties: copyProperties))
            let result = GoogleEventWindowBuilder.window(
                from: [source, syncCopy].map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) },
                calendar: utc,
                ownedCalendarIDs: ["personal@plan.example", "work@plan.example"],
                blockingCalendarIDs: ["personal@plan.example", "work@plan.example"])
            XCTAssertEqual(result.meetings.map(\.title), ["Dentist"])
            XCTAssertEqual(result.meetings.first?.blockingCalendarIDs,
                           [GoogleCalendarIDs.calendarInfoID("work@plan.example")])
            XCTAssertEqual(result.busyIntervals.count, 2)
            XCTAssertTrue(result.busyIntervals.allSatisfy { !$0.isAppWritten })
        }
    }

    func testReclaimSyncPlaceholderFromUnconnectedCalendarStaysHiddenCoverage() {
        let copyProperties = [
            "reclaim_entry_source": "RECLAIM_SYNC",
            "reclaim.personalSync": "true",
            "reclaim.personalSync.calendarId": "unconnected@plan.example",
            "reclaim.personalSync.eventId": "source-1",
        ]
        let timedBusy = ("work@plan.example", googleEvent(
            id: "reclaim-timed", summary: "Busy", location: "Hidden office",
            privateProperties: copyProperties))
        let allDayBusy = ("work@plan.example", googleEvent(
            id: "reclaim-allday", summary: "Busy", allDay: ("2026-10-05", "2026-10-06"),
            location: "Hidden city",
            privateProperties: copyProperties))
        let hiddenResult = GoogleEventWindowBuilder.window(
            from: [timedBusy, allDayBusy].map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) },
            calendar: utc,
            allDayCalendarIDs: ["work@plan.example"],
            ownedCalendarIDs: ["work@plan.example"],
            blockingCalendarIDs: ["work@plan.example"])
        XCTAssertTrue(hiddenResult.meetings.isEmpty)
        XCTAssertTrue(hiddenResult.allDayEvents.isEmpty)
        XCTAssertTrue(hiddenResult.travelEvents.isEmpty)
        XCTAssertEqual(hiddenResult.busyIntervals.count, 2)
        XCTAssertTrue(hiddenResult.busyIntervals.allSatisfy {
            !$0.isAppWritten && CalendarWriteBackVariant.production.reusesCoverage(
                markerScheme: $0.appMarkerScheme, appItemID: $0.appItemID)
        })

        let titledSyncCopy = ("work@plan.example", googleEvent(
            id: "reclaim-titled", summary: "Client Review",
            privateProperties: copyProperties))
        let titledResult = GoogleEventWindowBuilder.window(
            from: [.init(calendarID: titledSyncCopy.0, event: titledSyncCopy.1)],
            calendar: utc,
            ownedCalendarIDs: ["work@plan.example"],
            blockingCalendarIDs: ["work@plan.example"])
        XCTAssertEqual(titledResult.meetings.map(\.title), ["Client Review"])
    }

    func testReclaimConnectedCalendarRealEventsAreNotTreatedAsSyncCopies() {
        let lunch = googleEvent(
            id: "reclaim-lunch", summary: "Lunch",
            privateProperties: [
                "reclaim_entry_source": "CONNECTED_CALENDAR",
                "reclaim.ce.lineageId": "lineage-1",
            ])
        let soloBusy = googleEvent(
            id: "reclaim-connected-busy", summary: "Busy",
            start: "2026-10-05T17:00:00Z", end: "2026-10-05T18:00:00Z",
            privateProperties: [
                "reclaim_entry_source": "CONNECTED_CALENDAR",
                "reclaim.personalSync": "false",
                "reclaim.ce.lineageId": "lineage-2",
            ])
        XCTAssertNil(GoogleEventWindowBuilder.externalSyncCopy(of: lunch))
        XCTAssertNil(GoogleEventWindowBuilder.externalSyncCopy(of: soloBusy))
        let result = GoogleEventWindowBuilder.window(
            from: [
                .init(calendarID: "personal@plan.example", event: lunch),
                .init(calendarID: "personal@plan.example", event: soloBusy),
            ],
            calendar: utc,
            ownedCalendarIDs: ["personal@plan.example"],
            blockingCalendarIDs: ["personal@plan.example"])
        XCTAssertEqual(result.meetings.map(\.title), ["Lunch", "Busy"])
        XCTAssertTrue(result.meetings.allSatisfy(\.shouldMirrorBusyTime))
    }

    func testReclaimSyncCopyOnSharedCalendarStaysVisibleAsSharedAvailability() {
        let sharedReclaimBusy = googleEvent(
            id: "shared-reclaim", summary: "Busy",
            privateProperties: [
                "reclaim_entry_source": "RECLAIM_SYNC",
                "reclaim.personalSync": "true",
                "reclaim.personalSync.calendarId": "unconnected@plan.example",
                "reclaim.personalSync.eventId": "source-1",
            ])
        let result = GoogleEventWindowBuilder.window(
            from: [.init(calendarID: "partner@plan.example", event: sharedReclaimBusy)],
            calendar: utc,
            ownedCalendarIDs: ["me@plan.example"],
            blockingCalendarIDs: ["me@plan.example", "partner@plan.example"])
        XCTAssertEqual(result.meetings.map(\.title), ["Busy"])
        XCTAssertEqual(result.meetings.first?.isAvailabilityOnly, true)
        XCTAssertEqual(result.meetings.first?.shouldMirrorBusyTime, false)
        XCTAssertEqual(result.busyIntervals.count, 1)
    }

    func testDeclinedAndCancelledEventsDoNotCount() {
        let result = window([
            ("me@example.com", googleEvent(id: "d", summary: "Declined", declined: true)),
            ("me@example.com", googleEvent(id: "c", summary: "Cancelled", status: "cancelled")),
        ])
        XCTAssertTrue(result.meetings.isEmpty)
        XCTAssertTrue(result.busyIntervals.isEmpty)
    }

    /// A dinner marked "Show as: Free" is on your day but must never make you busy — and so never
    /// gets a block written for it.
    func testAFreeEventShowsButIsNotBusy() {
        let result = window([("me@example.com",
                              googleEvent(id: "f", summary: "Dinner", transparency: "transparent"))])
        XCTAssertEqual(result.meetings.count, 1)
        XCTAssertTrue(result.meetings[0].showsAsFree)
        XCTAssertTrue(result.busyIntervals.isEmpty)
    }

    /// A multi-day hotel stay is the location anchor for travel, but not a meeting.
    func testAnAllDayLocatedStayIsTravelNotAMeeting() {
        let stay = googleEvent(id: "h", summary: "Stay at The Hoxton",
                               allDay: ("2026-10-05", "2026-10-08"), location: "London")
        let result = window([("me@example.com", stay)])
        XCTAssertTrue(result.meetings.isEmpty)
        XCTAssertTrue(result.busyIntervals.isEmpty, "all-day events do not block time")
        XCTAssertEqual(result.travelEvents.count, 1)
        XCTAssertTrue(result.travelEvents[0].isAllDay)
        XCTAssertEqual(result.travelEvents[0].location, "London")
    }

    /// An invitation the owner hasn't answered is someone else's words: it is not where the owner
    /// is, so it never moves the booking hours. Answered, it counts.
    func testAnUnansweredInvitationIsNotTravel() {
        let flight = { (reply: String) in googleEvent(id: "f-\(reply)", summary: "Flight to Tokyo (NH 7)", location: "SFO",
                                                    myResponse: reply, attendees: 1) }
        XCTAssertTrue(window([("me@example.com", flight("needsAction"))]).travelEvents.isEmpty)
        XCTAssertEqual(window([("me@example.com", flight("accepted"))]).travelEvents.count, 1)
        XCTAssertEqual(window([("me@example.com", flight("tentative"))]).travelEvents.count, 1)
    }

    /// The same invite reaching two of your accounts is one meeting, and the richer copy wins.
    func testTheSameMeetingOnTwoCalendarsAppearsOnce() {
        let bare = googleEvent(id: "x1", summary: "Board meeting")
        let rich = googleEvent(id: "x2", summary: "Board meeting", location: "HQ 4th floor",
                               attendees: 3)
        let result = window([("a@example.com", bare), ("b@example.com", rich)])
        XCTAssertEqual(result.meetings.count, 1)
        XCTAssertEqual(result.meetings[0].address, "HQ 4th floor")
        // Both still occupy their own calendar's slot for coverage purposes.
        XCTAssertEqual(result.busyIntervals.count, 2)
    }

    func testTwoDifferentMeetingsInOneSlotBothShow() {
        let result = window([
            ("a@example.com", googleEvent(id: "m1", summary: "Standup")),
            ("b@example.com", googleEvent(id: "m2", summary: "Dentist")),
        ])
        XCTAssertEqual(Set(result.meetings.map(\.title)), ["Standup", "Dentist"])
    }

    func testAVideoLinkMakesAMeetingVirtual() {
        let call = googleEvent(id: "v", summary: "Sync",
                               description: "Join: https://us02web.zoom.us/j/123456789")
        let result = window([("me@example.com", call)])
        XCTAssertTrue(result.meetings[0].isVirtual)
        XCTAssertEqual(result.meetings[0].platform, .zoom)
    }

    /// Google adds a Meet link to any event with a guest. A doctor's appointment at a street
    /// address shared with a partner got no travel time, because the link read as "a call".
    func testAStreetAddressIsSomewhereYouGoEvenWithAMeetLink() {
        let meet = "https://meet.google.com/abc-defg-hij"
        let appointment = googleEvent(id: "a", summary: "Dentist",
                                      location: "Main Street Dental, 12 Main St, Springfield, IL 62701, USA",
                                      hangoutLink: meet, attendees: 1)
        let inPerson = window([("me@example.com", appointment)]).meetings[0]
        XCTAssertFalse(inPerson.isVirtual)
        XCTAssertTrue(inPerson.hasPhysicalLocation, "so it gets travel time")
        XCTAssertEqual(inPerson.joinURL?.absoluteString, meet, "the link stays for anyone joining remotely")

        for location in ["Google Meet (instructions in description)", "Office-10th Floor-CR B (6)",
                         "Microsoft Teams Meeting", "https://zoom.us/j/123"] {
            let call = googleEvent(id: "c", summary: "Sync", location: location, hangoutLink: meet)
            XCTAssertTrue(window([("me@example.com", call)]).meetings[0].isVirtual, location)
        }
    }

    /// A travel block the phone wrote to three calendars is ONE block of occupancy on the Mac.
    func testSyncedTravelBlocksGroupAcrossCalendars() {
        let titled = googleEvent(id: "t1", summary: "Travel home", ownedBy: "banana", itemID: "travel-9")
        let mirror = googleEvent(id: "t2", summary: "Busy", ownedBy: "banana", itemID: "travel-9")
        let unrelated = googleEvent(id: "t3", summary: "Busy",
                                    start: "2026-10-05T18:00:00Z", end: "2026-10-05T19:00:00Z",
                                    ownedBy: "banana", itemID: "mirror-abc")
        let result = window([("a@example.com", titled), ("b@example.com", mirror),
                             ("c@example.com", unrelated)])
        XCTAssertEqual(result.syncedTravelBlocks.count, 1)
        XCTAssertEqual(result.syncedTravelBlocks[0].appItemID, "travel-9")
        XCTAssertEqual(result.syncedTravelBlocks[0].title, "Travel home")
    }

    /// Each variant's reservation is kept apart: a fresh route is held to what this build already
    /// reserved, never to another build's copy of the same trip.
    func testSyncedTravelBlocksKeepEachVariantsSpan() {
        let stable = googleEvent(id: "s", summary: "Travel to Gym", start: "2026-10-05T15:40:00Z",
                                 end: "2026-10-05T15:45:00Z", ownedBy: "banana", itemID: "travel-7")
        let beta = googleEvent(id: "b", summary: "Busy", start: "2026-10-05T15:35:00Z",
                               end: "2026-10-05T15:45:00Z", ownedBy: "banana-beta", itemID: "travel-7")
        let block = window([("a@example.com", stable), ("b@example.com", beta)]).syncedTravelBlocks[0]
        XCTAssertEqual(block.spansByVariant["banana"]?.duration, 5 * 60)
        XCTAssertEqual(block.spansByVariant["banana-beta"]?.duration, 10 * 60)
        XCTAssertEqual(block.end.timeIntervalSince(block.start), 10 * 60, "occupancy is still the union")
        XCTAssertEqual(TravelBlockPolicy.writtenSpans([block], variant: .beta)["travel-7"]?.duration, 10 * 60)
        XCTAssertEqual(TravelBlockPolicy.writtenSpans([block], variant: .production)["travel-7"]?.duration, 5 * 60)
    }

    func testAnEventWithoutUsableTimesIsDropped() {
        let broken = googleEvent(id: "z", start: "2026-10-05T16:00:00Z", end: "2026-10-05T15:00:00Z")
        XCTAssertNil(GoogleEventWindowBuilder.normalize(
            GoogleFetchedEvent(calendarID: "me@example.com", event: broken)))
    }

    func testOwnershipNeedsBothTheVariantAndAnItemID() {
        XCTAssertNotNil(GoogleEventWindowBuilder.ownership(of: googleEvent(id: "o", ownedBy: "banana")))
        XCTAssertNotNil(GoogleEventWindowBuilder.ownership(of: googleEvent(id: "o", ownedBy: "banana-beta")))
        XCTAssertNil(GoogleEventWindowBuilder.ownership(of: googleEvent(id: "o", ownedBy: "someone-else")),
                     "another app's private properties are not ours")
        XCTAssertNil(GoogleEventWindowBuilder.ownership(of: googleEvent(id: "o")))
    }
}

// MARK: - Agenda helpers

final class CalendarAgendaTests: XCTestCase {

    func testFirstMeetingPerDaySkipsWhatHasAlreadyStartedToday() {
        let now = ISO8601DateFormatter().date(from: "2026-10-05T12:00:00Z")!
        func meeting(_ start: String, _ title: String) -> MeetingInfo {
            MeetingInfo(start: ISO8601DateFormatter().date(from: start)!, end: nil, coordinate: nil,
                        address: nil, isVirtual: false, title: title)
        }
        let result = CalendarAgenda.firstMeetings([
            meeting("2026-10-05T09:00:00Z", "earlier today"),
            meeting("2026-10-05T14:00:00Z", "later today"),
            meeting("2026-10-06T10:00:00Z", "tomorrow late"),
            meeting("2026-10-06T08:00:00Z", "tomorrow early"),
        ], now: now, calendar: utc)
        XCTAssertEqual(result[utc.startOfDay(for: now)]?.title, "later today")
        XCTAssertEqual(result[utc.date(byAdding: .day, value: 1, to: utc.startOfDay(for: now))!]?.title,
                       "tomorrow early")
    }

    func testTemplatesCountRepeatsAndKeepTheLatestShape() {
        let calendarID = GoogleCalendarIDs.calendarInfoID("me@example.com")
        func meeting(_ start: String, minutes: Double, _ title: String, calendar: String? = nil) -> MeetingInfo {
            let startDate = ISO8601DateFormatter().date(from: start)!
            return MeetingInfo(start: startDate, end: startDate.addingTimeInterval(minutes * 60),
                               coordinate: nil, address: nil, isVirtual: false, title: title,
                               calendarID: calendar ?? calendarID)
        }
        let templates = CalendarEventTemplate.build(from: [
            meeting("2026-09-01T10:00:00Z", minutes: 30, "1:1 with Sam"),
            meeting("2026-09-08T10:00:00Z", minutes: 45, "1:1 with Sam"),
            meeting("2026-09-03T10:00:00Z", minutes: 60, "Dentist"),
            meeting("2026-09-04T10:00:00Z", minutes: 60, "Someone else's", calendar: "google-calendar:other"),
        ], writableCalendarIDs: [calendarID])
        XCTAssertEqual(templates.map(\.title), ["1:1 with Sam", "Dentist"])
        XCTAssertEqual(templates[0].useCount, 2)
        XCTAssertEqual(templates[0].durationMinutes, 45, "the latest occurrence sets the shape")
    }
}

// MARK: - Identity

final class GoogleCalendarIDTests: XCTestCase {
    func testIDsRoundTripAndAreRecognisable() {
        let calendar = GoogleCalendarIDs.calendarInfoID("c_abc123@group.calendar.google.com")
        XCTAssertTrue(GoogleCalendarIDs.isCalendarInfoID(calendar))
        XCTAssertEqual(GoogleCalendarIDs.rawCalendarID(from: calendar), "c_abc123@group.calendar.google.com")
        let event = GoogleCalendarIDs.eventInfoID(calendarID: "me@example.com", eventID: "evt_1")
        XCTAssertTrue(GoogleCalendarIDs.isEventInfoID(event))
        XCTAssertFalse(GoogleCalendarIDs.isCalendarInfoID(event))
        XCTAssertEqual(GoogleCalendarIDs.rawEventRoute(from: event)?.calendarID, "me@example.com")
        XCTAssertEqual(GoogleCalendarIDs.rawEventRoute(from: event)?.eventID, "evt_1")
        XCTAssertNil(GoogleCalendarIDs.rawCalendarID(from: "ABCD-EVENTKIT-ID"))
    }
}

// MARK: - Removal safety

final class BlockRemovalGateTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// One pass is never enough, however healthy: every mass deletion so far came from a single
    /// pass that saw less than was really there.
    func testOneHealthyPassOnlyStartsTheClock() {
        var gate = BlockRemovalGate()
        XCTAssertTrue(gate.review(unwanted: ["a"], sourcesHealthy: true, now: t0).isEmpty)
        XCTAssertTrue(gate.review(unwanted: ["a"], sourcesHealthy: true, now: t0.addingTimeInterval(30)).isEmpty,
                      "two passes seconds apart are the same moment")
        XCTAssertEqual(gate.review(unwanted: ["a"], sourcesHealthy: true,
                                   now: t0.addingTimeInterval(BlockRemovalGate.confirmationDelay)), ["a"])
    }

    /// A calendar we could not read is not a calendar with no meetings.
    func testAnUnhealthyPassConfirmsNothingAndForgetsNothing() {
        var gate = BlockRemovalGate()
        _ = gate.review(unwanted: ["a"], sourcesHealthy: true, now: t0)
        XCTAssertTrue(gate.review(unwanted: ["a", "b"], sourcesHealthy: false,
                                  now: t0.addingTimeInterval(600)).isEmpty)
        XCTAssertEqual(gate.pendingSince.keys.sorted(), ["a"], "an unhealthy pass has no standing to add or clear")
        XCTAssertEqual(gate.review(unwanted: ["a", "b"], sourcesHealthy: true,
                                   now: t0.addingTimeInterval(601)), ["a"],
                       "b was only seen unwanted once while healthy")
    }

    /// The meeting came back (a blip, or an undo): the block is wanted again and its clock resets.
    func testABlockWantedAgainIsNoLongerPending() {
        var gate = BlockRemovalGate()
        _ = gate.review(unwanted: ["a"], sourcesHealthy: true, now: t0)
        _ = gate.review(unwanted: [], sourcesHealthy: true, now: t0.addingTimeInterval(60))
        XCTAssertTrue(gate.review(unwanted: ["a"], sourcesHealthy: true,
                                  now: t0.addingTimeInterval(200)).isEmpty,
                      "the earlier sighting no longer counts")
    }

    func testThePendingSetSurvivesARelaunch() throws {
        var gate = BlockRemovalGate()
        _ = gate.review(unwanted: ["a"], sourcesHealthy: true, now: t0)
        var restored = try JSONDecoder().decode(BlockRemovalGate.self,
                                                from: try JSONEncoder().encode(gate))
        XCTAssertEqual(restored.review(unwanted: ["a"], sourcesHealthy: true,
                                       now: t0.addingTimeInterval(120)), ["a"])
    }

    /// 291 blocks disappearing is something to be asked about, not told about.
    func testLargeRemovalsAreHeld() {
        XCTAssertTrue(MassRemovalGuard.shouldHold(removing: 291, owned: 622))
        XCTAssertTrue(MassRemovalGuard.shouldHold(removing: 30, owned: 40))
        XCTAssertFalse(MassRemovalGuard.shouldHold(removing: 3, owned: 4),
                       "a handful is routine cleanup even when it is most of what exists")
        XCTAssertFalse(MassRemovalGuard.shouldHold(removing: 25, owned: 622),
                       "a normal day's churn")
    }
}

// MARK: - Destinations and exclusions

final class WriteBackDestinationTests: XCTestCase {
    func testCleanupDoesNotClaimOtherPeoplesMarkedBlocks() {
        XCTAssertTrue(BusyBlockCleanupPolicy.mayDelete(calendarIsOwner: true, recordedEventID: nil, eventID: "copy"))
        XCTAssertFalse(BusyBlockCleanupPolicy.mayDelete(calendarIsOwner: false, recordedEventID: nil, eventID: "copy"))
        XCTAssertFalse(BusyBlockCleanupPolicy.mayDelete(calendarIsOwner: false, recordedEventID: "our-copy", eventID: "their-copy"))
        XCTAssertTrue(BusyBlockCleanupPolicy.mayDelete(calendarIsOwner: false, recordedEventID: "our-copy", eventID: "our-copy"))
    }

    /// A pass reads every writable calendar, a shared household calendar included, and the same
    /// marker is on everyone's copies: on a calendar the account doesn't own, only copies this app
    /// recorded or one of this person's accounts created are theirs to update or remove.
    func testOnSharedCalendarsOnlyThisPersonsCopiesAreOurs() {
        let accounts: Set<String> = ["noor@plan.example", "noor.work@plan.example"]
        func ours(_ owner: Bool, _ creator: String?, recorded: Set<String> = []) -> Bool {
            BusyBlockCleanupPolicy.isOurs(calendarIsOwner: owner, eventID: "copy", recordedEventIDs: recorded,
                                          creatorEmail: creator, accountEmails: accounts)
        }
        XCTAssertTrue(ours(true, "partner@plan.example"), "on an own calendar every marked block is ours")
        XCTAssertFalse(ours(false, "partner@plan.example"), "the partner's copy on a shared calendar")
        XCTAssertFalse(ours(false, nil))
        XCTAssertFalse(ours(false, "  "))
        XCTAssertTrue(ours(false, " Noor.Work@plan.example "), "written by the same person's other device")
        XCTAssertTrue(ours(false, "partner@plan.example", recorded: ["copy"]), "the exact copy this app recorded")
        XCTAssertFalse(BusyBlockCleanupPolicy.mayDelete(calendarIsOwner: false, recordedEventID: nil, eventID: "copy",
                                                        creatorEmail: "partner@plan.example", accountEmails: accounts))
        XCTAssertTrue(BusyBlockCleanupPolicy.mayDelete(calendarIsOwner: false, recordedEventID: nil, eventID: "copy",
                                                       creatorEmail: "noor@plan.example", accountEmails: accounts))
    }

    private let mine = WriteBackDestinations.Calendar(
        infoID: "google-calendar:mine", titles: ["bo@dewey.example"],
        accountEmail: "bo@dewey.example", isOwner: true)
    private let family = WriteBackDestinations.Calendar(
        infoID: "google-calendar:family", titles: ["Family"],
        accountEmail: "bbaker@gmail.example", isOwner: true)
    private let colleague = WriteBackDestinations.Calendar(
        infoID: "google-calendar:colleague", titles: ["James Michado"],
        accountEmail: "bo@dewey.example", isOwner: false)

    /// A colleague's calendar you can edit is off unless turned on: every block written to it
    /// notifies everyone on it.
    func testSomeoneElsesCalendarIsOptIn() {
        let off = WriteBackDestinations.destinations(
            [mine, colleague], excludedIDs: [], excludedIdentities: [], includedShared: [])
        XCTAssertEqual(off, [mine.infoID])
        let on = WriteBackDestinations.destinations(
            [mine, colleague], excludedIDs: [], excludedIdentities: [], includedShared: [colleague.infoID])
        XCTAssertEqual(Set(on), [mine.infoID, colleague.infoID])
    }

    func testAnExcludedCalendarIsNeverADestination() {
        let result = WriteBackDestinations.destinations(
            [mine, colleague], excludedIDs: [mine.infoID, colleague.infoID],
            excludedIdentities: [], includedShared: [colleague.infoID])
        XCTAssertTrue(result.isEmpty)
    }

    /// Exclusions made against Apple Calendar named the account the way Apple does: the address
    /// on the Mac, the address's local part on the iPhone. Both must still exclude.
    func testAppleCalendarExclusionsCarryOver() {
        let fromMac = WriteBackDestinations.Identity(sourceTitle: "bbaker@gmail.example", calendarTitle: "Family")
        let fromPhone = WriteBackDestinations.Identity(sourceTitle: "Bbaker", calendarTitle: "family")
        let fromBanana = WriteBackDestinations.Identity(sourceTitle: "Google · bbaker@gmail.example",
                                                        calendarTitle: "Family")
        for identity in [fromMac, fromPhone, fromBanana] {
            XCTAssertEqual(WriteBackDestinations.excluded([mine, family], ids: [], identities: [identity]),
                           [family.infoID], "\(identity)")
        }
    }

    func testAnExclusionForAnotherAccountsCalendarDoesNotMatch() {
        let identity = WriteBackDestinations.Identity(sourceTitle: "someone@else.com", calendarTitle: "Family")
        XCTAssertTrue(WriteBackDestinations.excluded([family], ids: [], identities: [identity]).isEmpty)
        let iCloud = WriteBackDestinations.Identity(sourceTitle: "iCloud", calendarTitle: "Family")
        XCTAssertTrue(WriteBackDestinations.excluded([family], ids: [], identities: [iCloud]).isEmpty,
                      "an iCloud calendar of the same name is a different calendar")
    }

    func testARenamedCalendarMatchesEitherName() {
        let renamed = WriteBackDestinations.Calendar(
            infoID: "google-calendar:r", titles: ["Home stuff", "Family"],
            accountEmail: "bbaker@gmail.example", isOwner: true)
        let identity = WriteBackDestinations.Identity(sourceTitle: "bbaker@gmail.example", calendarTitle: "Family")
        XCTAssertEqual(WriteBackDestinations.excluded([renamed], ids: [], identities: [identity]), [renamed.infoID])
    }
}

// MARK: - Token rejection

/// Only an answer that means "this grant is dead" may mark an account as signed out. A bare 400
/// used to be enough, which let a malformed request or a rate limit do it.
final class GoogleTokenRejectionTests: XCTestCase {

    func testOnlyGrantAndClientErrorsAreRejections() {
        XCTAssertTrue(GoogleTokenMinter.isCredentialRejection(status: 400, error: "invalid_grant"))
        XCTAssertTrue(GoogleTokenMinter.isCredentialRejection(status: 401, error: "unauthorized_client"))
        XCTAssertTrue(GoogleTokenMinter.isCredentialRejection(status: 401, error: "invalid_client"))
        XCTAssertFalse(GoogleTokenMinter.isCredentialRejection(status: 400, error: "invalid_request"))
        XCTAssertFalse(GoogleTokenMinter.isCredentialRejection(status: 429, error: "rate_limit_exceeded"))
        XCTAssertFalse(GoogleTokenMinter.isCredentialRejection(status: 400, error: nil),
                       "an unexplained 400 is not proof the account is gone")
        XCTAssertTrue(GoogleTokenMinter.isCredentialRejection(status: 401, error: nil))
        XCTAssertFalse(GoogleTokenMinter.isCredentialRejection(status: 503, error: nil))
    }

    /// Google's own words are kept, because they name the cause: an OAuth app still in Testing,
    /// or a Workspace session-control policy.
    func testGooglesReasonIsKept() {
        let body = Data(#"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#.utf8)
        let parsed = GoogleTokenMinter.OAuthError.parse(body)
        XCTAssertEqual(parsed?.error, "invalid_grant")
        XCTAssertEqual(parsed?.summary, "invalid_grant: Token has been expired or revoked.")
        XCTAssertNil(GoogleTokenMinter.OAuthError.parse(Data("<html>".utf8)))
    }
}

// MARK: - Finding Apple-Calendar-written blocks in Google

/// The ledger names each old block by its EventKit identifier, `<store>:<UID>`; Google keeps the
/// same UID as the event's iCalUID. Matching them is how old blocks are taken over with no Apple
/// Calendar access at all — and every way it could claim the wrong event must be refused.
final class LegacyBlockMatcherTests: XCTestCase {
    private let ekID = "54AB09BE-4064-4E2F-8980-2AA33DE31274:FE8DC360-6565-40BC-BAB9-BF3D149FE97E"
    private let uid = "FE8DC360-6565-40BC-BAB9-BF3D149FE97E"

    private func index(_ events: [(String, GoogleEvent)]) -> [String: [GoogleFetchedEvent]] {
        LegacyBlockMatcher.index(events.map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) })
    }

    func testTheUIDIsTheLastComponent() {
        XCTAssertEqual(LegacyBlockMatcher.uid(fromEventKitIdentifier: ekID), uid)
        XCTAssertNil(LegacyBlockMatcher.uid(fromEventKitIdentifier: "no-store-prefix"))
    }

    func testAnUntaggedBlockIsAdopted() {
        let idx = index([("me@example.com", googleEvent(id: "g1", summary: "Busy", iCalUID: uid.lowercased()))])
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: ekID, in: idx, variant: "banana"),
                       .adopt(calendarID: "me@example.com", eventID: "g1"))
    }

    func testATaggedBlockIsRecognisedNotRetagged() {
        let idx = index([("me@example.com", googleEvent(id: "g1", ownedBy: "banana", itemID: "mirror-1", iCalUID: uid))])
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: ekID, in: idx, variant: "banana"),
                       .alreadyOurs(calendarID: "me@example.com", eventID: "g1", appItemID: "mirror-1"))
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: ekID, in: idx, variant: "banana-beta"),
                       .otherVariant)
    }

    /// Banana's blocks never have guests. Something with guests is a real meeting, whatever the UID says.
    func testAnEventWithAttendeesIsNeverClaimed() {
        let idx = index([("me@example.com", googleEvent(id: "g1", attendees: 2, iCalUID: uid))])
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: ekID, in: idx, variant: "banana"), .unsafe)
    }

    func testAUIDNamingTwoDifferentEventsIsNeverClaimed() {
        let idx = index([("a@example.com", googleEvent(id: "g1", iCalUID: uid)),
                         ("b@example.com", googleEvent(id: "g2", iCalUID: uid))])
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: ekID, in: idx, variant: "banana"), .unsafe)
    }

    /// A calendar shared between two connected accounts lists the same event twice.
    func testTheSameEventSeenThroughTwoAccountsIsOneMatch() {
        let idx = index([("shared@group", googleEvent(id: "g1", iCalUID: uid)),
                         ("shared@group", googleEvent(id: "g1", iCalUID: uid))])
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: ekID, in: idx, variant: "banana"),
                       .adopt(calendarID: "shared@group", eventID: "g1"))
    }

    func testDeletedAndMissingEventsAreNotFound() {
        let idx = index([("me@example.com", googleEvent(id: "g1", status: "cancelled", iCalUID: uid))])
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: ekID, in: idx, variant: "banana"), .notFound)
        XCTAssertEqual(LegacyBlockMatcher.match(eventKitIdentifier: "X:OTHER", in: idx, variant: "banana"), .notFound)
    }
}

/// The phone and the Mac must name the same task's block the same way, or each deletes the
/// other's copy as unwanted.
final class WriteBackItemIDTests: XCTestCase {
    func testATaskBlockIsNamedByTheSyncedReminderID() {
        XCTAssertEqual(WriteBackItemID.forOccurrence(id: "task:LOCAL-1", reminderID: "LOCAL-1",
                                                     reminderExternalID: "SHARED-9"), "task:SHARED-9")
        XCTAssertEqual(WriteBackItemID.forOccurrence(id: "task:LOCAL-1:812345678", reminderID: "LOCAL-1",
                                                     reminderExternalID: "SHARED-9"), "task:SHARED-9:812345678",
                       "a repeating task keeps its per-occurrence suffix")
    }

    func testEverythingElseKeepsItsID() {
        XCTAssertEqual(WriteBackItemID.forOccurrence(id: "travel-abc", reminderID: nil, reminderExternalID: nil),
                       "travel-abc")
        XCTAssertEqual(WriteBackItemID.forOccurrence(id: "task:LOCAL-1", reminderID: "LOCAL-1",
                                                     reminderExternalID: nil), "task:LOCAL-1",
                       "no shared id to use: unchanged rather than invented")
    }
}

/// A calendar deleted in Google must stop being asked about — every read of it fails, and a failed
/// read suspends all removals — but a calendar merely missing because its account is signed out
/// must not be forgotten.
final class VanishedCalendarTests: XCTestCase {
    func testADeletedCalendarIsForgottenWhenTheListIsComplete() {
        XCTAssertEqual(WriteBackDestinations.vanishedCalendars(
            remembered: ["a", "transferred"], listed: ["a", "b"], listIsComplete: true), ["transferred"])
    }

    func testNothingIsForgottenFromAnIncompleteList() {
        XCTAssertTrue(WriteBackDestinations.vanishedCalendars(
            remembered: ["a", "signed-out"], listed: ["a"], listIsComplete: false).isEmpty)
        XCTAssertTrue(WriteBackDestinations.vanishedCalendars(
            remembered: ["a"], listed: [], listIsComplete: true).isEmpty,
                      "an empty list is a failed load, not every calendar deleted")
    }
}

/// The Mac menu bar's headline and the "join next meeting" shortcut.
final class MenuBarAgendaStateTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func meeting(_ title: String, from start: Double, to end: Double, link: Bool = false,
                         free: Bool = false) -> MeetingInfo {
        MeetingInfo(start: base.addingTimeInterval(start * 60), end: base.addingTimeInterval(end * 60),
                    coordinate: nil, address: nil, isVirtual: link, title: title,
                    joinURL: link ? URL(string: "https://meet.google.com/abc") : nil,
                    showsAsFree: free)
    }

    func testTheMeetingInProgressIsTheHeadline() {
        let moment = MenuBarAgendaState.moment(in: [meeting("Standup", from: -5, to: 25),
                                                    meeting("Review", from: 60, to: 90)], at: base)
        XCTAssertEqual(moment?.kind, .now)
        XCTAssertEqual(moment?.meeting.title, "Standup")
        XCTAssertEqual(moment?.minutes, 25)
        XCTAssertEqual(MenuBarAgendaState.label(for: moment), "Standup · 25m left")
    }

    func testOtherwiseTheNextMeetingWithACountdown() {
        let moment = MenuBarAgendaState.moment(in: [meeting("Review", from: 75, to: 90)], at: base)
        XCTAssertEqual(moment?.kind, .next)
        XCTAssertEqual(MenuBarAgendaState.label(for: moment), "Review in 1h 15m")
    }

    /// With a trip to make, the menu bar says when to leave, not when it starts.
    func testTheMenuBarLeadsWithLeavingWhenThereIsATrip() {
        let moment = MenuBarAgendaState.moment(in: [meeting("Lap Swim", from: 40, to: 85)], at: base)
        XCTAssertEqual(MenuBarAgendaState.label(for: moment, leaveBy: base.addingTimeInterval(15 * 60), now: base),
                       "Leave in 15m · Lap Swim")
        XCTAssertEqual(MenuBarAgendaState.label(for: moment, leaveBy: base, now: base), "Leave now · Lap Swim")
        // An hour or more away, the meeting itself is the news.
        XCTAssertEqual(MenuBarAgendaState.label(for: moment, leaveBy: base.addingTimeInterval(2 * 3600), now: base),
                       "Lap Swim in 40m")
    }

    func testFreeMarkedEventsAreNotTheHeadline() {
        let moment = MenuBarAgendaState.moment(in: [meeting("Dinner", from: -5, to: 60, free: true),
                                                    meeting("Call", from: 30, to: 60)], at: base)
        XCTAssertEqual(moment?.meeting.title, "Call")
    }

    /// Join opens a meeting that has started or starts within the hour, and never one without a link.
    func testJoinPicksTheRightMeeting() {
        XCTAssertEqual(MenuBarAgendaState.joinable(in: [meeting("Call", from: 5, to: 30, link: true)], at: base)?.title, "Call")
        XCTAssertEqual(MenuBarAgendaState.joinable(in: [meeting("Call", from: -20, to: 30, link: true)], at: base)?.title, "Call")
        XCTAssertNil(MenuBarAgendaState.joinable(in: [meeting("Later", from: 90, to: 120, link: true)], at: base))
        XCTAssertNil(MenuBarAgendaState.joinable(in: [meeting("In person", from: 5, to: 30)], at: base))
    }

    func testLongTitlesAreShortenedForTheMenuBar() {
        XCTAssertEqual(MenuBarAgendaState.shortTitle("Quarterly planning with the whole leadership team"),
                       "Quarterly planning wi…")
    }
}

/// "Go to …" in the ⌘K menu: plain-words dates, and never a command mistaken for one.
final class CommandMenuDateParserTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-09-24T15:00:00Z")!   // a Thursday

    func testPlainWordDatesAreRead() {
        XCTAssertNotNil(CommandMenuDateParser.date(in: "tomorrow", now: now))
        XCTAssertNotNil(CommandMenuDateParser.date(in: "oct 12", now: now))
        XCTAssertNotNil(CommandMenuDateParser.date(in: "next friday", now: now))
    }

    func testTheResultIsTheStartOfThatDay() {
        let date = CommandMenuDateParser.date(in: "December 3, 2026", now: now)
        XCTAssertEqual(date, Calendar.current.startOfDay(for: date ?? now))
        XCTAssertEqual(Calendar.current.component(.day, from: date ?? now), 3)
    }

    func testCommandsAreNotDates() {
        XCTAssertNil(CommandMenuDateParser.date(in: "share availability", now: now))
        XCTAssertNil(CommandMenuDateParser.date(in: "new event", now: now))
        XCTAssertNil(CommandMenuDateParser.date(in: "da", now: now), "too short to mean anything")
    }
}

/// Replying to an invitation rewrites the attendee list, so everyone else must survive untouched.
final class GoogleRSVPPatchTests: XCTestCase {
    func testOnlyMyReplyChangesAndEveryOtherFieldSurvives() {
        let attendees: [[String: Any]] = [
            ["email": "organizer@example.com", "organizer": true, "responseStatus": "accepted"],
            ["email": "me@example.com", "self": true, "responseStatus": "needsAction", "comment": "maybe late"],
            ["email": "room@resource.calendar.google.com", "resource": true, "responseStatus": "accepted"],
            ["email": "guest@example.com", "optional": true, "responseStatus": "tentative", "additionalGuests": 1],
        ]
        let patched = GoogleRSVPPatch.attendees(attendees, replying: .accepted)
        XCTAssertEqual(patched?.count, 4)
        XCTAssertEqual(patched?[1]["responseStatus"] as? String, "accepted")
        XCTAssertEqual(patched?[1]["comment"] as? String, "maybe late")
        XCTAssertEqual(patched?[2]["resource"] as? Bool, true)
        XCTAssertEqual(patched?[3]["optional"] as? Bool, true)
        XCTAssertEqual(patched?[3]["additionalGuests"] as? Int, 1)
        XCTAssertEqual(patched?[3]["responseStatus"] as? String, "tentative")
    }

    func testNotAGuestMeansNothingToReplyTo() {
        XCTAssertNil(GoogleRSVPPatch.attendees([["email": "someone@example.com"]], replying: .declined))
    }
}

// MARK: - Calendars shared between two people

/// Noor and her partner both use Banana and share calendars: a household calendar both manage
/// (owner role for each, no data owner; Google's family calendar is one of these), and the
/// partner's own calendars, one shared with Noor to read and one with manage-sharing access.
/// Noor's walk on the shared calendar was copied as Busy into the partner's Personal calendar,
/// and Noor saw both.
final class SharedCalendarBusyCopyTests: XCTestCase {
    private let household = "household@group.calendar.google.com"
    private let partnerPersonal = "partner-personal@group.calendar.google.com"

    private func calendars(_ json: String, account: String) throws -> [GoogleCalendar] {
        try JSONDecoder().decode([GoogleCalendar].self, from: Data(json.utf8)).map {
            var calendar = $0
            calendar.accountEmail = account
            return calendar
        }
    }

    private func window(_ calendars: [GoogleCalendar], _ events: [(String, GoogleEvent)],
                        overrides: [String: Bool] = [:]) -> CalendarEventWindow {
        let roles = GoogleEventWindowBuilder.CalendarRoles(calendars, blockingOverrides: overrides)
        return GoogleEventWindowBuilder.window(
            from: events.map { GoogleFetchedEvent(calendarID: $0.0, event: $0.1) }, calendar: utc,
            ownedCalendarIDs: roles.owned, calendarOwners: roles.owners, blockingCalendarIDs: roles.blocking)
    }

    private let walk = googleEvent(id: "walk", summary: "Walk in the park")

    private var walkMirror: String {
        let event = GoogleEventWindowBuilder.normalize(.init(calendarID: "household", event: walk))!
        return GoogleBusyBlocks.mirrorID(title: event.title, start: event.start, end: event.end)
    }

    /// The writer's side: an owner-role calendar that isn't the partner's own (no data owner,
    /// or someone else's) doesn't block the partner's time, so the partner's Banana does not
    /// mirror Noor's walk. The partner's own calendars still do.
    func testPartnersBananaCopiesOnlyFromCalendarsThatAreTheirOwnOrSwitchedOn() throws {
        for shared in [#"{"id":"\#(household)","summary":"Household","accessRole":"owner"}"#,
                       #"{"id":"\#(household)","summary":"Household","accessRole":"owner","dataOwner":"noor@plan.example"}"#] {
            try assertNoCopyOfTheWalk(sharedCalendarJSON: shared)
        }
    }

    private func assertNoCopyOfTheWalk(sharedCalendarJSON: String) throws {
        let list = try calendars("""
        [{"id":"partner@plan.example","summary":"partner@plan.example","accessRole":"owner","primary":true},
         {"id":"\(partnerPersonal)","summary":"Personal","accessRole":"owner","dataOwner":"partner@plan.example"},
         \(sharedCalendarJSON)]
        """, account: "partner@plan.example")
        let dentist = googleEvent(id: "dentist", summary: "Dentist", start: "2026-10-05T18:00:00Z", end: "2026-10-05T19:00:00Z")
        let result = window(list, [(household, walk), (partnerPersonal, dentist)])
        let walkMeeting = try XCTUnwrap(result.meetings.first { $0.title == "Walk in the park" })
        XCTAssertFalse(walkMeeting.shouldMirrorBusyTime, "no Busy copy of an event on a calendar that is not theirs")
        XCTAssertEqual(result.busyIntervals.map(\.calendarID), [GoogleCalendarIDs.calendarInfoID(partnerPersonal)])
        XCTAssertTrue(try XCTUnwrap(result.meetings.first { $0.title == "Dentist" }).shouldMirrorBusyTime,
                      "the partner's own appointments still protect their booking calendars")

        let optedIn = window(list, [(household, walk)], overrides: [household: true])
        XCTAssertTrue(try XCTUnwrap(optedIn.meetings.first).shouldMirrorBusyTime, "Blocks my time on the shared calendar copies again")
    }

    /// Copies that should never have been written go whether their event is over or not. The
    /// pass judges current and future copies; the sweep judges the rest by the events they copy.
    func testCopiesWhoseEventNoLongerCallsForThemAreUnwantedAtAnyDate() throws {
        let list = try calendars("""
        [{"id":"partner@plan.example","summary":"partner@plan.example","accessRole":"owner","primary":true},
         {"id":"\(partnerPersonal)","summary":"Personal","accessRole":"owner","dataOwner":"partner@plan.example"},
         {"id":"\(household)","summary":"Household","accessRole":"owner"}]
        """, account: "partner@plan.example")
        let dentist = googleEvent(id: "dentist", summary: "Dentist", start: "2026-10-05T18:00:00Z", end: "2026-10-05T19:00:00Z")
        let result = window(list, [(household, walk), (partnerPersonal, dentist)])
        let qualifying = MirrorSources.qualifying(meetings: result.meetings, allDay: result.allDayEvents, calendar: utc)
        let dentistStart = ISO8601DateFormatter().date(from: "2026-10-05T18:00:00Z")!
        let dentistEnd = ISO8601DateFormatter().date(from: "2026-10-05T19:00:00Z")!
        let dentistMirror = GoogleBusyBlocks.mirrorID(title: "Dentist", start: dentistStart, end: dentistEnd)
        XCTAssertEqual(qualifying, [dentistMirror])

        let later = ISO8601DateFormatter().date(from: "2026-11-08T00:00:00Z")!
        func copy(_ id: String, endsAt end: Date) -> BusyCopyPlanner.Owned {
            BusyCopyPlanner.Owned(eventID: id, etag: "e", end: end, start: end.addingTimeInterval(-3600))
        }
        let over = dentistEnd
        let copies: [String: [BusyCopyPlanner.Owned]] = [
            walkMirror: [copy("walk-copy-past", endsAt: over), copy("walk-copy-ahead", endsAt: later.addingTimeInterval(86_400))],
            dentistMirror: [copy("dentist-copy", endsAt: over)],
            "mirror-of-a-deleted-event": [copy("orphan", endsAt: over)],
            "travel-123": [copy("travel-copy", endsAt: over)],
        ]
        let unwanted = BusyCopySweep.unwanted(copies: copies, qualifying: qualifying, now: later)
        XCTAssertEqual(unwanted[walkMirror]?.map(\.eventID), ["walk-copy-past"], "the copy ahead is the pass's to judge")
        XCTAssertNil(unwanted[dentistMirror], "a copy its event still calls for stays")
        XCTAssertEqual(unwanted["mirror-of-a-deleted-event"]?.map(\.eventID), ["orphan"])
        XCTAssertNil(unwanted["travel-123"], "a past travel copy's route can't be re-derived: left")
        XCTAssertEqual(BusyCopySweep.earliestStart(copies: copies, now: later), over.addingTimeInterval(-3600))
    }

    /// The copy as the writer writes it, read back as Google returns it to a reader who can see
    /// event details.
    private func writtenCopy(id: String, sources: [String]) throws -> GoogleEvent {
        let start = ISO8601DateFormatter().date(from: "2026-10-05T15:00:00Z")!
        var body = GoogleBusyBlocks.body(title: "Busy", start: start, end: start.addingTimeInterval(3600),
                                         timeZoneID: "UTC", appItemID: "mirror-anything", variant: "banana",
                                         sources: sources)
        body["id"] = id
        body["status"] = "confirmed"
        return try JSONDecoder().decode(GoogleEvent.self, from: JSONSerialization.data(withJSONObject: body))
    }

    func testTracedBusyCopiesGroupWhenGoogleOmitsACalendarOwner() throws {
        let calendars = try calendars("""
        [{"id":"shared-personal","accessRole":"reader"},
         {"id":"partner@plan.example","accessRole":"reader"}]
        """, account: "noor@plan.example")
        let source = GoogleBusyBlocks.sourceKey(calendarID: "hidden-source", eventID: "one")
        let viewer = try window(calendars, [
            ("shared-personal", writtenCopy(id: "first", sources: [source])),
            ("partner@plan.example", writtenCopy(id: "second", sources: [source])),
        ], overrides: ["shared-personal": true, "partner@plan.example": true])

        XCTAssertEqual(viewer.meetings.map(\.title), ["Busy"])
        XCTAssertEqual(viewer.meetings.first?.alsoOnCalendarIDs.count, 1)
        XCTAssertEqual(viewer.busyIntervals.count, 2)
        XCTAssertFalse(viewer.meetings.first?.shouldMirrorBusyTime == true)
    }

    func testMatchingBusyFingerprintsWithoutSharedSourceProofStaySeparate() throws {
        let calendars = try calendars("""
        [{"id":"shared-personal","accessRole":"reader"},
         {"id":"partner@plan.example","accessRole":"reader"},
         {"id":"unmarked-calendar","accessRole":"reader"}]
        """, account: "noor@plan.example")
        let first = GoogleBusyBlocks.sourceKey(calendarID: "hidden-source", eventID: "one")
        let second = GoogleBusyBlocks.sourceKey(calendarID: "hidden-source", eventID: "two")
        let viewer = try window(calendars, [
            ("shared-personal", writtenCopy(id: "first", sources: [first])),
            ("partner@plan.example", writtenCopy(id: "second", sources: [second])),
            ("unmarked-calendar", googleEvent(id: "third", summary: "Busy")),
        ], overrides: ["shared-personal": true, "partner@plan.example": true, "unmarked-calendar": true])

        XCTAssertEqual(viewer.meetings.map(\.title), ["Busy", "Busy", "Busy"])
        XCTAssertEqual(viewer.busyIntervals.count, 3)
    }

    /// Each person chooses per calendar: blocking or visibility. The household calendar blocks
    /// the partner's time and is only visibility for Noor. The partner's Banana copies Noor's walk
    /// into the partner's calendars naming its source; Noor, who can see the walk, sees only the
    /// walk, and the walk says where it blocks time. A free/busy-only reader still sees Busy.
    func testBlockingForOneVisibilityForTheOtherAndCopiesTraceToTheirSource() throws {
        let partnerList = try calendars("""
        [{"id":"partner@plan.example","summary":"partner@plan.example","accessRole":"owner","primary":true},
         {"id":"\(partnerPersonal)","summary":"Personal","accessRole":"owner","dataOwner":"partner@plan.example"},
         {"id":"\(household)","summary":"Household","accessRole":"owner"}]
        """, account: "partner@plan.example")
        let writer = window(partnerList, [(household, walk)], overrides: [household: true])
        let source = try XCTUnwrap(writer.meetings.first)
        XCTAssertTrue(source.shouldMirrorBusyTime, "blocking for the partner: copied into the partner's calendars")
        XCTAssertEqual(source.copySources, [GoogleBusyBlocks.sourceKey(calendarID: household, eventID: "walk")])

        let body = GoogleBusyBlocks.body(title: "Busy", start: source.start, end: source.end!, timeZoneID: "UTC",
                                         appItemID: "mirror-x", variant: "banana", sources: source.copySources)
        XCTAssertEqual(body["visibility"] as? String, "default", "readers with details can read where it came from")
        let properties = try XCTUnwrap(body["extendedProperties"] as? [String: Any])
        XCTAssertEqual((properties["shared"] as? [String: String])?[GoogleBusyBlocks.sourceKeyName], source.copySources.first)
        XCTAssertEqual((properties["private"] as? [String: String])?[GoogleBusyBlocks.sourceKeyName], source.copySources.first)
        let titled = GoogleBusyBlocks.body(title: "Write report", start: source.start, end: source.end!, timeZoneID: "UTC",
                                           appItemID: "task:1", variant: "banana")
        XCTAssertEqual(titled["visibility"] as? String, "private", "a titled task copy keeps its title off shared views")

        let noorList = try calendars("""
        [{"id":"noor@plan.example","summary":"noor@plan.example","accessRole":"owner","primary":true},
         {"id":"\(household)","summary":"Household","accessRole":"owner"},
         {"id":"\(partnerPersonal)","summary":"Personal","accessRole":"reader","dataOwner":"partner@plan.example"},
         {"id":"partner@plan.example","summary":"partner@plan.example","accessRole":"reader"}]
        """, account: "noor@plan.example")
        let copies = [(partnerPersonal, try writtenCopy(id: "copy-1", sources: source.copySources)),
                      ("partner@plan.example", try writtenCopy(id: "copy-2", sources: source.copySources))]
        let viewer = window(noorList, [(household, walk)] + copies)
        XCTAssertEqual(viewer.meetings.map(\.title), ["Walk in the park"], "only the original is listed")
        XCTAssertFalse(viewer.meetings[0].shouldMirrorBusyTime, "visibility for Noor: never copied by her")
        XCTAssertEqual(Set(viewer.meetings[0].blockingCalendarIDs),
                       Set([partnerPersonal, "partner@plan.example"].map(GoogleCalendarIDs.calendarInfoID)))
        let bytes = try JSONEncoder().encode(viewer.meetings)
        XCTAssertEqual(try JSONDecoder().decode([MeetingInfo].self, from: bytes), viewer.meetings, "survives the saved window")

        // Free/busy only: Google returns the times and nothing else, so the Busy stays.
        let opaque = googleEvent(id: "opaque", summary: nil)
        let freeBusy = window(noorList, [(household, walk), ("partner@plan.example", opaque)])
        XCTAssertEqual(freeBusy.meetings.count, 2)
        // A traced copy whose source the viewer can't see stays: it is all she knows (the two
        // copies of one item on the same person's calendars show as one Busy).
        XCTAssertEqual(window(noorList, copies).meetings.map(\.title), ["Busy"])
    }

    func testSourceKeysMatchTheService() {
        XCTAssertEqual(GoogleBusyBlocks.sourceKey(calendarID: "household@group.calendar.google.com", eventID: "walk"),
                       "src-c7561de64aec65e9")
    }

    /// Blocking turned off: the copy is no longer called for, upcoming (the pass) or over (the sweep).
    func testTurningBlockingOffRemovesCopiesAtAnyDate() throws {
        let partnerList = try calendars("""
        [{"id":"partner@plan.example","summary":"partner@plan.example","accessRole":"owner","primary":true},
         {"id":"\(household)","summary":"Household","accessRole":"owner"}]
        """, account: "partner@plan.example")
        let on = window(partnerList, [(household, walk)], overrides: [household: true])
        let off = window(partnerList, [(household, walk)], overrides: [household: false])
        XCTAssertEqual(MirrorSources.qualifying(meetings: on.meetings, allDay: [], calendar: utc), [walkMirror])
        XCTAssertTrue(MirrorSources.qualifying(meetings: off.meetings, allDay: [], calendar: utc).isEmpty)
        let now = ISO8601DateFormatter().date(from: "2026-10-05T17:00:00Z")!
        let past = BusyCopyPlanner.Owned(eventID: "past", etag: "e", end: now.addingTimeInterval(-3600), start: now.addingTimeInterval(-7200))
        let ahead = BusyCopyPlanner.Owned(eventID: "ahead", etag: "e", end: now.addingTimeInterval(86_400))
        XCTAssertEqual(BusyCopySweep.unwanted(copies: [walkMirror: [past, ahead]], qualifying: [], now: now)[walkMirror]?.map(\.eventID), ["past"])
        XCTAssertEqual(BusyCopyPlanner.plan(desired: [], owned: [walkMirror: [past, ahead]], recorded: [:], now: now)
                        .unwanted[walkMirror]?.map(\.eventID), ["ahead"])
    }

    /// A copy that already says the same thing is rewritten once if it names none of its sources
    /// (written before copies named them), and left alone once it names any of them.
    func testUntracedCopiesAreRewrittenOnceThenLeft() {
        let now = Date(timeIntervalSince1970: 0)
        func plan(want: Set<String>, have: Set<String>) -> BusyCopyPlanner.CalendarPlan {
            BusyCopyPlanner.plan(
                desired: [.init(appItemID: "a", ledgerKey: "a|c", fingerprint: 1, content: "Busy", sources: want)],
                owned: ["a": [.init(eventID: "x", etag: "e", end: now.addingTimeInterval(60), content: "Busy", sources: have)]],
                recorded: [:], now: now)
        }
        XCTAssertEqual(plan(want: ["src-1"], have: []).updates, 1)
        XCTAssertEqual(plan(want: ["src-1", "src-2"], have: ["src-2"]).matches.count, 1, "overlap: no rewrite war between devices")
        XCTAssertEqual(plan(want: ["src-1"], have: ["src-9"]).updates, 1)
        XCTAssertEqual(plan(want: [], have: []).matches.count, 1)
    }

    /// The viewer's side: a copy already written (before this build) folds into the walk it
    /// mirrors, keeping the Personal calendar as one of the walk's calendars.
    func testNoorSeesOneWalkNotTheWalkAndThePartnersBusyCopy() throws {
        let list = try calendars("""
        [{"id":"noor@plan.example","summary":"noor@plan.example","accessRole":"owner","primary":true},
         {"id":"\(household)","summary":"Household","accessRole":"owner"},
         {"id":"\(partnerPersonal)","summary":"Personal","accessRole":"reader","dataOwner":"partner@plan.example"}]
        """, account: "noor@plan.example")
        let copy = googleEvent(id: "copy", summary: "Busy", ownedBy: "banana", itemID: walkMirror)
        let call = googleEvent(id: "call", summary: "Call", start: "2026-10-05T18:00:00Z", end: "2026-10-05T19:00:00Z")
        let result = window(list, [(household, walk), (partnerPersonal, copy), ("noor@plan.example", call)])
        XCTAssertEqual(result.meetings.map(\.title), ["Walk in the park", "Call"])
        XCTAssertEqual(result.meetings.first?.alsoOnCalendarIDs, [GoogleCalendarIDs.calendarInfoID(partnerPersonal)])
        XCTAssertFalse(result.meetings.contains { $0.isAvailabilityOnly })

        // Google withholding the copy's private properties leaves nothing that proves it is a copy.
        let redacted = window(list, [(household, walk), (partnerPersonal, googleEvent(id: "copy", summary: "Busy"))])
        XCTAssertEqual(redacted.meetings.map(\.title).sorted(), ["Busy", "Walk in the park"])
    }
}
