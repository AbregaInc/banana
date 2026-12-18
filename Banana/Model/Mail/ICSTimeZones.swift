#if !BANANA_PUBLIC
import Foundation

struct ICSZoneRules: Equatable, Sendable {
    struct Rule: Equatable, Sendable {
        var month: Int
        var weekday: Int?
        var ordinal: Int?
        var monthDays: [Int]
        var until: Date?
    }

    struct Observance: Equatable, Sendable {
        var start: Date
        var from: Int
        var to: Int
        var rule: Rule?
        var dates: [Date]
    }

    var observances: [Observance]

    static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func definitions(in lines: [Substring]) -> [String: ICSZoneRules] {
        var zones: [String: ICSZoneRules] = [:]
        var components: [String] = []
        var zoneID: String?
        var observances: [Observance] = []
        var broken = false
        var fields: [String: ICSContentLine] = [:]
        var dates: [ICSContentLine] = []
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            let upper = line.uppercased()
            if upper.hasPrefix("BEGIN:") {
                let name = String(upper.dropFirst(6))
                components.append(name)
                if name == "VTIMEZONE" { zoneID = nil; observances = []; broken = false }
                if name == "STANDARD" || name == "DAYLIGHT" { fields = [:]; dates = [] }
                continue
            }
            if upper.hasPrefix("END:") {
                let name = String(upper.dropFirst(4))
                if components.contains("VTIMEZONE"), name == "STANDARD" || name == "DAYLIGHT" {
                    if let observance = Observance(fields, dates: dates) { observances.append(observance) } else { broken = true }
                }
                if name == "VTIMEZONE", let zoneID, !broken, !observances.isEmpty {
                    zones[zoneID] = ICSZoneRules(observances: observances)
                }
                _ = components.popLast()
                continue
            }
            guard components.contains("VTIMEZONE"), let content = ICSContentLine(line) else { continue }
            if components.last == "VTIMEZONE", content.name == "TZID" {
                zoneID = content.value.trimmingCharacters(in: .whitespaces)
            } else if components.last == "STANDARD" || components.last == "DAYLIGHT" {
                if content.name == "RDATE" { dates.append(content) } else if fields[content.name] == nil { fields[content.name] = content }
            }
        }
        return zones
    }

    func instant(wall: Date) -> Date? {
        let year = Self.utcCalendar.component(.year, from: wall)
        var best: (moment: Date, offset: Int)?
        for observance in observances {
            for onset in observance.onsets(years: (year - 1)...year) {
                let moment = onset.addingTimeInterval(-Double(observance.from))
                guard wall.addingTimeInterval(-Double(max(observance.from, observance.to))) >= moment else { continue }
                if best == nil || moment > best!.moment { best = (moment, observance.to) }
            }
        }
        guard let offset = best?.offset ?? observances.min(by: { $0.start < $1.start })?.from else { return nil }
        return wall.addingTimeInterval(-Double(offset))
    }

    func offset(at instant: Date) -> Int? {
        let year = Self.utcCalendar.component(.year, from: instant)
        var best: (onset: Date, offset: Int)?
        for observance in observances {
            for onset in observance.onsets(years: (year - 1)...year) {
                let moment = onset.addingTimeInterval(-Double(observance.from))
                if moment <= instant, best == nil || moment > best!.onset { best = (moment, observance.to) }
            }
        }
        return best?.offset ?? observances.min(by: { $0.start < $1.start })?.from
    }

    func equivalentIdentifier(near date: Date) -> String? {
        let year = Self.utcCalendar.component(.year, from: date)
        let years = year...(year + 1)
        var samples = [date]
        for observance in observances {
            for onset in observance.onsets(years: years) where years.contains(Self.utcCalendar.component(.year, from: onset)) {
                let moment = onset.addingTimeInterval(-Double(observance.from))
                samples += [moment.addingTimeInterval(-3_600), moment.addingTimeInterval(3_600)]
            }
        }
        for sampleYear in year...(year + 1) {
            for month in 1...12 {
                if let middle = Self.utcCalendar.date(from: DateComponents(year: sampleYear, month: month, day: 15, hour: 12)) {
                    samples.append(middle)
                }
            }
        }
        let expected = samples.compactMap(offset(at:))
        guard expected.count == samples.count else { return nil }
        let preferred = TimeZone.abbreviationDictionary.sorted { $0.key < $1.key }.map(\.value) + [TimeZone.current.identifier]
        var tried = Set<String>()
        for identifier in preferred + TimeZone.knownTimeZoneIdentifiers.sorted() where tried.insert(identifier).inserted {
            guard let zone = TimeZone(identifier: identifier) else { continue }
            if zip(samples, expected).allSatisfy({ zone.secondsFromGMT(for: $0) == $1 }) { return identifier }
        }
        return nil
    }
}

extension ICSZoneRules.Observance {
    init?(_ fields: [String: ICSContentLine], dates: [ICSContentLine]) {
        guard let startValue = fields["DTSTART"]?.value, let start = ICSTime.wall(startValue),
              let from = fields["TZOFFSETFROM"].flatMap({ ICSTime.offset($0.value) }),
              let to = fields["TZOFFSETTO"].flatMap({ ICSTime.offset($0.value) }) else { return nil }
        self.start = start
        self.from = from
        self.to = to
        self.dates = dates.flatMap { $0.value.split(separator: ",").compactMap { ICSTime.wall(String($0)) } }
        if let rule = fields["RRULE"] {
            guard let parsed = ICSZoneRules.Rule(rule.value, start: start) else { return nil }
            self.rule = parsed
        } else {
            self.rule = nil
        }
    }

    func onsets(years: ClosedRange<Int>) -> [Date] {
        var result = [start] + dates
        guard let rule else { return result }
        let calendar = ICSZoneRules.utcCalendar
        let time = calendar.dateComponents([.hour, .minute, .second], from: start)
        let first = calendar.component(.year, from: start)
        for year in years where year >= first {
            guard let day = rule.day(year: year),
                  let onset = calendar.date(from: DateComponents(year: year, month: rule.month, day: day, hour: time.hour,
                                                                 minute: time.minute, second: time.second)),
                  onset > start else { continue }
            if let until = rule.until, onset.addingTimeInterval(-Double(from)) > until { continue }
            result.append(onset)
        }
        return result
    }
}

extension ICSZoneRules.Rule {
    private static let weekdays = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]

    init?(_ text: String, start: Date) {
        var parts: [String: String] = [:]
        for field in text.split(separator: ";") {
            let pair = field.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { return nil }
            parts[pair[0].trimmingCharacters(in: .whitespaces).uppercased()] = pair[1].trimmingCharacters(in: .whitespaces).uppercased()
        }
        let calendar = ICSZoneRules.utcCalendar
        guard parts["FREQ"] == "YEARLY", (parts["INTERVAL"] ?? "1") == "1", parts["COUNT"] == nil,
              parts.keys.allSatisfy({ ["FREQ", "INTERVAL", "BYMONTH", "BYDAY", "BYMONTHDAY", "UNTIL", "WKST"].contains($0) }) else {
            return nil
        }
        if let months = parts["BYMONTH"] {
            guard let month = Int(months), (1...12).contains(month) else { return nil }
            self.month = month
        } else {
            month = calendar.component(.month, from: start)
        }
        if let byDay = parts["BYDAY"] {
            guard !byDay.contains(","), let weekday = Self.weekdays[String(byDay.suffix(2))] else { return nil }
            self.weekday = weekday
            let count = byDay.dropLast(2)
            if count.isEmpty { ordinal = nil } else {
                guard let ordinal = Int(count), ordinal != 0, (-5...5).contains(ordinal) else { return nil }
                self.ordinal = ordinal
            }
        } else {
            weekday = nil
            ordinal = nil
        }
        if let days = parts["BYMONTHDAY"] {
            let values = days.split(separator: ",").compactMap { Int($0) }
            guard !values.isEmpty, values.allSatisfy({ (1...31).contains(abs($0)) }) else { return nil }
            monthDays = values
        } else {
            monthDays = weekday == nil ? [calendar.component(.day, from: start)] : []
        }
        if let until = parts["UNTIL"] {
            let text = until.hasSuffix("Z") ? String(until.dropLast()) : until
            guard let date = ICSTime.wall(text.count == 8 ? text + "T235959" : text) else { return nil }
            self.until = date
        } else {
            until = nil
        }
    }

    func day(year: Int) -> Int? {
        let calendar = ICSZoneRules.utcCalendar
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let length = calendar.range(of: .day, in: .month, for: first)?.count else { return nil }
        let days = monthDays.isEmpty ? Array(1...length)
            : monthDays.map { $0 > 0 ? $0 : length + 1 + $0 }.filter { (1...length).contains($0) }.sorted()
        guard let weekday else { return days.first }
        let firstWeekday = calendar.component(.weekday, from: first)
        let matching = days.filter { (firstWeekday + $0 - 1 - 1) % 7 + 1 == weekday }
        guard let ordinal else { return matching.first }
        let index = ordinal > 0 ? ordinal - 1 : matching.count + ordinal
        return matching.indices.contains(index) ? matching[index] : nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

struct ICSTime: Equatable, Sendable {
    var date: Date
    var day: String?
    var known: Bool
    var zone: String?
    var tzid: String?

    static func resolve(_ line: ICSContentLine, zones: [String: ICSZoneRules], naming: Bool = false,
                        device: TimeZone = .current) -> ICSTime? {
        let value = line.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let explicit = line.parameters["VALUE"]?.uppercased()
        if explicit == "DATE" || (explicit == nil && value.count == 8) {
            guard value.count == 8, value.allSatisfy(\.isASCIIDigit), let wall = wall(value + "T000000") else { return nil }
            return ICSTime(date: local(wall, in: device), day: value, known: true, zone: nil, tzid: nil)
        }
        if value.hasSuffix("Z") {
            guard let date = wall(String(value.dropLast())) else { return nil }
            return ICSTime(date: date, day: nil, known: true, zone: "UTC", tzid: nil)
        }
        guard let wall = wall(value) else { return nil }
        guard let tzid = line.parameters["TZID"]?.trimmingCharacters(in: .whitespaces), !tzid.isEmpty else {
            return ICSTime(date: local(wall, in: device), day: nil, known: false, zone: nil, tzid: nil)
        }
        if let named = namedZone(tzid) {
            return ICSTime(date: local(wall, in: named), day: nil, known: true, zone: named.identifier, tzid: tzid)
        }
        if let rules = zones[tzid], let date = rules.instant(wall: wall) {
            return ICSTime(date: date, day: nil, known: true, zone: naming ? rules.equivalentIdentifier(near: date) : nil, tzid: tzid)
        }
        if let mapped = aliases[tzid.uppercased()].flatMap(TimeZone.init(identifier:)) ?? TimeZone(abbreviation: tzid) {
            return ICSTime(date: local(wall, in: mapped), day: nil, known: true, zone: mapped.identifier, tzid: tzid)
        }
        return ICSTime(date: local(wall, in: device), day: nil, known: false, zone: nil, tzid: tzid)
    }

    static func namedZone(_ tzid: String) -> TimeZone? {
        let pieces = tzid.split(separator: "/", omittingEmptySubsequences: true)
        for start in pieces.indices {
            let name = pieces[start...].joined(separator: "/")
            guard name.contains("/") || TimeZone.knownTimeZoneIdentifiers.contains(name) else { continue }
            if let zone = TimeZone(identifier: name) { return zone }
        }
        return nil
    }

    static func wall(_ text: String) -> Date? {
        let digits = text.replacingOccurrences(of: "T", with: "")
        guard digits.count == 14, digits.allSatisfy(\.isASCIIDigit), text.count == 15,
              text[text.index(text.startIndex, offsetBy: 8)] == "T" else { return nil }
        func number(_ from: Int, _ length: Int) -> Int {
            Int(digits[digits.index(digits.startIndex, offsetBy: from)..<digits.index(digits.startIndex, offsetBy: from + length)])!
        }
        let parts = DateComponents(year: number(0, 4), month: number(4, 2), day: number(6, 2),
                                   hour: number(8, 2), minute: number(10, 2), second: number(12, 2))
        guard (1...12).contains(parts.month!), (1...31).contains(parts.day!), parts.hour! < 24, parts.minute! < 60,
              parts.second! < 61 else { return nil }
        return ICSZoneRules.utcCalendar.date(from: parts)
    }

    static func offset(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard let sign = value.first, sign == "+" || sign == "-" else { return nil }
        let digits = value.dropFirst()
        guard digits.count == 4 || digits.count == 6, digits.allSatisfy(\.isASCIIDigit) else { return nil }
        let numbers = stride(from: 0, to: digits.count, by: 2).map {
            Int(digits[digits.index(digits.startIndex, offsetBy: $0)..<digits.index(digits.startIndex, offsetBy: $0 + 2)])!
        }
        let seconds = numbers[0] * 3_600 + numbers[1] * 60 + (numbers.count > 2 ? numbers[2] : 0)
        return sign == "-" ? -seconds : seconds
    }

    private static func local(_ wall: Date, in zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = ICSZoneRules.utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: wall)
        return calendar.date(from: parts) ?? wall
    }

    private static let aliases: [String: String] = [
        "UTC": "UTC",
        "GMT STANDARD TIME": "Europe/London",
        "W. EUROPE STANDARD TIME": "Europe/Berlin",
        "CENTRAL EUROPE STANDARD TIME": "Europe/Budapest",
        "ISRAEL STANDARD TIME": "Asia/Jerusalem",
        "EASTERN STANDARD TIME": "America/New_York",
        "US EASTERN STANDARD TIME": "America/New_York",
        "CENTRAL STANDARD TIME": "America/Chicago",
        "MOUNTAIN STANDARD TIME": "America/Denver",
        "PACIFIC STANDARD TIME": "America/Los_Angeles",
        "ALASKAN STANDARD TIME": "America/Anchorage",
        "HAWAIIAN STANDARD TIME": "Pacific/Honolulu",
        "INDIA STANDARD TIME": "Asia/Kolkata",
        "TOKYO STANDARD TIME": "Asia/Tokyo",
        "AUS EASTERN STANDARD TIME": "Australia/Sydney",
    ]
}
#endif
