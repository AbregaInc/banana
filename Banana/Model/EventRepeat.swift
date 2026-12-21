import Foundation

struct EventRepeat: Hashable {
    enum Frequency: String, CaseIterable, Identifiable {
        case daily = "DAILY", weekly = "WEEKLY", monthly = "MONTHLY", yearly = "YEARLY"
        var id: String { rawValue }

        var unit: String {
            switch self {
            case .daily: return "day"
            case .weekly: return "week"
            case .monthly: return "month"
            case .yearly: return "year"
            }
        }
    }

    enum Weekday: Int, CaseIterable, Comparable, Identifiable {
        case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday
        var id: Int { rawValue }

        var code: String { ["SU", "MO", "TU", "WE", "TH", "FR", "SA"][rawValue - 1] }

        init?(code: String) {
            guard let index = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"].firstIndex(of: code.uppercased()) else {
                return nil
            }
            self.init(rawValue: index + 1)
        }

        init(of date: Date, calendar: Calendar) {
            self = Weekday(rawValue: calendar.component(.weekday, from: date)) ?? .monday
        }

        static func < (lhs: Weekday, rhs: Weekday) -> Bool { lhs.rawValue < rhs.rawValue }

        static let workdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]

        static func ordered(for calendar: Calendar) -> [Weekday] {
            let first = calendar.firstWeekday
            return (0..<7).compactMap { Weekday(rawValue: (first - 1 + $0) % 7 + 1) }
        }

        static func ruleOrder(_ days: Set<Weekday>) -> [Weekday] {
            days.sorted { ($0.rawValue + 5) % 7 < ($1.rawValue + 5) % 7 }
        }
    }

    enum MonthlyMode: Hashable {
        case dayOfMonth(Int)
        case weekdayOrdinal(ordinal: Int, weekday: Weekday)
    }

    enum End: Hashable {
        case never
        case onDate(Date)
        case afterCount(Int)
    }

    var frequency: Frequency
    var interval: Int = 1
    var weekdays: Set<Weekday> = []
    var monthly: MonthlyMode? = nil
    var end: End = .never
}

enum EventRecurrence: Hashable {
    case none
    case rule(EventRepeat)
    case unsupported([String])

    var repeatValue: EventRepeat? {
        if case .rule(let value) = self { return value }
        return nil
    }

    var repeats: Bool { self != .none }
}

enum EventRepeatPreset: String, CaseIterable, Identifiable {
    case never, daily, weekdays, weekly, monthly, yearly, custom
    var id: String { rawValue }
}

extension EventRepeat {
    static func preset(_ preset: EventRepeatPreset, start: Date, calendar: Calendar = .current) -> EventRecurrence {
        switch preset {
        case .never: return .none
        case .daily: return .rule(EventRepeat(frequency: .daily))
        case .weekdays: return .rule(EventRepeat(frequency: .weekly, weekdays: Weekday.workdays))
        case .weekly: return .rule(EventRepeat(frequency: .weekly, weekdays: [Weekday(of: start, calendar: calendar)]))
        case .monthly: return .rule(EventRepeat(frequency: .monthly))
        case .yearly: return .rule(EventRepeat(frequency: .yearly))
        case .custom: return .rule(EventRepeat(frequency: .weekly, weekdays: [Weekday(of: start, calendar: calendar)]))
        }
    }

    static func preset(of recurrence: EventRecurrence) -> EventRepeatPreset {
        switch recurrence {
        case .none: return .never
        case .unsupported: return .custom
        case .rule(let value):
            guard value.interval == 1 else { return .custom }
            switch value.frequency {
            case .daily: return .daily
            case .weekly: return value.weekdays == Weekday.workdays ? .weekdays : .weekly
            case .monthly:
                if case .weekdayOrdinal = value.monthly { return .custom }
                return .monthly
            case .yearly: return .yearly
            }
        }
    }

    func rule(isAllDay: Bool, calendar: Calendar = .current) -> String {
        var parts = ["FREQ=\(frequency.rawValue)"]
        if interval > 1 { parts.append("INTERVAL=\(interval)") }
        switch frequency {
        case .weekly:
            if !weekdays.isEmpty {
                parts.append("BYDAY=" + Weekday.ruleOrder(weekdays).map(\.code).joined(separator: ","))
            }
        case .monthly:
            switch monthly {
            case .dayOfMonth(let day): parts.append("BYMONTHDAY=\(day)")
            case .weekdayOrdinal(let ordinal, let weekday): parts.append("BYDAY=\(ordinal)\(weekday.code)")
            case nil: break
            }
        case .daily, .yearly:
            break
        }
        switch end {
        case .never: break
        case .afterCount(let count): parts.append("COUNT=\(max(1, count))")
        case .onDate(let lastDay):
            if isAllDay {
                parts.append("UNTIL=" + Self.dateFormatter(calendar).string(from: lastDay))
            } else {
                let lastInstant = RecurrenceEndDate.lastIncludedInstant(lastDayIncluded: lastDay, calendar: calendar)
                parts.append("UNTIL=" + Self.utcFormatter.string(from: lastInstant))
            }
        }
        return "RRULE:" + parts.joined(separator: ";")
    }

    func alignedStart(_ start: Date, calendar: Calendar = .current) -> Date? {
        guard frequency == .weekly, !weekdays.isEmpty,
              !weekdays.contains(Weekday(of: start, calendar: calendar)) else { return nil }
        for offset in 1...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
            if weekdays.contains(Weekday(of: day, calendar: calendar)) { return day }
        }
        return nil
    }
}

extension EventRepeat {
    static func parse(_ lines: [String], start: Date, calendar: Calendar = .current) -> EventRecurrence {
        let rules = lines.filter { $0.uppercased().hasPrefix("RRULE:") }
        guard !rules.isEmpty else { return .none }
        guard rules.count == 1 else { return .unsupported(lines) }
        var fields: [String: String] = [:]
        for part in rules[0].dropFirst("RRULE:".count).split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { return .unsupported(lines) }
            fields[pair[0].uppercased()] = pair[1].uppercased()
        }
        let known: Set<String> = ["FREQ", "INTERVAL", "BYDAY", "BYMONTHDAY", "BYMONTH", "COUNT", "UNTIL", "WKST"]
        guard Set(fields.keys).isSubset(of: known),
              let frequency = fields["FREQ"].flatMap(Frequency.init(rawValue:)) else { return .unsupported(lines) }

        var value = EventRepeat(frequency: frequency)
        if let interval = fields["INTERVAL"] {
            guard let number = Int(interval), number >= 1 else { return .unsupported(lines) }
            value.interval = number
        }
        let byDay = fields["BYDAY"].map { $0.split(separator: ",").map(String.init) }

        switch frequency {
        case .daily:
            guard fields["BYMONTHDAY"] == nil, fields["BYMONTH"] == nil else { return .unsupported(lines) }
            if let byDay {
                guard value.interval == 1, let days = plainWeekdays(byDay) else { return .unsupported(lines) }
                value.frequency = .weekly
                value.weekdays = days
            }
        case .weekly:
            guard fields["BYMONTHDAY"] == nil, fields["BYMONTH"] == nil else { return .unsupported(lines) }
            if let byDay {
                guard let days = plainWeekdays(byDay) else { return .unsupported(lines) }
                value.weekdays = days
            } else {
                value.weekdays = [Weekday(of: start, calendar: calendar)]
            }
        case .monthly:
            guard fields["BYMONTH"] == nil else { return .unsupported(lines) }
            if let monthDay = fields["BYMONTHDAY"] {
                guard byDay == nil, let day = Int(monthDay), (1...31).contains(day) else { return .unsupported(lines) }
                value.monthly = .dayOfMonth(day)
            } else if let byDay {
                guard byDay.count == 1, let ordinal = ordinalWeekday(byDay[0]) else { return .unsupported(lines) }
                value.monthly = .weekdayOrdinal(ordinal: ordinal.0, weekday: ordinal.1)
            }
        case .yearly:
            guard byDay == nil else { return .unsupported(lines) }
            if let month = fields["BYMONTH"], Int(month) != calendar.component(.month, from: start) {
                return .unsupported(lines)
            }
            if let day = fields["BYMONTHDAY"], Int(day) != calendar.component(.day, from: start) {
                return .unsupported(lines)
            }
        }

        if let count = fields["COUNT"] {
            guard fields["UNTIL"] == nil, let number = Int(count), number >= 1 else { return .unsupported(lines) }
            value.end = .afterCount(number)
        } else if let until = fields["UNTIL"] {
            guard let lastDay = lastDay(fromUntil: until, calendar: calendar) else { return .unsupported(lines) }
            value.end = .onDate(lastDay)
        }
        return .rule(value)
    }

    static func replacingRule(in lines: [String], with rule: String) -> [String] {
        [rule] + lines.filter { !$0.uppercased().hasPrefix("RRULE:") }
    }

    private static func plainWeekdays(_ codes: [String]) -> Set<Weekday>? {
        let days = codes.compactMap(Weekday.init(code:))
        return days.count == codes.count && !days.isEmpty ? Set(days) : nil
    }

    private static func ordinalWeekday(_ code: String) -> (Int, Weekday)? {
        guard code.count >= 3, let weekday = Weekday(code: String(code.suffix(2))),
              let ordinal = Int(code.dropLast(2)), ordinal != 0, (-5...5).contains(ordinal) else { return nil }
        return (ordinal, weekday)
    }

    private static func lastDay(fromUntil value: String, calendar: Calendar) -> Date? {
        if value.count == 8 { return dateFormatter(calendar).date(from: value) }
        guard let instant = utcFormatter.date(from: value) else { return nil }
        return calendar.startOfDay(for: instant)
    }

    private static let utcFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static func dateFormatter(_ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }
}

extension EventRepeat {
    func summary(start: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var text = cadence(start: start, calendar: calendar, locale: locale)
        switch end {
        case .never: break
        case .afterCount(let count): text += count == 1 ? ", once" : ", \(count) times"
        case .onDate(let lastDay):
            let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar,
                                         timeZone: calendar.timeZone)
            text += ", until \(lastDay.formatted(style))"
        }
        return text
    }

    func cadence(start: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let every = interval == 1 ? "Every \(frequency.unit)" : "Every \(interval) \(frequency.unit)s"
        switch frequency {
        case .daily:
            return every
        case .weekly:
            if interval == 1, weekdays == Weekday.workdays { return "Every weekday" }
            var symbols = calendar
            symbols.locale = locale
            let names = Weekday.ordered(for: calendar).filter(weekdays.contains)
                .map { symbols.shortWeekdaySymbols[$0.rawValue - 1] }
            guard !names.isEmpty else { return every }
            return "\(every) on \(Self.list(names, locale: locale))"
        case .monthly:
            switch monthly ?? .dayOfMonth(calendar.component(.day, from: start)) {
            case .dayOfMonth(let day):
                return "\(every) on the \(Self.ordinalNumber(day, locale: locale))"
            case .weekdayOrdinal(let ordinal, let weekday):
                var symbols = calendar
                symbols.locale = locale
                let which = ordinal == -1 ? "last" : ["first", "second", "third", "fourth", "fifth"][min(max(ordinal, 1), 5) - 1]
                return "\(every) on the \(which) \(symbols.weekdaySymbols[weekday.rawValue - 1])"
            }
        case .yearly:
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            return "\(every) on \(start.formatted(style))"
        }
    }

    private static func list(_ items: [String], locale: Locale) -> String {
        let formatter = ListFormatter()
        formatter.locale = locale
        return formatter.string(from: items) ?? items.joined(separator: ", ")
    }

    private static func ordinalNumber(_ value: Int, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

extension EventRecurrence {
    func detailLine(start: Date, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        switch self {
        case .none: return nil
        case .unsupported: return "Repeats on a custom rule from Google Calendar"
        case .rule(let value):
            let summary = value.summary(start: start, calendar: calendar, locale: locale)
            return "Repeats " + summary.prefix(1).lowercased() + summary.dropFirst()
        }
    }
}
