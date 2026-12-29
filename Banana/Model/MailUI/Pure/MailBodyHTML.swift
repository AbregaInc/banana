#if !BANANA_PUBLIC
import Foundation

struct MailList {
    static let maxDepth = 3
    static let indent = "  "

    static func prefix(_ depth: Int) -> String {
        String(repeating: indent, count: min(max(0, depth), maxDepth))
    }

    private var counters: [Int] = []

    mutating func marker(ordered: Bool, depth: Int, number: Int? = nil, bullet: String = "- ") -> String {
        let level = min(max(0, depth), Self.maxDepth)
        if counters.count > level + 1 { counters.removeLast(counters.count - level - 1) }
        while level >= counters.count { counters.append(0) }
        let index = counters[level]
        counters[level] = ordered ? (number ?? (index < Int.max ? index + 1 : index)) : 0
        return Self.prefix(level) + (ordered ? "\(counters[level]). " : bullet)
    }
}

enum MailBodyHTML {

    static let bananaSignature: MailDraftPart = {
        let text = MailText(blocks: [
            MailTextBlock(kind: .paragraph, runs: [
                MailTextRun(text: "Sent from ", link: nil),
                MailTextRun(text: "Banana", link: URL(string: "https://bananatheapp.com/")),
            ]),
        ])
        return MailDraftPart(
            fragment: MailFragment(html: "<div class=\"gmail_signature\">" + html(text) + "</div>"),
            body: .text(text, quoteStartsAt: nil, notices: [])
        )
    }()

    static func message(body: MailText, signature: MailDraftPart?,
                        quote: MailDraftPart?) -> (html: String, plain: String) {
        var html = Self.html(body)
        var parts: [String] = []
        let words = Self.plain(body)
        if !words.isEmpty { parts.append(words) }
        if let signature {
            html += signature.fragment.html
            if let text = signature.text.map { Self.plain($0) }, !text.isEmpty { parts.append("-- \n" + text) }
        }
        if let quote {
            html += quote.fragment.html
            if let text = quote.text.map { Self.plain($0) }, !text.isEmpty { parts.append(text) }
        }
        return (html, parts.joined(separator: "\n\n"))
    }

    static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    static let maxQuoteDepth = 5

    static func safeLink(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return nil }
        let text = url.absoluteString
        guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0.properties.isWhitespace })
        else { return nil }
        if scheme == "mailto" {
            return text.count > "mailto:".count ? url : nil
        }
        guard let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func html(_ text: MailText) -> String {
        let blocks = trimmed(text.blocks)
        guard !blocks.isEmpty else { return "" }
        var out = ""
        var lines: [String] = []
        var blanks = 0
        var lists: [(depth: Int, ordered: Bool)] = []
        var quoteDepth = 0
        var quoteLines: [String] = []

        func flushParagraph() {
            guard !lines.isEmpty else { return }
            out += "<p>" + lines.joined(separator: "<br>") + "</p>"
            lines = []
        }
        func flushQuote() {
            guard !quoteLines.isEmpty else { return }
            out += "<p>" + quoteLines.joined(separator: "<br>") + "</p>"
            quoteLines = []
        }
        func closeList(to depth: Int = 0) {
            while let last = lists.last, last.depth >= depth {
                out += lists.removeLast().ordered ? "</li></ol>" : "</li></ul>"
            }
        }
        func closeQuote() {
            flushQuote()
            while quoteDepth > 0 { out += "</blockquote>"; quoteDepth -= 1 }
        }
        for block in blocks {
            let empty = isEmpty(block)
            switch block.kind {
            case .quote(let rawDepth):
                let depth = min(max(rawDepth, 1), maxQuoteDepth)
                if empty, quoteDepth == 0 {
                    if !lines.isEmpty { flushParagraph(); blanks = 1 } else { blanks += 1 }
                    continue
                }
                if quoteDepth == 0 {
                    flushParagraph()
                    closeList()
                    if blanks > 1 { out += String(repeating: "<p><br></p>", count: blanks - 1) }
                    blanks = 0
                }
                if depth != quoteDepth {
                    flushQuote()
                    while quoteDepth < depth { out += "<blockquote>"; quoteDepth += 1 }
                    while quoteDepth > depth { out += "</blockquote>"; quoteDepth -= 1 }
                }
                if empty { flushQuote() } else { quoteLines.append(inline(block.runs)) }
            case .item(let ordered, let requested, _):
                guard !empty else { continue }
                if quoteDepth > 0 { closeQuote() }
                flushParagraph()
                let depth = min(max(0, requested), MailList.maxDepth)
                closeList(to: depth + 1)
                if let last = lists.last, last.depth == depth, last.ordered != ordered { closeList(to: depth) }
                if lists.last?.depth != depth {
                    if blanks > 1 { out += String(repeating: "<p><br></p>", count: blanks - 1) }
                    blanks = 0
                    let extra = depth - ((lists.last?.depth ?? -1) + 1)
                    let margin = extra > 0 ? " style=\"margin-inline-start:\(2 * extra)em\"" : ""
                    out += ordered ? "<ol\(margin)>" : "<ul\(margin)>"
                    lists.append((depth, ordered))
                } else {
                    out += "</li>"
                }
                out += "<li>" + inline(block.runs)
            case .paragraph, .heading, .preformatted, .rule, .fineprint, .picture, .table:
                if quoteDepth > 0 { closeQuote() }
                closeList()
                if empty {
                    if !lines.isEmpty { flushParagraph(); blanks = 1 } else { blanks += 1 }
                } else {
                    if lines.isEmpty, blanks > 1 { out += String(repeating: "<p><br></p>", count: blanks - 1) }
                    blanks = 0
                    lines.append(block.kind == .rule ? "---" : inline(block.runs))
                }
            }
        }
        flushParagraph()
        closeList()
        closeQuote()
        return out
    }

    private static func inline(_ runs: [MailTextRun]) -> String {
        var out = ""
        var afterSpace = true
        for run in coalesced(runs) {
            var piece = escaped(run.text, afterSpace: &afterSpace)
            if run.style.contains(.underline), safeLink(run.link) == nil { piece = "<u>" + piece + "</u>" }
            if run.style.contains(.italic) { piece = "<i>" + piece + "</i>" }
            if run.style.contains(.bold) { piece = "<b>" + piece + "</b>" }
            if let link = safeLink(run.link) {
                piece = "<a href=\"" + escaped(link.absoluteString) + "\">" + piece + "</a>"
            }
            out += piece
        }
        return out
    }

    static func escaped(_ text: String) -> String {
        var afterSpace = false
        return escaped(text, afterSpace: &afterSpace)
    }

    private static func escaped(_ text: String, afterSpace: inout Bool) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"; afterSpace = false
            case "<": out += "&lt;"; afterSpace = false
            case ">": out += "&gt;"; afterSpace = false
            case "\"": out += "&quot;"; afterSpace = false
            case "'": out += "&#39;"; afterSpace = false
            case "\n", "\r\n", "\r": out += "<br>"; afterSpace = true
            case " ":
                out += afterSpace ? "&nbsp;" : " "
                afterSpace = true
            default:
                out.append(character); afterSpace = false
            }
        }
        return out
    }

    static func plain(_ text: MailText) -> String {
        let blocks = trimmed(text.blocks)
        guard !blocks.isEmpty else { return "" }
        var lines: [String] = []
        var list = MailList()
        for block in blocks {
            if case .item(let ordered, let depth, _) = block.kind {
                guard !isEmpty(block) else { continue }
                lines.append(list.marker(ordered: ordered, depth: depth) + plainInline(block.runs))
                continue
            }
            list = MailList()
            switch block.kind {
            case .quote(let depth):
                let marks = String(repeating: ">", count: min(max(depth, 1), maxQuoteDepth))
                let line = plainInline(block.runs)
                lines.append(line.isEmpty ? marks : marks + " " + line)
            case .rule:
                lines.append("---")
            default:
                lines.append(plainInline(block.runs))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func plainInline(_ runs: [MailTextRun]) -> String {
        var out = ""
        for run in coalesced(runs) {
            guard let link = safeLink(run.link) else { out += run.text; continue }
            let address = link.absoluteString
            let shown = run.text.trimmingCharacters(in: .whitespaces)
            let bare = address.hasPrefix("mailto:") ? String(address.dropFirst("mailto:".count)) : address
            if shown.isEmpty {
                out += bare
            } else if shown == address || shown == bare {
                out += run.text
            } else {
                out += run.text + " (" + bare + ")"
            }
        }
        return out
    }

    private static func trimmed(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var first = 0
        var last = blocks.count
        while first < last, isEmpty(blocks[first]) { first += 1 }
        while last > first, isEmpty(blocks[last - 1]) { last -= 1 }
        return Array(blocks[first..<last])
    }

    private static func isEmpty(_ block: MailTextBlock) -> Bool {
        if case .rule = block.kind { return false }
        return block.runs.allSatisfy { $0.text.allSatisfy(\.isWhitespace) }
    }

    private static func coalesced(_ runs: [MailTextRun]) -> [MailTextRun] {
        var out: [MailTextRun] = []
        for run in runs where !run.text.isEmpty {
            let style = run.style.intersection([.bold, .italic, .underline])
            let link = safeLink(run.link)
            if var last = out.last, last.style == style, last.link == link {
                last.text += run.text
                out[out.count - 1] = last
            } else {
                out.append(MailTextRun(text: run.text, style: style, link: link))
            }
        }
        return out
    }
}

#endif
