#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import ImageIO
import SwiftUI

actor WhatsAppStickerFrames {
    let source: CGImageSource
    let count: Int

    init(url: URL) throws {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...8_388_608).contains(size),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source), type as String == "org.webmproject.webp",
              CGImageSourceGetCount(source) > 0 else { throw CocoaError(.fileReadCorruptFile) }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    func frame(_ index: Int) throws -> (CGImage, Double) {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 320, kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        return (image, max(0.02, webp?[kCGImagePropertyWebPUnclampedDelayTime] as? Double ?? 0.1))
    }
}

struct MacWhatsAppSticker: View {
    let load: (Bool) async throws -> URL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: CGImage?
    @State private var attempt = 0
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(image, scale: 2, label: Text("Sticker")).resizable().scaledToFit()
            } else if failed {
                VStack {
                    Text("Sticker unavailable").foregroundStyle(.secondary)
                    Button("Retry") { attempt += 1 }
                }
            } else {
                ProgressView("Loading sticker…").controlSize(.small)
            }
        }
        .frame(width: 144, height: 144)
        .task(id: "\(attempt)-\(reduceMotion)") {
            failed = false
            do {
                let url = try await load(attempt > 0)
                try Task.checkCancellation()
                let frames = try await Task.detached(priority: .utility) { try WhatsAppStickerFrames(url: url) }.value
                var index = 0
                repeat {
                    let (next, delay) = try await frames.frame(index)
                    try Task.checkCancellation()
                    image = next
                    if reduceMotion || frames.count == 1 { return }
                    try await Task.sleep(for: .seconds(delay))
                    index = (index + 1) % frames.count
                } while !Task.isCancelled
            } catch {
                if !Task.isCancelled { image = nil; failed = true }
            }
        }
    }
}
#endif
