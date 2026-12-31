import SwiftUI
import CoreText
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
enum CalendarNativeEventAdapter {
    static func request(paint: CalendarEventPaint, size: CGSize, paintHeight: CGFloat,
                        desktop: Bool, showsIcon: Bool, environment: EnvironmentValues)
        -> CalendarNativeEventRaster.Request {
        func color(_ value: Color) -> CGColor {
            let resolved = value.resolve(in: environment)
            return CGColor(srgbRed: CGFloat(resolved.red), green: CGFloat(resolved.green),
                blue: CGFloat(resolved.blue), alpha: CGFloat(resolved.opacity))
        }
        let tint = color(paint.tint), ink = color(paint.ink(increasedContrast: environment.colorSchemeContrast == .increased))
        let titleSize = DS.Typeface.Size.title(environment.dynamicTypeSize)
        let metaSize = DS.Typeface.Size.meta(environment.dynamicTypeSize)
        let redacted = !environment.redactionReasons.isEmpty
        func font(_ size: CGFloat, bold: Bool = false, digits: Bool = false, rounded: Bool = false) -> CTFont {
            #if os(macOS)
            let base = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
                : NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            return (rounded ? NSFont(descriptor: base.fontDescriptor.withDesign(.rounded)
                ?? base.fontDescriptor, size: size) ?? base : base) as CTFont
            #else
            let base = digits ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
                : UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            return (rounded ? UIFont(descriptor: base.fontDescriptor.withDesign(.rounded)
                ?? base.fontDescriptor, size: size) : base) as CTFont
            #endif
        }
        func text(_ value: String, size: CGFloat, bold: Bool = false, digits: Bool = false,
                  color: CGColor, lines: Int = 1, rounded: Bool = false) -> CalendarNativeEventRaster.Text {
            var string = redacted ? "" : value
            switch environment.textCase {
            case .uppercase: string = string.uppercased(with: environment.locale)
            case .lowercase: string = string.lowercased(with: environment.locale)
            default: break
            }
            return .init(value: NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font(size, bold: bold, digits: digits, rounded: rounded),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]), maximumLines: lines)
        }
        func symbol(_ name: String, tint: CGColor) -> CGImage? {
            guard !redacted else { return nil }
            #if os(macOS)
            let config = NSImage.SymbolConfiguration(pointSize: metaSize, weight: .semibold)
                .applying(.init(hierarchicalColor: NSColor(cgColor: tint) ?? .labelColor))
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let config = UIImage.SymbolConfiguration(pointSize: metaSize, weight: .semibold)
            return UIImage(systemName: name, withConfiguration: config)?
                .withTintColor(UIColor(cgColor: tint), renderingMode: .alwaysOriginal).cgImage
            #endif
        }
        func paletteSymbol(_ name: String, foreground: CGColor, background: CGColor) -> CGImage? {
            guard !redacted else { return nil }
            #if os(macOS)
            let config = NSImage.SymbolConfiguration(pointSize: metaSize, weight: .semibold)
                .applying(.init(paletteColors: [
                    NSColor(cgColor: foreground) ?? .white,
                    NSColor(cgColor: background) ?? .systemOrange,
                ]))
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            #else
            let config = UIImage.SymbolConfiguration(pointSize: metaSize, weight: .semibold)
                .applying(UIImage.SymbolConfiguration(paletteColors: [
                    UIColor(cgColor: foreground),
                    UIColor(cgColor: background),
                ]))
            return UIImage(systemName: name, withConfiguration: config)?
                .withRenderingMode(.alwaysOriginal).cgImage
            #endif
        }
        let layout = paint.textLayout(height: paintHeight, desktop: desktop, typeSize: environment.dynamicTypeSize)
        let marks = paint.symbols(layout: layout, showsIcon: desktop ? showsIcon : !paint.isEvent,
                                  distinguish: environment.accessibilityDifferentiateWithoutColor)
        let icon = marks.title.flatMap { symbol($0, tint: ink) }
        let warningBadge = DS.FilledControl(DS.Palette.warning)
        let warning = paint.othersDeclined
            ? paletteSymbol("exclamationmark.triangle.fill", foreground: color(warningBadge.foreground), background: color(warningBadge.background))
            : nil
        let inset = CalendarNativeEventRaster.leadingInset(ribbons: paint.ribbons.count)
        let available = size.width - inset - paint.trailingInset
        let advance = CalendarNativeEventRaster.iconAdvance
        var title = text(paint.title, size: titleSize, bold: true, color: ink, lines: layout.titleLines)
        if !redacted, let clock = paint.inlineTime(layout: layout, desktop: desktop) {
            let time = text(desktop ? "  " + clock : clock + "  ", size: metaSize, digits: true, color: ink)
            let combined = NSMutableAttributedString(attributedString: desktop ? title.value : time.value)
            combined.append(desktop ? time.value : title.value)
            let cue = CalendarNativeEventRaster.Text(value: combined, maximumLines: 1)
            if cue.fits(available - (icon == nil ? 0 : advance) - (warning == nil ? 0 : advance)) { title = cue }
        }
        var subtitle: CalendarNativeEventRaster.Text?
        var subtitleIcon: CGImage?
        if let line = paint.clockLine(layout: layout, desktop: desktop, symbol: marks.time) {
            let foreground = line.home ? color(Color.primary) : ink
            subtitleIcon = line.symbol.flatMap { symbol($0, tint: foreground) }
            let width = available - (subtitleIcon == nil ? 0 : advance)
            let full = text(line.text, size: metaSize, bold: line.home, digits: !line.home, color: foreground, rounded: line.home && !desktop)
            if full.fits(width) {
                subtitle = full
            } else if line.allowsStartOnly {
                let start = text(paint.startLabel, size: metaSize, digits: true, color: ink)
                if start.fits(width) { subtitle = start }
            }
            if subtitle == nil, subtitleIcon != nil { subtitle = text("", size: metaSize, color: foreground) }
        }
        return .init(size: size, scale: environment.displayScale, tint: tint,
            ribbons: paint.ribbons.map(color), fillOpacity: paint.fillOpacity,
            opacity: 1,
            title: title, subtitle: subtitle,
            location: layout.showsLocation
                ? paint.location.map { text($0, size: metaSize, color: ink, rounded: true) } : nil,
            icon: icon, warning: warning,
            desktop: desktop, rightToLeft: environment.layoutDirection == .rightToLeft,
            free: paint.showsAsFree, tentative: paint.tentative, needsAction: paint.needsAction,
            textVisible: layout.showsText, centerSingleLine: layout.centerSingleLine,
            strikeThrough: paint.completed || paint.skipped, redacted: redacted,
            subtitleIcon: subtitleIcon, trailingInset: paint.trailingInset,
            verticalInset: layout.verticalInset, rowSpacing: layout.rowSpacing)
    }
}
