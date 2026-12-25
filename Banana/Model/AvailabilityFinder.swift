import Foundation

struct AvailabilityRequest: Equatable {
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

    static func text(for slots: [DateInterval], request: AvailabilityRequest,
                     timeZone: TimeZone, locale: Locale = .current) -> String {
        guard !slots.isEmpty else { return "I don't have any open time in the days you asked about." }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let dayFormat = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: timeZone)
            .weekday(.abbreviated).month(.abbreviated).day()
        let zone = timeZone.abbreviation(for: slots[0].start) ?? timeZone.identifier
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
            dayParts.append(TimeRangeText.compact(slot.start, slot.end, calendar: calendar, locale: locale))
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
