import Foundation

struct AvailabilityRequest: Hashable, Sendable {
    var duration: TimeInterval = TimeInterval(AvailabilityPreferences.defaultDurationMinutes * 60)
    var dayStartMinutes = AvailabilityPreferences.defaultDayStartMinutes
    var dayEndMinutes = AvailabilityPreferences.defaultDayEndMinutes
    var dayCount = AvailabilityPreferences.defaultDayCount
    var includeWeekends = AvailabilityPreferences.defaultIncludeWeekends
    var buffer: TimeInterval = TimeInterval(AvailabilityPreferences.defaultBufferMinutes * 60)
}

enum AvailabilityPreferences {
    enum Key {
        static let durationMinutes = "availabilityDurationMinutes"
        static let dayCount = "availabilityDayCount"
        static let dayStartMinutes = "availabilityDayStartMinutes"
        static let dayEndMinutes = "availabilityDayEndMinutes"
        static let includeWeekends = "availabilityIncludeWeekends"
        static let bufferMinutes = "availabilityBufferMinutes"
    }

    static let defaultDurationMinutes = 30
    static let defaultDayCount = 5
    static let defaultDayStartMinutes = 9 * 60
    static let defaultDayEndMinutes = 18 * 60
    static let defaultIncludeWeekends = false
    static let defaultBufferMinutes = 0

    static let durationOptions = [15, 30, 45, 60, 90]
    static let dayCountOptions = [3, 5, 10]
    static let dayStartMinutesOptions = Array(stride(from: 6 * 60, through: 12 * 60, by: 30))
    static let dayEndMinutesOptions = Array(stride(from: 13 * 60, through: 22 * 60, by: 30))
    static let bufferOptions = [0, 5, 10, 15]
    static let minimumWindowMinutes = 15

    static func snapshot(read: (String) -> Any?) -> AvailabilityRequest {
        func value(_ key: String, _ choices: [Int], _ fallback: Int) -> Int {
            guard let number = read(key) as? Int, choices.contains(number) else { return fallback }
            return number
        }
        return request(
            durationMinutes: value(Key.durationMinutes, durationOptions, defaultDurationMinutes),
            dayCount: value(Key.dayCount, dayCountOptions, defaultDayCount),
            dayStartMinutes: value(Key.dayStartMinutes, dayStartMinutesOptions, defaultDayStartMinutes),
            dayEndMinutes: value(Key.dayEndMinutes, dayEndMinutesOptions, defaultDayEndMinutes),
            includeWeekends: read(Key.includeWeekends) as? Bool ?? defaultIncludeWeekends,
            bufferMinutes: value(Key.bufferMinutes, bufferOptions, defaultBufferMinutes)
        )
    }

    static func request(
        durationMinutes: Int,
        dayCount: Int,
        dayStartMinutes: Int,
        dayEndMinutes: Int,
        includeWeekends: Bool,
        bufferMinutes: Int
    ) -> AvailabilityRequest {
        var request = AvailabilityRequest()
        request.duration = TimeInterval(durationMinutes * 60)
        request.dayCount = dayCount
        request.dayStartMinutes = dayStartMinutes
        request.dayEndMinutes = max(dayEndMinutes, dayStartMinutes + minimumWindowMinutes)
        request.includeWeekends = includeWeekends
        request.buffer = TimeInterval(bufferMinutes * 60)
        return request
    }
}

enum AvailabilityRelaxation: Equatable {
    case extendDays(Int)
    case includeWeekends
    case clearBuffer

    var title: String {
        switch self {
        case .extendDays(let days): "Check next \(days) days"
        case .includeWeekends: "Include weekends"
        case .clearBuffer: "Remove meeting gap"
        }
    }

    func applying(to request: AvailabilityRequest) -> AvailabilityRequest {
        var updated = request
        switch self {
        case .extendDays(let days): updated.dayCount = days
        case .includeWeekends: updated.includeWeekends = true
        case .clearBuffer: updated.buffer = 0
        }
        return updated
    }
}

struct AvailabilitySelection: Equatable {
    private(set) var slots = Set<DateInterval>()
    private(set) var preview: String?

    mutating func toggle(_ slot: DateInterval) {
        if !slots.insert(slot).inserted { slots.remove(slot) }
        preview = nil
    }

    mutating func edit() { preview = nil }

    @discardableResult
    mutating func reconcile(with choices: [DateInterval], calendar: Calendar) -> Bool {
        let previous = slots
        slots.formIntersection(choices)
        if previous != slots || (preview != nil && preview != AvailabilityFinder.offer(slots, among: choices, calendar: calendar)) {
            preview = nil
            return false
        }
        return true
    }

    mutating func review(among choices: [DateInterval], calendar: Calendar) {
        preview = AvailabilityFinder.offer(slots, among: choices, calendar: calendar)
    }

    func verified(among choices: [DateInterval], calendar: Calendar) -> String? {
        guard let preview, preview == AvailabilityFinder.offer(slots, among: choices, calendar: calendar) else { return nil }
        return preview
    }
}

struct InvitationWindow: Equatable {
    let span: DateInterval
    let range: DateInterval

    init?(start: Date, end: Date?, allDay: Bool, uncertain: Bool, calendar: Calendar) {
        guard !uncertain, let day = calendar.dateInterval(of: .day, for: start) else { return nil }
        let finish: Date
        if let end, end > start { finish = end }
        else if allDay, end == nil { finish = day.end }
        else { return nil }
        guard let last = calendar.dateInterval(of: .day, for: finish),
              let limit = calendar.date(byAdding: .day, value: 31, to: day.start) else { return nil }
        let through = last.start == finish ? finish : last.end
        guard through <= limit else { return nil }
        span = DateInterval(start: start, end: finish)
        range = DateInterval(start: day.start, end: through)
    }
}

enum AvailabilityTimeText {
    enum DayLabel { case asNeeded, abbreviated, weekday }

    static func needsZonePerSlot(_ slots: [DateInterval], in zone: TimeZone) -> Bool {
        guard let first = slots.first else { return false }
        let offset = zone.secondsFromGMT(for: first.start)
        return slots.contains {
            zone.secondsFromGMT(for: $0.start) != offset || zone.secondsFromGMT(for: $0.end) != offset
        }
    }

    static func spansDays(start: Date, end: Date?, allDay: Bool, calendar: Calendar = .current) -> Bool {
        guard let end, end > start else { return false }
        return !calendar.isDate(start, inSameDayAs: allDay ? end.addingTimeInterval(-1) : end)
    }

    static func period(start: Date, end: Date?, allDay: Bool, day: DayLabel = .asNeeded,
                       includeZone: Bool = false, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let zone = calendar.timeZone
        let finish = end.flatMap { $0 > start ? $0 : nil }
        let changesOffset = !allDay && finish.map { zone.secondsFromGMT(for: start) != zone.secondsFromGMT(for: $0) } == true
        func suffix(_ date: Date) -> String {
            guard !allDay, includeZone || changesOffset else { return "" }
            return " " + (zone.abbreviation(for: date) ?? zone.identifier)
        }
        if let finish, spansDays(start: start, end: finish, allDay: allDay, calendar: calendar) {
            let last = allDay ? finish.addingTimeInterval(-1) : finish
            let style = Date.FormatStyle(date: .abbreviated, time: allDay ? .omitted : .shortened,
                                         locale: locale, calendar: calendar, timeZone: zone)
            return start.formatted(style) + (changesOffset ? suffix(start) : "") + " – " + last.formatted(style) + suffix(last)
        }
        let hours: String
        if allDay { hours = "All day" }
        else if let finish, changesOffset {
            let first = TimeRangeText.time(start, calendar: calendar, locale: locale) + suffix(start)
            hours = first + " – " + TimeRangeText.time(finish, calendar: calendar, locale: locale) + suffix(finish)
        } else {
            hours = TimeRangeText.compact(start, finish, calendar: calendar, locale: locale) + suffix(start)
        }
        guard day != .asNeeded else { return hours }
        let date = Date.FormatStyle(date: day == .weekday ? .omitted : .abbreviated, time: .omitted,
                                   locale: locale, calendar: calendar, timeZone: zone)
        let style = day == .weekday ? date.weekday(.abbreviated).day().month(.abbreviated) : date
        return start.formatted(style) + " · " + hours
    }

    static func sourceTime(start: Date, end: Date?, in zone: TimeZone, local: Calendar = .current,
                           locale: Locale = .current) -> String? {
        guard zone != local.timeZone else { return nil }
        let finish = max(start, end ?? start)
        let label = TripTimeZone.displayName(zone, at: start, locale: locale)
        let changesOffset = zone.secondsFromGMT(for: start) != zone.secondsFromGMT(for: finish)
        let name = changesOffset ? zone.localizedName(for: .generic, locale: locale) ?? label : label
        if TripTimeZone.sameClock(local.timeZone, zone, at: start),
           TripTimeZone.sameClock(local.timeZone, zone, at: finish) { return name }
        var source = local
        source.timeZone = zone
        let parts: Set<Calendar.Component> = [.year, .month, .day]
        let shifted = local.dateComponents(parts, from: start) != source.dateComponents(parts, from: start)
        let hours = period(start: start, end: end, allDay: false, day: shifted ? .abbreviated : .asNeeded,
                           calendar: source, locale: locale)
        return hours + " · " + name
    }
}

enum AvailabilityFinder {
    static let granularity: TimeInterval = 15 * 60

    static func nextRelaxation(for request: AvailabilityRequest) -> AvailabilityRelaxation? {
        if let maxDays = AvailabilityPreferences.dayCountOptions.max(), request.dayCount < maxDays {
            return .extendDays(maxDays)
        }
        if !request.includeWeekends {
            return .includeWeekends
        }
        if request.buffer > 0 {
            return .clearBuffer
        }
        return nil
    }

    static func days(for request: AvailabilityRequest, now: Date, calendar: Calendar) -> [Date] {
        var result: [Date] = []
        var day = calendar.startOfDay(for: now)
        var guardCount = 0
        while result.count < max(request.dayCount, 0), guardCount < 60 {
            guardCount += 1
            defer { day = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400) }
            if !request.includeWeekends, calendar.isDateInWeekend(day) { continue }
            let end = time(request.dayEndMinutes, on: day, calendar: calendar)
            if end <= now { continue }
            result.append(day)
        }
        return result
    }

    static func freeSlots(busy: [DateInterval], request: AvailabilityRequest,
                          now: Date, calendar: Calendar) -> [DateInterval] {
        let padded = busy
            .map { DateInterval(start: $0.start.addingTimeInterval(-request.buffer),
                                end: $0.end.addingTimeInterval(request.buffer)) }
            .sorted { $0.start < $1.start }
        var slots: [DateInterval] = []
        for day in days(for: request, now: now, calendar: calendar) {
            let dayStart = max(time(request.dayStartMinutes, on: day, calendar: calendar), now)
            let dayEnd = time(request.dayEndMinutes, on: day, calendar: calendar)
            guard dayEnd > dayStart else { continue }
            var cursor = dayStart
            for interval in padded where interval.end > cursor && interval.start < dayEnd {
                if interval.start > cursor {
                    append(cursor, interval.start, to: &slots, request: request)
                }
                cursor = max(cursor, interval.end)
                if cursor >= dayEnd { break }
            }
            if cursor < dayEnd {
                append(cursor, dayEnd, to: &slots, request: request)
            }
        }
        return slots
    }

    static func readRange(for request: AvailabilityRequest, now: Date, calendar: Calendar) -> DateInterval? {
        let days = days(for: request, now: now, calendar: calendar)
        guard let first = days.first, let last = days.last else { return nil }
        let start = time(request.dayStartMinutes, on: first, calendar: calendar).addingTimeInterval(-request.buffer)
        let end = time(request.dayEndMinutes, on: last, calendar: calendar).addingTimeInterval(request.buffer)
        return start < end ? DateInterval(start: start, end: end) : nil
    }

    static func choices(busy: [DateInterval], request: AvailabilityRequest,
                        now: Date, calendar: Calendar) -> [DateInterval] {
        guard request.duration > 0 else { return [] }
        let gaps = freeSlots(busy: busy, request: request, now: now, calendar: calendar)
        return gaps.flatMap { gap -> [DateInterval] in
            var result: [DateInterval] = []
            var start = gap.start
            while start.addingTimeInterval(request.duration) <= gap.end {
                result.append(DateInterval(start: start, duration: request.duration))
                start = start.addingTimeInterval(granularity)
            }
            return result
        }
    }

    static func checkedChoices(busy: [DateInterval], coverage: DateInterval, request: AvailabilityRequest,
                               now: Date, calendar: Calendar) -> [DateInterval]? {
        guard readRange(for: request, now: now, calendar: calendar) == coverage else { return nil }
        return choices(busy: busy, request: request, now: now, calendar: calendar)
    }

    static func offer(_ selected: Set<DateInterval>, among choices: [DateInterval],
                      calendar: Calendar, locale: Locale = .current) -> String? {
        guard !selected.isEmpty, selected.isSubset(of: choices) else { return nil }
        let zone = calendar.timeZone
        let day = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: zone)
            .weekday(.abbreviated).month(.abbreviated).day().year()
        return selected.sorted { $0.start < $1.start }.map { slot in
            let multiDay = AvailabilityTimeText.spansDays(start: slot.start, end: slot.end, allDay: false, calendar: calendar)
            let heading = multiDay ? "" : slot.start.formatted(day) + " · "
            let span = AvailabilityTimeText.period(start: slot.start, end: slot.end, allDay: false,
                                                   calendar: calendar, locale: locale)
            let steady = zone.secondsFromGMT(for: slot.start) == zone.secondsFromGMT(for: slot.end)
            let abbreviation = steady ? zone.abbreviation(for: slot.start) ?? zone.identifier : zone.identifier
            let location = abbreviation == zone.identifier ? abbreviation : "\(abbreviation), \(zone.identifier)"
            return "• \(heading)\(span) (\(location))"
        }.joined(separator: "\n")
    }

    static func busyPeriods(_ busy: [DateInterval], in window: DateInterval) -> [DateInterval] {
        var result: [DateInterval] = []
        for interval in busy.sorted(by: { $0.start < $1.start }) {
            let start = max(interval.start, window.start)
            let end = min(interval.end, window.end)
            guard start < end else { continue }
            if let last = result.last, last.end >= start {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, end))
            } else {
                result.append(DateInterval(start: start, end: end))
            }
        }
        return result
    }

    static func splitBusyPeriods(_ periods: [DateInterval], around span: DateInterval)
        -> (conflicts: [DateInterval], nearby: [DateInterval]) {
        var conflicts: [DateInterval] = []
        var nearby: [DateInterval] = []
        for period in periods {
            if period.start < span.end && span.start < period.end { conflicts.append(period) }
            else { nearby.append(period) }
        }
        return (conflicts, nearby)
    }

    static func text(for slots: [DateInterval], request: AvailabilityRequest,
                     timeZone: TimeZone, locale: Locale = .current) -> String {
        guard !slots.isEmpty else { return "I don't have any open time in the days you asked about." }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let dayFormat = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: timeZone)
            .weekday(.abbreviated).month(.abbreviated).day()
        let varies = AvailabilityTimeText.needsZonePerSlot(slots, in: timeZone)
        let zone = varies ? timeZone.identifier : timeZone.abbreviation(for: slots[0].start) ?? timeZone.identifier
        let minutes = Int(request.duration / 60)
        var lines = ["I'm free for \(minutes) minutes at any of these times (\(zone)):"]
        var currentDay: Date?
        var dayParts: [String] = []
        func flush() {
            guard let currentDay, !dayParts.isEmpty else { return }
            lines.append("• \(currentDay.formatted(dayFormat)): \(dayParts.joined(separator: ", "))")
        }
        for slot in slots {
            let day = calendar.startOfDay(for: slot.start)
            if day != currentDay {
                flush()
                currentDay = day
                dayParts = []
            }
            dayParts.append(AvailabilityTimeText.period(start: slot.start, end: slot.end, allDay: false,
                                                        includeZone: varies, calendar: calendar, locale: locale))
        }
        flush()
        return lines.joined(separator: "\n")
    }

    private static func append(_ start: Date, _ end: Date, to slots: inout [DateInterval],
                               request: AvailabilityRequest) {
        let roundedStart = Date(timeIntervalSinceReferenceDate:
            (start.timeIntervalSinceReferenceDate / granularity).rounded(.up) * granularity)
        let roundedEnd = Date(timeIntervalSinceReferenceDate:
            (end.timeIntervalSinceReferenceDate / granularity).rounded(.down) * granularity)
        guard roundedEnd.timeIntervalSince(roundedStart) >= request.duration else { return }
        slots.append(DateInterval(start: roundedStart, end: roundedEnd))
    }

    private static func time(_ minutes: Int, on day: Date, calendar: Calendar) -> Date {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
            ?? day.addingTimeInterval(TimeInterval(minutes * 60))
    }
}
