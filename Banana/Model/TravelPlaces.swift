import CoreLocation
import Foundation

struct SavedPlace: Codable, Equatable, Identifiable, Hashable {
    var query: String
    var name: String
    var address: String?
    var latitude: Double
    var longitude: Double
    var mode: TransitMode?

    var id: String { query }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init(query: String, name: String, address: String? = nil,
         latitude: Double, longitude: Double, mode: TransitMode? = nil) {
        self.query = Self.key(query)
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.mode = mode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query = try c.decode(String.self, forKey: .query)
        name = try c.decode(String.self, forKey: .name)
        address = try c.decodeIfPresent(String.self, forKey: .address)
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        mode = try? c.decodeIfPresent(TransitMode.self, forKey: .mode)
    }

    static func key(_ text: String) -> String {
        text.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .,;"))
    }
}

extension Array where Element == SavedPlace {
    func place(for locationText: String?) -> SavedPlace? {
        guard let locationText else { return nil }
        let key = SavedPlace.key(locationText)
        return first { $0.query == key }
    }

    mutating func remember(_ place: SavedPlace) {
        removeAll { $0.query == place.query }
        append(place)
    }
}

enum PlaceConfidence: String, Codable, Hashable {
    case exact
    case saved
    case address
    case guessed
}

enum PlaceQuery {
    static func looksLikeAddress(_ text: String) -> Bool {
        text.contains { $0.isNumber }
    }

    static func isStreetAddress(_ text: String) -> Bool {
        let patterns = [
            #"(^|[,\n])\s*\d+[A-Za-z]?(-\d+)?\s+[A-Za-z]"#,
            #"\b[A-Z]{2}\s+\d{5}(-\d{4})?\b"#,
            #"\b[A-Z]{1,2}\d[A-Z\d]?\s*\d[A-Z]{2}\b"#,
        ]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    static func shortName(_ text: String) -> String {
        let first = text.split(whereSeparator: { $0 == "," || $0.isNewline }).first.map(String.init) ?? text
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct PlaceCandidate: Identifiable, Hashable {
    let name: String
    let subtitle: String?
    let latitude: Double
    let longitude: Double
    let distanceMeters: Double
    var isPointOfInterest = true
    var id: String { "\(name)|\(latitude),\(longitude)" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    static func ranked(_ candidates: [PlaceCandidate], for locationText: String) -> [PlaceCandidate] {
        let needle = SavedPlace.key(locationText)
        func tier(_ c: PlaceCandidate) -> Int {
            let name = SavedPlace.key(c.name)
            if !needle.isEmpty && name.contains(needle) && name != needle { return 0 }
            if c.isPointOfInterest && name != needle { return 1 }
            return 2
        }
        var seen = Set<String>()
        return candidates
            .filter { seen.insert($0.id).inserted }
            .sorted { (tier($0), $0.distanceMeters) < (tier($1), $1.distanceMeters) }
    }
}

extension PlaceQuery {
    static func activityHints(forTitle title: String) -> [String] {
        let t = title.lowercased()
        let table: [(words: [String], hints: [String])] = [
            (["swim", "pool", "aqua", "lap "], ["pool"]),
            (["gym", "lift", "strength", "workout", "training", "crossfit", "boxing", "spin", "hiit"], ["gym", "fitness"]),
            (["yoga"], ["yoga"]),
            (["pilates"], ["pilates"]),
            (["climb", "boulder"], ["climbing"]),
            (["tennis"], ["tennis"]),
            (["coffee"], ["coffee"]),
            (["lunch", "dinner", "breakfast", "brunch"], ["restaurant"]),
            (["drinks", "happy hour"], ["bar"]),
            (["doctor", "dr.", "dentist", "physio", "therapy", "appointment"], ["clinic"]),
            (["haircut", "barber", "salon"], ["salon"]),
        ]
        var hints: [String] = []
        for row in table where row.words.contains(where: { t.contains($0) }) {
            for hint in row.hints where !hints.contains(hint) { hints.append(hint) }
        }
        return hints
    }
}

enum PlaceDistance {
    static func text(_ meters: Double, locale: Locale = .current) -> String {
        let miles = locale.measurementSystem == .us || locale.measurementSystem == .uk
        let value = miles ? meters / 1609.344 : meters / 1000
        let number = value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0)).locale(locale))
        return "\(number) \(miles ? "mi" : "km")"
    }
}

enum PlaceSearchHints {
    static let maxTerms = 3

    static func sanitize(_ raw: [String], location: String) -> [String] {
        let place = SavedPlace.key(location)
        var out: [String] = []
        for term in raw {
            let cleaned = SavedPlace.key(term.filter { $0.isLetter || $0 == " " || $0 == "-" })
            let words = cleaned.split(separator: " ")
            guard !cleaned.isEmpty, (1...3).contains(words.count), cleaned.count <= 30,
                  cleaned != place, !place.contains(cleaned), !out.contains(cleaned) else { continue }
            out.append(cleaned)
        }
        return Array(out.prefix(maxTerms))
    }

    static func merge(model: [String]?, keywords: [String], location: String) -> [String] {
        sanitize((model ?? []) + keywords, location: location)
    }
}

enum TravelModePolicy {
    static func mode(savedMode: TransitMode?, distanceMeters: Double?,
                     settings: SmartScheduleSettings) -> TransitMode {
        if let savedMode { return savedMode }
        if settings.walkShortTrips, let distanceMeters,
           distanceMeters <= Double(settings.walkShortTripMeters) {
            return .walk
        }
        return settings.transitMode
    }
}

struct TravelLegDetail: Codable, Equatable, Hashable {
    var mode: TransitMode
    var minutes: Int
    var placeName: String?
    var query: String?
    var confidence: PlaceConfidence
    var latitude: Double? = nil
    var longitude: Double? = nil
    var originLatitude: Double? = nil
    var originLongitude: Double? = nil
    var basis: String? = nil

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return .init(latitude: latitude, longitude: longitude)
    }

    var needsConfirming: Bool { confidence == .guessed && query != nil }

    var summary: String {
        guard let placeName, !placeName.isEmpty else { return "\(minutes) min" }
        return "\(minutes) min · \(placeName)\(needsConfirming ? "?" : "")"
    }
}
