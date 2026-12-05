import Foundation

enum MapsProvider: String, Codable, CaseIterable, Identifiable {
    case apple, google
    var id: String { rawValue }
    var label: String { self == .apple ? "Apple Maps" : "Google Maps" }
}
