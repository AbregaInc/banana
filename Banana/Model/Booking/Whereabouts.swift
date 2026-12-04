import Foundation

struct Whereabouts: Codable, Equatable, Sendable {
    struct Stay: Codable, Equatable, Sendable {
        var from: Date
        var to: Date
        var zone: String
    }

    struct Flight: Codable, Equatable, Sendable {
        var departs: Date
        var arrives: Date
    }

    var current: String
    var home: String
    var stays: [Stay]
    var flights: [Flight]
    var updatedAt: Date

    func sameContent(as other: Whereabouts?) -> Bool {
        guard var other else { return false }
        other.updatedAt = updatedAt
        return other == self
    }
}

enum WhereaboutsBuilder {
    static let horizonDays = 92
    static let longestFlight: TimeInterval = 36 * 3600

    struct Event: Sendable {
        var title: String
        var location: String?
        var notes: String?
        var start: Date
        var end: Date
    }

    static func flights(from events: [Event]) -> [TripTimeZone.Flight] {
        var found: [(departs: Date, code: String, flight: TripTimeZone.Flight)] = []
        for event in events {
            guard event.end > event.start, event.end.timeIntervalSince(event.start) <= longestFlight,
                  let parsed = FlightParser.parse(title: event.title, location: event.location, notes: event.notes)
            else { continue }
            let code = parsed.destination.code
            if found.contains(where: { $0.code == code && abs($0.departs.timeIntervalSince(event.start)) < 120 }) { continue }
            found.append((event.start, code, TripTimeZone.Flight(departs: event.start, arrives: event.end,
                                                                 zone: parsed.destination.timeZone)))
        }
        return found.map(\.flight).sorted { $0.departs < $1.departs }
    }

    static func build(flights: [TripTimeZone.Flight], current: TimeZone, home: TimeZone, now: Date,
                      horizonDays: Int = horizonDays) -> Whereabouts {
        let from = now.addingTimeInterval(-86_400)
        let to = now.addingTimeInterval(TimeInterval(horizonDays) * 86_400)
        let kept = flights
            .filter { $0.arrives > $0.departs && $0.arrives > from && $0.departs < to }
            .sorted { $0.departs < $1.departs }
        let stays = TripTimeZone.stays(flights: kept, home: home).map {
            Whereabouts.Stay(from: $0.interval.start, to: $0.interval.end, zone: BookingType.deviceZone($0.zone))
        }
        return Whereabouts(current: BookingType.deviceZone(current), home: BookingType.deviceZone(home),
                           stays: stays, flights: kept.map { Whereabouts.Flight(departs: $0.departs, arrives: $0.arrives) },
                           updatedAt: now)
    }

    static func shouldPublish(_ next: Whereabouts, over published: Whereabouts?, heartbeat: TimeInterval = 86_400) -> Bool {
        guard let published, next.sameContent(as: published) else { return true }
        return next.updatedAt.timeIntervalSince(published.updatedAt) >= heartbeat
    }
}
