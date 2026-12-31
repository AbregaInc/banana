#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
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

    static func formatted(_ text: String, mentions: [WhatsAppMention] = [], dark: Bool = false) -> AttributedString {
        let value = NSMutableAttributedString(string: text)
        for (index, mention) in mentions.enumerated() {
            let range = mention.range
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= value.length else { continue }
            #if os(iOS)
            let ink = UIColor.systemTeal
            #else
            let ink = dark ? NSColor(srgbRed: 0.42, green: 0.84, blue: 0.88, alpha: 1)
                           : NSColor(srgbRed: 0, green: 0.36, blue: 0.40, alpha: 1)
            #endif
            value.addAttributes([.foregroundColor: ink, .link: URL(string: "banana-mention://contact/\(index)")!,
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

#if os(macOS)
struct MacWhatsAppRichText: View {
    let text: String
    var mentions: [WhatsAppMention] = []
    var selectable = true
    @Environment(\.colorScheme) private var colorScheme
    private struct Source: Equatable { let text: String; let mentions: [WhatsAppMention]; let dark: Bool }
    @State private var result: (source: Source, value: AttributedString)?
    private var source: Source { Source(text: text, mentions: mentions, dark: colorScheme == .dark) }

    private var displayed: AttributedString {
        if let result, result.source == source { return result.value }
        return AttributedString(text)
    }

    @ViewBuilder private var messageText: some View {
        let value = displayed
        Group {
            if selectable, value.runs.count == 1, let destination = value.runs.first?.link {
                if destination.scheme == "banana-mention" {
                    Link(destination: destination) { Text(verbatim: String(value.characters)).fontWeight(.semibold) }
                        .buttonStyle(.plain).foregroundStyle(.teal)
                } else {
                    Link(destination: destination) { Text(verbatim: String(value.characters)).underline() }
                        .foregroundStyle(.link)
                }
            } else if selectable {
                Text(value).textSelection(.enabled)
            } else {
                Text(value)
            }
        }
    }

    var body: some View {
        Group {
            if mentions.isEmpty {
                messageText
            } else {
                messageText.modifier(MacMentionLinks(mentions: mentions))
            }
        }
        .task(id: source) {
            let source = self.source
            let formatted = await Task.detached(priority: .userInitiated) { MacWhatsAppText.formatted(source.text, mentions: source.mentions, dark: source.dark) }.value
            if !Task.isCancelled { result = (source, formatted) }
        }
    }
}
private struct MacMentionLinks: ViewModifier {
    let mentions: [WhatsAppMention]
    @Environment(\.whatsAppDirectory) private var directory
    @Environment(\.whatsAppPhotoSession) private var session
    @State private var request: MacMentionRequest?

    func body(content: Content) -> some View {
        content
            .background { MacMentionPresenter(request: request, directory: directory, session: session) }
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "banana-mention" else {
                    return LinkPolicy.allowed(url) != nil ? .systemAction : .discarded
                }
                guard let person = MacWhatsAppText.contact(for: url, mentions: mentions) else { return .discarded }
                let event = NSApp.currentEvent
                let point = event?.type == .leftMouseUp || event?.type == .leftMouseDown ? NSEvent.mouseLocation : nil
                request = MacMentionRequest(person: person, screenPoint: point, openChat: directory?.openDirectChat(for: person.jid))
                return .handled
            })
    }
}

extension MacWhatsAppText {
    static func contact(for url: URL, mentions: [WhatsAppMention]) -> WhatsAppMention? {
        guard url.scheme == "banana-mention", let index = Int(url.lastPathComponent),
              mentions.indices.contains(index), url.absoluteString == "banana-mention://contact/\(index)" else { return nil }
        return mentions[index]
    }
}

private struct MacMentionRequest: Identifiable {
    let id = UUID()
    let person: WhatsAppMention
    let screenPoint: CGPoint?
    let openChat: (() -> Void)?
}

private struct MacMentionPresenter: NSViewRepresentable {
    let request: MacMentionRequest?

    let directory: (any MacWhatsAppChatDirectory)?
    let session: String?

    final class Anchor: NSView {
        var last: UUID?
        var popover: NSPopover?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        guard let request, request.id != view.last, let window = view.window else { return }
        view.last = request.id
        view.popover?.close()
        let popover = NSPopover()
        let action = request.openChat.map { open in { [weak popover] in popover?.close(); open() } }
        popover.contentViewController = NSHostingController(rootView: EntityCard(reference: EntityReference(endpoint: .whatsApp(request.person.jid), name: request.person.name, context: "WhatsApp", phone: request.person.phone), openChat: action, close: { [weak popover] in popover?.close() }).environment(\.whatsAppDirectory, directory).environment(\.whatsAppPhotoSession, session))
        popover.behavior = .transient
        let point = request.screenPoint.map { view.convert(window.convertPoint(fromScreen: $0), from: nil) }
        let rect = point.flatMap { view.bounds.contains($0) ? NSRect(origin: $0, size: NSSize(width: 1, height: 1)) : nil }
        view.popover = popover
        popover.show(relativeTo: rect ?? view.bounds, of: view, preferredEdge: .minY)
    }

    static func dismantleNSView(_ view: Anchor, coordinator: Void) { view.popover?.close() }
}
#endif
#endif
