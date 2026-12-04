#if BANANA_MODULE_PODCASTS
import Foundation
import CoreLocation

struct ListenRoutePoint: Codable, Hashable, Sendable {
    var lat: Double
    var lon: Double
    var date: Date

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

struct ListenEvent: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var date: Date = .distantPast
    var endedAt: Date?
    var podcastID: UUID?
    var episodeID: String?
    var podcastTitle: String = ""
    var episodeTitle: String = ""
    var artworkURL: URL?
    var lat: Double?
    var lon: Double?
    var place: String?
    var route: [ListenRoutePoint] = []
    var routePointCount: Int = 0

    var coordinate: CLLocationCoordinate2D? {
        if let first = route.first { return first.coordinate }
        guard let lat, let lon else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var duration: TimeInterval {
        max(0, (endedAt ?? date).timeIntervalSince(date))
    }
}

extension ListenEvent {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? .distantPast
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        podcastID = try c.decodeIfPresent(UUID.self, forKey: .podcastID)
        episodeID = try c.decodeIfPresent(String.self, forKey: .episodeID)
        podcastTitle = try c.decodeIfPresent(String.self, forKey: .podcastTitle) ?? ""
        episodeTitle = try c.decodeIfPresent(String.self, forKey: .episodeTitle) ?? ""
        artworkURL = try c.decodeIfPresent(URL.self, forKey: .artworkURL)
        lat = try c.decodeIfPresent(Double.self, forKey: .lat)
        lon = try c.decodeIfPresent(Double.self, forKey: .lon)
        place = try c.decodeIfPresent(String.self, forKey: .place)
        route = try c.decodeIfPresent([ListenRoutePoint].self, forKey: .route) ?? []
        routePointCount = try c.decodeIfPresent(Int.self, forKey: .routePointCount) ?? route.count
    }
}
#endif
