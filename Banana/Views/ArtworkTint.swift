#if BANANA_MODULE_PODCASTS
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

@MainActor
enum ArtworkTint {
    private static var cache: [URL: String] = [:]

    static func color(for url: URL?) async -> Color? {
        guard let url else { return nil }
        if let hex = cache[url] { return CalendarColor.color(hex: hex) }
        guard let image = await ImageCache.shared.image(for: url, targetPixelSize: 64),
              let cg = cgImage(image), let hex = ImageAverage.hex(of: cg) else { return nil }
        cache[url] = hex
        return CalendarColor.color(hex: hex)
    }

    private static func cgImage(_ image: UIImage) -> CGImage? {
        #if os(iOS)
        image.cgImage
        #else
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }
}
#endif
