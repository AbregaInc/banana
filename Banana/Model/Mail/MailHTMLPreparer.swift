#if !BANANA_PUBLIC
import Foundation
import SwiftSoup

struct MailPreparedBody: Codable, Equatable, Sendable {
    var version: Int
    var text: MailText
    var shownAsText: Bool
    /// Index of the final quoted run, which may be followed by signature pictures.
    /// Made with the text, so opening a message does not parse it again.
    var quoteStartsAt: Int? = nil
    /// Use formatted HTML when the native grid cannot preserve a data table's structure.
    /// Optional so older cached bodies remain decodable until background preparation catches up.
    var prefersOriginal: Bool? = nil

    var body: MailBody {
        var notices: [MailBodyNotice] = shownAsText ? [.shownAsText] : []
        if prefersOriginal == true { notices.append(.designedLayout) }
        return .text(text, quoteStartsAt: quoteStartsAt, notices: notices)
    }

    static func quoteStart(of blocks: [MailTextBlock], allowTrailingSignature: Bool = false) -> Int? {
        guard let lastQuote = blocks.lastIndex(where: {
            if case .quote = $0.kind { return true }
            return false
        }) else { return nil }
        let afterQuote = blocks[(lastQuote + 1)...]
        var trimmedEnd = afterQuote.endIndex
        while trimmedEnd > afterQuote.startIndex {
            let prev = afterQuote.index(before: trimmedEnd)
            switch afterQuote[prev].kind {
            case .picture, .rule, .fineprint: trimmedEnd = prev
            default: break
            }
            if trimmedEnd != prev { break }
        }
        let remainder = afterQuote[afterQuote.startIndex..<trimmedEnd]
        if !remainder.isEmpty {
            guard allowTrailingSignature || isTrailingSignatureOrDisclaimer(remainder) else { return nil }
        }
        var start = lastQuote
        while start > 0 {
            guard case .quote = blocks[start - 1].kind else { break }
            start -= 1
        }
        // A message that is only a quote (a forward) has nothing to fold it under.
        return start == 0 ? nil : start
    }

    private static func isTrailingSignatureOrDisclaimer(_ slice: ArraySlice<MailTextBlock>) -> Bool {
        var totalBytes = 0
        var texts: [String] = []
        texts.reserveCapacity(slice.count)
        for block in slice {
            switch block.kind {
            case .paragraph, .heading, .item, .fineprint, .rule, .picture: break
            default: return false
            }
            let text = block.runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            totalBytes += text.utf8.count
            guard totalBytes <= 3_000, !text.contains("?") else { return false }
            texts.append(text)
        }
        guard let first = texts.first else { return true }
        if ["--", "---", "—", "——", "___", "____"].contains(first) || first.hasPrefix("--\n") || first.hasPrefix("---\n") {
            return true
        }
        let lower = first.lowercased()
        let clientFooters = ["sent from ", "sent via ", "get outlook for ", "download outlook", "enviado desde ", "envoyé de "]
        if texts.count <= 3, totalBytes <= 300, clientFooters.contains(where: lower.hasPrefix) {
            return true
        }
        let disclaimers = [
            "confidentiality notice", "confidential:", "disclaimer:", "important notice",
            "this email and any", "this e-mail and any", "the information in this email",
            "the information in this e-mail", "this message is intended", "privileged and confidential"
        ]
        return disclaimers.contains(where: lower.hasPrefix)
    }
}

/// Runs on the preparation worker, before opening. Uses the pinned library's parser.
enum MailHTMLPreparer {
    static let version = 16
    static let maximumBytes = 2 * 1024 * 1024
    static let maximumNodes = 50_000
    /// Tags counted before parsing (one pass over the bytes): the parser's work grows with them,
    /// so a message of many small tags is read only up to this many.
    static let maximumTags = 100_000

    /// The HTML up to its `maximumTags`th tag, or nil when it has fewer.
    static func cutAtTagLimit(_ html: String) -> String? {
        var tags = 0
        for (offset, byte) in html.utf8.enumerated() where byte == UInt8(ascii: "<") {
            tags += 1
            if tags > maximumTags { return String(decoding: html.utf8.prefix(offset), as: UTF8.self) }
        }
        return nil
    }
    /// How deep the walk recurses; deeper content is read flat, in document order.
    static let maximumDepth = 48
    enum Failure: Error { case tooLarge, tooComplex }

    /// The draft editor can round-trip this subset of Gmail's compose markup. The reader's
    /// ability to display a richer message is not evidence that the editor can save it.
    static func editableDraftHTML(_ html: String) throws -> (body: String, signature: MailDraftPart?, quote: MailDraftPart?)? {
        guard html.utf8.count <= 384 * 1024 else { return nil }
        let document = try SwiftSoup.parse(html)
        guard withinBounds(document), let body = document.body(),
              document.head()?.children().isEmpty() != false else { return nil }
        let plain: Set<String> = ["body", "div", "p", "span", "br", "b", "strong", "i", "em", "u", "blockquote", "ul", "ol", "li"]
        let gmailClasses: Set<String> = ["gmail_signature", "gmail_quote", "gmail_quote_container", "gmail_attr"]
        func classes(_ element: Element) throws -> Set<String> {
            Set(try element.attr("class").split(whereSeparator: \.isWhitespace).map(String.init))
        }
        var stack = [body]
        while let element = stack.popLast() {
            let tag = element.tagNameNormal()
            let keys = Set(element.getAttributes()?.asList().map { $0.getKey() } ?? [])
            if tag == "a" {
                guard keys == ["href"], safeHref(try element.attr("href")) != nil else { return nil }
            } else {
                guard plain.contains(tag) else { return nil }
                if keys.contains("dir"), try element.attr("dir") != "ltr" { return nil }
                if keys.contains("class"), try !classes(element).isSubset(of: gmailClasses) { return nil }
                if keys.contains("data-smartmail"), try element.attr("data-smartmail") != "gmail_signature" { return nil }
                if keys.contains("type"), tag != "blockquote" { return nil }
                if keys.contains("type"), try element.attr("type") != "cite" { return nil }
                if keys.contains("style") {
                    // Gmail's default reply border. Keep arbitrary styles out of the editable subset.
                    guard tag == "blockquote", try element.attr("style").filter({ !$0.isWhitespace })
                        == "margin:000.8ex;border-left:1px#cccsolid;padding-left:1ex" else { return nil }
                }
                guard keys.isSubset(of: ["dir", "class", "data-smartmail", "type", "style"]) else { return nil }
            }
            stack.append(contentsOf: elements(element))
        }
        func fragment(_ element: Element) throws -> MailDraftPart {
            let html = try element.outerHtml()
            return MailDraftPart(fragment: MailFragment(html: html), body: try prepare(plain: nil, html: html).body)
        }
        var signature: MailDraftPart?, quote: MailDraftPart?
        func split(_ container: Element, depth: Int) throws -> Bool {
            guard depth <= maximumDepth else { return false }
            for node in container.getChildNodes() {
                guard let element = node as? Element else {
                    if let text = node as? TextNode, signature != nil || quote != nil,
                       !text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
                    continue
                }
                let names = try classes(element)
                if names.contains("gmail_signature") {
                    guard signature == nil, quote == nil else { return false }
                    signature = try fragment(element)
                } else if names.contains("gmail_quote") || names.contains("gmail_quote_container") || element.tagNameNormal() == "blockquote" {
                    guard quote == nil else { return false }
                    quote = try fragment(element)
                } else {
                    guard try split(element, depth: depth + 1) else { return false }
                    continue
                }
                try element.remove()
            }
            return true
        }
        guard try split(body, depth: 0) else { return nil }
        return (try body.html(), signature, quote)
    }

    static func prepare(plain: String?, html: String?, preserveBlankLines: Bool = false,
                        measure: ((String, Double) -> Void)? = nil) throws -> MailPreparedBody {
        var previous = measure == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        func mark(_ phase: String) {
            guard let measure else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            measure(phase, Double(now - previous) / 1_000_000)
            previous = now
        }
        if let html {
            // Beyond what native text is made from: the plain part, else the words of as much of
            // the HTML as is taken. A message is never left without a body, so it is prepared once
            // and never asked for again (a failure here was retried on every pull, for ever).
            guard html.utf8.count <= maximumBytes else {
                if let shown = usablePlain(plain) { return shown }
                return try wordsOnly(SwiftSoup.parse(String(decoding: html.utf8.prefix(maximumBytes), as: UTF8.self)))
            }
            // More tags than are parsed in time: the plain part, else the words of the first ones.
            if let cut = cutAtTagLimit(html) {
                if let shown = usablePlain(plain) { return shown }
                return try wordsOnly(SwiftSoup.parse(cut))
            }
            // Parsed as a document, not a body fragment: SwiftSoup builds a document's tree in one
            // bulk pass, but registers every node of a fragment with its document as it is inserted,
            // walking up its ancestors, which was half the parse. What moves to the head is title,
            // style, meta, link and base, never shown as text, and a noscript before any body
            // content, now not shown; a frameset document has no body and shows its plain part.
            let source = try SwiftSoup.parse(MailCharset.recoverUTF8HTML(html))
            mark("parse")
            // Bound subsequent walks independently of the parser's input-size bound.
            // Depth is not a limit: below `maximumDepth` the walk reads a subtree's words flat
            // (`flatText`), so a newsletter of tables in tables, or a long chain of quoted replies,
            // still shows every word without recursing deeper. More pieces than are walked in time:
            // the plain part, else the document's words.
            if !withinBounds(source) { return try usablePlain(plain) ?? wordsOnly(source) }
            mark("bounds")
            // Native text reads only text nodes, the listed formatting tags and checked http/https/mailto
            // links, so it walks the parsed tree directly. Script and style content are data nodes and are
            // never read. The Original view prepares its own cleaned document (MailOriginalDocument).
            guard let body = source.body() else { return plainBody(plain ?? "", shownAsText: true) }
            let needs = DocNeeds(html)
            let (native, pictures, allowTrailingSignature) = try nativeText(body, needs: needs,
                                                                            preserveBlankLines: preserveBlankLines)
            mark("nativeText")
            if let measure {
                for (name, count) in pictures.named { measure("pictures." + name, Double(count)) }
            }
            let formatted = needsFormattedLayout(body, needs: needs, native: native)
            mark("layoutDecision")
            return MailPreparedBody(version: version, text: native, shownAsText: true,
                                    quoteStartsAt: MailPreparedBody.quoteStart(of: native.blocks,
                                                                             allowTrailingSignature: allowTrailingSignature),
                                    prefersOriginal: formatted)
        }
        return plainBody(clipped(plain ?? ""), shownAsText: false)
    }

    /// Use formatted layout when native blocks lose a visual relationship or omit a table image.
    /// Fonts, colors, wrapper tables, and quoted history alone are not evidence.
    /// This uses the same visibility and table rules as native preparation.
    private static func needsFormattedLayout(_ root: Element, needs: DocNeeds, native: MailText) -> Bool {
        var stack: [Element] = [root]
        while let element = stack.popLast() {
            let tag = element.tagNameNormal()
            let traits = look(of: element, tag: tag, needs: needs)
            if traits.contains(.hidden) || traits.contains(.quoteHeader) || traits.contains(.outlookReply) || tag == "blockquote" { continue }
            if tag == "td", traits.contains(.backgroundImage) {
                guard let alternate = backgroundAlternate(in: element), let url = URL(string: alternate.source),
                      native.blocks.contains(where: {
                          if case .picture(let image) = $0.kind { return image.source == .remote(url) }
                          return false
                      }) else { return true }
            }
            if tag == "tr", hasParallelHeadings(element, needs: needs),
               plainPanelCells(element, needs: needs) == nil, headedRecords(element, needs: needs) == nil {
                return true
            }
            if tag == "table", hasOwnDataSemantics(element) {
                // Native cells already include an image's text alternative. Only a graphic
                // without one needs the formatted renderer. Tracking pixels never justify layout.
                if let images = try? element.select("img") {
                    for image in images {
                        if (try? image.attr("role")) == "presentation" || (try? image.attr("aria-hidden")) == "true" { continue }
                        var counts = PictureCounts()
                        if let image = picture(of: image, link: nil, counts: &counts, preserveSmall: true),
                           image.alt.isEmpty { return true }
                    }
                }
                // Native grids currently have no caption slot. Do not silently drop one.
                if elements(element).contains(where: { $0.tagNameNormal() == "caption" }) || tableShape(element, needs: needs) == nil { return true }
            }
            stack.append(contentsOf: elements(element))
        }
        return false
    }

    /// An image-only cell can describe the same artwork as a CSS background and as an alternate
    /// image, hidden when its background is in use. Keep that image with its own description.
    private static func backgroundAlternate(in cell: Element) -> (image: Element, source: String)? {
        guard let style = try? cell.attr("style") else { return nil }
        let values = style.split(separator: ";").compactMap { declaration -> String? in
            let pair = declaration.split(separator: ":", maxSplits: 1)
            guard pair.count == 2,
                  pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "background-image"
            else { return nil }
            return pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard values.count == 1, let value = values.first, value.lowercased().hasPrefix("url("),
              value.hasSuffix(")") else { return nil }
        let source = value.dropFirst(4).dropLast().trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t\r\n"))
        guard !source.isEmpty else { return nil }
        var stack = cell.getChildNodes()
        var image: Element?
        while let node = stack.popLast() {
            if let text = node as? TextNode {
                guard text.getWholeText().allSatisfy(\.isWhitespace) else { return nil }
            } else if let element = node as? Element {
                switch element.tagNameNormal() {
                case "table", "tbody", "thead", "tfoot", "tr", "td", "div", "span":
                    stack.append(contentsOf: element.getChildNodes())
                case "img":
                    guard image == nil,
                          (try? element.attr("src"))?.trimmingCharacters(in: .whitespacesAndNewlines) == source
                    else { return nil }
                    image = element
                default: return nil
                }
            }
        }
        return image.map { ($0, source) }
    }

    private static let panelHeadings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    private static func hasPanelHeading(_ cell: Element, needs: DocNeeds) -> Bool {
        cell.tagNameNormal() == "td" && !look(of: cell, tag: "td", needs: needs).contains(.hidden)
            && elements(cell).contains {
                let tag = $0.tagNameNormal()
                return panelHeadings.contains(tag) && !look(of: $0, tag: tag, needs: needs).contains(.hidden)
            }
    }

    private static func hasParallelHeadings(_ row: Element, needs: DocNeeds) -> Bool {
        var headedCells = 0
        for cell in elements(row) where hasPanelHeading(cell, needs: needs) {
            headedCells += 1
            if headedCells == 2 { return true }
        }
        return false
    }

    /// A panel must keep its label and value in the same cell. A heading-only row may
    /// label cells in a later row or a separate part of the template.
    private static func plainPanelCells(_ row: Element, needs: DocNeeds) -> [Element]? {
        guard let cells = compactRowCells(row, needs: needs, allowingHeadings: true),
              cells.allSatisfy({ hasPanelValue($0, needs: needs) }) else { return nil }
        var container = row.parent()
        while let current = container, current.tagNameNormal() != "table" { container = current.parent() }
        guard let table = container, !hasOwnDataSemantics(table) else { return nil }
        return cells
    }

    private static func hasPanelValue(_ cell: Element, needs: DocNeeds) -> Bool {
        var hasHeading = false
        for child in cell.getChildNodes() where hasPanelText(child, needs: needs) {
            if hasHeading { return true }
            if let heading = child as? Element, panelHeadings.contains(heading.tagNameNormal()) {
                hasHeading = true
            }
        }
        return false
    }

    private static func hasPanelText(_ node: Node, needs: DocNeeds) -> Bool {
        var pending = [node]
        while let next = pending.popLast() {
            if let text = next as? TextNode {
                if text.getWholeText().unicodeScalars.contains(where: { !isSpace($0.value) && !isInvisible($0.value) }) {
                    return true
                }
            } else if let element = next as? Element,
                      !look(of: element, tag: element.tagNameNormal(), needs: needs).contains(.hidden) {
                pending.append(contentsOf: element.getChildNodes())
            }
        }
        return false
    }

    private static func ownRows(_ table: Element, needs: DocNeeds) -> [Element]? {
        var rows: [Element] = []
        for child in elements(table) {
            let children: [Element]
            switch child.tagNameNormal() {
            case "tr": children = [child]
            case "thead", "tbody", "tfoot": children = elements(child)
            default: continue
            }
            for row in children where row.tagNameNormal() == "tr" && !look(of: row, tag: "tr", needs: needs).contains(.hidden) {
                guard rows.count < maximumTableRows * 2 else { return nil }
                rows.append(row)
            }
        }
        return rows
    }

    private struct HeadedRecords {
        let labels: [Element]
        let values: [[Element]]
        let rows: [Element]
        let followingTable: Element?
    }

    /// Heading cells identify their columns by position. Preserve the association only
    /// where the body repeats that shape, including optional empty gutters.
    private static func headedRecords(_ row: Element, needs: DocNeeds) -> HeadedRecords? {
        var parent = row.parent()
        while let current = parent, current.tagNameNormal() != "table" { parent = current.parent() }
        guard let header = parent, !hasOwnDataSemantics(header) else { return nil }
        guard let headers = ownRows(header, needs: needs), headers.first === row else { return nil }
        let cells = elements(row)
        func unspanned(_ cell: Element) -> Bool {
            guard cell.tagNameNormal() == "td", !look(of: cell, tag: "td", needs: needs).contains(.hidden) else { return false }
            return !needs.span || ["colspan", "rowspan"].allSatisfy { key in
                (Int((try? cell.attr(key)) ?? "") ?? 1) == 1
            }
        }
        func gutter(_ cell: Element) -> Bool {
            elements(cell).isEmpty && !hasPanelText(cell, needs: needs)
        }
        guard (2...maximumTableColumns).contains(cells.count), cells.allSatisfy(unspanned) else { return nil }
        let columns = cells.indices.filter { !gutter(cells[$0]) }
        guard columns.count >= 2, columns.allSatisfy({ index in
            let cell = cells[index]
            let content = cell.getChildNodes().filter { hasPanelText($0, needs: needs) }
            guard content.count == 1, let heading = content[0] as? Element else { return false }
            return panelHeadings.contains(heading.tagNameNormal()) &&
                elements(cell).allSatisfy { $0 === heading || look(of: $0, tag: $0.tagNameNormal(), needs: needs).contains(.hidden) }
        }) else { return nil }

        var followingTable: Element?
        var body = Array(headers.dropFirst())
        if body.isEmpty, let container = header.parent() {
            let siblings = elements(container)
            if let index = siblings.firstIndex(where: { $0 === header }), index + 1 < siblings.count {
                let sibling = siblings[index + 1]
                if sibling.tagNameNormal() == "table", !hasOwnDataSemantics(sibling),
                   !look(of: sibling, tag: "table", needs: needs).contains(.hidden),
                   elements(sibling).allSatisfy({ ["tr", "tbody", "thead", "tfoot", "colgroup"].contains($0.tagNameNormal()) }) {
                    guard let siblingRows = ownRows(sibling, needs: needs) else { return nil }
                    followingTable = sibling
                    body = siblingRows
                }
            }
        }
        var values: [[Element]] = []
        var consumedRows: [Element] = []
        for candidate in body {
            let children = elements(candidate)
            if children.allSatisfy(gutter) { continue }
            let matched = children.count == cells.count && children.allSatisfy(unspanned) &&
                children.indices.allSatisfy { index in
                    columns.contains(index) ? hasPanelText(children[index], needs: needs) : gutter(children[index])
                }
            guard matched else {
                if followingTable != nil { return nil }
                break
            }
            guard values.count < maximumTableRows else { return nil }
            values.append(columns.map { children[$0] })
            consumedRows.append(candidate)
        }
        guard !values.isEmpty else { return nil }
        return HeadedRecords(labels: columns.map { cells[$0] }, values: values, rows: consumedRows, followingTable: followingTable)
    }

    private static func hasOwnDataSemantics(_ table: Element) -> Bool {
        guard (try? table.attr("role")) != "presentation" else { return false }
        var rowCount = 0
        var hasHeader = false
        for child in elements(table) {
            let tag = child.tagNameNormal()
            if tag == "caption" { return true }
            let rows: [Element]
            switch tag {
            case "tr": rows = [child]
            case "thead", "tbody", "tfoot": rows = elements(child).filter { $0.tagNameNormal() == "tr" }
            default: continue
            }
            rowCount += rows.count
            // A row of headings by itself has no data relationships to preserve.
            if rowCount > 1, hasHeader { return true }
            for row in rows {
                for cell in elements(row) {
                    let tag = cell.tagNameNormal()
                    if tag == "th" {
                        if rowCount > 1 { return true }
                        hasHeader = true
                    }
                    if tag == "td", let span = try? cell.attr("rowspan"), (Int(span) ?? 1) > 1 { return true }
                }
            }
        }
        return false
    }

    /// Whether native text can be made from the tree in time: at most `maximumNodes` pieces. Depth is
    /// not counted; the walk reads what lies below `maximumDepth` flat.
    static func withinBounds(_ root: Node) -> Bool {
        var stack: [Node] = [root], nodes = 0
        while let node = stack.popLast() {
            nodes += 1
            guard nodes <= maximumNodes else { return false }
            stack.append(contentsOf: node.getChildNodes())
        }
        return true
    }

    /// A plain part worth showing instead of HTML that cannot be made native.
    private static func usablePlain(_ plain: String?) -> MailPreparedBody? {
        guard let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return plainBody(clipped(plain), shownAsText: true)
    }

    /// The document's words, in order, without its structure. The walk is iterative, so no
    /// nesting depth can exhaust the stack.
    private static func wordsOnly(_ document: Document) throws -> MailPreparedBody {
        plainBody(clipped(try (document.body() ?? document).text()), shownAsText: true)
    }

    /// At most `maximumBytes` of text, cut at a character boundary.
    private static func clipped(_ value: String) -> String {
        guard value.utf8.count > maximumBytes else { return value }
        var end = value.utf8.index(value.utf8.startIndex, offsetBy: maximumBytes)
        while end.samePosition(in: value.unicodeScalars) == nil { end = value.utf8.index(before: end) }
        return String(value.unicodeScalars[..<end])
    }

    private static func plainBody(_ value: String, shownAsText: Bool) -> MailPreparedBody {
        MailPreparedBody(version: version, text: MailText(blocks: [MailTextBlock(kind: .preformatted,
            runs: [MailTextRun(text: value.replacingOccurrences(of: "\0", with: ""), link: nil)])]),
            shownAsText: shownAsText)
    }

    // MARK: Native text

    /// Characters that take no room on screen: zero-width and joiner characters, soft hyphens, the
    /// combining grapheme joiner and byte-order marks. Newsletters pad their preview line with them.
    @inline(__always) private static func isInvisible(_ v: UInt32) -> Bool {
        switch v {
        case 0x00AD, 0x034F, 0x061C, 0x180E, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x206F, 0xFEFF: return true
        default: return false
        }
    }

    @inline(__always) private static func isSpace(_ v: UInt32) -> Bool {
        switch v {
        case 0x20, 0x09, 0x0A, 0x0D, 0x0C, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    /// Text as a browser lays it out: invisible characters gone, every run of white space one space.
    static func collapse(_ value: String) -> String {
        var out = String.UnicodeScalarView()
        var lastSpace = false
        for scalar in value.unicodeScalars {
            let v = scalar.value
            if v == 0 || isInvisible(v) { continue }
            if isSpace(v) {
                if !lastSpace { out.append(" ") }
                lastSpace = true
            } else {
                out.append(scalar)
                lastSpace = false
            }
        }
        return String(out)
    }

    private static func stripInvisible(_ value: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in value.unicodeScalars where scalar.value != 0 && !isInvisible(scalar.value) { out.append(scalar) }
        return String(out)
    }

    private enum Bytes {
        static let k_0 = Array("0".utf8)
        static let k_0_0 = Array("0.0".utf8)
        static let k_block = Array("block".utf8)
        static let k_border_bottom_width = Array("border-bottom-width".utf8)
        static let k_border_style = Array("border-style".utf8)
        static let k_solid = Array("solid".utf8)
        static let k_class = Array("class".utf8)
        static let k_colspan = Array("colspan".utf8)
        static let k_rowspan = Array("rowspan".utf8)
        static let k_data_smartmail = Array("data-smartmail".utf8)
        static let k_display = Array("display".utf8)
        static let k_divRplyFwdMsg = Array("divRplyFwdMsg".utf8)
        static let k_flex = Array("flex".utf8)
        static let k_float = Array("float".utf8)
        static let k_font_size = Array("font-size".utf8)
        static let k_grid = Array("grid".utf8)
        static let k_hidden = Array("hidden".utf8)
        static let k_id = Array("id".utf8)
        static let k_inline_block = Array("inline-block".utf8)
        static let k_left = Array("left".utf8)
        static let k_mail_editor_reference_message_container = Array("mail-editor-reference-message-container".utf8)
        static let k_max_height = Array("max-height".utf8)
        static let k_none = Array("none".utf8)
        static let k_opacity = Array("opacity".utf8)
        static let k_overflow = Array("overflow".utf8)
        static let k_right = Array("right".utf8)
        static let k_background_image = Array("background-image".utf8)
        static let k_url = Array("url(".utf8)
        static let k_style = Array("style".utf8)
        static let k_visibility = Array("visibility".utf8)
    }

    /// Which attributes the message could possibly use that matter here, found in one pass over its bytes. Reading an
    /// attribute through the parser is the slowest thing the walk does, so a message that cannot use one never pays for it.
    struct DocNeeds {
        var style = false, hidden = false, quote = false, outlook = false, preview = false, span = false, signature = false

        init(_ html: String) {
            var copy = html
            copy.withUTF8 { b in
                let n = b.count
                func match(_ i: Int, _ word: StaticString) -> Bool {
                    let len = word.utf8CodeUnitCount
                    guard i + len <= n else { return false }
                    return word.withUTF8Buffer { w in
                        for j in 0..<len { var c = b[i + j]; if c >= 65 && c <= 90 { c += 32 }; if c != w[j] { return false } }
                        return true
                    }
                }
                var i = 0
                while i < n {
                    var c = b[i]; if c >= 65 && c <= 90 { c += 32 }
                    switch c {
                    case UInt8(ascii: "b"): if match(i, "border-bottom-width") { style = true }
                    case UInt8(ascii: "d"):
                        if match(i, "display") { style = true }
                        else if match(i, "divrplyfwdmsg") { outlook = true }
                        else if match(i, "data-smartmail") { signature = true }
                    case UInt8(ascii: "f"):
                        if match(i, "float") { style = true }
                        else if match(i, "font-size") {
                            var j = i + 9
                            while j < n, b[j] == 32 { j += 1 }
                            if j < n, b[j] == 58 { j += 1; while j < n, b[j] == 32 { j += 1 }; if j < n, b[j] == 48 { style = true } }
                        }
                    case UInt8(ascii: "v"): if match(i, "visibility") { style = true }
                    case UInt8(ascii: "o"): if match(i, "opacity") { style = true }
                    case UInt8(ascii: "m"):
                        if match(i, "max-height") { style = true }
                        else if match(i, "mcnpreviewtext") { preview = true }
                        else if match(i, "moz-cite-prefix") { quote = true }
                        else if match(i, "mail-editor-reference-message-container") { outlook = true }
                    case UInt8(ascii: "h"):
                        // The attribute (` hidden>` or ` hidden=`), not the CSS value (`overflow: hidden;`).
                        if match(i, "hidden"), i > 0, b[i - 1] == 32, i + 6 < n, b[i + 6] == 62 || b[i + 6] == 61 || b[i + 6] == 32 || b[i + 6] == 47 { hidden = true }
                    case UInt8(ascii: "g"):
                        if match(i, "gmail_attr") { quote = true }
                        else if match(i, "gmail_signature") { signature = true }
                    case UInt8(ascii: "s"): if match(i, "signature") { signature = true }
                    case UInt8(ascii: "c"): if match(i, "colspan") { span = true }
                    case UInt8(ascii: "r"): if match(i, "rowspan") { span = true }
                    case UInt8(ascii: "y"): if match(i, "yahoo_quoted") { quote = true }
                    default: break
                    }
                    i += 1
                }
            }
        }
    }

    /// What an element's own attributes say about layout, read in one pass over the bytes (no lower-cased copy
    /// of the style, no Character walks: preparation runs on every message that arrives).
    struct Look: OptionSet {
        let rawValue: Int
        static let hidden = Look(rawValue: 1)
        static let zeroFont = Look(rawValue: 2)
        static let sideBySide = Look(rawValue: 4)
        static let block = Look(rawValue: 8)
        static let quoteHeader = Look(rawValue: 16)
        static let outlookReply = Look(rawValue: 32)
        static let backgroundImage = Look(rawValue: 64)
        static let sectionRule = Look(rawValue: 128)
        static let signature = Look(rawValue: 256)
    }

    private static func contains(_ hay: [UInt8], _ needle: StaticString) -> Bool {
        let n = needle.utf8CodeUnitCount
        guard hay.count >= n else { return false }
        return needle.withUTF8Buffer { pattern in
            var i = 0
            while i + n <= hay.count {
                var j = 0
                while j < n {
                    var c = hay[i + j]
                    if c >= 65 && c <= 90 { c += 32 }
                    if c != pattern[j] { break }
                    j += 1
                }
                if j == n { return true }
                i += 1
            }
            return false
        }
    }

    private static func equalsFolded(_ hay: [UInt8], _ needle: StaticString) -> Bool {
        guard hay.count == needle.utf8CodeUnitCount else { return false }
        return needle.withUTF8Buffer { pattern in
            for i in 0..<hay.count {
                var c = hay[i]
                if c >= 65 && c <= 90 { c += 32 }
                if c != pattern[i] { return false }
            }
            return true
        }
    }

    private static let looksAt: Set<String> = ["img", "div", "span", "p", "td", "th", "tr", "table", "li", "ul", "ol", "section", "center", "blockquote",
        "h1", "h2", "h3", "h4", "h5", "h6", "a", "article", "header", "footer", "main", "figure"]

    private static func look(of element: Element, tag: String, needs: DocNeeds) -> Look {
        var look: Look = []
        switch tag {
        case "head", "title", "template", "meta", "link", "base", "object", "embed", "canvas", "audio", "video": return .hidden
        default: break
        }
        // Each attribute read costs a weak-reference load inside the parser: look only where layout or hiding is decided.
        guard looksAt.contains(tag) else { return look }
        // `attr` on an element that has no attributes allocates nothing; `getAttributes()` would.
        if needs.style, let style = try? element.attr(Bytes.k_style), !style.isEmpty { look.formUnion(styleLook(style)) }
        if needs.preview || needs.quote || needs.signature, let value = try? element.attr(Bytes.k_class), !value.isEmpty {
            if needs.preview, contains(value, "mcnpreviewtext") { look.insert(.hidden) }
            if needs.quote, contains(value, "gmail_attr") || contains(value, "moz-cite-prefix") || contains(value, "yahoo_quoted") { look.insert(.quoteHeader) }
            if needs.signature, contains(value, "gmail_signature") { look.insert(.signature) }
        }
        if needs.hidden, element.hasAttr(Bytes.k_hidden) { look.insert(.hidden) }
        if (needs.outlook || needs.signature), tag == "div", let value = try? element.attr(Bytes.k_id), !value.isEmpty {
            if needs.outlook, value == Bytes.k_divRplyFwdMsg || value == Bytes.k_mail_editor_reference_message_container { look.insert(.outlookReply) }
            if needs.signature, equalsFolded(value, "signature") || contains(value, "ms-outlook-mobile-signature") { look.insert(.signature) }
        }
        if needs.signature, let value = try? element.attr(Bytes.k_data_smartmail), contains(value, "gmail_signature") {
            look.insert(.signature)
        }
        // Zero font size hides a leaf (preview padding). On a container it is a layout trick: its cells set their own size.
        if look.contains(.zeroFont) {
            if !element.getChildNodes().contains(where: { $0 is Element }) { look.insert(.hidden) }
        }
        return look
    }

    /// `display`, `visibility`, `opacity`, `max-height`/`overflow`, `font-size` and `float`: what decides whether text is
    /// seen and whether boxes stand beside each other. Names and values are compared lower-cased without white space.
    private static func styleLook(_ style: [UInt8]) -> Look {
        var look: Look = []
        var name: [UInt8] = [], value: [UInt8] = []
        var inValue = false
        var maxHeightZero = false, overflowHidden = false
        var bottomWidth = false, solidBorder = false
        func finish() {
            defer { name.removeAll(keepingCapacity: true); value.removeAll(keepingCapacity: true); inValue = false }
            guard inValue else { return }
            switch name.count {
            case 7 where name == Bytes.k_display:
                if value == Bytes.k_none { look.insert(.hidden) }
                else if value == Bytes.k_block || value == Bytes.k_flex || value == Bytes.k_grid { look.insert(.block) }
                else if value == Bytes.k_inline_block { look.insert(.sideBySide) }
            case 10 where name == Bytes.k_visibility:
                if value == Bytes.k_hidden { look.insert(.hidden) }
            case 7 where name == Bytes.k_opacity:
                if value == Bytes.k_0 || value == Bytes.k_0_0 { look.insert(.hidden) }
            case 10 where name == Bytes.k_max_height:
                if value.first == 48, value.dropFirst().allSatisfy({ !($0 >= 49 && $0 <= 57) && $0 != 46 }) { maxHeightZero = true }
            case 8 where name == Bytes.k_overflow:
                if value == Bytes.k_hidden { overflowHidden = true }
            case 9 where name == Bytes.k_font_size:
                if value.first == 48, value.dropFirst().allSatisfy({ !($0 >= 49 && $0 <= 57) && $0 != 46 }) { look.insert(.zeroFont) }
            case 16 where name == Bytes.k_background_image:
                if value.starts(with: Bytes.k_url) { look.insert(.backgroundImage) }
            case 19 where name == Bytes.k_border_bottom_width:
                bottomWidth = value.first.map { (49...57).contains($0) } == true
            case 12 where name == Bytes.k_border_style:
                solidBorder = value == Bytes.k_solid
            case 5 where name == Bytes.k_float:
                if value == Bytes.k_left || value == Bytes.k_right { look.insert(.sideBySide) }
            default: break
            }
        }
        for byte in style {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D: continue
            case 0x3A: if inValue { value.append(byte) } else { inValue = true }
            case 0x3B: finish()
            default:
                let c = (byte >= 65 && byte <= 90) ? byte + 32 : byte
                if inValue { value.append(c) } else { name.append(c) }
            }
        }
        finish()
        if maxHeightZero && overflowHidden { look.insert(.hidden) }
        if bottomWidth && solidBorder { look.insert(.sectionRule) }
        return look
    }

    private static let blockTags: Set<String> = ["p", "div", "blockquote", "li", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "tr",
        "table", "ul", "ol", "section", "article", "header", "footer", "main", "aside", "nav", "address", "figure", "figcaption", "dl", "dt", "dd", "form", "center", "hr"]
    private static let cellSeparator = "\u{2003}\u{2003}"

    /// A link shown as its own address: where it goes, without scheme, tracking query or length. A search
    /// engine's redirect shows the page it redirects to.
    static func displayAddress(_ text: String) -> String {
        guard text.count > 40, let url = URL(string: text), let host = url.host else { return text }
        var target = url
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           host.hasSuffix("google.com"), url.path == "/url",
           let value = items.first(where: { $0.name == "q" || $0.name == "url" })?.value, let inner = URL(string: value), inner.host != nil { target = inner }
        var shown = (target.host ?? host).replacingOccurrences(of: "www.", with: "", options: .anchored)
        let path = target.path
        if path.count > 1 { shown += path }
        if shown.count > 36 { shown = String(shown.prefix(35)) + "\u{2026}" }
        return shown
    }


    // MARK: Pictures

    static let maximumPictures = 40

    struct PictureCounts {
        var kept = 0, tracker = 0, decorative = 0, quoted = 0, fineprint = 0, capped = 0, unsupported = 0, cid = 0
        var named: [(String, Int)] { [("kept", kept), ("tracker", tracker), ("decorative", decorative), ("quoted", quoted),
                                      ("fineprint", fineprint), ("capped", capped), ("unsupported", unsupported), ("cid", cid)] }
    }

    /// Path pieces that name a tracking pixel when the picture says nothing about its size.
    private static let trackerPaths: [StaticString] = ["/open", "/o/", "/e/o", "pixel", "beacon", "/track", "/imp/", "impression", "spacer", "blank.gif", "clear.gif", "transparent.gif"]

    /// A number of CSS pixels from an attribute or a style value: `120`, `120px`; not `100%` or `auto`.
    private static func pixels(_ value: String) -> Int? {
        let text = value.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = text.hasSuffix("px") ? String(text.dropLast(2)) : text
        guard let number = Double(digits), number >= 0, number < 10_000 else { return nil }
        return Int(number.rounded())
    }

    private static func declaredSize(_ style: [UInt8]) -> (width: Int?, height: Int?) {
        var width: Int?, height: Int?
        for declaration in String(decoding: style, as: UTF8.self).split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            if name == "width" { width = pixels(String(parts[1])) } else if name == "height" { height = pixels(String(parts[1])) }
        }
        return (width, height)
    }

    /// The picture an `img` stands for, or nil when it is a tracker, a spacer, an icon or something that cannot be shown.
    private static func picture(of element: Element, link: URL?, counts: inout PictureCounts, preserveSmall: Bool = false) -> MailPicture? {
        let raw = ((try? element.attr("src")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { counts.unsupported += 1; return nil }
        var width = (try? element.attr("width")).flatMap(pixels)
        var height = (try? element.attr("height")).flatMap(pixels)
        if width == nil || height == nil, let style = try? element.attr(Bytes.k_style), !style.isEmpty {
            let declared = declaredSize(style)
            width = width ?? declared.width
            height = height ?? declared.height
        }
        // One to three pixels is a pixel or a spacer, whatever its address.
        if let width, width <= 3 { counts.tracker += 1; return nil }
        if let height, height <= 3 { counts.tracker += 1; return nil }
        let source: MailPicture.Source
        let lower = raw.lowercased()
        if lower.hasPrefix("cid:") {
            let id = String(raw.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            guard !id.isEmpty else { counts.unsupported += 1; return nil }
            source = .cid(id)
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let url = URL(string: raw), url.host != nil,
                  !raw.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) {
            if width == nil && height == nil {
                let bytes = Array(lower.utf8)
                for needle in trackerPaths where contains(bytes, needle) { counts.tracker += 1; return nil }
            }
            source = .remote(url)
        } else {
            counts.unsupported += 1
            return nil
        }
        // A small icon (social buttons, bullets, check marks) is decoration, also when only one side is given.
        if !preserveSmall, let side = width ?? height, let other = height ?? width, side <= 32, other <= 32 { counts.decorative += 1; return nil }
        // Unlinked small remote chrome icons (headers, section glyphs, logos) add text noise without content or action.
        if !preserveSmall, link == nil, case .remote = source, let width, let height,
           max(width, height) <= 64, min(width, height) <= 48 { counts.decorative += 1; return nil }
        if case .cid = source { counts.cid += 1 }
        var alt = collapse((try? element.attr("alt")) ?? "").trimmingCharacters(in: .whitespaces)
        // "Shop, opens a new tab": what a screen reader is told about the link, not about the picture.
        for hint in [", opens a new tab", ", opens in a new tab", ", opens in a new window", " (opens in a new window)", " (opens in a new tab)", " - opens in a new window"] {
            if let range = alt.range(of: hint, options: [.caseInsensitive, .backwards]) { alt.removeSubrange(range) }
        }
        return MailPicture(source: source, width: width, height: height, alt: String(alt.prefix(200)), link: MailBodyHTML.safeLink(link))
    }


    // MARK: Tables

    struct TableCell { var element: Element; var header: Bool; var span: Int }
    static let maximumTableRows = 40
    static let maximumTableColumns = 8
    /// What a cell of a data table never holds: these lay a page out.
    private static let layoutInCell: Set<String> = ["table", "ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "hr"]
    private static let longestCell = 300

    private static func elements(_ node: Node) -> [Element] { node.getChildNodes().compactMap { $0 as? Element } }

    /// The rows and cells of a table that holds data: rows of the same width (two to eight columns),
    /// every cell short words with no layout inside, at least half the cells filled, and two rows
    /// with two filled cells. Anything else lays a page out (a single row is a row of links or a footer).
    static func tableShape(_ table: Element, needs: DocNeeds) -> (rows: [[TableCell]], columns: Int)? {
        var trs: [Element] = []
        for child in elements(table) {
            switch child.tagNameNormal() {
            case "tr": trs.append(child)
            case "thead", "tbody", "tfoot": trs.append(contentsOf: elements(child).filter { $0.tagNameNormal() == "tr" })
            default: break
            }
            guard trs.count <= maximumTableRows else { return nil }
        }
        guard !trs.isEmpty else { return nil }
        // First what costs nothing (tags and words), so a table that lays a page out is left before
        // any attribute is read: reading one through the parser is the slowest thing the walk does.
        var found: [(tr: Element, cells: [(cell: Element, header: Bool)])] = [], cells = 0, filled = 0, richRows = 0
        for tr in trs {
            var row: [(cell: Element, header: Bool)] = [], rowFilled = 0
            for cell in elements(tr) {
                let tag = cell.tagNameNormal()
                guard tag == "td" || tag == "th" else { continue }
                var length = 0, stack: [Node] = cell.getChildNodes()
                while let node = stack.popLast() {
                    if let text = node as? TextNode {
                        for scalar in text.getWholeText().unicodeScalars where !isSpace(scalar.value) && !isInvisible(scalar.value) { length += 1 }
                        guard length <= longestCell else { return nil }
                    } else if let element = node as? Element {
                        guard !layoutInCell.contains(element.tagNameNormal()) else { return nil }
                        stack.append(contentsOf: element.getChildNodes())
                    }
                }
                cells += 1
                if length > 0 { filled += 1; rowFilled += 1 }
                row.append((cell, tag == "th"))
            }
            if row.isEmpty { continue }
            if rowFilled >= 2 { richRows += 1 }
            found.append((tr, row))
        }
        guard richRows >= 2, filled * 2 >= cells else { return nil }
        // Then hidden rows and cells, and spans.
        var rows: [[TableCell]] = []
        for (tr, row) in found where !look(of: tr, tag: "tr", needs: needs).contains(.hidden) {
            var kept: [TableCell] = []
            for item in row where !look(of: item.cell, tag: item.header ? "th" : "td", needs: needs).contains(.hidden) {
                func number(_ key: [UInt8]) -> Int? {
                    guard needs.span else { return nil }
                    return (try? item.cell.attr(key)).flatMap { Int(String(decoding: $0, as: UTF8.self)) }
                }
                if let rowspan = number(Bytes.k_rowspan), rowspan > 1 { return nil }
                let span = min(max(number(Bytes.k_colspan) ?? 1, 1), maximumTableColumns)
                kept.append(TableCell(element: item.cell, header: item.header, span: span))
            }
            if !kept.isEmpty { rows.append(kept) }
        }
        let widths = rows.map { $0.reduce(0) { $0 + $1.span } }
        guard let columns = widths.max(), columns >= 2, columns <= maximumTableColumns,
              widths.filter({ $0 == columns }).count * 3 >= rows.count * 2,
              rows.count >= 2 else { return nil }
        return (rows, columns)
    }

    /// Short cells in a layout row still belong on one line (receipt labels and amounts).
    /// Rich/nested content keeps the normal walk; this never turns a layout table into a grid.
    private static func compactRowCells(_ row: Element, needs: DocNeeds, allowingHeadings: Bool = false) -> [Element]? {
        let cells = elements(row).filter { ["td", "th"].contains($0.tagNameNormal()) }
        guard (2...maximumTableColumns).contains(cells.count) else { return nil }
        var kept: [Element] = []
        for cell in cells {
            if look(of: cell, tag: cell.tagNameNormal(), needs: needs).contains(.hidden) { continue }
            if needs.span {
                for key in ["rowspan", "colspan"] where (Int((try? cell.attr(key)) ?? "1") ?? 1) > 1 { return nil }
            }
            var length = 0, count = 0, nodes = cell.getChildNodes()
            while let node = nodes.popLast() {
                count += 1
                guard count <= 128 else { return nil }
                if let text = node as? TextNode {
                    for scalar in text.getWholeText().unicodeScalars where !isSpace(scalar.value) && !isInvisible(scalar.value) { length += 1 }
                    guard length <= 120 else { return nil }
                } else if let element = node as? Element {
                    let tag = element.tagNameNormal()
                    // A one-cell nested table only wraps a label or amount. Rich grids keep
                    // their structure and are handled by the ordinary table walk.
                    if tag == "table" {
                        guard !allowingHeadings else { return nil }
                        var rows = 0, columns = 0, visited = 0, descendants = element.getChildNodes()
                        while let child = descendants.popLast() {
                            visited += 1
                            guard visited <= 128 else { return nil }
                            if let child = child as? Element {
                                let name = child.tagNameNormal()
                                if name == "tr" { rows += 1 }
                                if name == "td" || name == "th" { columns += 1 }
                                descendants.append(contentsOf: child.getChildNodes())
                            }
                            if rows > 1 || columns > 1 { return nil }
                        }
                        guard rows == 1, columns == 1 else { return nil }
                    }
                    let allowedHeading = allowingHeadings && panelHeadings.contains(tag)
                    guard (!layoutInCell.contains(tag) || tag == "table" || allowedHeading),
                          tag != "img", tag != "br", tag != "script", tag != "style" else { return nil }
                    nodes.append(contentsOf: element.getChildNodes())
                }
            }
            if length > 0 { kept.append(cell) }
        }
        return (2...4).contains(kept.count) ? kept : nil
    }

    // MARK: Lists written as text

    /// "1." "2)" "(3)" number a list; "a." "b)", "•", "-" and the like mark one.
    static func listMarker(_ text: String) -> (number: Int?, length: Int)? {
        let scalars = Array(text.unicodeScalars.prefix(6))
        guard let first = scalars.first else { return nil }
        if ["\u{2022}", "\u{00B7}", "\u{25AA}", "\u{25E6}", "\u{2023}", "\u{2013}", "-", "*", "\u{25CF}", "\u{25A0}"].contains(first) {
            return (nil, 1)
        }
        var i = 0
        if first == "(" { i = 1 }
        var digits = ""
        while i < scalars.count, scalars[i].properties.numericType == .decimal, digits.count < 2 { digits.unicodeScalars.append(scalars[i]); i += 1 }
        var letter = false
        if digits.isEmpty, i < scalars.count, CharacterSet.lowercaseLetters.contains(scalars[i]), scalars[i].isASCII { letter = true; i += 1 }
        guard !digits.isEmpty || letter, i < scalars.count, scalars[i] == "." || scalars[i] == ")" else { return nil }
        if first == "(", scalars[i] != ")" { return nil }
        return (digits.isEmpty ? nil : Int(digits), i + 1)
    }

    private static func plainText(_ runs: [MailTextRun]) -> String { runs.map(\.text).joined() }

    /// "b. Pears": a marker, a space and words.
    static func startsWithMarker(_ text: String) -> Bool {
        guard let marker = listMarker(text) else { return false }
        return text.unicodeScalars.dropFirst(marker.length).first == " "
    }

    /// The runs without their first `count` characters (a list marker) and the space after it.
    private static func dropping(_ count: Int, from runs: [MailTextRun]) -> [MailTextRun] {
        var left = count
        var out: [MailTextRun] = []
        for var run in runs {
            if left > 0 {
                let scalars = run.text.unicodeScalars
                let take = min(left, scalars.count)
                run.text = String(String.UnicodeScalarView(scalars.dropFirst(take)))
                left -= take
                if left == 0 { run.text = String(run.text.drop(while: { $0 == " " })) }
            }
            if !run.text.isEmpty { out.append(run) }
        }
        return out
    }

    /// The lines of a block, split where it breaks.
    private static func lines(_ runs: [MailTextRun]) -> [[MailTextRun]] {
        var out: [[MailTextRun]] = [[]]
        for run in runs { if run.text == "\n" { out.append([]) } else { out[out.count - 1].append(run) } }
        return out.filter { !$0.isEmpty }
    }

    /// A line that starts with a marker and a space, as an item; nil otherwise.
    private static func item(_ runs: [MailTextRun]) -> MailTextBlock? {
        let text = plainText(runs)
        guard let marker = listMarker(text) else { return nil }
        let rest = text.unicodeScalars.dropFirst(marker.length)
        guard rest.first == " ", rest.contains(where: { !CharacterSet.whitespaces.contains($0) }) else { return nil }
        return MailTextBlock(kind: .item(ordered: marker.number != nil, depth: 0, number: marker.number), runs: dropping(marker.length, from: runs))
    }

    /// Lists a sender wrote as text become lists: a marker on its own line followed by its words ("1."
    /// then "Deposit $5,000…"), two or more lines that each start with a marker, and short lines that
    /// follow a sentence ending in a colon ("…for the following reasons:" then one reason a line).
    static func listsFromLines(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out: [MailTextBlock] = []
        out.reserveCapacity(blocks.count)
        var i = 0
        while i < blocks.count {
            let block = blocks[i]
            guard case .paragraph = block.kind else { out.append(block); i += 1; continue }
            let text = plainText(block.runs).trimmingCharacters(in: .whitespaces)
            // A marker alone, its words in the next paragraph.
            if let marker = listMarker(text), marker.length == text.unicodeScalars.count, i + 1 < blocks.count,
               case .paragraph = blocks[i + 1].kind, !plainText(blocks[i + 1].runs).isEmpty {
                out.append(MailTextBlock(kind: .item(ordered: marker.number != nil, depth: 0, number: marker.number), runs: blocks[i + 1].runs))
                i += 2
                continue
            }
            // Lines that each start with a marker, in one paragraph or in several.
            let split = lines(block.runs)
            if split.count >= 2, case let items = split.compactMap(item), items.count == split.count {
                out.append(contentsOf: items); i += 1; continue
            }
            if split.count == 1, let first = item(block.runs), i + 1 < blocks.count, case .paragraph = blocks[i + 1].kind,
               let second = item(blocks[i + 1].runs) {
                out.append(first); out.append(second)
                i += 2
                while i < blocks.count, case .paragraph = blocks[i].kind, let next = item(blocks[i].runs) { out.append(next); i += 1 }
                continue
            }
            out.append(block)
            i += 1
            // A lead-in ending in a colon, then short lines that are not sentences: one item each.
            guard text.hasSuffix(":"), text.count >= 12 else { continue }
            var j = i
            func isShortLine(_ b: MailTextBlock) -> Bool {
                guard case .paragraph = b.kind, !b.runs.contains(where: { $0.text == "\n" }) else { return false }
                let line = plainText(b.runs).trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, line.count <= 120, let last = line.last else { return false }
                return !".!?:".contains(last)
            }
            while j < blocks.count, isShortLine(blocks[j]) { j += 1 }
            guard j - i >= 2 else { continue }
            for k in i..<j { out.append(MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil), runs: blocks[k].runs)) }
            i = j
        }
        return out
    }

    // MARK: Pictures beside their own link

    /// A linked picture next to a link to the same page, or to a link whose words its description names
    /// (a profile photo above the name, a logo by the shop's name), says nothing the words don't: it keeps its link but no description, so a picture
    /// that cannot be shown leaves no second label.
    static func picturesWithoutRepeatedLinks(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out = blocks
        for index in out.indices {
            guard case .picture(var picture) = out[index].kind, let link = picture.link, !picture.alt.isEmpty else { continue }
            let neighbours = [index - 1, index + 1].filter { out.indices.contains($0) }
            let alt = picture.alt.lowercased()
            func same(_ other: URL) -> Bool {
                other == link || (other.host != nil && other.host == link.host && other.path.count > 1 && other.path == link.path)
            }
            func named(_ run: MailTextRun) -> Bool {
                let words = run.text.trimmingCharacters(in: .whitespaces).lowercased()
                return words.count >= 3 && alt.contains(words)
            }
            guard neighbours.contains(where: { out[$0].runs.contains { run in run.link.map(same) == true || (run.link != nil && named(run)) } }) else { continue }
            picture.alt = ""
            out[index].kind = .picture(picture)
        }
        return out
    }

    /// Repeated vertically stacked metric cards whose label and numeric lines each carry the same link
    /// read as one bullet per metric (`Label  Value  Delta`), keeping the link on the label only.
    static func compactLinkedMetricCards(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        func startsNumericValue(_ text: String) -> Bool {
            guard let first = text.first else { return false }
            if first.isASCII && first.isNumber { return true }
            if "+-$€£~<>".contains(first) {
                return text.dropFirst().contains { $0.isASCII && $0.isNumber }
            }
            return false
        }
        func singleLineParagraph(_ index: Int) -> (text: String, link: URL, runs: [MailTextRun])? {
            guard blocks.indices.contains(index), case .paragraph = blocks[index].kind else { return nil }
            let runs = blocks[index].runs
            guard !runs.isEmpty, let link = runs.first?.link,
                  runs.allSatisfy({ $0.link == link && !$0.text.contains("\n") }) else { return nil }
            let text = plainText(runs).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.utf8.count <= 48 else { return nil }
            return (text, link, runs)
        }
        func metricGroup(at start: Int) -> (block: MailTextBlock, nextIndex: Int)? {
            guard let label = singleLineParagraph(start),
                  label.text.contains(where: \.isLetter),
                  !startsNumericValue(label.text) else { return nil }
            var values: [[MailTextRun]] = []
            var cursor = start + 1
            while values.count < 3, let part = singleLineParagraph(cursor),
                  part.link == label.link,
                  part.text.utf8.contains(where: { $0 >= 48 && $0 <= 57 }),
                  startsNumericValue(part.text) {
                values.append(part.runs)
                cursor += 1
            }
            guard !values.isEmpty else { return nil }
            var merged = label.runs
            for (offset, valueRuns) in values.enumerated() {
                merged.append(MailTextRun(text: offset == 0 ? "\u{2003}\u{2003}" : "\u{2003}", link: nil))
                merged.append(contentsOf: valueRuns.map { var run = $0; run.link = nil; return run })
            }
            let item = MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil), runs: merged)
            return (item, cursor)
        }

        var out: [MailTextBlock] = []
        out.reserveCapacity(blocks.count)
        var index = 0
        while index < blocks.count {
            var cursor = index
            var grouped: [MailTextBlock] = []
            while let group = metricGroup(at: cursor) {
                grouped.append(group.block)
                cursor = group.nextIndex
            }
            if grouped.count >= 2 {
                out.append(contentsOf: grouped)
                index = cursor
            } else {
                out.append(blocks[index])
                index += 1
            }
        }
        return out
    }

    /// Layout cards often make both a short label and their surrounding prose clickable.
    /// Keep the label as the action and let longer copy read as text. Compare full URLs so
    /// links to related actions, such as following an author or expanding a post, stay separate.
    private static func proseWithNearbyLinks(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out = blocks
        for index in blocks.indices where blocks[index].kind == .paragraph {
            for runIndex in blocks[index].runs.indices {
                let run = blocks[index].runs[runIndex]
                guard let link = run.link else { continue }
                let length = run.text.utf8.count
                guard length >= 24 else { continue }
                let wholeParagraph = blocks[index].runs.count == 1
                let host = link.host?.lowercased()
                func hasLabel(_ block: MailTextBlock, maxLength: Int = 50, requireBold: Bool = false) -> Bool {
                    guard case .paragraph = block.kind else { return false }
                    return block.runs.contains { label in
                        guard let labelLink = label.link else { return false }
                        let sameDestination = labelLink == link
                        let sameTrackedHost = wholeParagraph && block.runs.count == 1 && host != nil
                            && !host!.isEmpty && labelLink.host?.lowercased() == host
                        guard sameDestination || sameTrackedHost else { return false }
                        if !sameDestination && requireBold && !label.style.contains(.bold) { return false }
                        return (3...maxLength).contains(label.text.utf8.count) && label.text.contains(where: \.isLetter)
                    }
                }
                let hasAlternative: Bool
                if length >= 64 {
                    let before = blocks[max(0, index - 5)..<index].reversed().prefix { $0.kind != .rule }
                    let after = blocks[(index + 1)..<min(blocks.count, index + 6)].prefix { $0.kind != .rule }
                    hasAlternative = before.contains { hasLabel($0) } || after.contains { hasLabel($0) }
                } else if index > 0 {
                    let previous = blocks[index - 1]
                    let exactLinkMatch = previous.runs.first?.link == link
                    let trackedSubtitleMatch = run.style.contains(.italic)
                    hasAlternative = wholeParagraph && previous.runs.count == 1
                        && (exactLinkMatch || trackedSubtitleMatch)
                        && hasLabel(previous, maxLength: exactLinkMatch ? min(40, length / 2) : 50, requireBold: !exactLinkMatch)
                } else { hasAlternative = false }
                if hasAlternative { out[index].runs[runIndex].link = nil }
            }
        }
        return out
    }

    // MARK: Fine print

    private static let finePrintNeedles: [StaticString] = ["unsubscribe", "manage preferences", "manage your preferences", "email preferences", "update your preferences",
        "update preferences", "privacy policy", "all rights reserved", "\u{00A9}", "you are receiving", "you're receiving", "you received this", "you are subscribed",
        "you're subscribed", "opt out", "opt-out", "this email was sent", "this message was sent", "view in browser", "view this email", "terms of service"]

    private static func isFinePrint(_ block: MailTextBlock) -> Bool {
        var length = 0
        for run in block.runs { length += run.text.utf8.count }
        guard length <= 600 else { return false }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(length)
        for run in block.runs { bytes.append(contentsOf: run.text.utf8) }
        for needle in finePrintNeedles where contains(bytes, needle) { return true }
        return false
    }

    /// From the first piece of boilerplate in the last part of a sender's message to its end. Replies people write
    /// have none of these words in their closing lines; a newsletter's footer starts with them.
    private static func markingFinePrint(_ blocks: [MailTextBlock], counts: inout PictureCounts) -> [MailTextBlock] {
        guard blocks.count >= 3 else { return blocks }
        let earliest = max(1, blocks.count / 2)
        var start: Int?
        for index in earliest..<blocks.count {
            if case .paragraph = blocks[index].kind, isFinePrint(blocks[index]) { start = index; break }
        }
        guard var first = start else { return blocks }
        // A strip of small linked remote icons (social badges) immediately above the boilerplate belongs to the footer.
        var badgeCursor = first
        while badgeCursor > earliest, case .picture(let pic) = blocks[badgeCursor - 1].kind,
              case .remote = pic.source, pic.link != nil,
              (pic.height ?? .max) <= 48, (pic.width ?? 0) <= 160 {
            badgeCursor -= 1
        }
        if first - badgeCursor >= 3 {
            first = badgeCursor
            if first > earliest, case .paragraph = blocks[first - 1].kind,
               !blocks[first - 1].runs.isEmpty,
               blocks[first - 1].runs.allSatisfy({ $0.link == nil && !$0.text.contains("\n") }) {
                let prompt = plainText(blocks[first - 1].runs).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prompt.isEmpty, prompt.utf8.count <= 32, let last = prompt.last, !".!?:".contains(last) {
                    first -= 1
                }
            }
        }
        // The line or two above it that only name the sender or give its address belong with it.
        while first > earliest, case .paragraph = blocks[first - 1].kind, blocks[first - 1].runs.reduce(0, { $0 + $1.text.utf8.count }) <= 80,
              blocks[first - 1].runs.allSatisfy({ $0.link == nil }) { first -= 1 }
        var out = blocks
        for index in first..<out.count {
            switch out[index].kind {
            case .paragraph, .heading: out[index].kind = .fineprint
            default: break
            }
        }
        // Pictures under the boilerplate are its social icons, badges and logos.
        let before = out.count
        out = Array(out[..<first]) + out[first...].filter { if case .picture = $0.kind { return false }; return true }
        counts.fineprint += before - out.count
        counts.kept -= before - out.count
        return out
    }

    private static func nativeText(_ root: Element, needs: DocNeeds,
                                   preserveBlankLines: Bool = false) throws -> (MailText, PictureCounts, Bool) {
        var blocks: [MailTextBlock] = [], runs: [MailTextRun] = []
        var kind = MailTextBlock.Kind.paragraph
        var hasVisible = false
        var lists: [(ordered: Bool, count: Int)] = []
        var outlookQuote = false
        var emittedRecords: Set<ObjectIdentifier> = []
        var readingColumnLabel = false
        // A list item whose text sits in a div or p (Outlook, Apple Mail): the first block inside it is the item.
        var pendingItem: MailTextBlock.Kind?
        var counts = PictureCounts()
        // Inside a data table's cell: words only, no pictures and no blocks of its own.
        var inCell = false
        var seenQuote = false
        var nonSignatureAfterLastQuote = false
        var signatureDepth = 0
        var paragraphDepth = 0
        var paragraphHadBreak = false

        func recordBlock(_ block: MailTextBlock) {
            if case .quote = block.kind {
                seenQuote = true
                nonSignatureAfterLastQuote = false
            } else if signatureDepth == 0 {
                switch block.kind {
                case .picture, .rule, .fineprint: break
                default: if seenQuote { nonSignatureAfterLastQuote = true }
                }
            }
            blocks.append(block)
        }

        func appendBlocks(_ items: [MailTextBlock]) {
            for item in items { recordBlock(item) }
        }

        func stripDuplicateBullet(_ runs: [MailTextRun]) -> ([MailTextRun], emptyMarkerOnly: Bool) {
            let value = plainText(runs)
            if let marker = listMarker(value), marker.number == nil, value.first?.isLetter == false {
                let rest = value.unicodeScalars.dropFirst(marker.length)
                // A separate marker node must not consume the pending semantic list item.
                if rest.isEmpty { return (runs, true) }
                if rest.first == " " { return (dropping(marker.length, from: runs), false) }
            }
            return (runs, false)
        }

        func flush() {
            defer { runs.removeAll(keepingCapacity: true); hasVisible = false }
            guard hasVisible else { return }
            // Trim the block, and keep one space between runs, never two.
            var cleaned: [MailTextRun] = []
            cleaned.reserveCapacity(runs.count)
            var atStart = true
            for var run in runs {
                if run.text == "\n" {
                    while let last = cleaned.last, last.text == " " { cleaned.removeLast() }
                    if !atStart { cleaned.append(run) }
                    atStart = true
                    continue
                }
                if atStart { run.text = String(run.text.drop(while: { $0 == " " })) }
                else if run.text.hasPrefix(" "), let last = cleaned.last, last.text.hasSuffix(" ") || last.text.hasSuffix("\n") { run.text = String(run.text.dropFirst()) }
                if run.text.isEmpty { continue }
                atStart = false
                cleaned.append(run)
            }
            while let last = cleaned.last, last.text.allSatisfy(\.isWhitespace) { cleaned.removeLast() }
            if var last = cleaned.last, last.text.last?.isWhitespace == true {
                while last.text.last?.isWhitespace == true { last.text.removeLast() }
                cleaned[cleaned.count - 1] = last
            }
            guard cleaned.contains(where: { !$0.text.isEmpty }) else { return }
            var k = kind
            if outlookQuote, case .quote = k {} else if outlookQuote { k = .quote(depth: 1) }
            if let item = pendingItem {
                if case .paragraph = k { k = item }
                else if case .quote = k, case .item(let ordered, let itemDepth, let number) = item {
                    let (stripped, emptyMarker) = stripDuplicateBullet(cleaned)
                    if emptyMarker { return }
                    cleaned = stripped
                    let indent = itemDepth > 0 ? String(repeating: "  ", count: min(3, itemDepth)) : ""
                    if !ordered || listMarker(plainText(cleaned))?.number == nil {
                        let prefix = ordered ? "\(indent)\(number ?? 1). " : "\(indent)\u{2022} "
                        cleaned.insert(MailTextRun(text: prefix, style: [], link: nil), at: 0)
                    }
                }
            }
            if case .item = k {
                let (stripped, emptyMarker) = stripDuplicateBullet(cleaned)
                if emptyMarker { return }
                cleaned = stripped
            }
            pendingItem = nil
            // A break before a word that goes on in lower case only wrapped the line to the sender's
            // column ("Bank with the Power<br>of Membership"): in this column the sentence flows on.
            if k != .preformatted {
                for i in cleaned.indices.dropLast() where cleaned[i].text == "\n" {
                    guard let next = cleaned[i + 1].text.first, next.isLowercase, !startsWithMarker(cleaned[i + 1].text) else { continue }
                    cleaned[i].text = i > 0 && cleaned[i - 1].text.hasSuffix(" ") ? "" : " "
                }
                cleaned.removeAll { $0.text.isEmpty }
            }
            recordBlock(MailTextBlock(kind: k, runs: cleaned))
        }

        func append(_ text: String, style: MailTextStyle, link: URL?) {
            guard !text.isEmpty else { return }
            // A link around nothing but space (a padded table cell) is no link: there is nothing to tap.
            let link = link != nil && text.allSatisfy({ $0 == " " || $0 == "\n" }) ? nil : link
            if text != " " && text != "\n" { hasVisible = hasVisible || text.contains(where: { $0 != " " }) }
            if let last = runs.last, last.style == style, last.link == link, text != "\n", last.text != "\n" {
                runs[runs.count - 1].text += text
            } else {
                runs.append(MailTextRun(text: text, style: style, link: link))
            }
        }

        func shortened(_ text: String) -> String { displayAddress(text) }

        func emitPicture(_ picture: MailPicture) {
            if case .picture(let last)? = blocks.last?.kind, last.source == picture.source { return }
            if counts.kept >= maximumPictures { counts.capped += 1; return }
            counts.kept += 1
            flush()
            recordBlock(MailTextBlock(kind: .picture(picture), runs: []))
        }

        func walk(_ node: Node, style: MailTextStyle, link: URL?, quote: Int, pre: Bool, depth: Int) throws {
            if let text = node as? TextNode {
                if pre {
                    let value = stripInvisible(text.getWholeText())
                    if !value.isEmpty { append(value, style: style, link: link) }
                } else {
                    var value = collapse(text.getWholeText())
                    if link != nil, value.hasPrefix("http") || value.hasPrefix(" http") { value = shortened(value.trimmingCharacters(in: .whitespaces)) }
                    if !value.isEmpty { append(value, style: style, link: link) }
                }
                return
            }
            guard let element = node as? Element else { return }
            if emittedRecords.contains(ObjectIdentifier(element)) { return }
            if depth >= maximumDepth { flatText(element, style: style, link: link); return }
            let tag = element.tagNameNormal()
            let traits = look(of: element, tag: tag, needs: needs)
            if traits.contains(.hidden) { return }
            let sectionStart = tag == "td" && traits.contains(.sectionRule) && !inCell && !pre && quote == 0 && !outlookQuote
                ? blocks.count : nil
            if tag == "td", traits.contains(.backgroundImage), quote == 0, !outlookQuote, !inCell, !pre,
               let alternate = backgroundAlternate(in: element),
               let image = picture(of: alternate.image, link: link, counts: &counts) {
                emitPicture(image)
                return
            }
            if tag == "table", quote == 0, !outlookQuote, !inCell, !pre, let found = try table(element, depth: depth) {
                flush()
                appendBlocks(found)
                return
            }
            if tag == "tr", quote == 0, !outlookQuote, !inCell, !pre, lists.isEmpty,
               hasParallelHeadings(element, needs: needs), let record = headedRecords(element, needs: needs) {
                flush()
                for row in record.rows { emittedRecords.insert(ObjectIdentifier(row)) }
                if let table = record.followingTable { emittedRecords.insert(ObjectIdentifier(table)) }
                let labels = try record.labels.map { cell in
                    try cellRuns(cell, depth: depth, style: style, link: link, columnLabel: true).map { run in
                        var label = run
                        label.style.insert(.bold)
                        return label
                    }
                }
                for row in record.values {
                    for (label, cell) in zip(labels, row) {
                        let values = try blocksInCell(cell, depth: depth, style: style, link: link, flat: false)
                        if values.count == 1, values[0].kind == .paragraph {
                            recordBlock(MailTextBlock(kind: .paragraph,
                                                        runs: label + [MailTextRun(text: "\n", link: nil)] + values[0].runs))
                        } else {
                            recordBlock(MailTextBlock(kind: .heading(level: 3), runs: label))
                            appendBlocks(values)
                        }
                    }
                }
                return
            }
            if tag == "tr", quote == 0, !outlookQuote, !inCell, !pre, lists.isEmpty,
               hasParallelHeadings(element, needs: needs), let cells = plainPanelCells(element, needs: needs) {
                flush()
                for cell in cells {
                    let panel = try cellRuns(cell, depth: depth, style: style, link: link).map { line in
                        line.text == "\n" ? MailTextRun(text: " ", link: nil) : line
                    }
                    if !panel.isEmpty {
                        recordBlock(MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil), runs: panel))
                    }
                }
                return
            }
            if tag == "tr", quote == 0, !outlookQuote, !inCell, !pre, lists.isEmpty,
               let cells = compactRowCells(element, needs: needs) {
                flush()
                let runs = try cells.map { cell in
                    try cellRuns(cell, depth: depth).map { run in
                        var run = run
                        if run.text == "\n" { run.text = " " }
                        return run
                    }
                }
                let first = MailHTMLPreparer.plainText(runs[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                if runs.count == 2, let marker = listMarker(first), marker.length == first.unicodeScalars.count {
                    recordBlock(MailTextBlock(kind: .item(ordered: marker.number != nil, depth: 0, number: marker.number), runs: runs[1]))
                } else {
                    var row: [MailTextRun] = []
                    for cell in runs {
                        if !row.isEmpty { row.append(MailTextRun(text: cellSeparator, link: nil)) }
                        row.append(contentsOf: cell)
                    }
                    recordBlock(MailTextBlock(kind: .paragraph, runs: row))
                }
                return
            }
            let previous = kind
            let enteredParagraph = preserveBlankLines && tag == "p" && quote == 0 && !outlookQuote && !inCell && lists.isEmpty
            let previousParagraphHadBreak = paragraphHadBreak
            if enteredParagraph {
                flush()
                if !blocks.isEmpty {
                    recordBlock(MailTextBlock(kind: .paragraph, runs: []))
                }
                paragraphDepth += 1
                paragraphHadBreak = false
            }
            defer {
                if enteredParagraph {
                    paragraphDepth -= 1
                    paragraphHadBreak = previousParagraphHadBreak
                }
            }
            // Floated and inline-block boxes sit side by side (a label and its value): one line, a gap between.
            let sideBySide = traits.contains(.sideBySide)
            let isBlock = blockTags.contains(tag) || (traits.contains(.block) && !sideBySide)
            if sideBySide, hasVisible { append(cellSeparator, style: [], link: nil) }
            var quote = quote
            let isAttribution = traits.contains(.quoteHeader)
            let enteredSignature = traits.contains(.signature)
            if enteredSignature { signatureDepth += 1 }
            defer { if enteredSignature { signatureDepth -= 1 } }
            if traits.contains(.outlookReply) { outlookQuote = true }
            if tag == "hr" {
                flush()
                if quote == 0 && !outlookQuote { recordBlock(MailTextBlock(kind: .rule, runs: [])) }
                return
            }
            if tag == "img" {
                guard let picture = picture(of: element, link: link, counts: &counts, preserveSmall: inCell) else { return }
                if inCell {
                    if (try? element.attr("role")) != "presentation", (try? element.attr("aria-hidden")) != "true", !picture.alt.isEmpty {
                        append(picture.alt, style: style, link: link)
                    } else { counts.decorative += 1 }
                    return
                }
                if quote > 0 || outlookQuote { counts.quoted += 1; return }
                emitPicture(picture)
                return
            }
            if isBlock {
                flush()
                if tag == "blockquote" { quote += 1 }
                else if isAttribution { quote = max(quote, 1) }
            } else if isAttribution { quote = max(quote, 1) }
            let inQuote = quote > 0 || outlookQuote
            let quotedKind = MailTextBlock.Kind.quote(depth: min(5, max(1, quote)))
            if isBlock {
                if tag == "blockquote" || isAttribution { kind = quotedKind }
                else if tag == "pre" { kind = inQuote ? quotedKind : .preformatted }
                else if tag == "li" {
                    let top = lists.count - 1
                    if top >= 0 { lists[top].count += 1 }
                    let itemKind = MailTextBlock.Kind.item(ordered: top >= 0 && lists[top].ordered, depth: max(0, lists.count - 1), number: top >= 0 && lists[top].ordered ? lists[top].count : nil)
                    pendingItem = itemKind
                    kind = inQuote ? quotedKind : itemKind
                }
                else if tag.count == 2 && tag.hasPrefix("h"), let level = Int(tag.dropFirst()), level >= 1, level <= 6 {
                    kind = inQuote ? quotedKind : .heading(level: level)
                }
                else if tag == "ul" || tag == "ol" {
                    var start = 0
                    if tag == "ol", let s = try? element.attr("start"), let n = Int(s) { start = n - 1 }
                    lists.append((tag == "ol", start))
                    kind = inQuote ? quotedKind : .paragraph
                }
                else { kind = inQuote ? quotedKind : .paragraph }
            }
            var nextStyle = style
            switch tag {
            case "b", "strong": nextStyle.insert(.bold)
            case "i", "em", "cite": nextStyle.insert(.italic)
            case "u", "ins": nextStyle.insert(.underline)
            case "strike", "s", "del": nextStyle.insert(.strikethrough)
            case "code", "tt", "kbd", "samp": nextStyle.insert(.code)
            case "th": nextStyle.insert(.bold)
            default: break
            }
            if tag == "h1" || tag == "h2" || tag == "h3" || tag == "h4" || tag == "h5" || tag == "h6" {
                nextStyle = inQuote ? style.union(.bold) : style
            }
            var nextLink = link
            if tag == "a" {
                nextLink = safeHref(try element.attr("href"))
            }
            // A visually hidden inline supplement adds words to a column label.
            // Preserve that spoken label when the template has no separating space.
            if readingColumnLabel, tag == "span", runs.last?.text.last?.isLetter == true,
               let classes = try? element.attr("class"),
               classes.lowercased().split(whereSeparator: \.isWhitespace).contains(where: {
                   ["visuallyhidden", "visually-hidden", "sr-only", "screen-reader-text"].contains($0)
               }),
               (try? element.text())?.first?.isLetter == true {
                append(" ", style: style, link: nil)
            }
            if tag == "br" {
                if let last = runs.last, last.text == "\n" {
                    flush()
                    if preserveBlankLines, quote == 0, !outlookQuote, !inCell, lists.isEmpty {
                        recordBlock(MailTextBlock(kind: .paragraph, runs: []))
                        paragraphHadBreak = true
                    }
                } else if hasVisible {
                    append("\n", style: style, link: nil)
                } else if preserveBlankLines, quote == 0, !outlookQuote, !inCell, lists.isEmpty {
                    if paragraphDepth > 0, !paragraphHadBreak {
                        paragraphHadBreak = true
                    } else if !blocks.isEmpty {
                        recordBlock(MailTextBlock(kind: .paragraph, runs: []))
                    }
                }
            } else if preserveBlankLines, tag == "div", quote == 0, !outlookQuote, !inCell, lists.isEmpty,
                      !blocks.isEmpty, element.children().isEmpty,
                      element.getChildNodes().contains(where: { ($0 as? TextNode)?.getWholeText().contains("\u{00A0}") == true }) {
                recordBlock(MailTextBlock(kind: .paragraph, runs: []))
            }
            // One gap between cells however many empty cells lie between them (a calendar's blank days).
            if tag == "td" || tag == "th", hasVisible, runs.last?.text.hasSuffix(cellSeparator) != true { append(cellSeparator, style: [], link: nil) }
            for child in element.getChildNodes() {
                try walk(child, style: nextStyle, link: nextLink, quote: quote, pre: pre || tag == "pre", depth: depth + 1)
            }
            if let sectionStart, blocks.count >= sectionStart + 2 {
                flush()
                if blocks.count >= sectionStart + 3, blocks.last?.kind != .rule {
                    blocks.append(MailTextBlock(kind: .rule, runs: []))
                }
            }
            if isBlock {
                flush()
                kind = previous
                if tag == "li" { pendingItem = nil }
                if tag == "ul" || tag == "ol" { _ = lists.popLast() }
            }
        }
        /// A subtree below `maximumDepth`, read without recursion: its words in document order, a block
        /// element ending a line, a break a line break, its links kept; hidden parts and pictures skipped.
        func flatText(_ start: Element, style: MailTextStyle, link: URL?) {
            enum Step { case enter(Node, URL?), leave }
            var steps: [Step] = [.enter(start, link)]
            while let step = steps.popLast() {
                guard case .enter(let node, let link) = step else { flush(); continue }
                if let text = node as? TextNode {
                    let value = collapse(text.getWholeText())
                    if !value.isEmpty { append(value, style: style, link: link) }
                    continue
                }
                guard let element = node as? Element else { continue }
                let tag = element.tagNameNormal()
                if look(of: element, tag: tag, needs: needs).contains(.hidden) || tag == "img" { continue }
                if tag == "br" { if hasVisible { append("\n", style: style, link: nil) }; continue }
                var inner = link
                if tag == "a" {
                    inner = safeHref((try? element.attr("href")) ?? "")
                }
                let block = blockTags.contains(tag) || tag == "td" || tag == "th"
                if block { flush(); steps.append(.leave) }
                for child in element.getChildNodes().reversed() { steps.append(.enter(child, inner)) }
            }
        }

        func blocksInCell(_ cell: Element, depth: Int, style: MailTextStyle, link: URL?, flat: Bool,
                          columnLabel: Bool = false) throws -> [MailTextBlock] {
            let saved = (blocks, runs, hasVisible, kind, pendingItem, lists, inCell, outlookQuote, readingColumnLabel)
            blocks = []; runs = []; hasVisible = false; kind = .paragraph; pendingItem = nil; lists = []
            inCell = flat
            readingColumnLabel = columnLabel
            defer { (blocks, runs, hasVisible, kind, pendingItem, lists, inCell, outlookQuote, readingColumnLabel) = saved }
            for child in cell.getChildNodes() {
                try walk(child, style: style, link: link, quote: 0, pre: false, depth: depth + 1)
            }
            flush()
            return blocks
        }

        /// The runs a cell's content makes, its lines joined by line breaks.
        func cellRuns(_ cell: Element, depth: Int, style: MailTextStyle = [], link: URL? = nil,
                      columnLabel: Bool = false) throws -> [MailTextRun] {
            var out: [MailTextRun] = []
            for block in try blocksInCell(cell, depth: depth, style: style, link: link, flat: true, columnLabel: columnLabel) {
                if !out.isEmpty { out.append(MailTextRun(text: "\n", link: nil)) }
                out.append(contentsOf: block.runs)
            }
            return out
        }

        /// A table of data as a grid (or, when its first column only numbers or bullets the rows, as a
        /// list); nil for a table that lays a page out, which is read as text as before.
        func table(_ element: Element, depth: Int) throws -> [MailTextBlock]? {
            guard let shape = tableShape(element, needs: needs) else { return nil }
            var grid: [[MailTable.Cell]] = []
            for row in shape.rows {
                var cells: [MailTable.Cell] = []
                for cell in row {
                    let runs = try cellRuns(cell.element, depth: depth)
                    cells.append(MailTable.Cell(runs: runs, header: cell.header))
                    for _ in 1..<max(1, cell.span) { cells.append(MailTable.Cell(runs: [], header: cell.header)) }
                }
                while cells.count < shape.columns { cells.append(MailTable.Cell(runs: [])) }
                grid.append(Array(cells.prefix(shape.columns)))
            }
            // What each cell says, worked out once.
            let words = grid.map { row in row.map { MailHTMLPreparer.plainText($0.runs).trimmingCharacters(in: .whitespaces) } }
            // Empty columns (spacer cells) and empty rows are not part of the table.
            let used = (0..<shape.columns).filter { column in words.contains { !$0[column].isEmpty } }
            let kept = grid.indices.filter { row in used.contains { !words[row][$0].isEmpty } }
            guard used.count >= 2, !kept.isEmpty else { return nil }
            grid = kept.map { row in used.map { grid[row][$0] } }
            let shown = kept.map { row in used.map { words[row][$0] } }
            // "1." | "Deposit $5,000…": a list laid out in a table.
            if used.count == 2, grid.count >= 2, shown.allSatisfy({ listMarker($0[0])?.length == $0[0].unicodeScalars.count && !$0[1].isEmpty }) {
                return zip(grid, shown).map { row, text in
                    let number = listMarker(text[0])?.number
                    return MailTextBlock(kind: .item(ordered: number != nil, depth: 0, number: number), runs: row[1].runs)
                }
            }
            // A wide header above a single record describes fields, with no rows to compare.
            // Keep labels next to their values at reading width. A trailing single-cell note
            // belongs under the record rather than under an individual field.
            if used.count >= 4, grid.count >= 2,
               grid[0].allSatisfy(\.header), shown[0].allSatisfy({ !$0.isEmpty }),
               grid.dropFirst().allSatisfy({ $0.allSatisfy { !$0.header } }),
               shown[1].allSatisfy({ !$0.isEmpty }),
               kept.prefix(2).allSatisfy({ shape.rows[$0].allSatisfy { $0.span == 1 } }),
               shown.dropFirst(2).allSatisfy({ !$0[0].isEmpty && $0.dropFirst().allSatisfy(\.isEmpty) }) {
                let fields = zip(grid[0], grid[1]).map { label, value in
                    let bold = label.runs.map { run in
                        MailTextRun(text: run.text, style: run.style.union(.bold), link: run.link)
                    }
                    return MailTextBlock(kind: .paragraph, runs: bold + [MailTextRun(text: "\n", link: nil)] + value.runs)
                }
                return fields + grid.dropFirst(2).map { MailTextBlock(kind: .paragraph, runs: $0[0].runs) }
            }
            var flat: [MailTextRun] = []
            for (index, row) in grid.enumerated() {
                if index > 0 { flat.append(MailTextRun(text: "\n", link: nil)) }
                for (column, cell) in row.enumerated() {
                    if column > 0 { flat.append(MailTextRun(text: cellSeparator, link: nil)) }
                    flat.append(contentsOf: cell.runs.map { var run = $0; if run.text == "\n" { run.text = " " }; return run })
                }
            }
            return [MailTextBlock(kind: .table(MailTable(rows: grid)), runs: flat)]
        }

        try walk(root, style: [], link: nil, quote: 0, pre: false, depth: 0)
        flush()
        if preserveBlankLines {
            while let first = blocks.first, case .paragraph = first.kind, first.runs.isEmpty { blocks.removeFirst() }
            while let last = blocks.last, case .paragraph = last.kind, last.runs.isEmpty { blocks.removeLast() }
        }
        let joined = attributionsJoinedToTheirQuotes(blocks)
        let listed = listsFromLines(joined)
        let marked = markingFinePrint(picturesWithoutRepeatedLinks(listed), counts: &counts)
        let compacted = compactLinkedMetricCards(marked)
        return (MailText(blocks: proseWithNearbyLinks(compacted)), counts, seenQuote && !nonSignatureAfterLastQuote)
    }

    /// "On Tue, Nov 3, Ann wrote:" that a client wrote as a plain line above its quote belongs to the quote.
    private static func attributionsJoinedToTheirQuotes(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out = blocks
        var i = 0
        while i + 1 < out.count {
            if case .paragraph = out[i].kind, case .quote(let depth) = out[i + 1].kind, looksLikeAttribution(out[i]) {
                out[i].kind = .quote(depth: depth)
            }
            i += 1
        }
        return out
    }

    private static func looksLikeAttribution(_ block: MailTextBlock) -> Bool {
        let text = block.runs.map(\.text).joined().trimmingCharacters(in: .whitespaces)
        guard text.count < 800, text.count > 8 else { return false }
        for suffix in [" wrote:", " schrieb:", " a \u{00E9}crit :", " a \u{00E9}crit:", " escribi\u{00F3}:", " ha scritto:", " skrev:", " schreef:"] where text.hasSuffix(suffix) { return true }
        return text.hasPrefix("-------") || text.hasPrefix("From:") && text.contains("Sent:")
    }

    private static func safeHref(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        let candidate = trimmed.hasPrefix("//") && !trimmed.hasPrefix("///") ? "https:" + trimmed : trimmed
        let parsed = URL(string: candidate) ?? URL(string: candidate, encodingInvalidCharacters: true)
        return MailBodyHTML.safeLink(parsed)
    }
}

#endif
