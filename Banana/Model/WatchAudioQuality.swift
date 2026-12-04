import Foundation

enum WatchAudioQuality: String, Codable, CaseIterable, Identifiable {
    case original, medium, low

    var id: String { rawValue }
    var label: String {
        switch self {
        case .original: return "Original"
        case .medium:   return "Medium (48 kbps)"
        case .low:      return "Small (32 kbps)"
        }
    }
    var bitrate: Int? {
        switch self { case .original: return nil; case .medium: return 48_000; case .low: return 32_000 }
    }
    var sampleRate: Double {
        switch self { case .original: return 44_100; case .medium: return 32_000; case .low: return 24_000 }
    }
    var transcodes: Bool { self != .original }
}
