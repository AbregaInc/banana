import Foundation
import SwiftUI
import CoreLocation
import MapKit
#if os(macOS)
import AppKit
#endif

@MainActor
final class SmartScheduleStore: ObservableObject {
    static let shared = SmartScheduleStore()

    @Published var settings: SmartScheduleSettings {
        didSet {
            Calendar.appFirstWeekday = settings.weekStartWeekday
            persist()
            scheduleApply()
            if settings.mutedCalendarIDs != oldValue.mutedCalendarIDs
                || settings.excludedCalendarIDs != oldValue.excludedCalendarIDs {
                OccurrenceStore.shared.calendarNotificationSettingsChanged()
            }
            if settings.hiddenSharedAvailabilityCalendarIDs != oldValue.hiddenSharedAvailabilityCalendarIDs
                || settings.calendarBlockingOverrides != oldValue.calendarBlockingOverrides
                || settings.blockTravelTime != oldValue.blockTravelTime
                || settings.transitMode != oldValue.transitMode
                || settings.savedPlaces != oldValue.savedPlaces
                || settings.walkShortTrips != oldValue.walkShortTrips
                || settings.walkShortTripMeters != oldValue.walkShortTripMeters
                || settings.learnFromTrips != oldValue.learnFromTrips
                || settings.learnedTravel != oldValue.learnedTravel
                || settings.homeLatitude != oldValue.homeLatitude
                || settings.homeLongitude != oldValue.homeLongitude
                || settings.workLatitude != oldValue.workLatitude
                || settings.workLongitude != oldValue.workLongitude
                || settings.defaultTravelStart != oldValue.defaultTravelStart
                || settings.mutedCalendarIDs != oldValue.mutedCalendarIDs
                || settings.excludedCalendarIDs != oldValue.excludedCalendarIDs
                || settings.writeBackExcludedCalendarIDs != oldValue.writeBackExcludedCalendarIDs
                || settings.writeBackSharedCalendarIDs != oldValue.writeBackSharedCalendarIDs
                || settings.allDayChoice != oldValue.allDayChoice
                || settings.reserveTaskTime != oldValue.reserveTaskTime
                || settings.writeBackEnabled != oldValue.writeBackEnabled
                || settings.writeBackCalendarID != oldValue.writeBackCalendarID {
                OccurrenceStore.shared.requestRecompute(reason: "travel availability settings")
            }
            if settings.calendarColorChoices != oldValue.calendarColorChoices { refreshCalendarColors() }
        }
    }
    @Published private(set) var plan: WakePlan?
    @Published var calendarAuthorized = false

    @Published private(set) var todayMeetings: [MeetingInfo] = []
    @Published private(set) var tomorrowMeetings: [MeetingInfo] = []
    @Published private(set) var commuteLegs: [NotificationService.CommuteLeg] = []
    private var writtenTravel: [String: DateInterval] = [:]
    @Published private(set) var flightLegs: [FlightLeg] = []

    private struct FlightParseCacheKey: Hashable, Sendable {
        let title: String
        let location: String?
        let notes: String?
    }
    private var parsedFlightCache: [FlightParseCacheKey: FlightParser.Result?] = [:]

    private func cachedParsedFlight(title: String, location: String?, notes: String?) -> FlightParser.Result? {
        let key = FlightParseCacheKey(title: title, location: location, notes: notes)
        if let cached = parsedFlightCache[key] { return cached }
        let parsed = FlightParser.parse(title: title, location: location, notes: notes)
        if parsedFlightCache.count >= 512 { parsedFlightCache.removeAll(keepingCapacity: true) }
        parsedFlightCache[key] = parsed
        return parsed
    }

    private func preparseFlights(for events: [TravelEvent]) async {
        var missing: [FlightParseCacheKey] = []
        var seen: Set<FlightParseCacheKey> = []
        missing.reserveCapacity(events.count)
        for event in events {
            let key = FlightParseCacheKey(title: event.title, location: event.location, notes: event.notes)
            guard parsedFlightCache[key] == nil, seen.insert(key).inserted else { continue }
            missing.append(key)
        }
        guard !missing.isEmpty else { return }
        let computed: [(FlightParseCacheKey, FlightParser.Result?)] = await Task.detached(priority: .utility) {
            missing.map { ($0, FlightParser.parse(title: $0.title, location: $0.location, notes: $0.notes)) }
        }.value
        if parsedFlightCache.count + computed.count > 512 {
            parsedFlightCache.removeAll(keepingCapacity: true)
        }
        for (key, result) in computed {
            parsedFlightCache[key] = result
        }
    }

    func confirmPlace(_ locationText: String, name: String, address: String?,
                      coordinate: CLLocationCoordinate2D, mode: TransitMode? = nil,
                      replacingMode: Bool = false) {
        var places = settings.savedPlaces
        let keep = places.place(for: locationText)?.mode
        places.remember(SavedPlace(query: locationText, name: name, address: address,
                                   latitude: coordinate.latitude, longitude: coordinate.longitude,
                                   mode: replacingMode ? mode : keep))
        settings.savedPlaces = places
        Log.travel.notice("[travel] confirmed \(locationText, privacy: .public) → \(name, privacy: .public)")
    }

    func setMode(_ mode: TransitMode?, forPlace locationText: String, fallbackName: String,
                 coordinate: CLLocationCoordinate2D?) {
        var places = settings.savedPlaces
        if var place = places.place(for: locationText) {
            place.mode = mode
            places.remember(place)
        } else if let coordinate {
            places.remember(SavedPlace(query: locationText, name: fallbackName,
                                       latitude: coordinate.latitude, longitude: coordinate.longitude, mode: mode))
        } else {
            return
        }
        settings.savedPlaces = places
    }

    var travelSearchCenter: CLLocationCoordinate2D? { settings.initialTravelOrigin() }

    func placeCandidates(for locationText: String, eventTitle: String? = nil,
                         useModel: Bool = true) async -> [PlaceCandidate] {
        guard let center = travelSearchCenter else { return [] }
        return await travel.candidates(for: locationText, eventTitle: eventTitle, useModel: useModel, near: center)
    }

    func refreshAgenda() async {
        guard !AppSupport.isPiSampleWorkspace else { return }
        let google = GoogleCalendarService.shared
        await google.restoreIfNeeded()
        let authorized = google.isConnected
        if calendarAuthorized != authorized { calendarAuthorized = authorized }
        guard calendarAuthorized else {
            if !todayMeetings.isEmpty { todayMeetings = [] }
            if !tomorrowMeetings.isEmpty { tomorrowMeetings = [] }
            return
        }
        let excluded = settings.excludedCalendarIDs
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        guard let end = cal.date(byAdding: .day, value: 2, to: start) else { return }
        let merged = await google.meetings(from: start, to: end, excluding: excluded)
        let today = merged.filter { cal.isDate($0.start, inSameDayAs: start) }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: start) ?? start
        let nextDay = merged.filter { cal.isDate($0.start, inSameDayAs: tomorrow) }
        if !Self.sameMeetings(todayMeetings, today) { todayMeetings = today }
        if !Self.sameMeetings(tomorrowMeetings, nextDay) { tomorrowMeetings = nextDay }
        refreshCalendarColors()
    }

    private static func sameMeetings(_ lhs: [MeetingInfo], _ rhs: [MeetingInfo]) -> Bool {
        guard lhs.count == rhs.count,
              let left = try? JSONEncoder().encode(lhs),
              let right = try? JSONEncoder().encode(rhs) else { return false }
        return left == right
    }

    func planDay(for date: Date) -> WakePlan.Day? {
        plan?.days.first { Calendar.current.isDate($0.date, inSameDayAs: date) }
    }

    func refreshCalendar() async {
        guard !AppSupport.isPiSampleWorkspace else { return }
        GoogleCalendarService.shared.invalidateEventCache()
        await GoogleCalendarService.shared.refresh()
        try? await Task.sleep(for: .seconds(1.2))
        if settings.enabled {
            await recompute()
        } else {
            await refreshAgenda()
        }
    }

    var writableEventCalendars: [CalendarSourceInfo] {
        GoogleCalendarService.shared.writableCalendarInfos
    }

    func meetingRecurs(_ meeting: MeetingInfo) -> Bool {
        meeting.isRecurring
    }

    @discardableResult
    func moveMeeting(_ meeting: MeetingInfo, to newStart: Date,
                     span: CalendarEditSpan = .thisEvent) async -> String? {
        guard GoogleCalendarService.isGoogleEventInfoID(meeting.eventID) else {
            return "That event is no longer in your calendar."
        }
        let intent = CalendarMoveIntent(eventID: meeting.eventID!, title: meeting.title,
            originalStart: meeting.start, originalEnd: meeting.end, destination: newStart,
            scope: CalendarMoveIntent.Scope(span))
        return await CalendarMoveRecoveryStore.shared.perform(intent).error
    }

    func retryMoveIntent(_ intent: CalendarMoveIntent) async {
        _ = await CalendarMoveRecoveryStore.shared.retry(intent.id)
    }

    struct EventEdit: Codable, Equatable, Sendable {
        var original: GoogleCalendarEvent
        var edited: GoogleCalendarEvent
        var destinationCalendarID: String
        var scope: GoogleCalendarEventScope
        var recurrence: GoogleRecurrenceChange
        var fieldsChanged: Bool
        var guests = GoogleGuestChange()
        var message: String
        var earlier: [GoogleCalendarEvent]?
    }

    func saveEventEdit(_ edit: EventEdit) throws {
        try CalendarChanges.shared.edit(edit)
        Telemetry.shared.record(.feature(.eventEdited))
    }

    func sendEventEdit(_ edit: EventEdit, firstAttempt: Bool, failed: (Error) -> Void = { _ in },
                       written: () -> Void) async -> PendingChangeResult {
        let google = GoogleCalendarService.shared
        var outcome: GoogleEventEditOutcome?
        let landed = firstAttempt ? false : await hasLanded(edit)
        if !landed {
            do {
                outcome = try await google.updateEvent(
                    edit.edited,
                    base: edit.original,
                    earlier: edit.earlier ?? [],
                    destinationCalendarInfoID: edit.destinationCalendarID,
                    scope: edit.scope,
                    recurrence: edit.recurrence,
                    fieldsChanged: edit.fieldsChanged,
                    guests: edit.guests)
            } catch {
                failed(error)
                return GoogleCalendarService.pendingResult(of: error)
            }
        }
        written()
        if !edit.guests.isEmpty { google.invalidateEventCache() }
        let occurrences = OccurrenceStore.shared
        await refreshAgenda()
        await occurrences.recompute(reason: "calendar event edited")
        await occurrences.refreshOverlappingPlanningWindows(from: edit.edited.start, to: edit.edited.end)
        if let outcome { await ToastCenter.shared.offerUndo(edit.message, undo: undo(edit, outcome: outcome)) }
        return .done
    }

    private func hasLanded(_ edit: EventEdit) async -> Bool {
        guard edit.recurrence == .unchanged, edit.guests.isEmpty,
              edit.destinationCalendarID == edit.original.calendarInfoID,
              let current = try? await GoogleCalendarService.shared.event(infoID: edit.edited.id) else { return false }
        var wanted = edit.edited.patchFields
        wanted.reminders = edit.edited.reminders
        var seen = current.patchFields
        seen.reminders = current.reminders
        return wanted.landed(in: seen)
    }

    private func undo(_ edit: EventEdit, outcome: GoogleEventEditOutcome) -> (() async -> String?)? {
        guard edit.guests.isEmpty else { return nil }
        let google = GoogleCalendarService.shared
        let refresh: () async -> Void = { [weak self] in
            await self?.refreshAgenda()
            await OccurrenceStore.shared.recompute(reason: "calendar edit undone")
        }
        if outcome.newSeriesInfoID != nil {
            return {
                do { try await google.undoFollowing(outcome) } catch { return error.localizedDescription }
                await refresh()
                return nil
            }
        }
        guard edit.destinationCalendarID == edit.original.calendarInfoID else { return nil }
        switch edit.recurrence {
        case .setRule, .endAfterOccurrence:
            if edit.original.isRecurring {
                guard !edit.fieldsChanged || edit.recurrence == .endAfterOccurrence else { return nil }
                return {
                    do {
                        try await google.restoreRecurrence(outcome)
                        if edit.fieldsChanged {
                            try await google.updateEvent(edit.original.undoing(edit.edited), scope: .occurrence, checkUnchanged: false)
                        }
                    } catch { return error.localizedDescription }
                    await refresh()
                    return nil
                }
            }
            return {
                do {
                    try await google.updateEvent(edit.original.undoing(edit.edited), recurrence: .restore([]), checkUnchanged: false)
                } catch { return error.localizedDescription }
                await refresh()
                return nil
            }
        case .unchanged, .restore:
            guard edit.scope == .occurrence || !edit.original.isRecurring else { return nil }
            return {
                do {
                    try await google.updateEvent(edit.original.undoing(edit.edited), scope: .occurrence, checkUnchanged: false)
                } catch { return error.localizedDescription }
                await refresh()
                return nil
            }
        }
    }

    #if DEBUG
    func injectTodayMeetingsForPreview(_ meetings: [MeetingInfo]) {
        todayMeetings = meetings
    }

    func injectEventStateSamples() {
        calendarColorHex = ["google:work": "#1A73E8", "google:home": "#33B679", "google:side": "#F4511E"]
        todayMeetings = todayMeetings.enumerated().map { index, meeting in
            var meeting = meeting
            if meeting.end == nil { meeting.end = meeting.start.addingTimeInterval(60 * 60) }
            meeting.calendarID = "google:work"
            switch index {
            case 0: meeting.myResponse = .tentative; meeting.title = "Team standup (maybe)"
            case 1: meeting.myResponse = .needsAction; meeting.title = "Client review (not answered)"
            default:
                meeting.othersAllDeclined = true
                meeting.alsoOnCalendarIDs = ["google:home", "google:side"]
                meeting.title = "Site walkthrough (3 calendars, others declined)"
            }
            return meeting
        }
    }

    func injectFlightLegsForPreview(_ legs: [FlightLeg]) { flightLegs = legs }

    func injectTripSample() {
        let now = Date()
        func at(_ days: Int, _ hour: Int) -> Date {
            let day = Calendar.current.date(byAdding: .day, value: days, to: now) ?? now
            return Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        flightLegs = [
            FlightLeg(flightStart: at(-1, 18), destCode: "BER", arriveAt: at(0, 2), boardingAt: nil,
                      leaveBy: nil, toAirportMin: nil, bufferMin: 0, international: true, toStayMin: nil, stayName: nil),
            FlightLeg(flightStart: at(6, 10), destCode: "JFK", arriveAt: at(6, 13), boardingAt: nil,
                      leaveBy: nil, toAirportMin: nil, bufferMin: 0, international: true, toStayMin: nil, stayName: nil),
        ]
    }

    func injectSampleAgenda(anchoredToBusinessHours: Bool = false) {
        let cal = Calendar.current, now = Date()
        func offset(_ minutes: Int) -> Date {
            let shifted = now.addingTimeInterval(Double(minutes * 60))
            let minute = cal.component(.minute, from: shifted)
            return cal.date(byAdding: .minute, value: -(minute % 15), to: shifted) ?? shifted
        }
        func todayAt(_ hour: Int, _ minute: Int) -> Date {
            cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
        }
        let anchored = anchoredToBusinessHours && !ProcessInfo.processInfo.arguments.contains("--travel-sample")
        let standup = anchored ? todayAt(9, 0) : offset(-75)
        let review = anchored ? todayAt(11, 0) : offset(45)
        let walkthrough = anchored ? todayAt(15, 30) : offset(225)
        todayMeetings = [
            MeetingInfo(start: standup, coordinate: nil, address: nil, isVirtual: true, title: "Team standup"),
            MeetingInfo(start: review, coordinate: .init(latitude: 37.789, longitude: -122.401), address: "500 Howard St", isVirtual: false, title: "Client review"),
            MeetingInfo(start: walkthrough, coordinate: .init(latitude: 37.776, longitude: -122.417), address: "1 Dr Carlton B Goodlett Pl", isVirtual: false, title: "Site walkthrough"),
        ]
        commuteLegs = [
            .init(title: "Client review", start: review, leaveBy: review.addingTimeInterval(-22 * 60), travelMinutes: 22),
            .init(title: "Site walkthrough", start: walkthrough, leaveBy: walkthrough.addingTimeInterval(-18 * 60), travelMinutes: 18),
        ]
        if ProcessInfo.processInfo.arguments.contains("--travel-sample") {
            todayMeetings[2] = MeetingInfo(start: walkthrough, coordinate: nil, address: "Chelsea",
                                           isVirtual: false, title: "Lap Swim")
            commuteLegs = [
                .init(title: "Client review", start: review, leaveBy: review.addingTimeInterval(-25 * 60),
                      travelMinutes: 25,
                      detail: TravelLegDetail(mode: .transit, minutes: 22, placeName: "500 Howard St",
                                              query: "500 Howard St", confidence: .address,
                                              latitude: 37.789, longitude: -122.401)),
                .init(title: "Lap Swim", start: walkthrough, leaveBy: walkthrough.addingTimeInterval(-10 * 60),
                      travelMinutes: 10,
                      detail: TravelLegDetail(mode: .walk, minutes: 7, placeName: "Chelsea", query: "Chelsea",
                                              confidence: .guessed, latitude: 40.7465, longitude: -74.0014)),
            ]
        }
        let tmw = cal.date(byAdding: .day, value: 1, to: now) ?? now
        func atT(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: tmw) ?? tmw }
        tomorrowMeetings = [
            MeetingInfo(start: atT(9, 30), coordinate: nil, address: nil, isVirtual: true, title: "Design sync", eventID: nil),
            MeetingInfo(start: atT(13, 0), coordinate: .init(latitude: 37.79, longitude: -122.40), address: "Blue Bottle, 66 Mint St", isVirtual: false, title: "Lunch w/ Sam", eventID: nil),
            MeetingInfo(start: atT(15, 30), coordinate: nil, address: nil, isVirtual: true, title: "Board prep", eventID: nil),
        ]
        if Self.isStoreCapture { injectStoreCaptureAgenda() }
    }

    nonisolated static var isStoreCapture: Bool { ProcessInfo.processInfo.arguments.contains("--store-capture") }

    private static let storeCalendars = (work: "google:store-work", home: "google:store-home", side: "google:store-side")

    private func storeMeeting(_ day: Date, _ hour: Int, _ minute: Int, minutes: Int, _ title: String, _ calendar: String,
                              address: String? = nil, coordinate: CLLocationCoordinate2D? = nil) -> MeetingInfo {
        let start = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        var meeting = MeetingInfo(start: start, end: start.addingTimeInterval(Double(minutes) * 60), coordinate: coordinate,
                                  address: address, isVirtual: address == nil, title: title,
                                  eventID: GoogleCalendarIDs.eventInfoID(calendarID: String(calendar.dropFirst("google:".count)),
                                                                         eventID: "store-\(Occurrence.dayKey(day))-\(title)"))
        meeting.calendarID = calendar
        return meeting
    }

    private func injectStoreCaptureAgenda() {
        let now = Date(), cal = Calendar.current
        let c = Self.storeCalendars
        calendarColorHex = [c.work: "#1A73E8", c.home: "#33B679", c.side: "#8E24AA"]
        GoogleCalendarService.shared.injectStoreCaptureCalendars()
        let review = cal.date(bySettingHour: 11, minute: 0, second: 0, of: now) ?? now
        let walkthrough = cal.date(bySettingHour: 15, minute: 30, second: 0, of: now) ?? now
        todayMeetings = [
            storeMeeting(now, 9, 0, minutes: 30, "Team standup", c.work),
            storeMeeting(now, 11, 0, minutes: 60, "Client review", c.work, address: "500 Howard St",
                         coordinate: .init(latitude: 37.789, longitude: -122.401)),
            storeMeeting(now, 12, 30, minutes: 45, "Lunch with Sam", c.home),
            storeMeeting(now, 15, 30, minutes: 60, "Site walkthrough", c.work, address: "1 Dr Carlton B Goodlett Pl",
                         coordinate: .init(latitude: 37.776, longitude: -122.417)),
            storeMeeting(now, 18, 30, minutes: 60, "Yoga", c.side),
        ]
        commuteLegs = [
            .init(title: "Client review", start: review, leaveBy: review.addingTimeInterval(-22 * 60), travelMinutes: 22),
            .init(title: "Site walkthrough", start: walkthrough, leaveBy: walkthrough.addingTimeInterval(-18 * 60), travelMinutes: 18),
        ]
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now
        tomorrowMeetings = [
            storeMeeting(tomorrow, 9, 30, minutes: 45, "Design sync", c.work),
            storeMeeting(tomorrow, 13, 0, minutes: 60, "Dentist", c.home),
            storeMeeting(tomorrow, 15, 30, minutes: 60, "Board prep", c.work),
        ]
    }

    func storeCaptureOtherDays() -> [MeetingInfo] {
        guard Self.isStoreCapture else { return [] }
        let now = Date(), cal = Calendar.current
        let c = Self.storeCalendars
        let plans: [[(Int, Int, Int, String, String)]] = [
            [(10, 0, 60, "Roadmap review", c.work), (14, 0, 45, "1:1 with Priya", c.work), (18, 0, 60, "Run club", c.side)],
            [(9, 0, 30, "Team standup", c.work), (11, 30, 60, "Hiring sync", c.work), (14, 0, 45, "Design review", c.work),
             (16, 0, 30, "School pickup", c.home)],
            [(9, 0, 30, "Team standup", c.work), (13, 0, 90, "Workshop", c.work), (15, 30, 30, "Weekly review", c.work),
             (19, 0, 90, "Dinner with friends", c.home)],
        ]
        var meetings: [MeetingInfo] = []
        for offset in [-4, -3, -2, -1, 2, 3, 4] {
            guard let day = cal.date(byAdding: .day, value: offset, to: now) else { continue }
            let weekday = cal.component(.weekday, from: day)
            if weekday == 1 || weekday == 7 {
                meetings.append(storeMeeting(day, 10, 30, minutes: 90, weekday == 7 ? "Farmers market" : "Long run", c.side))
                continue
            }
            for (hour, minute, length, title, calendar) in plans[abs(offset) % plans.count] {
                meetings.append(storeMeeting(day, hour, minute, minutes: length, title, calendar))
            }
        }
        return meetings
    }
    #endif

    weak var alarms: AlarmStore?
    #if BANANA_MODULE_WORKOUTS
    weak var health: HealthKitStore?
    #endif

    @Published private(set) var healthNote: String?

    private let travel = TravelService()
    private let defaults = UserDefaults.standard
    private let key = "smartScheduleSettings"
    private let cloud = LegacyKVS.shared
    private static let cloudSettingsKey = "smartScheduleSettings.v1"
    private static let cloudWakePlanKey = "smartWakePlan.v1"
    private static let settingsUpdatedAtKey = "smartScheduleSettingsUpdatedAt.v1"
    private var applyingRemoteSettings = false
    private var answeringBeforeSignIn = false
    private var settingsUpdatedAt = Date.distantPast
    private var cloudObserver: NSObjectProtocol?
    private var remoteWakePlan: WakePlan?
    private var remoteExcludedCalendars: Set<CalendarIdentity>?
    private var remoteWriteBackExcludedCalendars: Set<CalendarIdentity>?
    private var settingsApplyTask: Task<Void, Never>?

    struct CalendarIdentity: Codable, Hashable {
        let sourceTitle: String
        let calendarTitle: String
    }

    struct CloudSettingsSnapshot: Codable, Equatable {
        let updatedAt: Date
        let settings: SmartScheduleSettings
        let excludedCalendars: Set<CalendarIdentity>
        let writeBackExcludedCalendars: Set<CalendarIdentity>?
        var calendarIDsAreGoogle: Bool? = nil
    }

    struct CloudWakePlanSnapshot: Codable, Equatable {
        let generatedAt: Date
        let timeZoneIdentifier: String
        let plan: WakePlan
    }

    init() {
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(SmartScheduleSettings.self, from: data) {
            settings = decoded
        } else {
            settings = SmartScheduleSettings()
        }
        Calendar.appFirstWeekday = settings.weekStartWeekday
        settingsUpdatedAt = defaults.object(forKey: Self.settingsUpdatedAtKey) as? Date ?? .distantPast
        calendarAuthorized = GoogleCalendarService.shared.isConnected
        calendarColorHex = defaults.dictionary(forKey: Self.calendarColorsKey) as? [String: String] ?? [:]
        refreshCalendarColors()
        observeCalendarChanges()

        observeCloudSchedule()
        LaunchClock.mark("smart.init")
    }

    var isEnabled: Bool { settings.enabled }

    @Published private(set) var availableCalendars: [CalendarSourceInfo] = []

    @Published private(set) var calendarColorHex: [String: String] = [:] {
        didSet { defaults.set(calendarColorHex, forKey: Self.calendarColorsKey) }
    }
    private static let calendarColorsKey = "calendarColorHexCache"
    #if DEBUG
    func injectPreviewCalendarColors(_ colors: [String: String]) { calendarColorHex = colors }
    #endif

    func shownColor(_ calendarID: String?, google: String?) -> String? {
        calendarID.flatMap { calendarColorHex[$0] } ?? google
    }

    func refreshCalendarColors() {
        let list = GoogleCalendarService.shared.allCalendarInfos
        if list.map(\.id) != availableCalendars.map(\.id) { migrateCalendarExclusionsToGoogle(list) }
        guard !list.isEmpty || calendarAuthorized else {
            guard GoogleCalendarService.shared.restorationFinished else { return }
            if !calendarColorHex.isEmpty { calendarColorHex = [:] }
            if !availableCalendars.isEmpty { availableCalendars = [] }
            return
        }
        guard !list.isEmpty else { return }
        if list.map(\.id) != availableCalendars.map(\.id) { availableCalendars = list }
        let loaded = CalendarColorAssignment.assign(
            list.map { .init(id: $0.id, googleHex: $0.colorHex, isPrimary: $0.isDefault,
                             account: $0.sourceTitle, title: $0.title) },
            chosen: settings.calendarColorChoices)
        let map = GoogleCalendarService.shared.calendarListIsComplete
            ? loaded
            : calendarColorHex.merging(loaded) { _, fresh in fresh }
        guard map != calendarColorHex else { return }
        if map.count < calendarColorHex.count {
            PlaybackDiagnostics.shared.log("calendar colours",
                                           "\(calendarColorHex.count) → \(map.count) after a complete calendar list")
        }
        calendarColorHex = map
    }

    private func migrateCalendarExclusionsToGoogle(_ list: [CalendarSourceInfo]) {
        guard !CalendarWriteBack.isDiagnosticLaunch else { return }
        let candidates = GoogleCalendarService.shared.matchableCalendars
        guard !candidates.isEmpty else { return }
        typealias Identity = WriteBackDestinations.Identity

        func migrate(_ ids: Set<String>, remote: Set<CalendarIdentity>?) -> Set<String> {
            var result = ids
            let remoteIdentities = Set((remote ?? []).map {
                Identity(sourceTitle: $0.sourceTitle, calendarTitle: $0.calendarTitle)
            })
            result.formUnion(WriteBackDestinations.excluded(candidates, ids: [], identities: remoteIdentities))
            return result
        }

        let read = migrate(settings.excludedCalendarIDs, remote: remoteExcludedCalendars)
        var write = migrate(settings.writeBackExcludedCalendarIDs, remote: remoteWriteBackExcludedCalendars)
        write.formUnion(CalendarWriteBack.consumeLegacyExclusionIdentities(
            GoogleCalendarService.shared.writeBackCandidates))
        remoteExcludedCalendars = nil
        remoteWriteBackExcludedCalendars = nil
        guard read != settings.excludedCalendarIDs || write != settings.writeBackExcludedCalendarIDs else { return }
        Log.sync.notice("calendar exclusions carried to Google: read \(self.settings.excludedCalendarIDs.count, privacy: .public)→\(read.count, privacy: .public), write-back \(self.settings.writeBackExcludedCalendarIDs.count, privacy: .public)→\(write.count, privacy: .public)")
        var updated = settings
        updated.excludedCalendarIDs = read
        updated.writeBackExcludedCalendarIDs = write
        settings = updated
    }

    func refreshCalendarAuthorization() async {
        await GoogleCalendarService.shared.restoreIfNeeded()
        calendarAuthorized = GoogleCalendarService.shared.isConnected
        refreshCalendarColors()
        CalendarWriteBack.shared.refreshCalendars()
        applyRemoteCalendarExclusionsIfPossible()
        if calendarAuthorized {
            await refreshAgenda()
        } else {
            todayMeetings = []
            tomorrowMeetings = []
        }
        OccurrenceStore.shared.calendarSourceDidChange()
    }

    func syncCalendarAuthorization() async {
        await GoogleCalendarService.shared.restoreIfNeeded()
        let current = GoogleCalendarService.shared.isConnected
        guard current != calendarAuthorized else { return }
        await refreshCalendarAuthorization()
    }

    func requestCalendarAccess() async {
        if !GoogleCalendarService.shared.isConnected {
            await GoogleCalendarService.shared.connect()
        }
        calendarAuthorized = GoogleCalendarService.shared.isConnected
        refreshCalendarColors()
        CalendarWriteBack.shared.refreshCalendars()
        if calendarAuthorized {
            await refreshAgenda()
            await apply()
        } else {
            todayMeetings = []
            tomorrowMeetings = []
        }
    }

    private func scheduleApply() {
        settingsApplyTask?.cancel()
        settingsApplyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.apply()
        }
    }

    func apply() async {
        guard let alarms else { return }
        if settings.enabled {
            _ = await NotificationService.requestAuthorization()
            alarms.suspendManual()
            await recompute()
        } else {
            alarms.cancelSmartWakes()
            await NotificationService.scheduleBedtimes(WakePlan(anchorMinutes: nil, days: [], explanation: ""),
                                                       settings: {
                                                           var s = settings; s.bedtimeRemindersEnabled = false; return s
                                                       }())
            await alarms.resumeManual()
            plan = nil
        }
    }

    private var lastRecompute: Date?
    private var recomputeTask: Task<Void, Never>?
    private var recomputeAgain = false

    func recomputeIfStale(maxAge: TimeInterval = 60) async {
        if let recomputeTask {
            await recomputeTask.value
            if calendarChangePending { await processPendingCalendarChange() }
            return
        }
        if calendarChangePending {
            await processPendingCalendarChange()
            return
        }
        if let last = lastRecompute, Date().timeIntervalSince(last) < maxAge { return }
        await recompute()
    }

    private var recomputeRequestsOccurrenceRecompute = false

    func recompute(requestingOccurrenceRecompute: Bool = true) async {
        if requestingOccurrenceRecompute { recomputeRequestsOccurrenceRecompute = true }
        recomputeAgain = true
        if let recomputeTask {
            await recomputeTask.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainRecomputeRequests()
        }
        recomputeTask = task
        await task.value
    }

    private func drainRecomputeRequests() async {
        while recomputeAgain {
            recomputeAgain = false
            let notifyOccurrences = recomputeRequestsOccurrenceRecompute
            recomputeRequestsOccurrenceRecompute = false
            await performRecompute(requestingOccurrenceRecompute: notifyOccurrences)
        }
        recomputeTask = nil
    }

    func refreshWakePlanInBackground() async {
        await performRecompute(wakePlanOnly: true)
    }

    private func performRecompute(wakePlanOnly: Bool = false, requestingOccurrenceRecompute: Bool = true) async {
        guard settings.enabled else { return }
        await GoogleCalendarService.shared.restoreIfNeeded()
        let authorized = GoogleCalendarService.shared.isConnected
        if calendarAuthorized != authorized { calendarAuthorized = authorized }
        guard calendarAuthorized else { return }
        let sp = Signpost.begin("smartRecompute")
        var completedFullPass = false
        defer {
            Signpost.end(sp)
            if completedFullPass { lastRecompute = Date() }
        }
        await refreshAgenda()
        let excluded = settings.excludedCalendarIDs
        let cal = Calendar.current
        let windowStart = cal.startOfDay(for: Date())
        let windowEnd = cal.date(byAdding: .day, value: 8, to: windowStart) ?? windowStart
        let direct = await GoogleCalendarService.shared.meetings(
            from: windowStart,
            to: windowEnd,
            excluding: excluded
        )
        #if os(iOS)
        guard wakePlanOnly || AppVisibility.shared.isActive else { return }
        #endif
        let meetings = CalendarAgenda.firstMeetings(direct, now: Date(), calendar: cal)
        let times = meetings.mapValues { $0.start }

        var travelMinutes: [Date: Int] = [:]
        if let home = settings.wakeTravelOrigin {
            for (day, info) in meetings where info.hasPhysicalLocation {
                #if os(iOS)
                guard wakePlanOnly || AppVisibility.shared.isActive else { return }
                #endif
                if let seconds = await travel.travelTime(to: info, from: home, settings: settings) {
                    travelMinutes[day] = Int((seconds / 60).rounded())
                }
            }
        }

        let adj = healthAdjustment()
        let localPlan = SmartScheduler.plan(settings: settings, firstMeetings: times,
                                            travelMinutes: travelMinutes,
                                            healthWakeShift: adj.wakeShift,
                                            healthBedtimeEarlier: adj.bedtimeEarlier,
                                            days: 8)
        let computed: WakePlan
        if DeviceRole.current.isHub {
            computed = localPlan
            publishWakePlanIfChanged(computed)
        } else {
            computed = usableRemoteWakePlan() ?? localPlan
        }
        let wakesChanged = computed.days.map(\.wake) != (plan?.days.map(\.wake) ?? [])
        if plan != computed { plan = computed }
        guard !wakePlanOnly else { return }
        if wakesChanged && requestingOccurrenceRecompute {
            OccurrenceStore.shared.requestRecompute(reason: "plan wake times changed")
        }
        await NotificationService.scheduleBedtimes(computed, settings: settings)
        let calendars = EventAlertPlan.CalendarMuteFilter(muted: settings.mutedCalendarIDs)
        await NotificationService.scheduleLeaveByAlerts(
            meetings: meetings.filter { calendars.allows(calendarID: $0.value.calendarID,
                alsoOn: $0.value.alsoOnCalendarIDs) },
            travelMinutes: travelMinutes, mode: settings.transitMode,
            enabled: settings.offersLeaveByAlerts && settings.leaveByAlerts)

        #if os(iOS)
        guard AppVisibility.shared.isActive else { return }
        #endif
        await scheduleCommute()
        #if os(iOS)
        guard AppVisibility.shared.isActive else { return }
        #endif
        await computeFlightLegs()
        completedFullPass = true
    }

    struct FlightLeg: Equatable {
        let flightStart: Date
        let destCode: String
        let arriveAt: Date
        let boardingAt: Date?
        let leaveBy: Date?
        let toAirportMin: Int?
        let bufferMin: Int
        let international: Bool
        let toStayMin: Int?
        let stayName: String?
    }

    func calendarTravelOccurrences(
        meetings: [MeetingInfo],
        travelEvents: [TravelEvent],
        fallingBackTo syncedBlocks: [CalendarSyncedTravelBlock] = []
    ) async -> [Occurrence] {
        guard settings.blockTravelTime else { return [] }
        writtenTravel = TravelBlockPolicy.writtenSpans(syncedBlocks, variant: .current)
        await preparseFlights(for: travelEvents)

        async let commuteTask = computedCommuteLegs(
            for: meetings,
            travelEvents: travelEvents
        )
        async let flightsTask = resolvedFlightLegs(from: travelEvents)
        let commute = await commuteTask
        let flights = await flightsTask
        let regularLegs = commute.legs
        if commuteLegs != regularLegs { commuteLegs = regularLegs }
        if flightLegs != flights { flightLegs = flights }
        for leg in regularLegs where leg.detail?.needsConfirming == true {
            if let query = leg.detail?.query, settings.savedPlaces.place(for: query) == nil {
                PlaceHintModel.prefetch(title: leg.title, location: query)
            }
        }

        var blocks = regularLegs.map { leg in
            travelOccurrence(
                kind: "meeting",
                identity: "\(leg.title)|\(leg.start.timeIntervalSinceReferenceDate)",
                title: "Travel to \(leg.title)",
                start: leg.leaveBy,
                end: leg.start,
                icon: (leg.detail?.mode ?? settings.transitMode).systemImage,
                detail: leg.detail
            )
        }
        let returnHome = await returnHomeTravelOccurrences(
            from: meetings,
            outboundLegs: regularLegs,
            syncedBlocks: syncedBlocks,
            commute: commute
        )
        blocks.append(contentsOf: returnHome.blocks)
        for leg in flights {
            if let leaveBy = leg.leaveBy, leaveBy < leg.flightStart {
                blocks.append(travelOccurrence(
                    kind: "airport",
                    identity: "\(leg.destCode)|\(leg.flightStart.timeIntervalSinceReferenceDate)",
                    title: "Travel to \(leg.destCode) flight",
                    start: roundedDown(leaveBy, interval: 5 * 60),
                    end: leg.flightStart,
                    icon: "airplane.departure"
                ))
            }
            if let minutes = leg.toStayMin, minutes > 0 {
                let blockedMinutes = max(5, Int(ceil(Double(minutes) / 5)) * 5)
                blocks.append(travelOccurrence(
                    kind: "arrival",
                    identity: "\(leg.destCode)|\(leg.flightStart.timeIntervalSinceReferenceDate)",
                    title: "Travel to \(leg.stayName ?? "destination")",
                    start: leg.arriveAt,
                    end: leg.arriveAt.addingTimeInterval(Double(blockedMinutes * 60)),
                    icon: "airplane.arrival"
                ))
            }
        }

        let meetingStarts = meetings.map(\.start)
        let meetingEnds = meetings.compactMap(\.end)
        let flightEvents = travelEvents.filter {
            cachedParsedFlight(title: $0.title, location: $0.location, notes: $0.notes) != nil
        }
        let flightStarts = flightEvents.map(\.start)
        let flightEnds = flightEvents.map(\.end)
        let generatedIDs = Set(blocks.map(\.id))
        for block in syncedBlocks where !generatedIDs.contains(block.appItemID) {
            if returnHome.declinedDepartures.contains(where: {
                abs($0.timeIntervalSince(block.start)) < 60
            }) {
                Log.travel.debug("[travel] pruned stale block \(block.title, privacy: .public) at \(block.start.timeIntervalSince1970, privacy: .public)")
                continue
            }
            let stillAnchored = (meetingStarts + flightStarts).contains {
                abs($0.timeIntervalSince(block.end)) < 60
            } || flightEnds.contains {
                abs($0.timeIntervalSince(block.start)) < 60
            } || meetingEnds.contains {
                abs($0.timeIntervalSince(block.start)) < 60
            }
            guard stillAnchored else { continue }
            let supersededByFreshBlock = blocks.contains { fresh in
                abs(fresh.start.timeIntervalSince(block.start)) < 60
                    || abs(fresh.resolvedEnd.timeIntervalSince(block.end)) < 60
            }
            guard !supersededByFreshBlock else {
                Log.travel.debug("[travel] dropped superseded block \(block.title, privacy: .public) at \(block.start.timeIntervalSince1970, privacy: .public)")
                continue
            }
            Log.travel.debug("[travel] retained block \(block.title, privacy: .public) at \(block.start.timeIntervalSince1970, privacy: .public)")
            blocks.append(Occurrence(
                id: block.appItemID,
                seriesID: nil, slotID: nil,
                source: .derived, behavior: .block,
                schedule: OccurrenceSchedule(mode: .derived, moveable: false),
                writePolicy: .busy,
                title: block.title, icon: "car.fill", tint: .orange,
                start: block.start, end: block.end, hasScheduledTime: true
            ))
        }
        return blocks.filter { $0.resolvedEnd > $0.start }.sorted { $0.start < $1.start }
    }

    private static let maxDayRoutingConcurrency = 4
    private static let maxFlightRoutingConcurrency = 4

    private struct MeetingPlaceKey: Hashable {
        let id: String
        let start: Date
        let address: String?

        init(_ meeting: MeetingInfo) {
            self.id = meeting.id
            self.start = meeting.start
            self.address = meeting.address
        }
    }

    private struct ReturnHomeDecisionKey: Hashable {
        let originLatitude: Double
        let originLongitude: Double
        let departingAt: Date
        let nextMeetingID: String
        let nextMeetingStart: Date
        let savedMode: TransitMode?

        init(origin: CLLocationCoordinate2D, departingAt: Date, nextMeeting: MeetingInfo, savedMode: TransitMode?) {
            self.originLatitude = origin.latitude
            self.originLongitude = origin.longitude
            self.departingAt = departingAt
            self.nextMeetingID = nextMeeting.id
            self.nextMeetingStart = nextMeeting.start
            self.savedMode = savedMode
        }
    }

    private struct CommutePassResult {
        let legs: [NotificationService.CommuteLeg]
        let resolvedPlaces: [MeetingPlaceKey: TravelService.ResolvedPlace]
        let returnHomeDecisions: [ReturnHomeDecisionKey: Bool?]
    }

    private func computedCommuteLegs(
        for meetings: [MeetingInfo],
        travelEvents: [TravelEvent]
    ) async -> CommutePassResult {
        let now = Date()
        let cal = Calendar.current
        let lodging: [(range: ClosedRange<Date>, coordinate: CLLocationCoordinate2D)] = travelEvents.compactMap {
            guard ($0.isAllDay || $0.end.timeIntervalSince($0.start) > 20 * 3_600),
                  let coordinate = $0.coordinate else { return nil }
            return ($0.start...max($0.start, $0.end), coordinate)
        }
        let arrivals: [(date: Date, coordinate: CLLocationCoordinate2D)] = travelEvents.compactMap {
            guard let flight = cachedParsedFlight(title: $0.title, location: $0.location, notes: $0.notes)
            else { return nil }
            let airport = flight.destination.coordinate
            let coordinate: CLLocationCoordinate2D
            if let home = homeCoordinate, near(airport, home) {
                coordinate = home
            } else {
                coordinate = lodging.first { near(airport, $0.coordinate) }?.coordinate ?? airport
            }
            return ($0.end, coordinate)
        }.sorted { $0.date < $1.date }

        let grouped = Dictionary(grouping: meetings.filter { $0.start > now }) {
            cal.startOfDay(for: $0.start)
        }
        let sortedDays = grouped.keys.sorted()
        let dayResults = await TravelConcurrency.map(
            sortedDays,
            maxConcurrency: Self.maxDayRoutingConcurrency
        ) { day -> CommutePassResult in
            let dayMeetings = (grouped[day] ?? []).sorted { $0.start < $1.start }
            var origin = self.settings.initialTravelOrigin(
                arrival: arrivals.last(where: { $0.date <= day })?.coordinate,
                lodging: lodging.first(where: { $0.range.contains(day) })?.coordinate
            )
            var previousPhysicalEnd: Date?
            var previousSavedMode: TransitMode?
            var dayLegs: [NotificationService.CommuteLeg] = []
            var dayPlaces: [MeetingPlaceKey: TravelService.ResolvedPlace] = [:]
            var dayDecisions: [ReturnHomeDecisionKey: Bool?] = [:]

            for meeting in dayMeetings {
                if let arrived = arrivals.last(where: { $0.date <= meeting.start && $0.date >= day }) {
                    origin = arrived.coordinate
                }
                if self.cachedParsedFlight(title: meeting.title, location: meeting.address, notes: nil) != nil {
                    continue
                }
                guard meeting.hasPhysicalLocation else { continue }
                guard let previousOrigin = origin else {
                    origin = meeting.coordinate
                    continue
                }
                if let previousPhysicalEnd {
                    let decision = await self.shouldReturnHome(
                        from: previousOrigin, departingAt: previousPhysicalEnd, before: meeting,
                        savedMode: previousSavedMode)
                    dayDecisions[ReturnHomeDecisionKey(
                        origin: previousOrigin,
                        departingAt: previousPhysicalEnd,
                        nextMeeting: meeting,
                        savedMode: previousSavedMode
                    )] = decision
                    if decision == true {
                        origin = self.homeCoordinate
                    }
                }
                guard let routeOrigin = origin else { continue }
                guard let estimate = await self.travel.estimate(
                    to: meeting,
                    from: routeOrigin,
                    settings: self.settings
                ) else {
                    origin = meeting.coordinate ?? origin
                    continue
                }
                dayPlaces[MeetingPlaceKey(meeting)] = estimate.resolvedPlace
                guard let routed = TravelBlockPolicy.blockDuration(
                    routeSeconds: estimate.duration,
                    fallbackMinutes: nil
                ) else { continue }
                let tripID = Self.travelOccurrenceID(
                    kind: "meeting", identity: "\(meeting.title)|\(meeting.start.timeIntervalSinceReferenceDate)")
                let written = self.writtenTravel[tripID].flatMap {
                    abs($0.end.timeIntervalSince(meeting.start)) < 1 ? $0.duration : nil
                }
                let seconds = TravelBlockPolicy.settledDuration(computed: routed, written: written)
                var detail = estimate.detail
                detail.minutes = Int(seconds / 60)
                detail.originLatitude = routeOrigin.latitude
                detail.originLongitude = routeOrigin.longitude
                dayLegs.append(.init(
                    title: meeting.title,
                    start: meeting.start,
                    leaveBy: meeting.start.addingTimeInterval(-seconds),
                    travelMinutes: Int(seconds / 60),
                    detail: detail
                ))
                origin = estimate.destination
                previousPhysicalEnd = meeting.end ?? meeting.start
                previousSavedMode = self.settings.savedPlaces.place(for: meeting.address)?.mode
            }
            return CommutePassResult(
                legs: dayLegs,
                resolvedPlaces: dayPlaces,
                returnHomeDecisions: dayDecisions
            )
        }

        var legs: [NotificationService.CommuteLeg] = []
        var resolvedPlaces: [MeetingPlaceKey: TravelService.ResolvedPlace] = [:]
        var returnHomeDecisions: [ReturnHomeDecisionKey: Bool?] = [:]
        for result in dayResults {
            legs.append(contentsOf: result.legs)
            for (key, place) in result.resolvedPlaces {
                resolvedPlaces[key] = place
            }
            for (key, decision) in result.returnHomeDecisions {
                returnHomeDecisions[key] = decision
            }
        }
        return CommutePassResult(
            legs: legs,
            resolvedPlaces: resolvedPlaces,
            returnHomeDecisions: returnHomeDecisions
        )
    }

    private static var minimumHomeDwell: TimeInterval { TravelBlockPolicy.minimumHomeDwell }
    private func shouldReturnHome(
        from origin: CLLocationCoordinate2D, departingAt: Date, before next: MeetingInfo,
        savedMode: TransitMode? = nil
    ) async -> Bool? {
        guard let home = homeCoordinate, next.hasPhysicalLocation else { return nil }
        let mode = homewardMode(from: origin, savedMode: savedMode)
        async let homewardTask = travel.groundTime(
            from: origin, to: home, arriveBy: nil, departAt: departingAt, mode: mode)
        async let outboundTask = travel.estimate(
            to: next, from: home, settings: settings)
        let (homeward, outboundEstimate) = await (homewardTask, outboundTask)
        guard let homeward, let outbound = outboundEstimate?.duration else { return nil }
        return next.start.timeIntervalSince(departingAt)
            >= homeward + outbound + Self.minimumHomeDwell
    }

    private func returnHomeTravelOccurrences(
        from meetings: [MeetingInfo],
        outboundLegs: [NotificationService.CommuteLeg],
        syncedBlocks: [CalendarSyncedTravelBlock],
        commute: CommutePassResult
    ) async -> (blocks: [Occurrence], declinedDepartures: [Date]) {
        guard let home = homeCoordinate else { return ([], []) }
        let calendar = Calendar.current
        let now = Date()
        let grouped = Dictionary(grouping: meetings.filter {
            $0.hasPhysicalLocation && ($0.end ?? $0.start) > now
        }, by: { calendar.startOfDay(for: $0.start) })
        let sortedDays = grouped.keys.sorted()
        let dayResults = await TravelConcurrency.map(
            sortedDays,
            maxConcurrency: Self.maxDayRoutingConcurrency
        ) { day -> (blocks: [Occurrence], declined: [Date]) in
            var blocks: [Occurrence] = []
            var declined: [Date] = []
            let ordered = (grouped[day] ?? []).sorted { $0.start < $1.start }
            for (index, meeting) in ordered.enumerated() {
                let next = ordered.dropFirst(index + 1).first
                let departure = meeting.end ?? meeting.start
                let place: TravelService.ResolvedPlace?
                if let cachedPlace = commute.resolvedPlaces[MeetingPlaceKey(meeting)] {
                    place = cachedPlace
                } else {
                    place = await self.travel.resolvePlace(
                        for: meeting, near: home, saved: self.settings.savedPlaces)
                }
                let origin = place?.coordinate
                let outboundMinutes = outboundLegs.first {
                    $0.title == meeting.title
                        && abs($0.start.timeIntervalSince(meeting.start)) < 60
                }?.travelMinutes ?? syncedBlocks.first {
                    $0.title != "Travel home"
                        && $0.start < $0.end
                        && abs($0.end.timeIntervalSince(meeting.start)) < 60
                }.map {
                    max(1, Int(ceil($0.end.timeIntervalSince($0.start) / 60)))
                }
                let shouldBlock: Bool
                var routedForLog: Bool?
                if let next {
                    let routedDecision: Bool?
                    if let origin {
                        let decisionKey = ReturnHomeDecisionKey(
                            origin: origin,
                            departingAt: departure,
                            nextMeeting: next,
                            savedMode: place?.savedMode
                        )
                        if let cachedDecision = commute.returnHomeDecisions[decisionKey] {
                            routedDecision = cachedDecision
                        } else {
                            routedDecision = await self.shouldReturnHome(
                                from: origin, departingAt: departure, before: next,
                                savedMode: place?.savedMode)
                        }
                    } else {
                        routedDecision = nil
                    }
                    routedForLog = routedDecision
                    shouldBlock = TravelBlockPolicy.shouldReserveReturnHome(
                        routedDecision: routedDecision,
                        fallbackMinutes: outboundMinutes,
                        gapToNext: next.start.timeIntervalSince(departure)
                    )
                } else {
                    shouldBlock = true
                }
                Log.travel.debug("[travel] \(meeting.title, privacy: .public) end=\(departure.timeIntervalSince1970, privacy: .public) next=\(next?.title ?? "none", privacy: .public) gap=\(next.map { $0.start.timeIntervalSince(departure) } ?? -1, privacy: .public) routed=\(routedForLog == nil ? "nil" : String(describing: routedForLog!), privacy: .public) fallback=\(outboundMinutes ?? -1, privacy: .public) reserve=\(shouldBlock, privacy: .public)")
                guard shouldBlock else {
                    if next != nil { declined.append(departure) }
                    continue
                }
                let mode = origin.map { self.homewardMode(from: $0, savedMode: place?.savedMode) } ?? self.settings.transitMode
                let routedSeconds: TimeInterval?
                if let origin {
                    routedSeconds = await self.travel.groundTime(
                        from: origin, to: home, arriveBy: nil, departAt: departure, mode: mode)
                } else {
                    routedSeconds = nil
                }
                guard let routedInterval = TravelBlockPolicy.returnHomeInterval(
                    departingAt: departure,
                    routeSeconds: routedSeconds,
                    fallbackMinutes: outboundMinutes
                )
                else { continue }
                let identity = "\(meeting.eventID ?? meeting.id)|\(departure.timeIntervalSinceReferenceDate)"
                let written = self.writtenTravel[Self.travelOccurrenceID(kind: "return-home", identity: identity)].flatMap {
                    abs($0.start.timeIntervalSince(departure)) < 1 ? $0.duration : nil
                }
                let interval = DateInterval(
                    start: departure,
                    duration: TravelBlockPolicy.settledDuration(computed: routedInterval.duration, written: written))
                var detail = TravelLegDetail(
                    mode: mode,
                    minutes: Int(interval.duration / 60),
                    placeName: "Home", query: nil, confidence: .exact)
                detail.originLatitude = origin?.latitude
                detail.originLongitude = origin?.longitude
                blocks.append(self.travelOccurrence(
                    kind: "return-home", identity: identity, title: "Travel home",
                    start: interval.start, end: interval.end,
                    icon: mode.systemImage, detail: detail
                ))
            }
            return (blocks, declined)
        }
        return (dayResults.flatMap(\.blocks), dayResults.flatMap(\.declined))
    }

    private func homewardMode(from origin: CLLocationCoordinate2D, savedMode: TransitMode?) -> TransitMode {
        let metres = homeCoordinate.map {
            CLLocation(latitude: origin.latitude, longitude: origin.longitude)
                .distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))
        }
        return TravelModePolicy.mode(savedMode: savedMode, distanceMeters: metres, settings: settings)
    }

    private func travelOccurrence(
        kind: String,
        identity: String,
        title: String,
        start: Date,
        end: Date,
        icon: String,
        detail: TravelLegDetail? = nil
    ) -> Occurrence {
        var occurrence = Occurrence(
            id: Self.travelOccurrenceID(kind: kind, identity: identity),
            seriesID: nil, slotID: nil,
            source: .derived, behavior: .block,
            schedule: OccurrenceSchedule(mode: .derived, moveable: false),
            writePolicy: .busy,
            title: title, icon: icon, tint: .orange,
            start: start, end: end, hasScheduledTime: true
        )
        occurrence.travel = detail
        return occurrence
    }

    nonisolated static func travelOccurrenceID(kind: String, identity: String) -> String {
        "travel-\(stableHash("\(kind)|\(identity)"))"
    }

    private nonisolated static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    private func roundedDown(_ date: Date, interval: TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate:
            floor(date.timeIntervalSinceReferenceDate / interval) * interval)
    }

    private func near(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        AirportTable.haversineKm(a.latitude, a.longitude, b.latitude, b.longitude) < 100
    }

    private func computeFlightLegs() async {
        guard calendarAuthorized else {
            if !flightLegs.isEmpty { flightLegs = [] }
            return
        }
        let excluded = settings.excludedCalendarIDs
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: Date())) ?? Date()
        let end = cal.date(byAdding: .day, value: 8, to: cal.startOfDay(for: Date())) ?? Date()
        let events = await GoogleCalendarService.shared.windowFetch(
            from: start, to: end, excluding: excluded).window.travelEvents
        let resolved = await resolvedFlightLegs(from: events)
        if flightLegs != resolved { flightLegs = resolved }
    }

    private func resolvedFlightLegs(from events: [TravelEvent]) async -> [FlightLeg] {
        await preparseFlights(for: events)
        let lodging: [(range: ClosedRange<Date>, coord: CLLocationCoordinate2D, name: String)] = events.compactMap {
            guard $0.isAllDay || $0.end.timeIntervalSince($0.start) > 20 * 3600, let c = $0.coordinate else { return nil }
            return ($0.start...max($0.start, $0.end), c, Self.tidyStayName($0.title))
        }

        let home = homeCoordinate
        let mode: TransitMode = .drive
        func near(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
            AirportTable.haversineKm(a.latitude, a.longitude, b.latitude, b.longitude) < 100
        }
        func stayNear(_ airport: CLLocationCoordinate2D) -> (coord: CLLocationCoordinate2D, name: String)? {
            lodging.first { near(airport, $0.coord) }.map { ($0.coord, $0.name) }
        }
        @MainActor @Sendable
        func legMinutes(from a: CLLocationCoordinate2D?, to b: CLLocationCoordinate2D?, arriveBy: Date?) async -> (min: Int, sec: TimeInterval)? {
            guard let a, let b else { return nil }
            let km = AirportTable.haversineKm(a.latitude, a.longitude, b.latitude, b.longitude)
            guard km < 150 else { return nil }
            if let sec = await travel.groundTime(from: a, to: b, arriveBy: arriveBy, mode: mode), sec < 6 * 3600 {
                return (Int((sec / 60).rounded()), sec)
            }
            let sec = km / 40.0 * 3600
            return (max(5, Int((sec / 60).rounded())), sec)
        }

        var flights: [(e: TravelEvent, f: FlightParser.Result)] = []
        for e in events {
            guard let f = cachedParsedFlight(title: e.title, location: e.location, notes: e.notes) else { continue }
            if let i = flights.firstIndex(where: { abs($0.e.start.timeIntervalSince(e.start)) < 120 && $0.f.destination.code == f.destination.code }) {
                let existingRich = flights[i].e.coordinate != nil || flights[i].f.origin != nil
                let newRich = e.coordinate != nil || f.origin != nil
                if newRich && !existingRich { flights[i] = (e, f) }
            } else {
                flights.append((e, f))
            }
        }

        struct BoardingRequest: Sendable {
            let title: String
            let location: String?
            let notes: String?
            let start: Date
            let timeZoneIdentifier: String?
        }
        let boardingRequests = flights.map {
            BoardingRequest(title: $0.e.title, location: $0.e.location, notes: $0.e.notes,
                            start: $0.e.start, timeZoneIdentifier: $0.e.timeZone?.identifier)
        }
        let boardingTimes: [Date?] = boardingRequests.isEmpty ? [] : await Task.detached(priority: .utility) {
            boardingRequests.map {
                FlightParser.boardingTime(title: $0.title, location: $0.location, notes: $0.notes,
                                          departure: $0.start,
                                          timeZone: $0.timeZoneIdentifier.flatMap(TimeZone.init(identifier:)))
            }
        }.value

        let indexedFlights = Array(flights.enumerated())
        return await TravelConcurrency.map(
            indexedFlights,
            maxConcurrency: Self.maxFlightRoutingConcurrency
        ) { entry -> FlightLeg in
            let index = entry.offset
            let (e, f) = entry.element
            let intl = f.origin.map { $0.country != f.destination.country } ?? false
            let boardingAt = boardingTimes[index]
            let buffer = boardingAt == nil ? (intl ? 120 : 90) : (intl ? 90 : 60)
            let airportArrivalTarget = (boardingAt ?? e.start).addingTimeInterval(-Double(buffer * 60))
            let depAirport = e.coordinate ?? f.origin?.coordinate
            let arrAirport = f.destination.coordinate

            let depOrigin: CLLocationCoordinate2D? = depAirport.flatMap { airport in
                (home.map { near(airport, $0) } == true) ? home : (stayNear(airport)?.coord ?? home)
            }
            let dest: (coord: CLLocationCoordinate2D, name: String)? = (home.map { near(arrAirport, $0) } == true)
                ? home.map { ($0, "home") } : stayNear(arrAirport)

            async let departureLegTask = legMinutes(
                from: depOrigin,
                to: depAirport,
                arriveBy: airportArrivalTarget
            )
            async let arrivalLegTask = legMinutes(
                from: dest == nil ? nil : arrAirport,
                to: dest?.coord,
                arriveBy: e.end
            )
            let (departureLeg, arrivalLeg) = await (departureLegTask, arrivalLegTask)

            let toAirportMin = departureLeg?.min
            let leaveBy = departureLeg.map { airportArrivalTarget.addingTimeInterval(-$0.sec) }
            let toStayMin = arrivalLeg?.min
            let stayName = arrivalLeg == nil ? nil : dest?.name

            return FlightLeg(flightStart: e.start, destCode: f.destination.code, arriveAt: e.end,
                             boardingAt: boardingAt,
                             leaveBy: leaveBy, toAirportMin: toAirportMin, bufferMin: buffer,
                             international: intl, toStayMin: toStayMin, stayName: stayName)
        }
    }

    private static func tidyStayName(_ title: String) -> String {
        var s = title
        for p in ["Stay: ", "Stay at ", "Stay - ", "Hotel: "] where s.hasPrefix(p) { s = String(s.dropFirst(p.count)) }
        return s
    }

    private static let commuteHorizonDays = 8
    private func scheduleCommute() async {
        guard settings.commuteAlerts || settings.blockTravelTime else {
            if !commuteLegs.isEmpty { commuteLegs = [] }
            await NotificationService.scheduleCommuteAlerts([], bufferMinutes: 0, mode: settings.transitMode, enabled: false)
            return
        }
        let excluded = settings.excludedCalendarIDs
        let horizonStart = Calendar.current.startOfDay(for: Date())
        let horizonEnd = Calendar.current.date(
            byAdding: .day, value: Self.commuteHorizonDays, to: horizonStart) ?? horizonStart
        let now = Date()
        let meetings = await GoogleCalendarService.shared.meetings(
            from: now, to: horizonEnd, excluding: excluded
        ).filter { $0.start >= now && $0.hasPhysicalLocation }
        var legs = await computedCommuteLegs(for: meetings, travelEvents: []).legs

        let cal = Calendar.current
        let todayEnds = meetings
            .filter { cal.isDateInToday($0.start) && $0.hasPhysicalLocation }
            .compactMap { $0.end ?? $0.start }
        if let lastEnd = todayEnds.max() {
            let todayLegs = legs.filter { cal.isDateInToday($0.start) }
            let rideHome = TimeInterval((todayLegs.last?.travelMinutes ?? 0) * 60)
            let homeBy = lastEnd.addingTimeInterval(rideHome)
            legs = legs.map { leg in
                guard cal.isDateInToday(leg.start), homeBy > leg.leaveBy else { return leg }
                var leg = leg
                leg.rain = WeatherStore.shared.rainOutlook(from: leg.leaveBy, to: homeBy)
                return leg
            }
        }

        if commuteLegs != legs { commuteLegs = legs }
        let calendars = EventAlertPlan.CalendarMuteFilter(muted: settings.mutedCalendarIDs)
        await NotificationService.scheduleCommuteAlerts(
            legs.filter { leg in
                cal.isDateInToday(leg.start) && meetings.contains { meeting in
                    meeting.start == leg.start && meeting.title == leg.title
                        && calendars.allows(calendarID: meeting.calendarID, alsoOn: meeting.alsoOnCalendarIDs)
                }
            },
            bufferMinutes: settings.commuteBufferMinutes,
            mode: settings.transitMode,
            enabled: settings.commuteAlerts)
    }

    private func healthAdjustment() -> (wakeShift: Int, bedtimeEarlier: Int) {
        #if BANANA_MODULE_WORKOUTS
        guard settings.healthAdaptive, let health else {
            if healthNote != nil { healthNote = nil }
            return (0, 0)
        }
        #else
        if healthNote != nil { healthNote = nil }
        return (0, 0)
        #endif
        #if BANANA_MODULE_WORKOUTS

        let sleep = health.trends.sleepHours.map(\.value)
        guard sleep.count >= 3 else {
            if healthNote != nil { healthNote = nil }
            return (0, 0)
        }

        let recent = Array(sleep.suffix(7))
        let avgSleep = recent.reduce(0, +) / Double(recent.count)
        let targetH = Double(settings.sleepTargetMinutes) / 60
        let deficitH = max(0, targetH - avgSleep)
        let recovery = recoveryPenalty()

        var wakeShift = Int((deficitH * 30).rounded()) + Int((recovery * 15).rounded())
        wakeShift = min(45, wakeShift)
        let bedtimeEarlier = min(30, Int((deficitH * 20).rounded()))

        if wakeShift > 0 || bedtimeEarlier > 0 {
            var parts: [String] = []
            if deficitH >= 0.1 { parts.append(String(format: "%.1fh sleep debt", deficitH)) }
            if recovery > 0.15 { parts.append("low recovery") }
            let note = "+\(wakeShift)m on free days · bed \(bedtimeEarlier)m earlier"
                + (parts.isEmpty ? "" : " (\(parts.joined(separator: " · ")))")
            if healthNote != note { healthNote = note }
        } else {
            let note = "Well rested — no change"
            if healthNote != note { healthNote = note }
        }
        return (wakeShift, bedtimeEarlier)
        #endif
    }

    #if BANANA_MODULE_WORKOUTS
    private func recoveryPenalty() -> Double {
        guard let health else { return 0 }
        func mean(_ a: ArraySlice<Double>) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
        var penalty = 0.0, signals = 0

        let hrv = health.trends.hrv.suffix(30).map(\.value)
        if hrv.count >= 5 {
            let base = mean(hrv[...]), recent = mean(hrv.suffix(3))
            if base > 0 { penalty += max(0, (base - recent) / base); signals += 1 }
        }
        let rhr = health.trends.restingHR.suffix(30).map(\.value)
        if rhr.count >= 5 {
            let base = mean(rhr[...]), recent = mean(rhr.suffix(3))
            if base > 0 { penalty += max(0, (recent - base) / base); signals += 1 }
        }
        guard signals > 0 else { return 0 }
        return min(1, (penalty / Double(signals)) * 4)
    }
    #endif

    var homeCoordinate: CLLocationCoordinate2D? { settings.homeCoordinate }

    func setHome(latitude: Double, longitude: Double, label: String) {
        var s = settings
        s.homeLatitude = latitude
        s.homeLongitude = longitude
        s.homeLabel = label
        settings = s
    }
    func setWork(latitude: Double, longitude: Double, label: String) {
        var s = settings
        s.workLatitude = latitude
        s.workLongitude = longitude
        s.workLabel = label
        settings = s
    }

    @discardableResult
    func useCurrentLocation(for kind: LocationKind = .home) async -> Bool {
        guard let loc = await OneShotLocation().current(), !Task.isCancelled else { return false }
        var label = "Saved location"
        if let request = MKReverseGeocodingRequest(location: loc),
           let items = try? await request.mapItems, let item = items.first {
            label = item.address?.shortAddress ?? item.name ?? label
        }
        guard !Task.isCancelled else { return false }
        switch kind {
        case .home: setHome(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude, label: label)
        case .work: setWork(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude, label: label)
        }
        return true
    }

    private var calendarChangeDebounce: Task<Void, Never>?
    private var calendarChangePending = false

    private func observeCalendarChanges() {
        googleChangePoll?.cancel()
        googleChangePoll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let inFront = Self.isInFront
                let wait = CalendarRefreshPace.remaining(
                    last: self.lastCalendarAsk, now: Date(), inFront: inFront,
                    lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
                guard wait == 0, self.calendarAuthorized, inFront || Self.mayAskWhileAway else {
                    try? await Task.sleep(for: .seconds(wait > 0 ? min(wait, 60) : 60))
                    continue
                }
                #if os(iOS)
                if !inFront {
                    self.lastCalendarAsk = Date()
                    await CalendarWriteBackRefresh.look(reason: "while playing")
                    SpaceSyncLaunch.stepWhileAway()
                    continue
                }
                #endif
                guard let changed = await self.askWhetherCalendarsChanged() else { continue }
                if changed { self.calendarStoreChanged() }
            }
        }
    }

    func calendarChangedElsewhere() async {
        #if os(iOS)
        if !Self.isInFront {
            await CalendarWriteBackRefresh.look(reason: "push")
            return
        }
        #endif
        guard calendarAuthorized else { return }
        let changed = await askWhetherCalendarsChanged()
        PlaybackDiagnostics.shared.log("☁️ push", changed == nil ? "calendars not read" : changed == true ? "changes found" : "nothing new here")
        if changed == true {
            calendarStoreChanged(after: CalendarChangeEchoPolicy.pushDebounceDelay(
                lastSelfCommit: CalendarWriteBack.shared.lastSelfCommit))
        }
    }

    private var googleChangePoll: Task<Void, Never>?
    private var lastCalendarAsk = Date()
    private var seenCalendarNews = CalendarRefreshPace.Seen()

    func askWhetherCalendarsChanged() async -> Bool? {
        lastCalendarAsk = Date()
        guard let serial = await GoogleCalendarService.shared.newsSerialAfterRefreshing(
            excluding: settings.excludedCalendarIDs) else { return nil }
        let isNews = seenCalendarNews.isNews(serial)
        if !isNews && OccurrenceStore.shared.pendingWrites.hasAwaitingReadBack {
            OccurrenceStore.shared.requestRecompute(reason: "pending calendar write read-back")
        }
        return isNews
    }

    private static var isInFront: Bool {
        #if os(macOS)
        NSApplication.shared.isActive
        #else
        AppVisibility.shared.isActive
        #endif
    }

    private static var mayAskWhileAway: Bool {
        #if os(macOS)
        true
        #elseif BANANA_MODULE_PODCASTS
        WakeCoordinator.shared.player.isPlaying
        #else
        false
        #endif
    }

    private func calendarStoreChanged(after delay: TimeInterval? = nil) {
        let wait = delay ?? CalendarChangeEchoPolicy.debounceDelay(
            lastSelfCommit: CalendarWriteBack.shared.lastSelfCommit)
        calendarChangePending = true
        calendarChangeDebounce?.cancel()
        calendarChangeDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            guard AppVisibility.shared.isActive else { return }
            await self?.processPendingCalendarChange()
        }
    }

    private func processPendingCalendarChange() async {
        guard calendarChangePending else { return }
        calendarChangePending = false
        refreshCalendarColors()
        if settings.enabled {
            await recompute(requestingOccurrenceRecompute: false)
        } else {
            await refreshAgenda()
        }
        OccurrenceStore.shared.requestRecompute(reason: "calendar changed")
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
        guard !applyingRemoteSettings, !answeringBeforeSignIn else { return }
        settingsUpdatedAt = Date()
        defaults.set(settingsUpdatedAt, forKey: Self.settingsUpdatedAtKey)
        publishSettings()
    }

    func answerWake(minutes: Int, signedIn: Bool) {
        guard settings.defaultWakeMinutes != minutes else { return }
        answeringBeforeSignIn = !SettingsAdoption.dates(answerSignedIn: signedIn, over: settingsUpdatedAt)
        defer { answeringBeforeSignIn = false }
        settings.defaultWakeMinutes = minutes
    }

    private func observeCloudSchedule() {
        cloudObserver = LegacyKVS.observeExternalChanges(tier: .personal) { [weak self] in
            self?.applyCloudSchedule()
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.cloud.synchronize()
            self.applyCloudSchedule()
            if DeviceRole.current.isHub, self.settingsUpdatedAt != .distantPast,
               self.cloud.data(forKey: Self.cloudSettingsKey) == nil {
                self.publishSettings()
            }
        }
    }

    var onSettingsBroadcast: ((Data) -> Void)?

    func primePeerSettings() {
        guard let data = portableSettingsSnapshotData() else { return }

        if let portable = try? JSONDecoder().decode(CloudSettingsSnapshot.self, from: data),
           portable.writeBackExcludedCalendars != nil,
           let storedData = cloud.data(forKey: Self.cloudSettingsKey),
           let stored = try? JSONDecoder().decode(CloudSettingsSnapshot.self, from: storedData),
           stored.updatedAt == portable.updatedAt,
           stored.writeBackExcludedCalendars == nil {
            cloud.set(data, forKey: Self.cloudSettingsKey)
            cloud.synchronize()
        }
        onSettingsBroadcast?(data)
    }

    private func portableSettingsSnapshotData() -> Data? {
        var portable = settings
        portable.excludedCalendarIDs = settings.excludedCalendarIDs.filter(GoogleCalendarIDs.isCalendarInfoID)
        let calendars = Dictionary(availableCalendars.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let excluded = Set(settings.excludedCalendarIDs.compactMap { id -> CalendarIdentity? in
            guard let info = calendars[id] else { return nil }
            return CalendarIdentity(sourceTitle: info.sourceTitle, calendarTitle: info.title)
        })
        let writeBackExcluded = portableWriteBackExclusions()
        let snapshot = CloudSettingsSnapshot(
            updatedAt: settingsUpdatedAt,
            settings: portable,
            excludedCalendars: excluded,
            writeBackExcludedCalendars: writeBackExcluded,
            calendarIDsAreGoogle: true
        )
        return try? JSONEncoder().encode(snapshot)
    }

    private func portableWriteBackExclusions() -> Set<CalendarIdentity>? {
        let calendars = Dictionary(CalendarWriteBack.shared.writableCalendars.map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first })
        var identities = Set<CalendarIdentity>()
        for id in settings.writeBackExcludedCalendarIDs {
            guard let info = calendars[id] else { return nil }
            identities.insert(CalendarIdentity(
                sourceTitle: info.sourceTitle,
                calendarTitle: info.title
            ))
        }
        return identities
    }

    private func publishSettings() {
        guard let data = portableSettingsSnapshotData() else { return }
        cloud.set(data, forKey: Self.cloudSettingsKey)
        cloud.synchronize()
        onSettingsBroadcast?(data)
        SyncReport.changed(Self.syncSettingsType, [Self.syncSettingsID])
        Log.sync.notice(
            "smart schedule settings published; enabled=\(self.settings.enabled) exclusions=\(self.settings.excludedCalendarIDs.count) writeBackExclusions=\(self.settings.writeBackExcludedCalendarIDs.count)"
        )
    }

    func adoptSettingsSnapshot(_ data: Data) {
        guard let snapshot = try? JSONDecoder().decode(CloudSettingsSnapshot.self, from: data) else { return }
        adopt(snapshot, source: "peer")
    }

    static let syncSettingsType = "core.smartSettings"
    static let syncSettingsID = "smart-settings"
    static let syncWakePlanType = "core.wakePlan"
    static let syncWakePlanID = "wakePlan"

    func resetForAccountChange() {
        applyingRemoteSettings = true
        settings = SmartScheduleSettings()
        applyingRemoteSettings = false
        settingsUpdatedAt = .distantPast
        defaults.removeObject(forKey: Self.settingsUpdatedAtKey)
        remoteExcludedCalendars = nil
        remoteWriteBackExcludedCalendars = nil
        remoteWakePlan = nil
    }

    var syncSettingsSnapshot: CloudSettingsSnapshot? {
        portableSettingsSnapshotData().flatMap { try? JSONDecoder().decode(CloudSettingsSnapshot.self, from: $0) }
    }

    var syncSettingsUpdatedAt: Date? { settingsUpdatedAt == .distantPast ? nil : settingsUpdatedAt }

    func joinAccount(_ snapshot: CloudSettingsSnapshot) {
        guard snapshot.calendarIDsAreGoogle == true, SyncStamp.isLater(settingsUpdatedAt, than: snapshot.updatedAt),
              let merged = settings.joining(snapshot.settings) else { return }
        settings = merged
    }

    func adoptSyncedSettings(_ snapshot: CloudSettingsSnapshot) {
        adopt(snapshot, source: "space")
    }

    var syncWakePlan: CloudWakePlanSnapshot? {
        cloud.data(forKey: Self.cloudWakePlanKey).flatMap { try? JSONDecoder().decode(CloudWakePlanSnapshot.self, from: $0) }
    }

    func adoptSyncedWakePlan(_ snapshot: CloudWakePlanSnapshot) {
        guard !DeviceRole.current.isHub, let data = try? JSONEncoder().encode(snapshot) else { return }
        cloud.set(data, forKey: Self.cloudWakePlanKey)
        adoptWakePlan(snapshot)
    }

    private func adoptWakePlan(_ snapshot: CloudWakePlanSnapshot) {
        guard snapshot.timeZoneIdentifier == TimeZone.current.identifier else { return }
        let changed = remoteWakePlan != snapshot.plan
        remoteWakePlan = snapshot.plan
        if settings.enabled, changed {
            plan = snapshot.plan
            Log.sync.notice("phone wake plan adopted; days=\(snapshot.plan.days.count)")
            OccurrenceStore.shared.requestRecompute(reason: "phone wake plan changed")
        }
    }

    private func adopt(_ snapshot: CloudSettingsSnapshot, source: String) {
        let isNewer = SettingsAdoption.takes(snapshot.updatedAt, over: settingsUpdatedAt, fromAccount: source == "space")
        let addsWriteBackIdentity = SyncStamp.ms(snapshot.updatedAt) == SyncStamp.ms(settingsUpdatedAt)
            && remoteWriteBackExcludedCalendars == nil
            && snapshot.writeBackExcludedCalendars != nil
        guard isNewer || addsWriteBackIdentity else { return }
        defer {
            if source != "space" {
                LegacyCloud.applyingFromCloud { SyncReport.changed(Self.syncSettingsType, [Self.syncSettingsID]) }
            }
        }

        remoteExcludedCalendars = snapshot.calendarIDsAreGoogle == true ? nil : snapshot.excludedCalendars
        if let identities = snapshot.writeBackExcludedCalendars {
            remoteWriteBackExcludedCalendars = identities
        }
        var adopted = snapshot.settings
        if snapshot.calendarIDsAreGoogle == true {
            adopted.excludedCalendarIDs = snapshot.settings.excludedCalendarIDs
                .union(settings.excludedCalendarIDs.filter { !GoogleCalendarIDs.isCalendarInfoID($0) })
            adopted.writeBackExcludedCalendarIDs = snapshot.settings.writeBackExcludedCalendarIDs
                .union(settings.writeBackExcludedCalendarIDs.filter { !GoogleCalendarIDs.isCalendarInfoID($0) })
        } else {
            adopted.excludedCalendarIDs = settings.excludedCalendarIDs
                .union(localCalendarIDs(for: snapshot.excludedCalendars) ?? [])
            adopted.writeBackExcludedCalendarIDs = settings.writeBackExcludedCalendarIDs
                .union(snapshot.writeBackExcludedCalendars.flatMap(localWriteBackCalendarIDs(for:)) ?? [])
            adopted.writeBackSharedCalendarIDs = settings.writeBackSharedCalendarIDs
        }
        settingsUpdatedAt = snapshot.updatedAt
        defaults.set(settingsUpdatedAt, forKey: Self.settingsUpdatedAtKey)
        applyingRemoteSettings = true
        settings = adopted
        applyingRemoteSettings = false
        Log.sync.notice(
            "smart schedule settings adopted via \(source, privacy: .public); enabled=\(adopted.enabled) exclusions=\(adopted.excludedCalendarIDs.count) writeBackExclusions=\(adopted.writeBackExcludedCalendarIDs.count)"
        )
    }

    private func applyCloudSchedule() {
        if let data = cloud.data(forKey: Self.cloudSettingsKey),
           let snapshot = try? JSONDecoder().decode(CloudSettingsSnapshot.self, from: data) {
            adopt(snapshot, source: "kvs")
        }

        guard !DeviceRole.current.isHub,
              let data = cloud.data(forKey: Self.cloudWakePlanKey),
              let snapshot = try? JSONDecoder().decode(CloudWakePlanSnapshot.self, from: data)
        else { return }
        adoptWakePlan(snapshot)
    }

    private func applyRemoteCalendarExclusionsIfPossible() {
        migrateCalendarExclusionsToGoogle(availableCalendars)
    }

    private func localCalendarIDs(for identities: Set<CalendarIdentity>) -> Set<String>? {
        resolveCalendarIDs(
            for: identities,
            candidates: availableCalendars.map {
                ($0.id, CalendarIdentity(sourceTitle: $0.sourceTitle, calendarTitle: $0.title))
            }
        )
    }

    private func localWriteBackCalendarIDs(for identities: Set<CalendarIdentity>) -> Set<String>? {
        resolveCalendarIDs(
            for: identities,
            candidates: CalendarWriteBack.shared.writableCalendars.map {
                ($0.id, CalendarIdentity(sourceTitle: $0.sourceTitle, calendarTitle: $0.title))
            }
        )
    }

    private func resolveCalendarIDs(
        for identities: Set<CalendarIdentity>,
        candidates: [(id: String, identity: CalendarIdentity)]
    ) -> Set<String>? {
        var resolved = Set<String>()
        for identity in identities {
            let exact = candidates.filter { $0.identity == identity }
            if exact.count == 1 {
                resolved.insert(exact[0].id)
                continue
            }

            let compatible = candidates.filter {
                sameCalendarTitle($0.identity.calendarTitle, identity.calendarTitle)
                    && compatibleSourceTitle($0.identity.sourceTitle, identity.sourceTitle)
            }
            if compatible.count == 1 {
                resolved.insert(compatible[0].id)
                continue
            }

            let titleOnly = candidates.filter {
                sameCalendarTitle($0.identity.calendarTitle, identity.calendarTitle)
            }
            guard titleOnly.count == 1 else { return nil }
            resolved.insert(titleOnly[0].id)
        }
        return resolved
    }

    private func sameCalendarTitle(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedCaseInsensitiveCompare(rhs) == .orderedSame
    }

    private func compatibleSourceTitle(_ lhs: String, _ rhs: String) -> Bool {
        let lhsLabels = sourceLabels(lhs)
        let rhsLabels = sourceLabels(rhs)
        return !lhsLabels.isDisjoint(with: rhsLabels)
    }

    private func sourceLabels(_ value: String) -> Set<String> {
        var full = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !full.isEmpty else { return [] }
        if full.hasPrefix("google · ") { full = String(full.dropFirst("google · ".count)) }
        var labels: Set<String> = [full]
        if let at = full.firstIndex(of: "@"), at != full.startIndex {
            labels.insert(String(full[..<at]))
        }
        return labels
    }

    private func publishWakePlanIfChanged(_ plan: WakePlan) {
        if let data = cloud.data(forKey: Self.cloudWakePlanKey),
           let existing = try? JSONDecoder().decode(CloudWakePlanSnapshot.self, from: data),
           existing.timeZoneIdentifier == TimeZone.current.identifier,
           existing.plan == plan {
            return
        }
        let snapshot = CloudWakePlanSnapshot(
            generatedAt: Date(),
            timeZoneIdentifier: TimeZone.current.identifier,
            plan: plan
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        cloud.set(data, forKey: Self.cloudWakePlanKey)
        cloud.synchronize()
        SyncReport.changed(Self.syncWakePlanType, [Self.syncWakePlanID])
        Log.sync.notice("phone wake plan published; days=\(plan.days.count)")
    }

    private func usableRemoteWakePlan(now: Date = Date()) -> WakePlan? {
        guard let remoteWakePlan,
              remoteWakePlan.days.contains(where: {
                  Calendar.current.isDate($0.date, inSameDayAs: now)
              })
        else { return nil }
        return remoteWakePlan
    }
}

extension ToastCenter {
    func deferDelete(_ meeting: MeetingInfo, span: CalendarEditSpan, smart: SmartScheduleStore) {
        guard let eventID = meeting.eventID, GoogleCalendarService.isGoogleEventInfoID(eventID) else {
            notify("That event is no longer in your calendar.")
            return
        }
        CalendarChanges.shared.delete(eventID: eventID, title: meeting.title, start: meeting.start, span: span)
    }

    func offerMoveUndo(_ meeting: MeetingInfo, from oldStart: Date, to newStart: Date,
                       span: CalendarEditSpan, smart: SmartScheduleStore) {
        var moved = meeting
        moved.start = newStart
        moved.end = meeting.end.map { newStart.addingTimeInterval($0.timeIntervalSince(meeting.start)) }
        Task {
            await offerMoveUndo(title: meeting.title, to: newStart, span: span) {
                await smart.moveMeeting(moved, to: oldStart, span: .thisEvent)
            }
        }
    }
}

extension CalendarMoveRecoveryStore {
    static let shared: CalendarMoveRecoveryStore = {
        let store = CalendarMoveRecoveryStore(directory: recoveryDirectory)
        store.start(.live)
        return store
    }()

    private static var recoveryDirectory: URL {
        #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--stress-days"),
           let flag = arguments.firstIndex(of: "--calendar-recovery-fixture"), flag + 1 < arguments.count,
           let id = UUID(uuidString: arguments[flag + 1]) {
            return FileManager.default.temporaryDirectory
                .appending(path: "CalendarMoveRecoveryFixture-\(id.uuidString)", directoryHint: .isDirectory)
        }
        #endif
        return AppSupport.directory
    }
}

extension CalendarMoveRecoveryStore.Mover {
    static var live: Self {
        Self(prepare: { try await GoogleCalendarService.shared.prepareMove($0) },
             apply: { try await GoogleCalendarService.shared.applyPreparedMove($0) },
             outcome: { GoogleCalendarService.pendingResult(of: $0) },
             isStale: GoogleCalendarError.isStale,
             status: CalendarWriteJournal.status(of:),
             landed: { _ in
                 await SmartScheduleStore.shared.refreshAgenda()
                 await OccurrenceStore.shared.recompute(reason: "pending calendar move recovered")
             },
             report: { progress, intent in CalendarWriteJournal.record(CalendarWriteJournal.line(progress, move: intent)) })
    }
}
