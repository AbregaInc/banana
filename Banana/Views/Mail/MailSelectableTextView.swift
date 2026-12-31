#if !BANANA_PUBLIC
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

private enum MailSelectableAttributes {
    static let quoteDepth = NSAttributedString.Key("banana.mailQuoteDepth")
}

struct MailSelectableTextView: View {
    let blocks: ArraySlice<MailTextBlock>
    let styled: [AttributedString?]?
    let timeNotes: [Int: [MailReaderTime.Note]]
    var secondary = false

    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale

    fileprivate struct ContentKey: Equatable {
        let blocks: [MailTextBlock]
        let notes: [TimeEntry]
        let secondary: Bool
        let colorScheme: ColorScheme
        let dynamicTypeSize: DynamicTypeSize
        let timeZoneID: String
        let localeID: String

        struct TimeEntry: Equatable {
            let offset: Int
            let notes: [MailReaderTime.Note]
        }
    }

    private var contentKey: ContentKey {
        let noteEntries = blocks.indices.compactMap { index -> ContentKey.TimeEntry? in
            guard let notes = timeNotes[index], !notes.isEmpty else { return nil }
            return ContentKey.TimeEntry(offset: index - blocks.startIndex, notes: notes)
        }
        return ContentKey(
            blocks: Array(blocks),
            notes: noteEntries,
            secondary: secondary,
            colorScheme: colorScheme,
            dynamicTypeSize: dynamicTypeSize,
            timeZoneID: timeZone.identifier,
            localeID: locale.identifier
        )
    }

    private func buildContent() -> MailSelectableRenderer.RenderedContent {
        MailSelectableRenderer.render(
            blocks: blocks,
            styled: styled,
            timeNotes: timeNotes,
            secondary: secondary,
            zone: timeZone,
            locale: locale
        )
    }

    var body: some View {
        #if os(iOS)
        MailUIKitTextRepresentable(
            contentKey: contentKey,
            buildContent: buildContent,
            openURL: openURL
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        #elseif os(macOS)
        MailAppKitTextRepresentable(
            contentKey: contentKey,
            buildContent: buildContent,
            openURL: openURL
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}

private final class MailQuoteBarLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let textStorage, glyphsToShow.length > 0 else { return }
        let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        #if os(iOS)
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let color = UIColor.label.withAlphaComponent(0.09)
        #else
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let color = NSColor.labelColor.withAlphaComponent(0.09)
        #endif
        context.saveGState()
        defer { context.restoreGState() }
        color.setFill()
        textStorage.enumerateAttribute(MailSelectableAttributes.quoteDepth, in: charRange, options: []) { value, range, _ in
            guard let depth = (value as? NSNumber)?.intValue, depth > 0 else { return }
            let bars = min(depth, 5)
            let glyphRange = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { return }
            var minY = CGFloat.greatestFiniteMagnitude
            var maxY = -CGFloat.greatestFiniteMagnitude
            self.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
                minY = min(minY, usedRect.minY)
                maxY = max(maxY, usedRect.maxY)
            }
            guard maxY > minY else { return }
            for bar in 0..<bars {
                let x = origin.x + CGFloat(bar) * (DS.Space.hair + DS.Space.s)
                context.fill(CGRect(x: x, y: origin.y + minY, width: DS.Space.hair, height: maxY - minY))
            }
        }
    }
}

private enum MailSelectableRenderer {
    #if os(iOS)
    private typealias PlatformFont = UIFont
    private typealias PlatformColor = UIColor
    private typealias PlatformImage = UIImage
    #else
    private typealias PlatformFont = NSFont
    private typealias PlatformColor = NSColor
    private typealias PlatformImage = NSImage
    #endif

    struct RenderedContent {
        let attributed: NSAttributedString
        let accessibilityLabel: String?
    }

    static func render(
        blocks: ArraySlice<MailTextBlock>,
        styled: [AttributedString?]?,
        timeNotes: [Int: [MailReaderTime.Note]],
        secondary: Bool,
        zone: TimeZone,
        locale: Locale
    ) -> RenderedContent {
        let output = NSMutableAttributedString()
        var spokenBadges: [String] = []
        let startIndex = blocks.startIndex
        let endIndex = blocks.endIndex
        for index in blocks.indices {
            let block = blocks[index]
            let isFirst = index == startIndex
            let isLast = index == blocks.index(before: endIndex)
            let sourceStyled = (styled?[index] ?? nil) ?? MailAttributedText.make(block.runs, detectLinks: true)
            let blockResult = renderBlock(
                kind: block.kind,
                attributed: sourceStyled,
                notes: timeNotes[index] ?? [],
                secondary: secondary,
                isFirstBlock: isFirst,
                hasFollowingBlock: !isLast,
                zone: zone,
                locale: locale
            )
            output.append(blockResult.attributed)
            spokenBadges.append(contentsOf: blockResult.spokenBadges)
        }
        return RenderedContent(
            attributed: output,
            accessibilityLabel: spokenBadges.isEmpty ? nil : spokenBadges.joined(separator: "; ")
        )
    }

    private static func renderBlock(
        kind: MailTextBlock.Kind,
        attributed: AttributedString,
        notes: [MailReaderTime.Note],
        secondary: Bool,
        isFirstBlock: Bool,
        hasFollowingBlock: Bool,
        zone: TimeZone,
        locale: Locale
    ) -> (attributed: NSAttributedString, spokenBadges: [String]) {
        let block = NSMutableAttributedString()
        let defaultColor = foregroundColor(for: kind, secondary: secondary)
        let activeNotes = notes.filter { MailReaderTime.localBadge(for: $0, zone: zone, locale: locale) != nil }
        var spokenBadges: [String] = []

        if case .item(let ordered, _, let number) = kind {
            let marker = (ordered ? "\(number ?? 1)." : "\u{2022}") + "\t"
            let markerFont = platformFont(for: kind, style: [])
            block.append(NSAttributedString(string: marker, attributes: [
                .font: markerFont,
                .foregroundColor: quietColor,
            ]))
        }

        if activeNotes.isEmpty {
            appendStyledRuns(attributed, kind: kind, color: defaultColor, into: block)
        } else {
            var previous = attributed.startIndex
            for note in activeNotes {
                guard let end = attributed.characters.index(attributed.startIndex, offsetBy: note.end,
                                                            limitedBy: attributed.endIndex),
                      end >= previous else { continue }
                if end > previous {
                    appendStyledRuns(AttributedString(attributed[previous..<end]), kind: kind, color: defaultColor, into: block)
                }
                if let badge = MailReaderTime.localBadge(for: note, zone: zone, locale: locale) {
                    appendLocalTimeBadge(badge.display, color: defaultColor, font: platformFont(for: kind, style: []), into: block)
                    spokenBadges.append(badge.spoken)
                }
                previous = end
            }
            if previous < attributed.endIndex {
                appendStyledRuns(AttributedString(attributed[previous..<attributed.endIndex]), kind: kind, color: defaultColor, into: block)
            }
        }

        let spacingBefore: CGFloat = if !isFirstBlock, case .heading = kind { DS.Space.m } else { 0 }
        let baseStyle = paragraphStyle(for: kind, paragraphSpacing: 0, paragraphSpacingBefore: spacingBefore)
        if block.length > 0 {
            block.addAttribute(.paragraphStyle, value: baseStyle, range: NSRange(location: 0, length: block.length))
        }

        if case .quote(let depth) = kind {
            block.addAttribute(MailSelectableAttributes.quoteDepth, value: NSNumber(value: depth),
                               range: NSRange(location: 0, length: block.length))
        }

        if hasFollowingBlock {
            let trailingSpacing: CGFloat = if case .heading = kind { DS.Space.xs } else { DS.Space.s }
            let trailingStyle = paragraphStyle(for: kind, paragraphSpacing: trailingSpacing, paragraphSpacingBefore: spacingBefore)
            if block.length > 0 {
                let nsText = block.string as NSString
                let lastParaRange = nsText.paragraphRange(for: NSRange(location: max(0, block.length - 1), length: 0))
                block.addAttribute(.paragraphStyle, value: trailingStyle, range: lastParaRange)
            }
            let newline = NSMutableAttributedString(string: "\n", attributes: [
                .font: platformFont(for: kind, style: []),
                .paragraphStyle: trailingStyle,
            ])
            block.append(newline)
        }

        return (block, spokenBadges)
    }

    private static func appendStyledRuns(
        _ attributed: AttributedString,
        kind: MailTextBlock.Kind,
        color: PlatformColor,
        into target: NSMutableAttributedString
    ) {
        for run in attributed.runs {
            let text = String(attributed[run.range].characters)
            guard !text.isEmpty else { continue }
            var style: MailTextStyle = []
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { style.insert(.bold) }
                if intent.contains(.emphasized) { style.insert(.italic) }
                if intent.contains(.code) { style.insert(.code) }
            }
            if run.underlineStyle != nil { style.insert(.underline) }
            if run.strikethroughStyle != nil { style.insert(.strikethrough) }

            var attrs: [NSAttributedString.Key: Any] = [
                .font: platformFont(for: kind, style: style),
                .foregroundColor: color,
            ]
            if style.contains(.underline) {
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if style.contains(.strikethrough) {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = run.link.flatMap(MailBodyHTML.safeLink) {
                attrs[.link] = link
                attrs[.foregroundColor] = linkColor
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            target.append(NSAttributedString(string: text, attributes: attrs))
        }
    }

    private static func appendLocalTimeBadge(
        _ display: String,
        color: PlatformColor,
        font: PlatformFont,
        into target: NSMutableAttributedString
    ) {
        target.append(NSAttributedString(string: " (", attributes: [.font: font, .foregroundColor: color]))
        if let mark = brandMarkImage() {
            let attachment = NSTextAttachment()
            attachment.image = mark
            attachment.bounds = CGRect(x: 0, y: floor((font.capHeight - 14) / 2), width: 14, height: 14)
            #if os(iOS)
            attachment.accessibilityLabel = "Banana, your local time"
            #endif
            target.append(NSAttributedString(attachment: attachment))
            target.append(NSAttributedString(string: " ", attributes: [.font: font, .foregroundColor: color]))
        }
        target.append(NSAttributedString(string: "\(display))", attributes: [.font: font, .foregroundColor: color]))
    }

    private static func paragraphStyle(for kind: MailTextBlock.Kind, paragraphSpacing: CGFloat,
                                       paragraphSpacingBefore: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.hyphenationFactor = 0
        style.paragraphSpacing = paragraphSpacing
        style.paragraphSpacingBefore = paragraphSpacingBefore
        switch kind {
        case .quote(let depth):
            let bars = CGFloat(min(max(depth, 1), 5))
            let indent = bars * (DS.Space.hair + DS.Space.s)
            style.firstLineHeadIndent = indent
            style.headIndent = indent
        case .item(_, let depth, _):
            let base = DS.Space.l * CGFloat(max(depth, 0))
            let tabOffset = base + 18
            style.firstLineHeadIndent = base
            style.headIndent = tabOffset
            style.tabStops = [NSTextTab(textAlignment: .left, location: tabOffset)]
            style.defaultTabInterval = 18
        default:
            break
        }
        return style
    }

    private static var primaryLabelColor: PlatformColor {
        #if os(iOS)
        .label
        #else
        .labelColor
        #endif
    }

    private static var quietColor: PlatformColor { DS.Palette.quietInk }

    private static var linkColor: PlatformColor {
        #if os(iOS)
        .link
        #else
        .linkColor
        #endif
    }

    private static func foregroundColor(for kind: MailTextBlock.Kind, secondary: Bool) -> PlatformColor {
        MailTextInk.of(kind, secondary: secondary) == .quiet ? quietColor : primaryLabelColor
    }

    private static func brandMarkImage() -> PlatformImage? {
        cachedBrandMark
    }

    #if os(iOS)
    private static let cachedBrandMark: UIImage? = {
        guard let original = UIImage(named: "BrandMark") else { return nil }
        let size = CGSize(width: 14, height: 14)
        return UIGraphicsImageRenderer(size: size).image { _ in
            original.draw(in: CGRect(origin: .zero, size: size))
        }
    }()

    private static func platformFont(for kind: MailTextBlock.Kind, style: MailTextStyle) -> UIFont {
        let base: UIFont = switch kind {
        case .heading(let level):
            if level <= 2 {
                UIFont.preferredFont(forTextStyle: .title3).withBoldTrait()
            } else if level == 3 {
                UIFont.preferredFont(forTextStyle: .headline)
            } else {
                UIFont.preferredFont(forTextStyle: .subheadline).withBoldTrait()
            }
        case .quote:
            UIFont.preferredFont(forTextStyle: .callout)
        case .preformatted:
            DS.Mail.preformattedFont()
        case .fineprint:
            UIFont.preferredFont(forTextStyle: .caption1)
        default:
            UIFont.preferredFont(forTextStyle: .body)
        }
        if style.contains(.code), kind != .preformatted {
            return UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: style.contains(.bold) ? .semibold : .regular)
        }
        var traits = base.fontDescriptor.symbolicTraits
        if style.contains(.bold) { traits.insert(.traitBold) }
        if style.contains(.italic) { traits.insert(.traitItalic) }
        if let descriptor = base.fontDescriptor.withSymbolicTraits(traits) {
            return UIFont(descriptor: descriptor, size: 0)
        }
        return base
    }
    #else
    private static let cachedBrandMark: NSImage? = {
        guard let original = NSImage(named: "BrandMark") else { return nil }
        let size = NSSize(width: 14, height: 14)
        return NSImage(size: size, flipped: false) { rect in
            original.draw(in: rect)
            return true
        }
    }()

    private static func platformFont(for kind: MailTextBlock.Kind, style: MailTextStyle) -> NSFont {
        let base: NSFont = switch kind {
        case .heading(let level):
            if level <= 2 {
                NSFontManager.shared.convert(NSFont.preferredFont(forTextStyle: .title3), toHaveTrait: .boldFontMask)
            } else if level == 3 {
                NSFont.preferredFont(forTextStyle: .headline)
            } else {
                NSFontManager.shared.convert(NSFont.preferredFont(forTextStyle: .subheadline), toHaveTrait: .boldFontMask)
            }
        case .quote:
            NSFont.preferredFont(forTextStyle: .callout)
        case .preformatted:
            NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        case .fineprint:
            NSFont.preferredFont(forTextStyle: .caption1)
        default:
            NSFont.preferredFont(forTextStyle: .body)
        }
        var font: NSFont = if style.contains(.code), kind != .preformatted {
            NSFont.monospacedSystemFont(ofSize: base.pointSize, weight: style.contains(.bold) ? .semibold : .regular)
        } else {
            base
        }
        if style.contains(.bold) {
            font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        }
        if style.contains(.italic) {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }
    #endif
}

#if os(iOS)
private extension UIFont {
    func withBoldTrait() -> UIFont {
        var traits = fontDescriptor.symbolicTraits
        traits.insert(.traitBold)
        return fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ?? self
    }
}

private struct MailUIKitTextRepresentable: UIViewRepresentable {
    let contentKey: MailSelectableTextView.ContentKey
    let buildContent: () -> MailSelectableRenderer.RenderedContent
    let openURL: OpenURLAction

    func makeCoordinator() -> Coordinator {
        Coordinator(openURL: openURL)
    }

    func makeUIView(context: Context) -> UITextView {
        let storage = NSTextStorage()
        let layoutManager = MailQuoteBarLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = UITextView(frame: .zero, textContainer: container)
        textView.delegate = context.coordinator
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.textContainerInset = .zero
        textView.contentInset = .zero
        textView.dataDetectorTypes = []
        textView.linkTextAttributes = [
            .foregroundColor: UIColor.link,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        textView.adjustsFontForContentSizeCategory = true
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentCompressionResistancePriority(.required, for: .vertical)
        textView.setContentHuggingPriority(.required, for: .vertical)

        let rendered = buildContent()
        storage.setAttributedString(rendered.attributed)
        textView.accessibilityLabel = rendered.accessibilityLabel
        context.coordinator.lastKey = contentKey
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.openURL = openURL
        if context.coordinator.lastKey != contentKey {
            let rendered = buildContent()
            uiView.textStorage.setAttributedString(rendered.attributed)
            uiView.accessibilityLabel = rendered.accessibilityLabel
            context.coordinator.lastKey = contentKey
            uiView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width
        let measureWidth: CGFloat
        if let proposedWidth, proposedWidth.isFinite, proposedWidth > 0 {
            measureWidth = proposedWidth
        } else if uiView.bounds.width > 0 {
            measureWidth = uiView.bounds.width
        } else {
            measureWidth = CGFloat.greatestFiniteMagnitude
        }
        let container = uiView.textContainer
        let previousSize = container.size
        container.size = CGSize(width: measureWidth, height: .greatestFiniteMagnitude)
        uiView.layoutManager.ensureLayout(for: container)
        let used = uiView.layoutManager.usedRect(for: container)
        if previousSize.width > 0 && previousSize.width != measureWidth {
            container.size = previousSize
        }
        let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? ceil(used.width)
        return CGSize(width: max(1, width), height: max(1, ceil(used.height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var openURL: OpenURLAction
        var lastKey: MailSelectableTextView.ContentKey?

        init(openURL: OpenURLAction) {
            self.openURL = openURL
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                      defaultAction: UIAction) -> UIAction? {
            if case .link(let url) = textItem.content, let safe = MailBodyHTML.safeLink(url) {
                let action = openURL
                return UIAction { _ in action(safe) }
            }
            return defaultAction
        }

        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem,
                      defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            nil
        }
    }
}
#endif

#if os(macOS)
private struct MailAppKitTextRepresentable: NSViewRepresentable {
    let contentKey: MailSelectableTextView.ContentKey
    let buildContent: () -> MailSelectableRenderer.RenderedContent
    let openURL: OpenURLAction

    func makeCoordinator() -> Coordinator {
        Coordinator(openURL: openURL)
    }

    func makeNSView(context: Context) -> NSTextView {
        let storage = NSTextStorage()
        let layoutManager = MailQuoteBarLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let textView = NSTextView(frame: .zero, textContainer: container)
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.textContainerInset = .zero
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ]
        textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textView.setContentHuggingPriority(.required, for: .vertical)

        let rendered = buildContent()
        storage.setAttributedString(rendered.attributed)
        textView.setAccessibilityLabel(rendered.accessibilityLabel)
        context.coordinator.lastKey = contentKey
        return textView
    }

    func updateNSView(_ nsView: NSTextView, context: Context) {
        context.coordinator.openURL = openURL
        if context.coordinator.lastKey != contentKey {
            let rendered = buildContent()
            nsView.textStorage?.setAttributedString(rendered.attributed)
            nsView.setAccessibilityLabel(rendered.accessibilityLabel)
            context.coordinator.lastKey = contentKey
            nsView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let container = nsView.textContainer, let layoutManager = nsView.layoutManager else { return nil }
        let proposedWidth = proposal.width
        let measureWidth: CGFloat
        if let proposedWidth, proposedWidth.isFinite, proposedWidth > 0 {
            measureWidth = proposedWidth
        } else if nsView.bounds.width > 0 {
            measureWidth = nsView.bounds.width
        } else {
            measureWidth = CGFloat.greatestFiniteMagnitude
        }
        let previousSize = container.size
        container.size = NSSize(width: measureWidth, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container)
        if previousSize.width > 0 && previousSize.width != measureWidth {
            container.size = previousSize
        }
        let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? ceil(used.width)
        return CGSize(width: max(1, width), height: max(1, ceil(used.height)))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var openURL: OpenURLAction
        var lastKey: MailSelectableTextView.ContentKey?

        init(openURL: OpenURLAction) {
            self.openURL = openURL
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let candidate = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url = MailBodyHTML.safeLink(candidate) else { return false }
            openURL(url)
            return true
        }
    }
}
#endif

#endif
