#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import SwiftUI

enum MacWhatsAppText {
    private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let code = try! NSRegularExpression(pattern: #"(?s)`{3}(.+?)`{3}|(?<!\w)`([^`\n]+)`(?!\w)"#)
    private static let styles: [(NSRegularExpression, InlinePresentationIntent)] = [
        (#"(?<![\p{L}\p{N}])\*(?!\s)([^*\n]+?)(?<!\s)\*(?![\p{L}\p{N}])"#, InlinePresentationIntent.stronglyEmphasized),
        (#"(?<![\p{L}\p{N}])_(?!\s)([^_\n]+?)(?<!\s)_(?![\p{L}\p{N}])"#, InlinePresentationIntent.emphasized),
        (#"(?<![\p{L}\p{N}])~(?!\s)([^~\n]+?)(?<!\s)~(?![\p{L}\p{N}])"#, InlinePresentationIntent.strikethrough)
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    private static let linePrefix = try! NSRegularExpression(pattern: #"(?m)^([-*]|>) "#)
    private static let verbatim = NSAttributedString.Key("BananaWhatsAppVerbatim")

    static func formatted(_ text: String, mentions: [NSRange] = [], dark: Bool = false) -> AttributedString {
        let value = NSMutableAttributedString(string: text)
        for range in mentions where range.location >= 0 && range.length > 0 && NSMaxRange(range) <= value.length {
            let ink = dark ? NSColor(srgbRed: 0.42, green: 0.84, blue: 0.88, alpha: 1)
                           : NSColor(srgbRed: 0, green: 0.36, blue: 0.40, alpha: 1)
            value.addAttributes([.foregroundColor: ink,
                                 .inlinePresentationIntent: NSNumber(value: InlinePresentationIntent.stronglyEmphasized.rawValue),
                                 verbatim: true], range: range)
        }
        func whole() -> NSRange { NSRange(location: 0, length: value.length) }
        func isProtected(_ index: Int) -> Bool {
            value.attribute(verbatim, at: index, effectiveRange: nil) != nil ||
                value.attribute(.link, at: index, effectiveRange: nil) != nil
        }
        for match in code.matches(in: text, range: whole()).reversed() {
            guard !isProtected(match.range.location) else { continue }
            let enclosed = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
            let literal = (text as NSString).substring(with: enclosed)
            value.replaceCharacters(in: match.range, with: NSAttributedString(string: literal, attributes: [
                .inlinePresentationIntent: NSNumber(value: InlinePresentationIntent.code.rawValue), verbatim: true
            ]))
        }
        if text.contains(".") || text.contains("://") {
            for match in links?.matches(in: value.string, range: whole()) ?? [] {
                if !isProtected(match.range.location), let url = LinkPolicy.allowed(match.url) {
                    value.addAttributes([.link: url, .underlineStyle: NSUnderlineStyle.single.rawValue], range: match.range)
                }
            }
        }
        for match in linePrefix.matches(in: value.string, range: whole()).reversed() where !isProtected(match.range.location) {
            let marker = (value.string as NSString).substring(with: match.range(at: 1))
            value.replaceCharacters(in: match.range, with: marker == ">" ? "│ " : "• ")
        }
        for (pattern, trait) in styles {
            for match in pattern.matches(in: value.string, range: whole()).reversed() {
                let start = match.range.location
                let end = NSMaxRange(match.range) - 1
                guard !isProtected(start), !isProtected(end) else { continue }
                let inner = match.range(at: 1)
                value.enumerateAttribute(.inlinePresentationIntent, in: inner) { previous, range, _ in
                    let flags = (previous as? NSNumber)?.uintValue ?? 0
                    value.addAttribute(.inlinePresentationIntent, value: NSNumber(value: flags | trait.rawValue), range: range)
                }
                value.deleteCharacters(in: NSRange(location: end, length: 1))
                value.deleteCharacters(in: NSRange(location: start, length: 1))
            }
        }
        return AttributedString(value)
    }
}

struct MacWhatsAppRichText: View {
    let text: String
    var mentions: [NSRange] = []
    @Environment(\.colorScheme) private var colorScheme
    private struct Source: Equatable { let text: String; let mentions: [NSRange]; let dark: Bool }
    @State private var result: (source: Source, value: AttributedString)?
    private var source: Source { Source(text: text, mentions: mentions, dark: colorScheme == .dark) }

    private var displayed: AttributedString {
        if let result, result.source == source { return result.value }
        return AttributedString(text)
    }

    var body: some View {
        let value = displayed
        Group {
            if value.runs.count == 1, let destination = value.runs.first?.link {
                Link(destination: destination) { Text(verbatim: String(value.characters)).underline() }
                    .foregroundStyle(.link)
            } else {
                Text(value).textSelection(.enabled)
            }
        }
        .task(id: source) {
            let source = self.source
            let formatted = await Task.detached(priority: .userInitiated) { MacWhatsAppText.formatted(source.text, mentions: source.mentions, dark: source.dark) }.value
            if !Task.isCancelled { result = (source, formatted) }
        }
    }
}
#endif
