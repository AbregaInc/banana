import Foundation

enum CalendarNowLine {
    static func segments(width: CGFloat, at y: CGFloat, avoiding frames: [CGRect]) -> [Range<CGFloat>] {
        guard width > 0 else { return [] }
        let occupied = frames.filter { $0.minY - 1 <= y && $0.maxY + 1 >= y && $0.maxX > 0 && $0.minX < width }
            .sorted { $0.minX < $1.minX }
        var start: CGFloat = 0
        var segments: [Range<CGFloat>] = []
        for frame in occupied {
            let end = min(width, frame.minX - 1)
            if start < end { segments.append(start..<end) }
            start = max(start, frame.maxX + 1)
        }
        if start < width { segments.append(start..<width) }
        return segments
    }

    static func minute(of date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }
}

struct CalendarHomeArrival: Hashable, Sendable {
    let time: String

    init?(eventStart: Date, departure: Date, arrival: Date?, now: Date,
          calendar: Calendar = .current, locale: Locale = .current) {
        guard let arrival, arrival > departure, arrival > now else { return nil }
        let clock = TimeRangeText.time(arrival, calendar: calendar, locale: locale)
        let zone = calendar.timeZone
        let arrivalOffset = zone.secondsFromGMT(for: arrival)
        let offsetChanges = zone.secondsFromGMT(for: departure) != arrivalOffset || zone.secondsFromGMT(for: eventStart) != arrivalOffset
        let zoned = offsetChanges ? clock + " " + (zone.abbreviation(for: arrival) ?? zone.identifier) : clock
        if calendar.isDate(eventStart, inSameDayAs: arrival) {
            time = zoned
        } else {
            let day = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: zone)
                .month(.abbreviated).day()
            time = arrival.formatted(day) + " · " + zoned
        }
    }

    var spoken: String { "Home by \(time)" }
}

struct CalendarEventStatus: Equatable, Sendable {
    var completed = false
    var skipped = false
    var task = false
    var conflict = false
    var needsReply = false
    var tentative = false
    var free = false

    var settled: Bool { skipped || completed }

    func symbol(distinguish: Bool, fallback: String?) -> String? {
        if skipped { return "xmark.circle" }
        if completed { return "checkmark.circle.fill" }
        if task { return conflict ? "exclamationmark.circle" : "circle" }
        if conflict { return "exclamationmark.triangle" }
        if needsReply { return "envelope.badge" }
        if tentative { return "questionmark.circle" }
        if free && distinguish { return "circle.dashed" }
        return fallback
    }

    func symbols(besideTime: Bool, distinguish: Bool, fallback: String?) -> (title: String?, time: String?) {
        let mark = symbol(distinguish: distinguish, fallback: fallback)
        if conflict && !task && !settled {
            return besideTime ? (nil, mark) : ("exclamationmark", nil)
        }
        return (mark, nil)
    }

    func descriptions(overdue: Bool) -> [String] {
        var parts: [String] = []
        if conflict { parts.append("Time conflict") }
        if skipped { parts.append("Skipped") }
        else if completed { parts.append("Completed") }
        else if task { parts.append("Incomplete") }
        if overdue { parts.append("Overdue") }
        if free { parts.append("Free") }
        if tentative { parts.append("Tentative") }
        if needsReply { parts.append("Reply needed") }
        return parts
    }
}

enum CalendarEmphasis: Equatable, Hashable, Sendable {
    case quieter, usual, current, attention

    func textOpacity(selected: Bool, increasedContrast: Bool) -> Double {
        if increasedContrast || selected { return 1 }
        switch self {
        case .attention, .current: return 1
        case .usual: return 0.94
        case .quieter: return 0.85
        }
    }

    static func resolve(now: Date, start: Date, end: Date, settled: Bool, needsReply: Bool,
                        unsettled: Bool, conflict: Bool) -> Self {
        if unsettled || needsReply || conflict { return .attention }
        if settled || end <= now { return .quieter }
        return start <= now ? .current : .usual
    }
}

enum CalendarConflict {
    static func identifiers<S: Sequence>(inStartOrder intervals: S) -> Set<String> where S.Element == (String, DateInterval) {
        var result: Set<String> = []
        var latest: (String, Date)?
        for (id, span) in intervals where span.duration > 0 {
            if let (previous, end) = latest, span.start < end, id != previous {
                result.insert(previous)
                result.insert(id)
            }
            if span.end > (latest?.1 ?? .distantPast) { latest = (id, span.end) }
        }
        return result
    }
}
