#if BANANA_MODULE_PODCASTS
import Foundation

enum VoiceGender: String, Codable, Sendable, CaseIterable {
    case male, female

    var label: String {
        switch self {
        case .male: return "Male"
        case .female: return "Female"
        }
    }
}
#endif
