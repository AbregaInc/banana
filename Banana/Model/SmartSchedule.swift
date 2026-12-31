import CoreLocation
import Foundation

enum WeekendMode: String, Codable, CaseIterable, Identifiable {
    case hold
    case sleepIn
    case later

    var id: String { rawValue }
    var label: String {
        switch self {
        case .hold: return "Usual time"
        case .sleepIn: return "No alarm"
        case .later: return "Later"
        }
    }
}

enum LocationKind: String, Codable, Identifiable, Sendable {
    case home, work

    var id: Self { self }
    var title: String { self == .home ? "Home" : "Work" }
}

struct SmartScheduleSettings: Codable, Equatable {
    var enabled = false
    var sleepTargetMinutes = 8 * 60
    var fallAsleepMinutes = 30
    var prepBufferMinutes = 60
    var earliestWakeMinutes = 5 * 60 + 30
    var defaultWakeMinutes = 6 * 60 + 30
    var weekendMode: WeekendMode = .hold
    var offDayShiftMinutes = 60
    var bedtimeRemindersEnabled = true
    var windDownEnabled = true
    var excludedCalendarIDs: Set<String> = []
    var mutedCalendarIDs: Set<String> = []
    var calendarBlockingOverrides: [String: Bool] = [:]
    var hiddenSharedAvailabilityCalendarIDs: Set<String> = []
    var writeBackExcludedCalendarIDs: Set<String> = []
    var writeBackSharedCalendarIDs: Set<String> = []
    var allDayHiddenCalendarIDs: Set<String> = []
    var allDayShownCalendarIDs: Set<String> = []
    var allDayHiddenTitles: Set<String> = []
    var allDayHiddenDisplayTitles: [String: String] = [:]
    var showsBirthdays = true

    var calendarColorChoices: [String: String] = [:]

    var allDayChoice: AllDayEvents.Choice {
        AllDayEvents.Choice(hidden: allDayHiddenCalendarIDs, shown: allDayShownCalendarIDs,
                            hiddenTitles: allDayHiddenTitles, showsBirthdays: showsBirthdays)
    }
    var reserveTaskTime = true
    var writeBackEnabled: Bool?
    var writeBackMainCalendarsOnly = false
    var writeBackCalendarID: String?
    var weekStartWeekday = 2
    var showArchivedNotes = false

    var healthAdaptive = true

    var accountForTravel = false
    var transitMode: TransitMode = .drive
    var homeLatitude: Double?
    var homeLongitude: Double?
    var homeLabel: String?
    var leaveByAlerts = true
    var savedPlaces: [SavedPlace] = []
    var walkShortTrips = true
    var walkShortTripMeters = 1300
    var learnFromTrips = false
    var learnedTravel = LearnedTravel()
    var babyDutyAtNight = false
    var nightWakeLabels: [String: String] = [:]
    var blockTravelTime = true

    var commuteAlerts = false
    var commuteBufferMinutes = 5
    var workLatitude: Double?
    var workLongitude: Double?
    var workLabel: String?
    var defaultTravelStart: LocationKind = .home

    var homeCoordinate: CLLocationCoordinate2D? {
        guard let homeLatitude, let homeLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: homeLatitude, longitude: homeLongitude)
    }

    var workCoordinate: CLLocationCoordinate2D? {
        guard let workLatitude, let workLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: workLatitude, longitude: workLongitude)
    }

    var hasHome: Bool { homeCoordinate != nil }
    var hasWork: Bool { workCoordinate != nil }
    var wakeTravelOrigin: CLLocationCoordinate2D? { accountForTravel ? homeCoordinate : nil }
    var offersLeaveByAlerts: Bool { wakeTravelOrigin != nil && !commuteAlerts }

    var travelStart: LocationKind? {
        if hasHome && hasWork { return defaultTravelStart }
        if hasHome { return .home }
        return hasWork ? .work : nil
    }

    func initialTravelOrigin(arrival: CLLocationCoordinate2D? = nil, lodging: CLLocationCoordinate2D? = nil) -> CLLocationCoordinate2D? {
        if let origin = arrival ?? lodging { return origin }
        switch travelStart {
        case .home: return homeCoordinate
        case .work: return workCoordinate
        case nil: return nil
        }
    }

    func locationLabel(for kind: LocationKind) -> String? {
        guard (kind == .home ? hasHome : hasWork) else { return nil }
        let label = (kind == .home ? homeLabel : workLabel)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return label?.isEmpty == false ? label : "Saved location"
    }

    mutating func clearLocation(_ kind: LocationKind) {
        switch kind {
        case .home:
            homeLatitude = nil
            homeLongitude = nil
            homeLabel = nil
        case .work:
            workLatitude = nil
            workLongitude = nil
            workLabel = nil
            defaultTravelStart = .home
        }
    }
}

extension SmartScheduleSettings {
    mutating func startCopyingBusyTime() {
        if writeBackEnabled == nil { writeBackMainCalendarsOnly = true }
        writeBackEnabled = true
    }

    func everyOwnCalendarStartsOn(alreadyCopying: Bool) -> Bool {
        !writeBackMainCalendarsOnly && (writeBackEnabled != nil || alreadyCopying)
    }

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        sleepTargetMinutes = try c.decodeIfPresent(Int.self, forKey: .sleepTargetMinutes) ?? sleepTargetMinutes
        fallAsleepMinutes = try c.decodeIfPresent(Int.self, forKey: .fallAsleepMinutes) ?? fallAsleepMinutes
        prepBufferMinutes = try c.decodeIfPresent(Int.self, forKey: .prepBufferMinutes) ?? prepBufferMinutes
        earliestWakeMinutes = try c.decodeIfPresent(Int.self, forKey: .earliestWakeMinutes) ?? earliestWakeMinutes
        defaultWakeMinutes = try c.decodeIfPresent(Int.self, forKey: .defaultWakeMinutes) ?? defaultWakeMinutes
        weekendMode = try c.decodeIfPresent(WeekendMode.self, forKey: .weekendMode) ?? weekendMode
        offDayShiftMinutes = try c.decodeIfPresent(Int.self, forKey: .offDayShiftMinutes) ?? offDayShiftMinutes
        bedtimeRemindersEnabled = try c.decodeIfPresent(Bool.self, forKey: .bedtimeRemindersEnabled) ?? bedtimeRemindersEnabled
        windDownEnabled = try c.decodeIfPresent(Bool.self, forKey: .windDownEnabled) ?? windDownEnabled
        excludedCalendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .excludedCalendarIDs) ?? excludedCalendarIDs
        hiddenSharedAvailabilityCalendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenSharedAvailabilityCalendarIDs) ?? []
        calendarBlockingOverrides = try c.decodeIfPresent([String: Bool].self, forKey: .calendarBlockingOverrides) ?? [:]
        mutedCalendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .mutedCalendarIDs) ?? mutedCalendarIDs
        writeBackExcludedCalendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .writeBackExcludedCalendarIDs) ?? writeBackExcludedCalendarIDs
        reserveTaskTime = try c.decodeIfPresent(Bool.self, forKey: .reserveTaskTime) ?? reserveTaskTime
        writeBackEnabled = try c.decodeIfPresent(Bool.self, forKey: .writeBackEnabled)
        writeBackMainCalendarsOnly = try c.decodeIfPresent(Bool.self, forKey: .writeBackMainCalendarsOnly) ?? writeBackMainCalendarsOnly
        writeBackCalendarID = try c.decodeIfPresent(String.self, forKey: .writeBackCalendarID)
        writeBackSharedCalendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .writeBackSharedCalendarIDs) ?? writeBackSharedCalendarIDs
        allDayHiddenCalendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .allDayHiddenCalendarIDs) ?? allDayHiddenCalendarIDs
        allDayShownCalendarIDs = try c.decodeIfPresent(Set<String>.self, forKey: .allDayShownCalendarIDs) ?? allDayShownCalendarIDs
        calendarColorChoices = try c.decodeIfPresent([String: String].self, forKey: .calendarColorChoices) ?? calendarColorChoices
        allDayHiddenTitles = try c.decodeIfPresent(Set<String>.self, forKey: .allDayHiddenTitles) ?? allDayHiddenTitles
        allDayHiddenDisplayTitles = try c.decodeIfPresent([String: String].self, forKey: .allDayHiddenDisplayTitles) ?? allDayHiddenDisplayTitles
        showsBirthdays = try c.decodeIfPresent(Bool.self, forKey: .showsBirthdays) ?? showsBirthdays
        weekStartWeekday = try c.decodeIfPresent(Int.self, forKey: .weekStartWeekday) ?? weekStartWeekday
        showArchivedNotes = try c.decodeIfPresent(Bool.self, forKey: .showArchivedNotes) ?? showArchivedNotes
        healthAdaptive = try c.decodeIfPresent(Bool.self, forKey: .healthAdaptive) ?? healthAdaptive
        accountForTravel = try c.decodeIfPresent(Bool.self, forKey: .accountForTravel) ?? accountForTravel
        transitMode = try c.decodeIfPresent(TransitMode.self, forKey: .transitMode) ?? transitMode
        homeLatitude = try c.decodeIfPresent(Double.self, forKey: .homeLatitude) ?? homeLatitude
        homeLongitude = try c.decodeIfPresent(Double.self, forKey: .homeLongitude) ?? homeLongitude
        homeLabel = try c.decodeIfPresent(String.self, forKey: .homeLabel) ?? homeLabel
        leaveByAlerts = try c.decodeIfPresent(Bool.self, forKey: .leaveByAlerts) ?? leaveByAlerts
        savedPlaces = (try? c.decodeIfPresent([SavedPlace].self, forKey: .savedPlaces)) ?? savedPlaces
        walkShortTrips = try c.decodeIfPresent(Bool.self, forKey: .walkShortTrips) ?? walkShortTrips
        walkShortTripMeters = try c.decodeIfPresent(Int.self, forKey: .walkShortTripMeters) ?? walkShortTripMeters
        learnFromTrips = try c.decodeIfPresent(Bool.self, forKey: .learnFromTrips) ?? learnFromTrips
        learnedTravel = (try? c.decodeIfPresent(LearnedTravel.self, forKey: .learnedTravel)) ?? learnedTravel
        babyDutyAtNight = try c.decodeIfPresent(Bool.self, forKey: .babyDutyAtNight) ?? babyDutyAtNight
        nightWakeLabels = (try? c.decodeIfPresent([String: String].self, forKey: .nightWakeLabels)) ?? nightWakeLabels
        blockTravelTime = try c.decodeIfPresent(Bool.self, forKey: .blockTravelTime) ?? blockTravelTime
        commuteAlerts = try c.decodeIfPresent(Bool.self, forKey: .commuteAlerts) ?? commuteAlerts
        commuteBufferMinutes = try c.decodeIfPresent(Int.self, forKey: .commuteBufferMinutes) ?? commuteBufferMinutes
        workLatitude = try c.decodeIfPresent(Double.self, forKey: .workLatitude) ?? workLatitude
        workLongitude = try c.decodeIfPresent(Double.self, forKey: .workLongitude) ?? workLongitude
        workLabel = try c.decodeIfPresent(String.self, forKey: .workLabel) ?? workLabel
        defaultTravelStart = (try? c.decode(LocationKind.self, forKey: .defaultTravelStart)) ?? .home
    }
}

enum TransitMode: String, Codable, CaseIterable, Identifiable {
    case drive, transit, walk

    var id: String { rawValue }
    var label: String {
        switch self {
        case .drive: return "Driving"
        case .transit: return "Transit"
        case .walk: return "Walking"
        }
    }
    var systemImage: String {
        switch self {
        case .drive: return "car.fill"
        case .transit: return "tram.fill"
        case .walk: return "figure.walk"
        }
    }
}

struct WakePlan: Codable, Equatable {
    struct Day: Codable, Equatable, Identifiable {
        var id: Date { date }
        var date: Date
        var weekday: Int
        var firstMeeting: Date?
        var wake: Date?
        var bedtime: Date?
    }

    var anchorMinutes: Int?
    var days: [Day]
    var explanation: String

    var displayExplanation: String {
        guard let first = days.first, days.allSatisfy({ $0.firstMeeting == nil }) else { return explanation }
        guard let wake = first.wake else {
            return days.allSatisfy { $0.wake == nil } ? "No meetings planned. No wake alarm." : "No meetings planned."
        }
        let wakeTime = wake.formatted(date: .omitted, time: .shortened)
        guard days.allSatisfy({ $0.wake?.formatted(date: .omitted, time: .shortened) == wakeTime }) else {
            return "No meetings planned."
        }
        let summary = "No meetings planned. Wake at \(wakeTime)."
        guard let bedTime = first.bedtime?.formatted(date: .omitted, time: .shortened),
              days.allSatisfy({ $0.bedtime?.formatted(date: .omitted, time: .shortened) == bedTime }) else {
            return summary
        }
        return summary + " Bed by \(bedTime)."
    }
}

extension Calendar {
    static var app: Calendar {
        var cal = Calendar.current
        cal.firstWeekday = appFirstWeekday
        return cal
    }

    nonisolated(unsafe) static var appFirstWeekday = 2
}
