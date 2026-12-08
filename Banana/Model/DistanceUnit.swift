import Foundation

enum DistanceUnit: String, Codable, CaseIterable, Identifiable {
    case kilometers, miles

    var id: String { rawValue }
    var label: String { self == .kilometers ? "Kilometers" : "Miles" }

    func format(meters: Double) -> String {
        switch self {
        case .kilometers:
            return meters >= 1000 ? String(format: "%.2f km", meters / 1000) : "\(Int(meters)) m"
        case .miles:
            let miles = meters / 1609.344
            return miles >= 0.1 ? String(format: "%.2f mi", miles) : "\(Int(meters * 3.28084)) ft"
        }
    }
}
