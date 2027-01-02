#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import QuickLook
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
                Image(image, scale: 2, label: Text("Sticker"))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 128)
                    .frame(maxHeight: 144)
            } else if failed {
                VStack(spacing: 4) {
                    Text("Sticker unavailable").font(.caption).foregroundStyle(DS.Palette.quietText)
                    Button("Retry") { attempt += 1 }.buttonStyle(.bordered).controlSize(.small)
                }
                .frame(width: 120, height: 96)
            } else {
                ProgressView("Loading sticker…").controlSize(.small)
                    .frame(width: 120, height: 96)
            }
        }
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

extension EnvironmentValues {
    @Entry var openWhatsAppAlbum: ((URL) -> Void)?
}

struct MacWhatsAppPhoto: View {
    @Environment(\.openWhatsAppAlbum) private var album
    let load: (Bool) async throws -> URL
    var tile = false
    var squareSide: CGFloat? = nil
    private var cornerRadius: CGFloat { squareSide != nil ? 10 : tile ? 8 : 14 }
    @State private var file: URL?
    @State private var preview: URL?
    @State private var image: CGImage?
    @State private var failed = false
    @State private var attempt = 0

    nonisolated static func thumbnail(at url: URL) throws -> CGImage {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 720,
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return image
    }

    var body: some View {
        ZStack {
            if let image {
                Button {
                    if let album, let file { album(file) } else { preview = file }
                } label: {
                    if !tile {
                        let ratio = CGFloat(image.width) / CGFloat(image.height)
                        let width = min(280, 240 * ratio)
                        Image(image, scale: 2, label: Text("Photo")).renderingMode(.original).resizable()
                            .aspectRatio(ratio, contentMode: .fit)
                            .frame(idealWidth: width, maxWidth: width, alignment: .leading)
                    } else {
                        GeometryReader { bounds in
                            Image(image, scale: 2, label: Text("Photo")).resizable()
                                .scaledToFill()
                                .frame(width: bounds.size.width, height: bounds.size.height).clipped()
                        }
                    }
                }.buttonStyle(.plain).accessibilityLabel("Open photo")
            } else if failed {
                if squareSide != nil {
                    Button { attempt += 1 } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retry loading photo")
                } else {
                    VStack {
                        Text("Photo unavailable").foregroundStyle(.secondary)
                        Button("Retry") { attempt += 1 }
                    }
                }
            } else {
                if squareSide != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading photo")
                } else {
                    ProgressView("Loading photo…").controlSize(.small)
                }
            }
        }
        .frame(idealWidth: tile ? squareSide ?? 160 : nil, maxWidth: tile ? squareSide ?? 280 : nil)
        .frame(width: squareSide, height: squareSide ?? (tile ? 126 : image == nil && !failed ? 176 : nil))
        .background {
            if squareSide != nil { Rectangle().fill(.quaternary) }
        }
        .quickLookPreview($preview)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if image != nil {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .task(id: attempt) {
            failed = false
            do {
                let url = try await load(attempt > 0)
                try Task.checkCancellation()
                let thumbnail = try await Task.detached(priority: .utility) { try Self.thumbnail(at: url) }.value
                try Task.checkCancellation()
                file = url
                image = thumbnail
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
#endif
