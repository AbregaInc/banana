#if BANANA_MODULE_PODCASTS
import CoreGraphics
import Foundation

enum ImageAverage {
    static func hex(of image: CGImage) -> String? {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard pixel[3] > 0 else { return nil }
        return String(format: "#%02X%02X%02X", pixel[0], pixel[1], pixel[2])
    }
}
#endif
