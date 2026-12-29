import CoreGraphics
import CoreText
import Foundation

enum CalendarNativeEventRaster {
    static let iconAdvance: CGFloat = 13
    static func leadingInset(ribbons: Int) -> CGFloat { 8 + (ribbons > 1 ? 9 : 0) }

    struct Text {
        let value: NSAttributedString
        let maximumLines: Int

        func fits(_ width: CGFloat) -> Bool {
            let line = CTLineCreateWithAttributedString(value)
            return CTLineGetTypographicBounds(line, nil, nil, nil) <= Double(width)
        }
    }
    struct Request {
        let size: CGSize
        let scale: CGFloat
        let tint: CGColor
        let ribbons: [CGColor]
        let fillOpacity: CGFloat
        let opacity: CGFloat
        let title: Text
        let subtitle: Text?
        let location: Text?
        let icon: CGImage?
        let warning: CGImage?
        let desktop: Bool
        let rightToLeft: Bool
        let free: Bool
        let tentative: Bool
        let needsAction: Bool
        let textVisible: Bool
        let centerSingleLine: Bool
        let strikeThrough: Bool
        var redacted = false
        var subtitleIcon: CGImage? = nil
        var trailingInset: CGFloat = 4
        var verticalInset: CGFloat? = nil
        var rowSpacing: CGFloat = 1
    }
    enum Failure: Error { case invalidDimensions, exceedsBudget, allocation }

    static func render(_ request: Request, maximumBytes: Int = 2 * 1024 * 1024) throws -> CGImage {
        let size = request.size, scale = request.scale
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0 else { throw Failure.invalidDimensions }
        let width = ceil(size.width * scale), height = ceil(size.height * scale)
        guard width.isFinite, height.isFinite, maximumBytes > 0,
              width * height <= CGFloat(maximumBytes / 4) else { throw Failure.exceedsBudget }
        guard let context = CGContext(data: nil, width: Int(width), height: Int(height),
            bitsPerComponent: 8, bytesPerRow: Int(width) * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.allocation }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: size.height); context.scaleBy(x: 1, y: -1)
        draw(request, in: context)
        guard let image = context.makeImage() else { throw Failure.allocation }
        return image
    }

    static func draw(_ request: Request, in context: CGContext) {
        let size = request.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(request.opacity)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        let bounds = CGRect(origin: .zero, size: size)
        let radius = min(5, size.width / 2, size.height / 2)
        let outline = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(outline); context.clip()
        func fill(_ color: CGColor, alpha: CGFloat, rect: CGRect) {
            context.setFillColor(color.copy(alpha: color.alpha * alpha)!)
            context.fill(rect)
        }
        fill(request.tint, alpha: request.fillOpacity, rect: bounds)
        if request.ribbons.count > 1 {
            for (index, color) in request.ribbons.enumerated() {
                let diameter: CGFloat = 5
                let x = request.rightToLeft ? size.width - 4 - diameter : 4
                let rect = CGRect(x: x, y: 4 + CGFloat(index) * 7, width: diameter, height: diameter)
                context.setFillColor(color.copy(alpha: color.alpha * (request.free ? 0.4 : 1))!)
                context.fillEllipse(in: rect)
            }
        }
        if request.redacted && request.textVisible {
            let inset = leadingInset(ribbons: request.ribbons.count)
            let available = max(0, size.width - inset - request.trailingInset)
            for (index, fraction) in [CGFloat(0.8), 0.6, 0.7].enumerated() {
                let y = CGFloat(index) * 15 + 4
                guard y + 8 <= size.height else { break }
                let width = available * fraction
                let x = request.rightToLeft ? size.width - inset - width : inset
                context.setFillColor(request.tint.copy(alpha: request.tint.alpha * 0.25)!)
                context.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: 8),
                    cornerWidth: 2, cornerHeight: 2, transform: nil))
                context.fillPath()
            }
        } else if request.textVisible {
            let inset = leadingInset(ribbons: request.ribbons.count)
            var leading = request.rightToLeft ? request.trailingInset : inset
            var available = max(0, size.width - inset - request.trailingInset)
            let initialY: CGFloat = request.verticalInset ?? (request.centerSingleLine ? 0 : (request.desktop ? 4 : (size.height < 16 ? 0 : 2)))
            var icons: [CGImage] = []
            if let icon = request.icon { icons.append(icon) }
            if let warning = request.warning { icons.append(warning) }
            for image in icons {
                let iconX = request.rightToLeft ? leading + available - 9 : leading
                let iconY = request.centerSingleLine ? max(0, (size.height - 9) / 2) : initialY + 1
                context.saveGState()
                context.translateBy(x: iconX, y: iconY + 9); context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 9))
                context.restoreGState()
                if !request.rightToLeft { leading += iconAdvance }
                available = max(0, available - iconAdvance)
            }
            let title = CalendarNativeText(request.title.value, width: available,
                maximumLines: request.title.maximumLines)
            var y = request.centerSingleLine ? max(0, (size.height - title.height) / 2) : initialY
            title.draw(in: context, rect: CGRect(x: leading, y: y, width: available,
                height: max(0, size.height - y)), rightAligned: request.rightToLeft)
            if request.strikeThrough {
                context.saveGState()
                context.clip(to: CGRect(x: leading, y: y, width: available, height: max(0, size.height - y)))
                context.setStrokeColor(request.tint); context.setLineWidth(0.7)
                for line in title.lines {
                    let extent = min(available, line.width)
                    let x = leading + (request.rightToLeft ? available - extent : 0)
                    let strikeY = y + line.baseline - 3.5
                    context.move(to: CGPoint(x: x, y: strikeY))
                    context.addLine(to: CGPoint(x: x + extent, y: strikeY))
                }
                context.strokePath(); context.restoreGState()
            }
            y += title.height + request.rowSpacing
            let metaX: CGFloat = request.rightToLeft ? request.trailingInset : inset
            let metaWidth = max(0, size.width - inset - request.trailingInset)
            for (index, text) in [request.subtitle, request.location].enumerated() {
                guard let text else { continue }
                let icon = index == 0 ? request.subtitleIcon : nil
                let textX = metaX + (icon != nil && !request.rightToLeft ? iconAdvance : 0)
                let textWidth = max(0, metaWidth - (icon == nil ? 0 : iconAdvance))
                if let icon {
                    let iconX = request.rightToLeft ? metaX + metaWidth - 9 : metaX
                    context.saveGState()
                    context.translateBy(x: iconX, y: y + 10); context.scaleBy(x: 1, y: -1)
                    context.draw(icon, in: CGRect(x: 0, y: 0, width: 9, height: 9))
                    context.restoreGState()
                }
                let layout = CalendarNativeText(text.value, width: textWidth, maximumLines: text.maximumLines)
                layout.draw(in: context, rect: CGRect(x: textX, y: y, width: textWidth,
                    height: max(0, size.height - y)), rightAligned: request.rightToLeft)
                y += layout.height + request.rowSpacing
            }
        }
        func border(width: CGFloat, dash: [CGFloat]) {
            context.setLineWidth(width); context.setLineDash(phase: 0, lengths: dash)
            context.setStrokeColor(request.tint.copy(alpha: request.tint.alpha * 0.85)!)
            let inset = bounds.insetBy(dx: width / 2, dy: width / 2)
            guard inset.width > 0, inset.height > 0 else { return }
            context.addPath(CGPath(roundedRect: inset, cornerWidth: max(0, radius - width / 2),
                cornerHeight: max(0, radius - width / 2), transform: nil))
            context.strokePath()
        }
        if request.free { border(width: 1.5, dash: [4, 3]) }
        if request.tentative {
            let edge = request.rightToLeft ? size.width - 5 : 0
            context.clip(to: CGRect(x: edge, y: 3, width: 5, height: max(0, size.height - 6)))
            context.setLineDash(phase: 0, lengths: [])
            context.setLineWidth(1.5)
            context.setStrokeColor(request.tint)
            var x = -size.height
            while x < size.width {
                context.move(to: CGPoint(x: x, y: size.height))
                context.addLine(to: CGPoint(x: x + size.height, y: 0)); x += 6
            }
            context.strokePath()
        } else if request.needsAction { border(width: 1, dash: []) }
        context.endTransparencyLayer()
    }
}
