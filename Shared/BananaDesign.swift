import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum DS {

    enum Space {
        static let hair: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let block: CGFloat = 5
        static let chip: CGFloat = 6
        static let control: CGFloat = 8
        static let card: CGFloat = 12
        static let panel: CGFloat = 16
    }

    static func artworkRadius(for size: CGFloat) -> CGFloat {
        switch size {
        case ..<48: return Radius.chip
        case ..<80: return Radius.control
        case ..<160: return Radius.card
        default: return Radius.panel
        }
    }

    enum Typeface {
        #if os(macOS)
        static let minimumSize: CGFloat = 10
        #else
        static let minimumSize: CGFloat = 11
        #endif
        static let gridLargest = DynamicTypeSize.xxxLarge

        #if os(macOS)
        static let periodTitle = Font.system(size: 17, weight: .semibold)
        static let eyebrow = Font.system(size: 10, weight: .semibold)
        static let dayHeader = Font.system(size: 12, weight: .medium)
        static let dayHeaderToday = Font.system(size: 12, weight: .semibold)
        static let gutter = Font.system(size: 10, weight: .medium).monospacedDigit()
        static let eventTitle = Font.system(size: 11, weight: .semibold)
        static let eventMeta = Font.system(size: 10, weight: .regular).monospacedDigit()
        #else
        static let periodTitle = Font.headline
        static let eyebrow = Font.caption2.weight(.semibold)
        static let dayHeader = Font.caption.weight(.medium)
        static let dayHeaderToday = Font.caption.weight(.semibold)
        static let gutter = Font.caption2.weight(.medium).monospacedDigit()
        static let eventTitle = Font.caption2.weight(.semibold)
        static let eventMeta = Font.caption2.monospacedDigit()
        #endif
        static let eyebrowTracking: CGFloat = 0.6

        static func small(_ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
            #if os(macOS)
            Font.system(size: minimumSize, weight: weight, design: design)
            #else
            Font.system(.caption2, design: design, weight: weight)
            #endif
        }

        static let keyCap = Font.system(size: 11, weight: .medium)

        enum Size {
            static func title(_ typeSize: DynamicTypeSize) -> CGFloat { scaled(11, typeSize) }
            static func meta(_ typeSize: DynamicTypeSize) -> CGFloat { scaled(max(10, minimumSize), typeSize) }

            static func scaled(_ size: CGFloat, _ typeSize: DynamicTypeSize) -> CGFloat {
                #if os(iOS)
                let capped = min(typeSize, gridLargest)
                let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(capped))
                return UIFontMetrics(forTextStyle: .caption2).scaledValue(for: size, compatibleWith: traits)
                #else
                return size
                #endif
            }
        }
    }

    enum Palette {
        static let accent = Color.accentColor
        static let now = accent
        static let link: Color = {
            #if os(iOS)
            Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.30, green: 0.64, blue: 1.0, alpha: 1) : UIColor(red: 0.0, green: 0.38, blue: 0.80, alpha: 1) })
            #elseif os(macOS)
            Color(nsColor: .linkColor)
            #else
            Color.accentColor
            #endif
        }()

        static let success: Color = {
            #if os(iOS)
            Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGreen : UIColor(red: 0.09, green: 0.48, blue: 0.20, alpha: 1) })
            #elseif os(macOS)
            Color(nsColor: NSColor(name: nil) {
                $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemGreen : NSColor(red: 0.09, green: 0.48, blue: 0.20, alpha: 1)
            })
            #else
            Color.green
            #endif
        }()
        static let danger: Color = {
            #if os(iOS)
            Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1.0, green: 0.42, blue: 0.40, alpha: 1) : UIColor(red: 0.78, green: 0.14, blue: 0.17, alpha: 1) })
            #elseif os(macOS)
            Color(nsColor: NSColor(name: nil) {
                $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(red: 1.0, green: 0.42, blue: 0.40, alpha: 1) : NSColor(red: 0.78, green: 0.14, blue: 0.17, alpha: 1)
            })
            #else
            Color.red
            #endif
        }()
        static let warning: Color = {
            #if os(iOS)
            Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemYellow : UIColor(red: 0.61, green: 0.36, blue: 0, alpha: 1) })
            #elseif os(macOS)
            Color(nsColor: NSColor(name: nil) {
                $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .systemYellow : NSColor(red: 0.61, green: 0.36, blue: 0, alpha: 1)
            })
            #else
            Color.yellow
            #endif
        }()
        static let info = Color.blue

        static let task = Color.green
        static let travel = Color.blue

        enum Weather {
            static let cloud = Color.secondary
            static let light = Color.yellow
            static let wet = Color.blue
        }

        enum Feature {
            static let calendar = Color.red
            static let booking = Color.teal
            static let travel = Palette.travel
            static let wake = Color.indigo
            static let podcasts = Color.purple
            static let workouts = Color.green
            static let food = Color.purple
            static let system = Color.gray
            static let mail = Color.brown
        }

        static let zones: [Color] = [.blue, .cyan, .green, .yellow, .red]

        enum Macro {
            static let protein = Color.pink
            static let carbs = Color.teal
            static let fat = Color.purple
        }

        enum Brand {
            static let yellow = Color(red: 1.0, green: 0.82, blue: 0.149)
            static let orange = Color(red: 1.0, green: 0.545, blue: 0.173)
            static let coral = Color(red: 1.0, green: 0.349, blue: 0.396)
            static let green = Color(red: 0.31, green: 0.78, blue: 0.404)
            static let purple = Color(red: 0.408, green: 0.31, blue: 0.902)
            static let blue = Color(red: 0.204, green: 0.498, blue: 0.91)
            static let ink = Color(red: 0.09, green: 0.09, blue: 0.075)
            static let ivory = Color(red: 1.0, green: 0.973, blue: 0.918)
            static let night = Color(red: 0.133, green: 0.114, blue: 0.22)
        }

        static let onAccent = Color.white

        static let separator = Color.primary.opacity(0.08)
        static let gridHour = Color.primary.opacity(0.12)
        static let gridHalfHour = Color.primary.opacity(0.04)
        static let selection = Color.primary.opacity(0.08)
        static let todayWash = accent.opacity(Tint.wash)

        private static let quiet = (light: UInt32(0x6C6C70), dark: UInt32(0xAEAEB2),
                                    lightHighContrast: UInt32(0x48484A), darkHighContrast: UInt32(0xC7C7CC))

        #if os(iOS)
        static let quietInk = UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark, high = traits.accessibilityContrast == .high
            let (r, g, b) = rgb(isDark ? (high ? quiet.darkHighContrast : quiet.dark) : (high ? quiet.lightHighContrast : quiet.light))
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        }
        static let quietText = Color(uiColor: quietInk)
        #elseif os(macOS)
        static let quietInk = NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let hex: UInt32 = switch match {
            case .darkAqua: quiet.dark
            case .accessibilityHighContrastAqua: quiet.lightHighContrast
            case .accessibilityHighContrastDarkAqua: quiet.darkHighContrast
            default: quiet.light
            }
            let (r, g, b) = rgb(hex)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }
        static let quietText = Color(nsColor: quietInk)
        #else
        static let quietText: Color = {
            let (r, g, b) = rgb(quiet.dark)
            return Color(red: r, green: g, blue: b)
        }()
        #endif

        private static func rgb(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
        }
    }

    struct FilledControl {
        static let action = FilledControl(Palette.accent)

        let background: Color
        let foreground: Color

        init(_ tint: Color) {
            background = Color(Layer(tint: tint, label: false))
            foreground = Color(Layer(tint: tint, label: true))
        }

        private struct Layer: ShapeStyle, Hashable {
            let tint: Color
            let label: Bool

            func resolve(in environment: EnvironmentValues) -> Color.Resolved {
                let colors = FilledControl.resolve(tint.resolve(in: environment),
                                                   increasedContrast: environment.colorSchemeContrast == .increased)
                return label ? colors.foreground : colors.background
            }
        }

        static func resolve(_ tint: Color.Resolved, increasedContrast: Bool) -> (background: Color.Resolved, foreground: Color.Resolved) {
            let red = min(1, max(0, tint.linearRed))
            let green = min(1, max(0, tint.linearGreen))
            let blue = min(1, max(0, tint.linearBlue))
            let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            let ratio: Float = increasedContrast ? 7.1 : 4.7
            let lightLabel = luminance <= 0.3
            let ceiling = 1.05 / ratio - 0.05
            let floor = 0.05 * (ratio - 1)
            let scale = lightLabel && luminance > ceiling ? ceiling / luminance : 1
            let lift = !lightLabel && luminance < floor ? (floor - luminance) / (1 - luminance) : 0
            func channel(_ value: Float) -> Float { value * scale * (1 - lift) + lift }
            var fill = tint
            fill.opacity = 1
            fill.linearRed = channel(red)
            fill.linearGreen = channel(green)
            fill.linearBlue = channel(blue)
            let ink: Float = lightLabel ? 1 : 0
            return (fill, Color.Resolved(red: ink, green: ink, blue: ink))
        }
    }

    enum Tint {
        static let wash: Double = 0.04
        static let subtle: Double = 0.08
        static let soft: Double = 0.14
        static let fill: Double = 0.2
        static let strong: Double = 0.35
    }

    enum Event {
        static let spineWidth: CGFloat = 3
        static let calendarDot: CGFloat = 5
        static let fill: Double = Tint.fill
        static let quietFill: Double = 0.13
        static let twoLineMinHeight: CGFloat = 34
        static let mobileTimeMinHeight: CGFloat = 40
        static let detailMinHeight: CGFloat = 64
        static let iconMinColumnWidth: CGFloat = 132
        static let syncBadgeWidth: CGFloat = 19
        static let titleGap: CGFloat = 1
        static let currentOutline = Color.primary.opacity(0.5)

        private static func mobileLineHeight(_ size: DynamicTypeSize) -> CGFloat {
            size >= .xxxLarge ? 20 : size >= .xxLarge ? 18 : size >= .xLarge ? 16 : 14
        }

        static func minimumArrivalHeight(_ size: DynamicTypeSize) -> CGFloat {
            max(twoLineMinHeight, 2 * mobileLineHeight(size))
        }

        struct TextLayout: Equatable {
            let showsTime: Bool
            let showsLocation: Bool
            let showsText: Bool
            let titleLines: Int
            let verticalInset: CGFloat
            let rowSpacing: CGFloat
            let centerSingleLine: Bool

            init(height: CGFloat, desktop: Bool, hasLocation: Bool, typeSize: DynamicTypeSize, hasArrival: Bool = false) {
                let height = height.isFinite ? max(0, height) : 0
                showsTime = height >= (desktop ? twoLineMinHeight : mobileTimeMinHeight)
                centerSingleLine = desktop && !showsTime
                showsText = desktop || height >= 9
                if desktop {
                    verticalInset = showsTime ? Space.xs : 0
                    rowSpacing = titleGap
                    showsLocation = false
                    titleLines = showsTime ? max(1, Int(min(128, (height - 20) / 13))) : 1
                } else {
                    let line = mobileLineHeight(typeSize)
                    showsLocation = hasLocation && height >= max(detailMinHeight, 3 * line + 2 * (titleGap + Space.hair))
                    let details: CGFloat = (showsTime || hasArrival ? 1 : 0) + (showsLocation ? 1 : 0)
                    let spare = max(0, height - (details + 1) * line)
                    rowSpacing = details == 0 ? titleGap : min(titleGap, spare / details)
                    verticalInset = height < 16 ? 0 : min(Space.hair, max(0, spare - details * rowSpacing) / 2)
                    let room = height - 2 * verticalInset - details * (line + rowSpacing)
                    let cap: CGFloat = height >= 76 ? 3 : 2
                    titleLines = showsTime ? max(1, Int(min(cap, room / line))) : 1
                }
            }
        }

        static let inkMix: Double = 0.45

        static func ink(_ tint: Color) -> Color { tint.mix(with: .primary, by: inkMix) }
    }

    enum Row {
        static let minHeight: CGFloat = 44
        static let iconTile: CGFloat = 28
        #if os(macOS)
        static let controlTarget = iconTile
        #else
        static let controlTarget = minHeight
        #endif
        static let glyphTile: CGFloat = 40
        static let thumbnail: CGFloat = 44
        static let avatar: CGFloat = 32
        static let statusDot: CGFloat = 8
    }

    enum Page {
        static let readingWidth: CGFloat = 520
        static let buttonHeight: CGFloat = 52
        static let heroTile: CGFloat = 64
        static let brandMark: CGFloat = 88
    }

    static let placeholder = "\u{2014}"

    static func duration(minutes: Double) -> String {
        let whole = max(0, Int(minutes.rounded()))
        guard whole >= 60 else { return "\(whole)m" }
        let hours = whole / 60, rest = whole % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    enum Agenda {
        static let dateColumn: CGFloat = 112
        static let timeColumn: CGFloat = 116
    }

    enum Mail {
        static let star = Color.orange
        static let gutter: CGFloat = 20
        static let cursorSpine: CGFloat = Event.spineWidth
        #if os(macOS)
        static let oneLineRow: CGFloat = 32
        #else
        static let oneLineRow: CGFloat = Row.minHeight
        #endif
        static let threeLineRow: CGFloat = 76
        static let senderColumn: CGFloat = 176
        static let dateColumn: CGFloat = 72
        static let glyphSlot: CGFloat = 20
        static let header = Row.minHeight
        static let face: CGFloat = Row.avatar
        static let faceInline: CGFloat = 20
        static let readingMeasure: CGFloat = 680

        #if os(iOS)
        static func preformattedFont(compatibleWith traits: UITraitCollection? = nil) -> UIFont {
            let size = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        #endif

        static let composerBodyMin: CGFloat = 120
        static let composerBodyMax: CGFloat = 320
        static let composerLabel: CGFloat = 48
        static let composerControlDirection: LayoutDirection = .leftToRight
        static let composerColumnGap = Space.xs
        static let composerToolFont = Font.callout.weight(.medium)
        static let suggestionInitial = Row.iconTile
        static let suggestionInset = suggestionInitial + Space.s
        #if os(macOS)
        static let composerGlyphHeight: CGFloat = 13
        static let composerFieldFont = Font.callout
        #else
        static let composerGlyphHeight: CGFloat = 16
        static let composerFieldFont = Font.footnote
        #endif

        static func composerGlyphSize(scaledHeight: CGFloat) -> CGSize {
            let height = min(scaledHeight, min(Row.iconTile, composerGlyphHeight * 1.25))
            return CGSize(width: min(Row.iconTile, height * 1.65), height: height)
        }

        static func composerFieldSpacing(_ size: DynamicTypeSize) -> CGFloat {
            size >= .xxLarge ? Space.xs : 0
        }

        static let composerDetail = Palette.quietText.mix(with: .primary, by: Tint.strong)
        static let controlTarget = Row.controlTarget
        static let footerLeading = max(Space.xs, Space.l - (controlTarget - Space.l) / 2)
        static let footerTrailing = Space.s
        static let tokenInset = max(Space.hair, (controlTarget - Row.iconTile) / 2)
        static let recipientInset = (controlTarget - 20) / 2
        static let recipientTextPadding = recipientInset + Space.hair
        static let recipientRemoveInset = controlTarget - 18
        static let recipientRowSpacing: CGFloat = 0
        static let tokenTextPadding = tokenInset + Space.xs
        #if os(macOS)
        static let choiceSize = ControlSize.regular
        #else
        static let choiceSize = ControlSize.large
        #endif
        static let composerSheetWidth: CGFloat = 520
        static let composerSheetHeight: CGFloat = 560
        static let composerTyping: CGFloat = 120
        static let composerTypingCompact: CGFloat = 28
        static let actionButton: CGFloat = 120
    }
}

enum TimeRangeText {
    static func compact(_ start: Date, _ end: Date?, calendar: Calendar = .current,
                        locale: Locale = .current) -> String {
        guard let end, end > start else { return time(start, calendar: calendar, locale: locale) }
        guard uses12Hour(locale) else {
            return "\(time(start, calendar: calendar, locale: locale))–\(time(end, calendar: calendar, locale: locale))"
        }
        let sameHalf = calendar.component(.hour, from: start) / 12 == calendar.component(.hour, from: end) / 12
            && calendar.isDate(start, inSameDayAs: end)
        if sameHalf {
            return "\(clock(start, calendar: calendar))–\(time(end, calendar: calendar, locale: locale))"
        }
        return "\(time(start, calendar: calendar, locale: locale))–\(time(end, calendar: calendar, locale: locale))"
    }

    static func time(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard uses12Hour(locale) else {
            let h = calendar.component(.hour, from: date), m = calendar.component(.minute, from: date)
            return String(format: "%02d:%02d", h, m)
        }
        let symbol = calendar.component(.hour, from: date) < 12 ? amSymbol(locale) : pmSymbol(locale)
        return "\(clock(date, calendar: calendar)) \(symbol)"
    }

    static func clockOnly(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard uses12Hour(locale) else { return time(date, calendar: calendar, locale: locale) }
        let hour24 = calendar.component(.hour, from: date)
        let hour = hour24 % 12 == 0 ? 12 : hour24 % 12
        return String(format: "%d:%02d", hour, calendar.component(.minute, from: date))
    }

    private static func clock(_ date: Date, calendar: Calendar) -> String {
        let hour24 = calendar.component(.hour, from: date)
        let hour = hour24 % 12 == 0 ? 12 : hour24 % 12
        let minute = calendar.component(.minute, from: date)
        return minute == 0 ? "\(hour)" : String(format: "%d:%02d", hour, minute)
    }

    private final class Convention: NSObject {
        let uses12Hour: Bool
        let am: String
        let pm: String
        init(locale: Locale) {
            uses12Hour = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("a") ?? false
            let formatter = DateFormatter()
            formatter.locale = locale
            am = formatter.amSymbol ?? "AM"
            pm = formatter.pmSymbol ?? "PM"
        }
    }

    private static let conventions: NSCache<NSLocale, Convention> = {
        let cache = NSCache<NSLocale, Convention>()
        cache.countLimit = 8
        _ = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification,
                                                    object: nil, queue: nil) { _ in
            cache.removeAllObjects()
        }
        return cache
    }()

    private static func convention(_ locale: Locale) -> Convention {
        let key = locale as NSLocale
        if let cached = conventions.object(forKey: key) { return cached }
        let value = Convention(locale: locale)
        conventions.setObject(value, forKey: key)
        return value
    }

    static func uses12Hour(_ locale: Locale) -> Bool { convention(locale).uses12Hour }
    private static func amSymbol(_ locale: Locale) -> String { convention(locale).am }
    private static func pmSymbol(_ locale: Locale) -> String { convention(locale).pm }
}

struct Monogram: View {
    let initial: String
    let hue: Int
    var size: CGFloat = DS.Row.avatar

    static let hues: [Color] = [.blue, .indigo, .purple, .pink, .orange, .green, .teal, .cyan, .brown, .mint]

    var body: some View {
        let tint = Self.hues[((hue % Self.hues.count) + Self.hues.count) % Self.hues.count]
        Circle()
            .fill(tint.opacity(DS.Tint.fill))
            .frame(width: size, height: size)
            .overlay {
                Text(initial)
                    .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                    .foregroundStyle(DS.Event.ink(tint))
            }
            .accessibilityHidden(true)
    }
}

struct KeyCap: View {
    let key: String
    var emphasized = false

    var body: some View {
        Text(key)
            .font(DS.Typeface.keyCap)
            .tracking(key.count > 1 ? 0.5 : 0)
            .foregroundStyle(emphasized ? Color.white.opacity(0.95) : Color.primary.opacity(0.76))
            .frame(minWidth: 22, minHeight: 20)
            .padding(.horizontal, key.count > 1 ? 6 : 4)
            .background(
                emphasized ? Color.white.opacity(0.18) : Color.primary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(emphasized ? Color.white.opacity(0.24) : Color.primary.opacity(0.14), lineWidth: 0.5)
            }
    }
}

struct KeyCombo: View {
    let combo: String
    var emphasized = false

    struct Token: Equatable {
        let text: String
        let isSeparator: Bool
    }

    private struct Part: Equatable {
        let text: String
        let isSeparator: Bool
    }

    private static func parts(_ combo: String) -> [Part] {
        var grouped: [Part] = []
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            grouped.append(Part(text: buffer, isSeparator: false))
            buffer = ""
        }
        for token in tokens(combo) {
            if token.isSeparator {
                flush()
                grouped.append(Part(text: token.text, isSeparator: true))
            } else {
                buffer.append(token.text)
            }
        }
        flush()
        return grouped
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(Self.parts(combo).enumerated()), id: \.offset) { _, part in
                if part.isSeparator {
                    Text(part.text)
                        .font(.caption)
                        .foregroundStyle(emphasized ? Color.white.opacity(0.75) : DS.Palette.quietText)
                } else {
                    KeyCap(key: part.text, emphasized: emphasized)
                }
            }
        }
    }

    static func tokens(_ combo: String) -> [Token] {
        combo.split(separator: " ").flatMap { part -> [Token] in
            let word = String(part)
            if word == "then" || word == "/" || word == "–" {
                return [Token(text: word, isSeparator: true)]
            }
            if word.count > 1, word.allSatisfy({ $0.isLetter }) {
                return [Token(text: word, isSeparator: false)]
            }
            return word.map { Token(text: String($0), isSeparator: false) }
        }
    }

    static func keys(_ combo: String) -> [String] {
        tokens(combo).map(\.text)
    }
}

struct StatValue: View {
    enum Size {
        case row
        case tile
        case hero
    }

    let label: String?
    let value: String?
    var unit: String? = nil
    var footnote: String? = nil
    var size: Size = .tile
    var alignment: HorizontalAlignment = .leading

    @ScaledMetric(relativeTo: .body) private var rowSize: CGFloat = 17
    @ScaledMetric(relativeTo: .title2) private var tileSize: CGFloat = 22
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 44

    private var valueSize: CGFloat {
        switch size {
        case .row: rowSize
        case .tile: tileSize
        case .hero: heroSize
        }
    }

    static func split(_ text: String) -> (value: String?, unit: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == DS.placeholder || trimmed == "\u{2013}" || trimmed == "-" {
            return (nil, nil)
        }
        guard let space = trimmed.lastIndex(of: " ") else { return (trimmed, nil) }
        let unit = String(trimmed[trimmed.index(after: space)...])
        let value = String(trimmed[..<space]).trimmingCharacters(in: .whitespaces)
        guard unit.contains(where: \.isLetter), !unit.contains(where: \.isNumber),
              !value.isEmpty, value.contains(where: \.isNumber) else { return (trimmed, nil) }
        return (value, unit)
    }

    private var valueFont: Font {
        switch size {
        case .row: .system(size: valueSize, weight: .medium).monospacedDigit()
        case .tile: .system(size: valueSize, weight: .semibold).monospacedDigit()
        case .hero: .system(size: valueSize, weight: .bold, design: .rounded).monospacedDigit()
        }
    }

    var body: some View {
        VStack(alignment: alignment, spacing: DS.Space.hair) {
            if let label {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(DS.Palette.quietText)
                    .lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: size == .hero ? DS.Space.xs : DS.Space.hair) {
                Text(value ?? DS.placeholder)
                    .font(valueFont)
                    .foregroundStyle(value == nil ? .tertiary : .primary)
                if let unit, value != nil {
                    Text(unit)
                        .font(.system(size: (valueSize * 0.58).rounded(), weight: .medium))
                        .foregroundStyle(DS.Palette.quietText)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            if let footnote {
                Text(footnote)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DS.Palette.quietText)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct DSCard: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
        #if os(macOS)
        content
            .background(Color.primary.opacity(DS.Tint.wash), in: shape)
            .overlay { shape.strokeBorder(DS.Palette.separator) }
        #else
        content.background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
        #endif
    }
}

extension View {
    func dsCard() -> some View { modifier(DSCard()) }
}

struct IconTile: View {
    enum Style {
        case solid
        case soft
    }

    let systemImage: String
    var tint: Color = DS.Palette.accent
    var style: Style = .solid
    var size: CGFloat = DS.Row.iconTile
    var glyph: Color?

    private var radius: CGFloat {
        if size <= DS.Row.iconTile { return DS.Radius.chip }
        return size <= DS.Row.minHeight ? DS.Radius.control : DS.Radius.panel
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Image(systemName: systemImage)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(style == .solid ? (glyph ?? .white) : tint)
            .frame(width: size, height: size)
            .background(style == .solid ? tint : tint.opacity(DS.Tint.soft), in: shape)
            .accessibilityHidden(true)
    }
}

enum ConnectionStatus: Equatable {
    case ok, working, attention, off

    var color: Color {
        switch self {
        case .ok: DS.Palette.success
        case .working: DS.Palette.accent
        case .attention: DS.Palette.danger
        case .off: .secondary
        }
    }
}

struct StatusDot: View {
    let status: ConnectionStatus

    var body: some View {
        Circle()
            .fill(status.color)
            .frame(width: DS.Row.statusDot, height: DS.Row.statusDot)
            .accessibilityHidden(true)
    }
}

enum CalendarColor {
    struct HSB: Equatable {
        var hue: Double, saturation: Double, brightness: Double
    }

    static func hsb(hex: String?) -> HSB? {
        guard var hex = hex?.trimmingCharacters(in: .whitespaces) else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255, g = Double((value >> 8) & 0xFF) / 255, b = Double(value & 0xFF) / 255
        let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
        var hue = 0.0
        if delta > 0 {
            if maxC == r { hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == g { hue = (b - r) / delta + 2 }
            else { hue = (r - g) / delta + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return HSB(hue: hue, saturation: maxC == 0 ? 0 : delta / maxC, brightness: maxC)
    }

    static func normalized(_ c: HSB, dark: Bool) -> HSB {
        guard c.saturation > 0.08 else {
            return HSB(hue: c.hue, saturation: c.saturation, brightness: dark ? 0.72 : 0.5)
        }
        return dark
            ? HSB(hue: c.hue, saturation: min(max(c.saturation, 0.4), 0.62), brightness: 0.9)
            : HSB(hue: c.hue, saturation: min(max(c.saturation, 0.5), 0.8), brightness: min(max(c.brightness, 0.55), 0.72))
    }

    static func color(hex: String?) -> Color? {
        guard let source = hsb(hex: hex) else { return nil }
        let light = normalized(source, dark: false), dark = normalized(source, dark: true)
        #if os(iOS)
        return Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(hue: c.hue, saturation: c.saturation, brightness: c.brightness, alpha: 1)
        })
        #elseif os(macOS)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(hue: c.hue, saturation: c.saturation, brightness: c.brightness, alpha: 1)
        })
        #else
        return Color(hue: dark.hue, saturation: dark.saturation, brightness: dark.brightness)
        #endif
    }
}
