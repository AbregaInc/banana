import SwiftUI

@MainActor
enum TripZoneForGrid {
    static func zone(first: Date?, last: Date?, legs: [SmartScheduleStore.FlightLeg]) -> TimeZone? {
        guard TripTimeZone.isEnabled, let first, let last,
              let end = Calendar.current.date(byAdding: .day, value: 1, to: last) else { return nil }
        let flights = legs.compactMap { leg -> TripTimeZone.Flight? in
            guard let airport = AirportTable.lookup(leg.destCode) else { return nil }
            return TripTimeZone.Flight(departs: leg.flightStart, arrives: leg.arriveAt, zone: airport.timeZone)
        }
        return TripTimeZone.secondaryZone(visible: DateInterval(start: first, end: end), flights: flights,
                                          home: TripTimeZone.home, current: .current)
    }
}

struct TripZoneNames: View {
    let secondary: TimeZone
    let date: Date

    static func city(_ zone: TimeZone) -> String {
        zone.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") }
            ?? zone.identifier
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(Self.city(.current)).foregroundStyle(.secondary)
            Text(Self.city(secondary)).foregroundStyle(DS.Palette.quietText)
        }
        .font(DS.Typeface.small(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hours in \(TimeZone.current.identifier) and \(secondary.identifier)")
        .accessibilityIdentifier("plan.tripZones")
    }
}
