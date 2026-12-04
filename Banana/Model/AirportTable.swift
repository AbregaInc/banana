import Foundation
import CoreLocation

struct Airport: Hashable, Sendable {
    enum Size: String, Sendable { case large = "L", medium = "M", small = "S" }

    let code: String
    let latitude: Double
    let longitude: Double
    let tzIdentifier: String
    let city: String
    let country: String
    var size: Size = .large
    var scheduled = true

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var timeZone: TimeZone { TimeZone(identifier: tzIdentifier) ?? .current }
}

enum AirportTable {
    static func lookup(_ code: String) -> Airport? { all[code.uppercased()] }

    static func nearest(to coord: CLLocationCoordinate2D) -> (airport: Airport, distanceKm: Double)? {
        var best: (Airport, Double)?
        for a in served {
            if let found = best, abs(a.latitude - coord.latitude) * 111 > found.1 { continue }
            let d = haversineKm(coord.latitude, coord.longitude, a.latitude, a.longitude)
            if best == nil || d < best!.1 { best = (a, d) }
        }
        return best.map { (airport: $0.0, distanceKm: $0.1) }
    }

    private static let served: [Airport] = all.values.filter(\.scheduled)

    static func haversineKm(_ aLat: Double, _ aLon: Double, _ bLat: Double, _ bLon: Double) -> Double {
        let R = 6371.0
        let dLat = (bLat - aLat) * .pi / 180, dLon = (bLon - aLon) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(aLat * .pi / 180) * cos(bLat * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * R * asin(min(1, sqrt(h)))
    }

    static let all: [String: Airport] = load(from: resourceBundle)

    private static var resourceBundle: Bundle {
        if Bundle.main.url(forResource: "Airports", withExtension: "tsv") != nil { return .main }
        return Bundle.allBundles.first { $0.url(forResource: "Airports", withExtension: "tsv") != nil } ?? .main
    }

    static func load(from bundle: Bundle) -> [String: Airport] {
        guard let url = bundle.url(forResource: "Airports", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        return parse(text)
    }

    static func parse(_ text: String) -> [String: Airport] {
        var table: [String: Airport] = [:]
        table.reserveCapacity(6_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 8, fields[0].count == 3,
                  let latitude = Double(fields[1]), let longitude = Double(fields[2]),
                  let size = Airport.Size(rawValue: String(fields[6])) else { continue }
            let code = String(fields[0])
            table[code] = Airport(code: code, latitude: latitude, longitude: longitude,
                                  tzIdentifier: String(fields[3]), city: String(fields[4]),
                                  country: String(fields[5]), size: size, scheduled: fields[7] == "1")
        }
        return table
    }
}
