import Foundation

enum TripTimeZone {
    struct Flight: Equatable {
        let departs: Date
        let arrives: Date
        let zone: TimeZone
    }

    struct Stay: Equatable {
        let interval: DateInterval
        let zone: TimeZone
    }

    static let openEndedStay: TimeInterval = 14 * 86_400

    static func stays(flights: [Flight], home: TimeZone) -> [Stay] {
        let ordered = flights.sorted { $0.departs < $1.departs }
        var result: [Stay] = []
        for (index, flight) in ordered.enumerated() {
            let leaves = index + 1 < ordered.count ? ordered[index + 1].departs
                                                   : flight.arrives.addingTimeInterval(openEndedStay)
            guard leaves > flight.arrives,
                  !sameClock(flight.zone, home, during: DateInterval(start: flight.arrives, end: leaves)) else { continue }
            result.append(Stay(interval: DateInterval(start: flight.arrives, end: leaves), zone: flight.zone))
        }
        return result
    }

    static func secondaryZone(visible: DateInterval, flights: [Flight], home: TimeZone,
                              current: TimeZone) -> TimeZone? {
        if !sameClock(current, home, during: visible) { return home }
        var overlapByZone: [String: (zone: TimeZone, seconds: TimeInterval)] = [:]
        for stay in stays(flights: flights, home: home) {
            guard let overlap = stay.interval.intersection(with: visible), overlap.duration > 0 else { continue }
            guard !sameClock(stay.zone, current, during: overlap) else { continue }
            overlapByZone[stay.zone.identifier, default: (stay.zone, 0)].seconds += overlap.duration
        }
        return overlapByZone.values.max { $0.seconds < $1.seconds }?.zone
    }

    static func label(forHour hour: Int, on day: Date, primary: Calendar, zone: TimeZone,
                      locale: Locale = .current) -> String {
        let instant = primary.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: zone).hour()
        var other = Calendar(identifier: .gregorian)
        other.timeZone = zone
        if other.component(.minute, from: instant) != 0 { style = style.minute() }
        return instant.formatted(style)
    }

    static func shortName(_ zone: TimeZone, at date: Date) -> String {
        if let abbreviation = zone.abbreviation(for: date), !abbreviation.hasPrefix("GMT") {
            return abbreviation
        }
        return zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") }
            ?? zone.identifier
    }

    static func displayName(_ zone: TimeZone, at date: Date = Date(), locale: Locale = .current) -> String {
        let components = zone.identifier.split(separator: "/")
        if components.count >= 2, components[0] != "Etc", let rawCity = components.last {
            let city = rawCity.replacingOccurrences(of: "_", with: " ")
            if let abbreviation = zone.abbreviation(for: date), !abbreviation.hasPrefix("GMT"), abbreviation != city {
                return "\(city) (\(abbreviation))"
            }
            return city
        }
        return zone.localizedName(for: .generic, locale: locale)
            ?? zone.localizedName(for: .standard, locale: locale)
            ?? zone.abbreviation(for: date)
            ?? zone.identifier.replacingOccurrences(of: "_", with: " ")
    }

    static let homeKey = "tripTimeZoneHome"
    static let enabledKey = "tripTimeZoneEnabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var home: TimeZone {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: homeKey), let zone = TimeZone(identifier: id) { return zone }
        defaults.set(TimeZone.current.identifier, forKey: homeKey)
        return .current
    }

    static func sameClock(_ a: TimeZone, _ b: TimeZone, during interval: DateInterval) -> Bool {
        guard sameClock(a, b, at: interval.start),
              sameClock(a, b, at: max(interval.start, interval.end.addingTimeInterval(-1))) else { return false }
        for zone in [a, b] {
            var cursor = interval.start
            while let transition = zone.nextDaylightSavingTimeTransition(after: cursor), transition < interval.end {
                guard sameClock(a, b, at: transition) else { return false }
                cursor = transition.addingTimeInterval(1)
            }
        }
        return true
    }

    static func sameClock(_ a: TimeZone, _ b: TimeZone, at date: Date) -> Bool {
        a.secondsFromGMT(for: date) == b.secondsFromGMT(for: date)
    }
}
