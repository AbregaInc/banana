import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import ImageIO
import CryptoKit

final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let maximumPixel: CGFloat = 1000

    private struct Variant: Hashable, Sendable {
        var url: URL
        var maxPixel: Int
    }

    private let memory = NSCache<NSString, UIImage>()
    private let directory: URL
    private let inFlightLock = NSLock()
    private struct InFlight {
        var id: UUID
        var task: Task<UIImage?, Never>
    }
    private var inFlight: [Variant: InFlight] = [:]
    private struct DataInFlight {
        var id: UUID
        var task: Task<Data?, Never>
    }
    private var dataInFlight: [URL: DataInFlight] = [:]

    private init() {
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        memory.countLimit = 120
        memory.totalCostLimit = 40 * 1024 * 1024
        sweepStale()
    }

    private func sweepStale() {
        let dir = directory
        Task.detached(priority: .utility) {
            let cutoff = Date().addingTimeInterval(-60 * 24 * 3600)
            let keys: [URLResourceKey] = [.contentAccessDateKey, .contentModificationDateKey]
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: keys) else { return }
            for file in files {
                let values = try? file.resourceValues(forKeys: Set(keys))
                let touched = values?.contentAccessDate ?? values?.contentModificationDate ?? .distantPast
                if touched < cutoff { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    func memoryImage(for url: URL, targetPixelSize: CGFloat? = nil) -> UIImage? {
        memory.object(forKey: memoryKey(for: variant(
            for: url,
            targetPixelSize: targetPixelSize)))
    }

    func clearMemory() {
        memory.removeAllObjects()
    }

    func image(for url: URL, targetPixelSize: CGFloat? = nil) async -> UIImage? {
        let variant = variant(for: url, targetPixelSize: targetPixelSize)
        let key = memoryKey(for: variant)
        if let hit = memory.object(forKey: key) { return hit }
        return await sharedTask(for: variant).task.value
    }

    private func sharedTask(for variant: Variant) -> InFlight {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        if let existing = inFlight[variant] { return existing }
        let id = UUID()
        let task = Task.detached(priority: .userInitiated) { [weak self] () -> UIImage? in
            defer { self?.removeSharedTask(for: variant, id: id) }
            return await self?.loadImage(for: variant)
        }
        let entry = InFlight(id: id, task: task)
        inFlight[variant] = entry
        return entry
    }

    private func removeSharedTask(for variant: Variant, id: UUID) {
        inFlightLock.lock()
        if inFlight[variant]?.id == id { inFlight[variant] = nil }
        inFlightLock.unlock()
    }

    private func loadImage(for variant: Variant) async -> UIImage? {
        let key = memoryKey(for: variant)
        if let hit = memory.object(forKey: key) { return hit }
        guard let data = await originalData(for: variant.url),
              let image = downsample(data, maxPixel: CGFloat(variant.maxPixel))
        else { return nil }
        store(image, for: variant)
        return image
    }

    private func originalData(for url: URL) async -> Data? {
        let fileURL = diskURL(for: url)
        if let data = try? Data(contentsOf: fileURL) { return data }

        let shared: DataInFlight = {
            inFlightLock.lock()
            defer { inFlightLock.unlock() }
            if let existing = dataInFlight[url] { return existing }
            let id = UUID()
            let task = Task.detached(priority: .userInitiated) { [weak self] () -> Data? in
                defer { self?.removeSharedDataTask(for: url, id: id) }
                guard let (data, response) = try? await URLSession.shared.data(from: url),
                      (response as? HTTPURLResponse)
                        .map({ (200..<300).contains($0.statusCode) }) ?? true
                else { return nil }
                if let self {
                    try? data.write(to: self.diskURL(for: url), options: .atomic)
                }
                return data
            }
            let created = DataInFlight(id: id, task: task)
            dataInFlight[url] = created
            return created
        }()
        return await shared.task.value
    }

    private func removeSharedDataTask(for url: URL, id: UUID) {
        inFlightLock.lock()
        if dataInFlight[url]?.id == id { dataInFlight[url] = nil }
        inFlightLock.unlock()
    }

    private func store(_ image: UIImage, for variant: Variant) {
        #if os(iOS)
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        #else
        let pixels = image.size.width * image.size.height
        #endif
        memory.setObject(image, forKey: memoryKey(for: variant), cost: Int(pixels * 4))
    }

    private func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        #if os(iOS)
        return UIImage(cgImage: cgImage)
        #else
        return NSImage(cgImage: cgImage, size: .zero)
        #endif
    }

    private func diskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name)
    }

    private func variant(for url: URL, targetPixelSize: CGFloat?) -> Variant {
        let requestedPixels = targetPixelSize ?? maximumPixel
        let bucket = [128, 256, 512, Int(maximumPixel)]
            .first(where: { CGFloat($0) >= requestedPixels })
            ?? Int(maximumPixel)
        return Variant(url: url, maxPixel: bucket)
    }

    private func memoryKey(for variant: Variant) -> NSString {
        "\(variant.url.absoluteString)|\(variant.maxPixel)" as NSString
    }

    #if DEBUG
    func injectPreviewOriginal(_ data: Data, for url: URL) {
        try? data.write(to: diskURL(for: url), options: .atomic)
    }
    #endif

    #if PERFORMANCE_TESTING && os(iOS)
    func performanceDecode(data: Data, maxPixel: CGFloat, count: Int) -> Int {
        var decodedPixelCount = 0
        for _ in 0..<count {
            autoreleasepool {
                guard let image = downsample(data, maxPixel: maxPixel),
                      let cgImage = image.cgImage else { return }
                decodedPixelCount += cgImage.width * cgImage.height
            }
        }
        return decodedPixelCount
    }
    #endif
}
