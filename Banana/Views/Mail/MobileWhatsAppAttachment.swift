#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct WhatsAppPickedMovie: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(file: copy)
        }
    }
}

struct WhatsAppComposerAttachment: Equatable {
    let id = UUID()
    let isVideo: Bool
    var file: URL?
    var thumbnail: UIImage?
}

enum WhatsAppMediaPreparation {
    static let longestPhotoEdge = 2560
    static let thumbnailEdge = 480

    static func isVideo(_ item: PhotosPickerItem) -> Bool {
        item.supportedContentTypes.contains { $0.conforms(to: .movie) }
    }

    static func prepare(_ item: PhotosPickerItem, staging: WhatsAppStagedMedia) async throws -> URL {
        if isVideo(item) {
            guard let movie = try await item.loadTransferable(type: WhatsAppPickedMovie.self) else { throw WhatsAppRelayUploadFailure.invalid }
            return try await video(movie.file, staging: staging)
        }
        guard let data = try await item.loadTransferable(type: Data.self) else { throw WhatsAppRelayUploadFailure.invalid }
        return try await Task.detached(priority: .userInitiated) { try photo(data, staging: staging) }.value
    }

    static func photo(_ data: Data, staging: WhatsAppStagedMedia) throws -> URL {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: longestPhotoEdge] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw WhatsAppRelayUploadFailure.invalid }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw WhatsAppRelayUploadFailure.invalid
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw WhatsAppRelayUploadFailure.invalid }
        return try staging.stage(output as Data, named: "photo-" + shortName() + ".jpg")
    }

    static func video(_ source: URL, staging: WhatsAppStagedMedia) async throws -> URL {
        defer { try? FileManager.default.removeItem(at: source) }
        let exported = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPreset1280x720) else {
            throw WhatsAppRelayUploadFailure.invalid
        }
        session.shouldOptimizeForNetworkUse = true
        try await session.export(to: exported, as: .mp4)
        let staged = try staging.adopt(exported, named: "video-" + shortName() + ".mp4")
        let bytes = (try? staged.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard bytes > 0, bytes <= WhatsAppStagedMedia.largest else {
            staging.remove(staged.path(percentEncoded: false))
            throw bytes == 0 ? WhatsAppRelayUploadFailure.invalid : WhatsAppRelayUploadFailure.tooLarge
        }
        return staged
    }

    static func document(_ source: URL, staging: WhatsAppStagedMedia) throws -> URL {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let size = values.fileSize ?? 0
        guard values.isRegularFile == true, size > 0, WhatsAppRelayUploads.validName(source.lastPathComponent) else {
            throw CocoaError(.fileReadUnknown)
        }
        guard size <= WhatsAppStagedMedia.largest else { throw WhatsAppRelayUploadFailure.tooLarge }
        return try staging.stage(Data(contentsOf: source, options: .mappedIfSafe), named: source.lastPathComponent)
    }

    static func thumbnail(of file: URL, video: Bool) async -> UIImage? {
        if video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: thumbnailEdge, height: thumbnailEdge)
            guard let frame = try? await generator.image(at: .zero).image else { return nil }
            return UIImage(cgImage: frame)
        }
        return await Task.detached(priority: .userInitiated) {
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: thumbnailEdge] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil as UIImage? }
            return UIImage(cgImage: image)
        }.value
    }

    private static func shortName() -> String {
        String(UUID().uuidString.lowercased().prefix(8))
    }
}

struct WhatsAppAttachmentChip: View {
    let attachment: WhatsAppComposerAttachment
    let remove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let thumbnail = attachment.thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Color.secondary.opacity(0.12)
                    if attachment.file != nil { Image(systemName: "doc.fill") }
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                if attachment.file == nil {
                    ProgressView()
                } else if attachment.isVideo {
                    Image(systemName: "play.fill").font(.title3).foregroundStyle(.white).shadow(radius: 3)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(attachment.isVideo ? "Video" : "Photo")
            .accessibilityValue(attachment.file == nil ? "Preparing" : "")
            .accessibilityIdentifier("whatsapp.composer.attachment")
            Button(action: remove) {
                PaletteDismissIcon(size: 18)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 14, y: -14)
            .accessibilityLabel(attachment.isVideo ? "Remove video" : "Remove photo")
        }
        .padding(.top, DS.Space.s)
    }
}

struct WhatsAppPendingMedia: View {
    let file: URL?
    let isVideo: Bool
    @Binding var preview: URL?
    var width: CGFloat? = nil
    @State private var thumbnail: UIImage?

    var body: some View {
        Button {
            preview = file
        } label: {
            Group {
                if let width {
                    Color.secondary.opacity(0.12)
                        .frame(width: width, height: width * 0.75)
                        .overlay {
                            if let thumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
                        }
                        .clipped()
                } else if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFit().frame(maxWidth: 240, maxHeight: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Color.secondary.opacity(0.12).frame(width: 180, height: 135)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .overlay {
                if isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 44))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.55))
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(file == nil)
        .accessibilityLabel(isVideo ? "Video" : "Photo")
        .task(id: file) {
            guard let file else { return }
            thumbnail = await WhatsAppMediaPreparation.thumbnail(of: file, video: isVideo)
        }
    }
}

struct MobileWhatsAppPhotoPreviewItem: Identifiable, Equatable {
    let id = UUID()
    var urls: [URL]
    var initialIndex: Int

    var url: URL { urls[min(max(initialIndex, 0), max(0, urls.count - 1))] }

    init(url: URL) {
        self.urls = [url]
        self.initialIndex = 0
    }

    init(urls: [URL], initialIndex: Int = 0) {
        self.urls = urls
        self.initialIndex = min(max(initialIndex, 0), max(0, urls.count - 1))
    }
}

struct MobileWhatsAppPhotoLightbox: View {
    let urls: [URL]
    let initialIndex: Int
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIndex: Int
    @State private var dragOffset: CGSize = .zero

    static let photoExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif"]

    static func isPhotoURL(_ url: URL) -> Bool {
        photoExtensions.contains(url.pathExtension.lowercased())
    }

    init(url: URL) {
        self.urls = [url]
        self.initialIndex = 0
        _selectedIndex = State(initialValue: 0)
    }

    init(urls: [URL], initialIndex: Int = 0) {
        self.urls = urls
        let clamped = min(max(initialIndex, 0), max(0, urls.count - 1))
        self.initialIndex = clamped
        _selectedIndex = State(initialValue: clamped)
    }

    private var currentURL: URL? {
        guard urls.indices.contains(selectedIndex) else { return urls.first }
        return urls[selectedIndex]
    }

    private var backdropOpacity: Double {
        max(0.25, 1.0 - Double(abs(dragOffset.height)) / 360.0)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(backdropOpacity)
                .ignoresSafeArea()
            if urls.count > 1 {
                TabView(selection: $selectedIndex) {
                    ForEach(Array(urls.enumerated()), id: \.offset) { index, fileURL in
                        MobileWhatsAppLightboxPage(url: fileURL, dragOffset: $dragOffset, onDismiss: { dismiss() })
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .ignoresSafeArea()
            } else if let only = urls.first {
                MobileWhatsAppLightboxPage(url: only, dragOffset: $dragOffset, onDismiss: { dismiss() })
            }
        }
        .overlay(alignment: .top) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                        .background(Color.black.opacity(0.55), in: Circle())
                        .overlay { Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5) }
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("whatsapp.photo.close")
                Spacer()
                if urls.count > 1 {
                    Text("\(selectedIndex + 1) of \(urls.count)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, DS.Space.m)
                        .padding(.vertical, DS.Space.xs)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .accessibilityIdentifier("whatsapp.photo.counter")
                }
                Spacer()
                if let currentURL {
                    ShareLink(item: currentURL) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                            .background(Color.black.opacity(0.55), in: Circle())
                            .overlay { Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5) }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share")
                    .accessibilityIdentifier("whatsapp.photo.share")
                }
            }
            .padding(.horizontal, DS.Space.l)
            .padding(.top, DS.Space.s)
        }
        .statusBarHidden(false)
    }
}

private struct MobileWhatsAppLightboxPage: View {
    let url: URL
    @Binding var dragOffset: CGSize
    let onDismiss: () -> Void
    @State private var image: UIImage?
    @State private var scale: CGFloat = 1
    @State private var gestureScale: CGFloat = 1

    private var effectiveScale: CGFloat {
        min(max(scale * gestureScale, 1), 4)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(effectiveScale)
                    .offset(y: scale <= 1.01 ? dragOffset.height : 0)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                gestureScale = value.magnification
                            }
                            .onEnded { value in
                                scale = min(max(scale * value.magnification, 1), 4)
                                gestureScale = 1
                            }
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { value in
                                guard scale <= 1.01 else { return }
                                if abs(value.translation.height) > abs(value.translation.width) {
                                    dragOffset = value.translation
                                }
                            }
                            .onEnded { value in
                                guard scale <= 1.01 else { dragOffset = .zero; return }
                                if value.translation.height > 90 || value.predictedEndTranslation.height > 180 {
                                    onDismiss()
                                } else {
                                    withAnimation(.snappy(duration: 0.2)) { dragOffset = .zero }
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy(duration: 0.2)) {
                            scale = scale > 1.01 ? 1 : 2.2
                            gestureScale = 1
                            dragOffset = .zero
                        }
                    }
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            image = await Task.detached(priority: .userInitiated) {
                UIImage(contentsOfFile: url.path(percentEncoded: false))
            }.value
        }
    }
}

extension MobileWhatsApp {
    static let reviewsMedia = ["--ui-preview", "--mail-fixtures", "--messages-review-media"].allSatisfy(ProcessInfo.processInfo.arguments.contains)

    static func reviewPhoto(_ index: Int) -> Data {
        let colors: [UIColor] = [.systemTeal, .systemOrange, .systemIndigo]
        let image = UIGraphicsImageRenderer(size: CGSize(width: 960, height: 720)).image { context in
            colors[index % colors.count].setFill()
            context.fill(CGRect(x: 0, y: 0, width: 960, height: 720))
            UIColor.white.withAlphaComponent(0.85).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 600, y: 120, width: 200, height: 200))
            UIColor.black.withAlphaComponent(0.25).setFill()
            context.cgContext.fill(CGRect(x: 0, y: 520, width: 960, height: 200))
        }
        return image.jpegData(compressionQuality: 0.8) ?? Data()
    }
}
struct MobileWhatsAppSticker: View {
    let file: URL
    let thumbnail: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame: UIImage?

    var body: some View {
        Group {
            if let image = frame ?? thumbnail {
                Image(uiImage: image).resizable().scaledToFit()
            }
        }
        .task(id: reduceMotion) {
            frame = nil
            guard !reduceMotion else { return }
            let frames = await Task.detached(priority: .utility) {
                Self.decode(file)
            }.value
            guard frames.count > 1 else { return }
            while !Task.isCancelled {
                for (image, duration) in frames {
                    guard !Task.isCancelled else { return }
                    frame = image
                    do { try await Task.sleep(for: .seconds(duration)) } catch { return }
                }
            }
        }
    }

    private nonisolated static func decode(_ file: URL) -> [(UIImage, Double)] {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return [] }
        let count = CGImageSourceGetCount(source)
        guard (2...240).contains(count) else { return [] }
        return (0..<count).compactMap { index in
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 288
            ] as CFDictionary) else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
            let duration = webp?[kCGImagePropertyWebPUnclampedDelayTime] as? Double ?? 0.1
            return (UIImage(cgImage: image), max(0.02, duration))
        }
    }
}

struct MobileWhatsAppVoiceNote: View {
    let url: URL
    @Environment(\.colorScheme) private var colorScheme
    @State private var player: AVPlayer?
    @State private var controller: AVAudioPlayer?
    @State private var playing = false
    @State private var elapsed = 0.0
    @State private var duration = 0.0
    @State private var speed = 1.0

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if playing { pause() } else { play() }
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(WhatsAppTheme.sendButtonFill(colorScheme), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(playing ? "Pause voice message" : "Play voice message")
            VStack(alignment: .leading, spacing: 0) {
                Slider(value: Binding(get: { elapsed }, set: seek), in: 0...max(1, duration))
                    .tint(WhatsAppTheme.sendButtonFill(colorScheme))
                    .accessibilityLabel("Playback position")
                Text("\(Self.time(elapsed)) / \(Self.time(duration))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(DS.Palette.quietText)
            }
            Button {
                speed = speed == 1 ? 1.5 : speed == 1.5 ? 2 : 1
                controller?.rate = Float(speed)
                if playing { player?.rate = Float(speed) }
            } label: {
                Text(speed == 1.5 ? "1.5×" : speed == 2 ? "2×" : "1×")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Playback speed")
            .accessibilityValue("\(speed, format: .number) times")
        }
        .buttonStyle(.plain)
        .frame(width: 230)
        .task(id: url) {
            let asset = AVURLAsset(url: url)
            if let time = try? await asset.load(.duration), time.seconds.isFinite && time.seconds > 0 {
                duration = time.seconds
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            } else if let fallback = try? AVAudioPlayer(contentsOf: url) {
                fallback.enableRate = true
                controller = fallback
                duration = fallback.duration
            }
        }
        .task(id: playing) {
            guard playing else { return }
            while !Task.isCancelled {
                elapsed = controller?.currentTime ?? player?.currentTime().seconds ?? 0
                if elapsed >= duration - 0.05 { pause(); seek(0); return }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
        .onDisappear { pause() }
    }

    private func play() {
        guard player != nil || controller != nil else { return }
        controller?.rate = Float(speed)
        controller?.play()
        player?.playImmediately(atRate: Float(speed))
        playing = true
    }

    private func pause() {
        controller?.pause()
        player?.pause()
        playing = false
    }

    private func seek(_ time: Double) {
        elapsed = time
        controller?.currentTime = time
        player?.seek(to: CMTime(seconds: time, preferredTimescale: 600))
    }

    private static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let whole = max(0, Int(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
#endif
