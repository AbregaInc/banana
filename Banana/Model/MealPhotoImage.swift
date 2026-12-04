#if BANANA_MODULE_FOOD
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MealPhotoImage {
    static let keptPixels = 1_280
    static let quality = 0.72

    struct Prepared: Sendable {
        var jpeg: Data
        var takenAt: Date?
        var depth: PhotoDepth?
        var carriesDepth = false
    }

    static func captureDate(from data: Data, timeZone: TimeZone = .current) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let stamp = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
        guard let stamp else { return nil }
        let offset = (exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String)
            ?? (exif?[kCGImagePropertyExifOffsetTime] as? String)
        return parse(stamp, offset: offset, timeZone: timeZone)
    }

    static func parse(_ stamp: String, offset: String?, timeZone: TimeZone = .current) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        if let offset, let zone = zone(offset) { formatter.timeZone = zone } else { formatter.timeZone = timeZone }
        return formatter.date(from: String(stamp.prefix(19)))
    }

    private static func zone(_ offset: String) -> TimeZone? {
        let trimmed = offset.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 6, let sign = trimmed.first, sign == "+" || sign == "-" else { return nil }
        let parts = trimmed.dropFirst().split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        let seconds = (h * 3_600 + m * 60) * (sign == "-" ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }

    static func prepare(_ data: Data, maxPixels: Int = keptPixels, depthSource: PhotoDepth.Source = .portrait) -> Prepared? {
        guard let image = downscaled(data, maxPixels: maxPixels), let jpeg = jpeg(image) else { return nil }
        let map = MealPhotoDepth.read(from: data, source: depthSource)
        return Prepared(jpeg: jpeg, takenAt: captureDate(from: data), depth: map.flatMap(MealPhotoDepth.measure),
                        carriesDepth: map != nil)
    }

    static func downscaled(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func jpeg(_ image: CGImage, quality: Double = quality) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
#endif
