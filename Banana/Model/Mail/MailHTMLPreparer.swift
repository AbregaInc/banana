#if !BANANA_PUBLIC
import Foundation
import SwiftSoup
#if canImport(libxml2)
import libxml2
#endif

struct MailPreparedBody: Codable, Equatable, Sendable {
    var version: Int
    var text: MailText
    var shownAsText: Bool
    var quoteStartsAt: Int? = nil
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

enum MailHTMLPreparer {
    static let version = 21
    static let maximumBytes = 2 * 1024 * 1024
    static let maximumNodes = 50_000
    static let maximumTags = 100_000

    static func cutAtTagLimit(_ html: String) -> String? {
        var input = html
        return input.withUTF8 { bytes in
            var tags = 0
            for index in bytes.indices where bytes[index] == UInt8(ascii: "<") {
                tags += 1
                if tags > maximumTags { return String(decoding: bytes[..<index], as: UTF8.self) }
            }
            return nil
        }
    }
    static let maximumDepth = 48
    enum Failure: Error { case tooLarge, tooComplex }

    static func editableDraftHTML(_ html: String) throws -> (body: String, signature: MailDraftPart?, quote: MailDraftPart?)? {
        guard html.utf8.count <= maximumBytes, cutAtTagLimit(html) == nil else { return nil }
        let document = try SwiftSoup.parse(html)
        guard withinBounds(document), let body = document.body() else { return nil }
        document.outputSettings().prettyPrint(pretty: false)
        func classes(_ element: Element) -> Set<String> {
            Set(((try? element.attr("class")) ?? "").split(whereSeparator: \.isWhitespace).map { $0.lowercased() })
        }
        func isQuote(_ element: Element) -> Bool {
            element.tagNameNormal() == "blockquote" || !classes(element).isDisjoint(with: draftQuoteClasses)
        }
        func isSignature(_ element: Element) -> Bool {
            classes(element).contains("gmail_signature") || (try? element.attr("data-smartmail")) == "gmail_signature"
        }
        func isSignaturePrefix(_ element: Element) -> Bool { classes(element).contains("gmail_signature_prefix") }
        func part(_ run: [Node]) throws -> MailDraftPart? {
            guard !run.isEmpty else { return nil }
            let html = try run.map { try $0.outerHtml() }.joined()
            for node in run { try node.remove() }
            return MailDraftPart(fragment: MailFragment(html: html), body: try prepare(plain: nil, html: html).body)
        }
        var quote: MailDraftPart?, signature: MailDraftPart?
        if let last = trailingElement(in: body, depth: 0, where: isQuote) {
            quote = try part(leadingRun(ending: last, where: isQuote))
        }
        if let last = trailingElement(in: body, depth: 0, where: isSignature) {
            signature = try part(leadingRun(ending: last, where: isSignaturePrefix))
        }
        return (try body.html(), signature, quote)
    }

    private static let draftQuoteClasses: Set<String> = ["gmail_quote", "gmail_quote_container", "gmail_attr", "moz-cite-prefix", "yahoo_quoted"]
    private static let draftMediaTags: Set<String> = ["img", "hr", "table", "iframe", "svg", "video", "audio", "object", "embed", "input", "picture"]

    private static func isBlank(_ node: Node) -> Bool {
        var stack = [node]
        while let next = stack.popLast() {
            if let text = next as? TextNode {
                guard text.getWholeText().allSatisfy(\.isWhitespace) else { return false }
            } else if let element = next as? Element {
                guard !draftMediaTags.contains(element.tagNameNormal()) else { return false }
                stack.append(contentsOf: element.getChildNodes())
            }
        }
        return true
    }

    private static func trailingElement(in container: Element, depth: Int, where marked: (Element) -> Bool) -> Element? {
        guard depth <= maximumDepth else { return nil }
        for node in container.getChildNodes().reversed() where !isBlank(node) {
            guard let element = node as? Element else { return nil }
            return marked(element) ? element : trailingElement(in: element, depth: depth + 1, where: marked)
        }
        return nil
    }

    private static func leadingRun(ending last: Element, where joins: (Element) -> Bool) -> [Node] {
        var run: [Node] = [last], pending: [Node] = []
        var cursor = last.previousSibling()
        while let node = cursor {
            if isBlank(node) {
                pending.insert(node, at: 0)
            } else if let element = node as? Element, joins(element) {
                run.insert(contentsOf: [element] + pending, at: 0)
                pending = []
            } else {
                break
            }
            cursor = node.previousSibling()
        }
        return run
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
            guard html.utf8.count <= maximumBytes else {
                if let shown = usablePlain(plain, editing: preserveBlankLines) { return shown }
                return try wordsOnly(SwiftSoup.parse(String(decoding: html.utf8.prefix(maximumBytes), as: UTF8.self)), editing: preserveBlankLines)
            }
            if let cut = cutAtTagLimit(html) {
                if let shown = usablePlain(plain, editing: preserveBlankLines) { return shown }
                return try wordsOnly(SwiftSoup.parse(cut), editing: preserveBlankLines)
            }
            let repaired = MailCharset.recoverUTF8HTML(html)
            #if canImport(libxml2)
            if !preserveBlankLines, let blocks = ParagraphReader.read(repaired) {
                let (native, _) = finishNative(blocks, counts: PictureCounts())
                mark("paragraphParser")
                return MailPreparedBody(version: version, text: native, shownAsText: true,
                                        quoteStartsAt: MailPreparedBody.quoteStart(of: native.blocks), prefersOriginal: false)
            }
            #endif
            let source = try SwiftSoup.parse(repaired)
            mark("parse")
            let shape = boundedShape(source, inspectTables: true)
            if !shape.allowed { return try usablePlain(plain, editing: preserveBlankLines) ?? wordsOnly(source, editing: preserveBlankLines) }
            mark("bounds")
            guard let body = source.body() else { return plainBody(plain ?? "", shownAsText: true, editing: preserveBlankLines) }
            let needs = DocNeeds(html)
            let (native, pictures, allowTrailingSignature) = try nativeText(body, needs: needs,
                                                                            preserveBlankLines: preserveBlankLines)
            mark("nativeText")
            if let measure {
                for (name, count) in pictures.named { measure("pictures." + name, Double(count)) }
            }
            let formatted = shape.hasTableElements && needsFormattedLayout(body, needs: needs, native: native)
            mark("layoutDecision")
            return MailPreparedBody(version: version, text: native, shownAsText: true,
                                    quoteStartsAt: MailPreparedBody.quoteStart(of: native.blocks,
                                                                             allowTrailingSignature: allowTrailingSignature),
                                    prefersOriginal: formatted)
        }
        return plainBody(clipped(plain ?? ""), shownAsText: false, editing: preserveBlankLines)
    }

    private static func isReplyHeaderBlockText(_ raw: String) -> Bool {
        let collapsed = collapse(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard collapsed.count > 12, collapsed.count < 1200 else { return false }
        if collapsed.hasPrefix("from:")
            && (collapsed.contains("sent:") || collapsed.contains("date:"))
            && (collapsed.contains("to:") || collapsed.contains("subject:") || collapsed.contains("cc:")) {
            return true
        }
        return collapsed.hasPrefix("-----original message-----")
            || collapsed.hasPrefix("---------- forwarded message")
    }

    private struct ReplyDividerPrefixProbe {
        var count = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0)
        var failed = false

        var isComplete: Bool { failed || count == 5 }

        var matches: Bool {
            !failed && count == 5 && (
                (bytes.0 == 0x66 && bytes.1 == 0x72 && bytes.2 == 0x6F && bytes.3 == 0x6D && bytes.4 == 0x3A)
                || (bytes.0 == 0x2D && bytes.1 == 0x2D && bytes.2 == 0x2D && bytes.3 == 0x2D && bytes.4 == 0x2D)
            )
        }

        mutating func feed(_ text: String) {
            guard !isComplete else { return }
            for scalar in text.unicodeScalars {
                let v = scalar.value
                if v == 0 || isInvisible(v) { continue }
                if count == 0 && isSpace(v) { continue }
                guard v < 128 else {
                    failed = true
                    return
                }
                let lower = (v >= 0x41 && v <= 0x5A) ? UInt8(v + 32) : UInt8(v)
                switch count {
                case 0:
                    guard lower == 0x66 || lower == 0x2D else { failed = true; return }
                    bytes.0 = lower
                case 1:
                    guard lower == (bytes.0 == 0x66 ? 0x72 : 0x2D) else { failed = true; return }
                    bytes.1 = lower
                case 2:
                    guard lower == (bytes.0 == 0x66 ? 0x6F : 0x2D) else { failed = true; return }
                    bytes.2 = lower
                case 3:
                    guard lower == (bytes.0 == 0x66 ? 0x6D : 0x2D) else { failed = true; return }
                    bytes.3 = lower
                case 4:
                    guard lower == (bytes.0 == 0x66 ? 0x3A : 0x2D) else { failed = true; return }
                    bytes.4 = lower
                    count = 5
                    return
                default:
                    return
                }
                count += 1
            }
        }
    }

    private static func scanReplyDividerPrefix(in element: Element, probe: inout ReplyDividerPrefixProbe, depth: Int) {
        guard depth < 16, !probe.isComplete else { return }
        for node in element.getChildNodes() {
            if let text = node as? TextNode {
                probe.feed(text.getWholeText())
                if probe.isComplete { return }
            } else if let child = node as? Element {
                let childTag = child.tagNameNormal()
                if childTag == "table" {
                    probe.failed = true
                    return
                }
                if childTag == "style" || childTag == "script" { continue }
                scanReplyDividerPrefix(in: child, probe: &probe, depth: depth + 1)
                if probe.isComplete { return }
            }
        }
    }

    private static func containsDescendantTable(_ element: Element) -> Bool {
        var stack: [Element] = [element]
        while let current = stack.popLast() {
            for node in current.getChildNodes() {
                guard let child = node as? Element else { continue }
                if child.tagNameNormal() == "table" { return true }
                stack.append(child)
            }
        }
        return false
    }

    private static func isInlineReplyDividerElement(_ element: Element, tag: String) -> Bool {
        guard tag == "div" || tag == "p" else { return false }
        var probe = ReplyDividerPrefixProbe()
        scanReplyDividerPrefix(in: element, probe: &probe, depth: 0)
        guard probe.matches else { return false }
        if tag == "div" {
            let style = ((try? element.attr("style")) ?? "").lowercased()
            if !style.contains("border-top") {
                for child in elements(element) {
                    let childTag = child.tagNameNormal()
                    if childTag == "div" || childTag == "blockquote" || childTag == "table" {
                        return false
                    }
                }
            }
        }
        guard !containsDescendantTable(element) else { return false }
        return isReplyHeaderBlockText((try? element.text()) ?? "")
    }

    private static func needsFormattedLayout(_ root: Element, needs: DocNeeds, native: MailText) -> Bool {
        var stack: [Element] = [root]
        var sawAuthoredContent = false
        while let element = stack.popLast() {
            let tag = element.tagNameNormal()
            let traits = look(of: element, tag: tag, needs: needs)
            if traits.contains(.hidden) || traits.contains(.quoteHeader) || tag == "blockquote" { continue }
            if traits.contains(.outlookReply) || (sawAuthoredContent && isInlineReplyDividerElement(element, tag: tag)) {
                if sawAuthoredContent { return false }
                continue
            }
            if !sawAuthoredContent, tag != "style", tag != "script" {
                if element.getChildNodes().contains(where: { node in
                    guard let text = node as? TextNode else { return false }
                    return text.getWholeText().unicodeScalars.contains { !isSpace($0.value) && !isInvisible($0.value) }
                }) {
                    sawAuthoredContent = true
                } else if tag == "img",
                          (try? element.attr("role")) != "presentation",
                          (try? element.attr("aria-hidden")) != "true" {
                    var scratch = PictureCounts()
                    if picture(of: element, link: nil, counts: &scratch, preserveSmall: false) != nil {
                        sawAuthoredContent = true
                    }
                }
            }
            if tag == "td", traits.contains(.backgroundImage), !hasReadableForegroundText(element, needs: needs, native: native) {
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
                if let images = try? element.select("img") {
                    for image in images {
                        if (try? image.attr("role")) == "presentation" || (try? image.attr("aria-hidden")) == "true" { continue }
                        var counts = PictureCounts()
                        if let image = picture(of: image, link: nil, counts: &counts, preserveSmall: true),
                           image.alt.isEmpty { return true }
                    }
                }
                if elements(element).contains(where: { $0.tagNameNormal() == "caption" }) || (!isStackedSection(element) && tableShape(element, needs: needs) == nil) { return true }
            }
            stack.append(contentsOf: elements(element).reversed())
        }
        return false
    }

    private static func hasReadableForegroundText(_ cell: Element, needs: DocNeeds, native: MailText) -> Bool {
        guard hasVisibleForegroundText(cell, needs: needs),
              let images = try? cell.select("img") else { return false }
        let nativePictures = Set(native.blocks.compactMap { block -> MailPicture.Source? in
            if case .picture(let image) = block.kind { return image.source }
            return nil
        })
        return images.allSatisfy { image in
            let width = (try? image.attr("width")).flatMap(pixels)
            let height = (try? image.attr("height")).flatMap(pixels)
            let style = (try? image.attr(Bytes.k_style)).map { declaredSize($0) }
            let resolvedWidth = width ?? style?.width
            let resolvedHeight = height ?? style?.height
            let alt = ((try? image.attr("alt")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if (resolvedWidth == 1 || resolvedHeight == 1) && alt.isEmpty { return true }
            if let raw = (try? image.attr("src"))?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty, let source = pictureSource(of: raw), nativePictures.contains(source) { return true }
            return false
        }
    }

    private static func pictureSource(of raw: String) -> MailPicture.Source? {
        let lower = raw.lowercased()
        if lower.hasPrefix("cid:") {
            let id = String(raw.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            return id.isEmpty ? nil : .cid(id)
        }
        guard (lower.hasPrefix("http://") || lower.hasPrefix("https://")), let url = URL(string: raw),
              url.host != nil, !raw.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            return nil
        }
        return .remote(url)
    }

    private static func hasVisibleForegroundText(_ root: Element, needs: DocNeeds) -> Bool {
        var stack: [Node] = root.getChildNodes()
        while let node = stack.popLast() {
            if let text = node as? TextNode {
                if text.getWholeText().unicodeScalars.contains(where: {
                    !CharacterSet.whitespacesAndNewlines.contains($0)
                        && $0.value != 0x00A0 && $0.value != 0x200B && $0.value != 0xFEFF
                }) {
                    return true
                }
            } else if let element = node as? Element {
                let tag = element.tagNameNormal()
                if tag == "style" || tag == "script" { continue }
                if look(of: element, tag: tag, needs: needs).contains(.hidden) { continue }
                stack.append(contentsOf: element.getChildNodes())
            }
        }
        return false
    }

    private static func isStackedSection(_ table: Element) -> Bool {
        var cells: [Element] = []
        for child in elements(table) {
            let rows: [Element]
            switch child.tagNameNormal() {
            case "tr": rows = [child]
            case "tbody", "thead", "tfoot": rows = elements(child)
            case "colgroup": continue
            default: return false
            }
            for row in rows {
                let columns = elements(row)
                guard row.tagNameNormal() == "tr", columns.count == 1, let cell = columns.first else { return false }
                let rowspan = ((try? cell.attr("rowspan")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard rowspan.isEmpty || rowspan == "1" else { return false }
                cells.append(cell)
            }
        }
        return cells.count > 1 && cells.first?.tagNameNormal() == "th"
            && cells.dropFirst().allSatisfy { $0.tagNameNormal() == "td" }
    }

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
            isEmptyOrSpacerCell(cell, needs: needs)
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

    static func withinBounds(_ root: Node) -> Bool {
        boundedShape(root, inspectTables: false).allowed
    }

    private static func boundedShape(_ root: Node, inspectTables: Bool) -> (allowed: Bool, hasTableElements: Bool) {
        var stack: [Node] = [root], nodes = 0, hasTableElements = false
        while let node = stack.popLast() {
            nodes += 1
            guard nodes <= maximumNodes else { return (false, hasTableElements) }
            if inspectTables, !hasTableElements, let element = node as? Element {
                switch element.tagNameNormal() {
                case "table", "tr", "td": hasTableElements = true
                default: break
                }
            }
            stack.append(contentsOf: node.getChildNodes())
        }
        return (true, hasTableElements)
    }

    private static func usablePlain(_ plain: String?, editing: Bool) -> MailPreparedBody? {
        guard let plain, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return plainBody(clipped(plain), shownAsText: true, editing: editing)
    }

    private static func wordsOnly(_ document: Document, editing: Bool) throws -> MailPreparedBody {
        plainBody(clipped(try (document.body() ?? document).text()), shownAsText: true, editing: editing)
    }

    private static func clipped(_ value: String) -> String {
        guard value.utf8.count > maximumBytes else { return value }
        var end = value.utf8.index(value.utf8.startIndex, offsetBy: maximumBytes)
        while end.samePosition(in: value.unicodeScalars) == nil { end = value.utf8.index(before: end) }
        return String(value.unicodeScalars[..<end])
    }

    private static func plainBody(_ value: String, shownAsText: Bool, editing: Bool) -> MailPreparedBody {
        let repaired = MailCharset.recoverUTF8Text(value)
        let blocks = editing ? [MailTextBlock(kind: .preformatted, runs: [MailTextRun(text: repaired.replacingOccurrences(of: "\0", with: ""), link: nil)])]
            : MailPlainBody.blocks(repaired)
        return MailPreparedBody(version: version, text: MailText(blocks: blocks), shownAsText: shownAsText)
    }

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

    static func collapse(_ value: String, keepingFixedSpaces: Bool) -> String {
        guard keepingFixedSpaces, value.unicodeScalars.contains(where: { $0.value == 0xA0 }) else { return collapse(value) }
        return value.split(separator: "\u{00A0}", omittingEmptySubsequences: false).map { collapse(String($0)) }.joined(separator: " ")
    }

    static func collapse(_ value: String) -> String {
        let ordinary = value.utf8.withContiguousStorageIfAvailable { bytes in
            var previous: UInt8 = 0
            for byte in bytes {
                if byte < 32 || byte >= 127 || (byte == 32 && previous == 32) { return false }
                previous = byte
            }
            return true
        }
        if ordinary == true { return value }
        let scalars = value.unicodeScalars
        var lastSpace = false
        let firstChange = scalars.firstIndex { scalar in
            let v = scalar.value
            let space = isSpace(v)
            if v == 0 || isInvisible(v) || (space && (v != 0x20 || lastSpace)) { return true }
            lastSpace = space
            return false
        }
        guard let firstChange else { return value }
        var out = String(scalars[..<firstChange]).unicodeScalars
        for scalar in scalars[firstChange...] {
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
        static let k_border = Array("border".utf8)
        static let k_border_top = Array("border-top".utf8)
        static let k_border_bottom = Array("border-bottom".utf8)
        static let k_border_width = Array("border-width".utf8)
        static let k_border_top_width = Array("border-top-width".utf8)
        static let k_border_bottom_width = Array("border-bottom-width".utf8)
        static let k_border_style = Array("border-style".utf8)
        static let k_border_top_style = Array("border-top-style".utf8)
        static let k_border_bottom_style = Array("border-bottom-style".utf8)
        static let k_border_radius = Array("border-radius".utf8)
        static let k_background = Array("background".utf8)
        static let k_background_color = Array("background-color".utf8)
        static let k_padding = Array("padding".utf8)
        static let k_solid = Array("solid".utf8)
        static let k_dashed = Array("dashed".utf8)
        static let k_dotted = Array("dotted".utf8)
        static let k_double = Array("double".utf8)
        static let k_class = Array("class".utf8)
        static let k_colspan = Array("colspan".utf8)
        static let k_rowspan = Array("rowspan".utf8)
        static let k_data_smartmail = Array("data-smartmail".utf8)
        static let k_display = Array("display".utf8)
        static let k_divRplyFwdMsg = Array("divRplyFwdMsg".utf8)
        static let k_flex = Array("flex".utf8)
        static let k_float = Array("float".utf8)
        static let k_font_size = Array("font-size".utf8)
        static let k_font_weight = Array("font-weight".utf8)
        static let k_bold = Array("bold".utf8)
        static let k_bolder = Array("bolder".utf8)
        static let k_normal = Array("normal".utf8)
        static let k_lighter = Array("lighter".utf8)
        static let k_grid = Array("grid".utf8)
        static let k_hidden = Array("hidden".utf8)
        static let k_id = Array("id".utf8)
        static let k_important = Array("!important".utf8)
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
        static let k_text_align = Array("text-align".utf8)
        static let k_center = Array("center".utf8)
        static let k_visibility = Array("visibility".utf8)
    }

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
                    case UInt8(ascii: "b"):
                        if match(i, "border-bottom") || match(i, "border-top") || match(i, "border-width")
                            || match(i, "border:") || match(i, "border-radius") || match(i, "background-image") {
                            style = true
                        }
                    case UInt8(ascii: "d"):
                        if match(i, "display") { style = true }
                        else if match(i, "divrplyfwdmsg") { outlook = true }
                        else if match(i, "data-smartmail") { signature = true }
                    case UInt8(ascii: "f"):
                        if match(i, "float") || match(i, "font-weight") || match(i, "font-size") { style = true }
                    case UInt8(ascii: "v"): if match(i, "visibility") { style = true }
                    case UInt8(ascii: "o"): if match(i, "opacity") { style = true }
                    case UInt8(ascii: "m"):
                        if match(i, "max-height") { style = true }
                        else if match(i, "mcnpreviewtext") { preview = true }
                        else if match(i, "moz-cite-prefix") { quote = true }
                        else if match(i, "mail-editor-reference-message-container") { outlook = true }
                    case UInt8(ascii: "h"):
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

    struct Look: OptionSet {
        let rawValue: Int
        static let hidden = Look(rawValue: 1)
        static let zeroFont = Look(rawValue: 2)
        static let sideBySide = Look(rawValue: 4)
        static let block = Look(rawValue: 8)
        static let quoteHeader = Look(rawValue: 16)
        static let outlookReply = Look(rawValue: 32)
        static let backgroundImage = Look(rawValue: 64)
        static let bottomRule = Look(rawValue: 128)
        static let signature = Look(rawValue: 256)
        static let topRule = Look(rawValue: 512)
        static let boxRule = Look(rawValue: 1024)
        static let inlineBlock = Look(rawValue: 2048)
        static let pill = Look(rawValue: 4096)
        static let boldWeight = Look(rawValue: 8192)
        static let normalWeight = Look(rawValue: 16384)
        static let largeHeading = Look(rawValue: 32768)
        static let mediumHeading = Look(rawValue: 65536)
        static let monogramBox = Look(rawValue: 131072)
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
        guard looksAt.contains(tag) else { return look }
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
        if look.contains(.zeroFont) {
            if !element.getChildNodes().contains(where: { $0 is Element }) { look.insert(.hidden) }
        }
        return look
    }

    private static func styleLook(_ style: [UInt8]) -> Look {
        var look: Look = []
        var name: [UInt8] = [], value: [UInt8] = []
        var inValue = false
        var maxHeightZero = false, overflowHidden = false
        var borderStyleVisible = false
        var topStyleOverride: Bool? = nil, bottomStyleOverride: Bool? = nil
        var topWidth = false, bottomWidth = false, boxWidth = false
        var topShorthand = false, bottomShorthand = false, boxShorthand = false
        var hasPillDecoration = false
        var hasRadius = false, centeredText = false

        func stripImportant(_ raw: [UInt8]) -> [UInt8] {
            guard raw.count >= Bytes.k_important.count,
                  raw.suffix(Bytes.k_important.count).elementsEqual(Bytes.k_important) else { return raw }
            return Array(raw.dropLast(Bytes.k_important.count))
        }

        func isVisibleBorderStyle(_ raw: [UInt8]) -> Bool {
            raw == Bytes.k_solid || raw == Bytes.k_dashed || raw == Bytes.k_dotted || raw == Bytes.k_double
        }

        func hasPositiveWidth(_ raw: [UInt8]) -> Bool {
            var sawDigit = false
            for byte in raw {
                if (49...57).contains(byte) { return true }
                if byte == 48 || byte == 46 { sawDigit = true; continue }
                if sawDigit { break }
            }
            return false
        }

        func shorthandBorderState(_ raw: [UInt8]) -> (clears: Bool, visible: Bool) {
            if raw == Bytes.k_0 || raw == Bytes.k_0_0 || raw == Bytes.k_none { return (true, false) }
            if contains(raw, "none") || contains(raw, "hidden") { return (true, false) }
            let styled = contains(raw, "solid") || contains(raw, "dashed") || contains(raw, "dotted") || contains(raw, "double")
            let positive = hasPositiveWidth(raw)
            if !positive { return (true, false) }
            return (false, styled)
        }

        func parseFontSizePx(_ raw: [UInt8]) -> Double? {
            let text = String(decoding: raw, as: UTF8.self)
            var index = text.startIndex
            while index < text.endIndex, text[index].isNumber || text[index] == "." {
                index = text.index(after: index)
            }
            guard index > text.startIndex, let number = Double(text[..<index]) else { return nil }
            let unit = text[index...]
            if unit == "pt" { return number * 4.0 / 3.0 }
            if unit == "px" || unit.isEmpty { return number }
            return nil
        }

        func finish() {
            defer { name.removeAll(keepingCapacity: true); value.removeAll(keepingCapacity: true); inValue = false }
            guard inValue else { return }
            let clean = stripImportant(value)
            guard !clean.isEmpty else { return }
            switch name.count {
            case 7 where name == Bytes.k_display:
                if clean == Bytes.k_none { look.insert(.hidden) }
                else if clean == Bytes.k_block || clean == Bytes.k_flex || clean == Bytes.k_grid { look.insert(.block) }
                else if clean == Bytes.k_inline_block { look.insert(.inlineBlock) }
            case 10 where name == Bytes.k_visibility:
                if clean == Bytes.k_hidden { look.insert(.hidden) }
            case 7 where name == Bytes.k_opacity:
                if clean == Bytes.k_0 || clean == Bytes.k_0_0 { look.insert(.hidden) }
            case 10 where name == Bytes.k_max_height:
                if clean.first == 48, clean.dropFirst().allSatisfy({ !($0 >= 49 && $0 <= 57) && $0 != 46 }) { maxHeightZero = true }
            case 8 where name == Bytes.k_overflow:
                if clean == Bytes.k_hidden { overflowHidden = true }
            case 9 where name == Bytes.k_font_size:
                if clean.first == 48, clean.dropFirst().allSatisfy({ !($0 >= 49 && $0 <= 57) && $0 != 46 }) {
                    look.insert(.zeroFont)
                } else if let px = parseFontSizePx(clean) {
                    if px >= 24 { look.insert(.largeHeading); look.remove(.mediumHeading) }
                    else if px >= 17 { look.insert(.mediumHeading); look.remove(.largeHeading) }
                }
            case 11 where name == Bytes.k_font_weight:
                if clean == Bytes.k_bold || clean == Bytes.k_bolder {
                    look.insert(.boldWeight); look.remove(.normalWeight)
                } else if clean == Bytes.k_normal || clean == Bytes.k_lighter {
                    look.insert(.normalWeight); look.remove(.boldWeight)
                } else if let weight = Int(String(decoding: clean, as: UTF8.self)) {
                    if weight >= 600 { look.insert(.boldWeight); look.remove(.normalWeight) }
                    else if weight > 0 { look.insert(.normalWeight); look.remove(.boldWeight) }
                }
            case 16 where name == Bytes.k_background_image:
                if clean.starts(with: Bytes.k_url) { look.insert(.backgroundImage) }
            case 10 where name == Bytes.k_background, 16 where name == Bytes.k_background_color, 7 where name == Bytes.k_padding:
                hasPillDecoration = true
            case 13 where name == Bytes.k_border_radius:
                hasPillDecoration = true
                if hasPositiveWidth(clean) { hasRadius = true }
            case 10 where name == Bytes.k_text_align:
                if clean == Bytes.k_center { centeredText = true }
            case 6 where name == Bytes.k_border:
                let state = shorthandBorderState(clean)
                if state.clears {
                    boxShorthand = false; topShorthand = false; bottomShorthand = false
                    boxWidth = false; topWidth = false; bottomWidth = false
                } else if state.visible {
                    boxShorthand = true
                }
            case 10 where name == Bytes.k_border_top:
                let state = shorthandBorderState(clean)
                if state.clears { topShorthand = false; topWidth = false }
                else if state.visible { topShorthand = true }
            case 13 where name == Bytes.k_border_bottom:
                let state = shorthandBorderState(clean)
                if state.clears { bottomShorthand = false; bottomWidth = false }
                else if state.visible { bottomShorthand = true }
            case 12 where name == Bytes.k_border_width:
                let positive = hasPositiveWidth(clean)
                boxWidth = positive
                if !positive { topWidth = false; bottomWidth = false }
            case 16 where name == Bytes.k_border_top_width:
                topWidth = hasPositiveWidth(clean)
            case 19 where name == Bytes.k_border_bottom_width:
                bottomWidth = hasPositiveWidth(clean)
            case 12 where name == Bytes.k_border_style:
                borderStyleVisible = isVisibleBorderStyle(clean)
            case 16 where name == Bytes.k_border_top_style:
                topStyleOverride = isVisibleBorderStyle(clean)
            case 19 where name == Bytes.k_border_bottom_style:
                bottomStyleOverride = isVisibleBorderStyle(clean)
            case 5 where name == Bytes.k_float:
                if clean == Bytes.k_left || clean == Bytes.k_right { look.insert(.sideBySide) }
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
        let topVisible = topShorthand || (topWidth && (topStyleOverride ?? borderStyleVisible))
        let bottomVisible = bottomShorthand || (bottomWidth && (bottomStyleOverride ?? borderStyleVisible))
        let boxVisible = boxShorthand || (boxWidth && borderStyleVisible)
        if topVisible { look.insert(.topRule) }
        if bottomVisible { look.insert(.bottomRule) }
        if boxVisible { look.insert(.boxRule) }
        if look.contains(.inlineBlock) && hasPillDecoration { look.insert(.pill) }
        if hasRadius && centeredText { look.insert(.monogramBox) }
        return look
    }

    private static let blockTags: Set<String> = ["p", "div", "blockquote", "li", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "tr",
        "table", "ul", "ol", "section", "article", "header", "footer", "main", "aside", "nav", "address", "figure", "figcaption", "dl", "dt", "dd", "form", "center", "hr"]
    private static let cellSeparator = "\u{2003}\u{2003}"

    static func displayAddress(_ text: String) -> String {
        guard text.count > 40, let url = URL(string: text), let host = url.host else { return text }
        var target = url
        if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
           host.hasSuffix("google.com"), url.decodedPathWithoutTrailingSlashes == "/url",
           let value = items.first(where: { $0.name == "q" || $0.name == "url" })?.value, let inner = URL(string: value), inner.host != nil { target = inner }
        var shown = (target.host ?? host).replacingOccurrences(of: "www.", with: "", options: .anchored)
        let path = target.decodedPathWithoutTrailingSlashes
        if path.count > 1 { shown += path }
        if shown.count > 36 { shown = String(shown.prefix(35)) + "\u{2026}" }
        return shown
    }

    static let maximumPictures = 40

    struct PictureCounts {
        var kept = 0, tracker = 0, decorative = 0, quoted = 0, fineprint = 0, capped = 0, unsupported = 0, cid = 0
        var named: [(String, Int)] { [("kept", kept), ("tracker", tracker), ("decorative", decorative), ("quoted", quoted),
                                      ("fineprint", fineprint), ("capped", capped), ("unsupported", unsupported), ("cid", cid)] }
    }

    private static let trackerPaths: [StaticString] = ["/open", "/o/", "/e/o", "pixel", "beacon", "/track", "/imp/", "impression", "spacer", "blank.gif", "clear.gif", "transparent.gif"]

    private static func pixels(_ value: String) -> Int? {
        var text = value.trimmingCharacters(in: .whitespaces).lowercased()
        if text.hasSuffix("!important") {
            text = String(text.dropLast("!important".count)).trimmingCharacters(in: .whitespaces)
        }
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
        if let width, width <= 3 { counts.tracker += 1; return nil }
        if let height, height <= 3 { counts.tracker += 1; return nil }
        guard let source = pictureSource(of: raw) else { counts.unsupported += 1; return nil }
        if case .remote = source, width == nil && height == nil {
            let bytes = Array(raw.lowercased().utf8)
            for needle in trackerPaths where contains(bytes, needle) { counts.tracker += 1; return nil }
        }
        if !preserveSmall, let side = width ?? height, let other = height ?? width, side <= 32, other <= 32 { counts.decorative += 1; return nil }
        if !preserveSmall, link == nil, case .remote = source, let width, let height,
           max(width, height) <= 64, min(width, height) <= 48 { counts.decorative += 1; return nil }
        if case .cid = source { counts.cid += 1 }
        var alt = collapse((try? element.attr("alt")) ?? "").trimmingCharacters(in: .whitespaces)
        for hint in [", opens a new tab", ", opens in a new tab", ", opens in a new window", " (opens in a new window)", " (opens in a new tab)", " - opens in a new window"] {
            if let range = alt.range(of: hint, options: [.caseInsensitive, .backwards]) { alt.removeSubrange(range) }
        }
        return MailPicture(source: source, width: width, height: height, alt: String(alt.prefix(200)), link: MailBodyHTML.safeLink(link))
    }

    struct TableCell { var element: Element; var header: Bool; var span: Int }
    static let maximumTableRows = 40
    static let maximumTableColumns = 8
    private static let layoutInCell: Set<String> = ["table", "ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "hr"]
    private static let forbiddenInCompactCell: Set<String> = ["ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "hr"]
    private static let longestCell = 300

    private static func elements(_ node: Node) -> [Element] { node.getChildNodes().compactMap { $0 as? Element } }

    private static func isDecorativeOrSpacerImage(_ element: Element) -> Bool {
        var width = (try? element.attr("width")).flatMap(pixels)
        var height = (try? element.attr("height")).flatMap(pixels)
        if width == nil || height == nil, let style = try? element.attr(Bytes.k_style), !style.isEmpty {
            let declared = declaredSize(style)
            width = width ?? declared.width
            height = height ?? declared.height
        }
        if let width, width <= 3 { return true }
        if let height, height <= 3 { return true }
        let alt = collapse((try? element.attr("alt")) ?? "").trimmingCharacters(in: .whitespaces)
        if (try? element.attr("aria-hidden")) == "true" && alt.isEmpty { return true }
        if alt.isEmpty, let side = width ?? height, let other = height ?? width, side <= 32, other <= 32 { return true }
        return false
    }

    private static func isEmptyOrSpacerCell(_ cell: Element, needs: DocNeeds) -> Bool {
        var count = 0
        var stack: [Node] = cell.getChildNodes()
        while let node = stack.popLast() {
            count += 1
            guard count <= 128 else { return false }
            if let text = node as? TextNode {
                for scalar in text.getWholeText().unicodeScalars where !isSpace(scalar.value) && !isInvisible(scalar.value) {
                    return false
                }
            } else if let element = node as? Element {
                let tag = element.tagNameNormal()
                if look(of: element, tag: tag, needs: needs).contains(.hidden) { continue }
                if tag == "img" {
                    guard isDecorativeOrSpacerImage(element) else { return false }
                    continue
                }
                if tag == "script" || tag == "style" { continue }
                stack.append(contentsOf: element.getChildNodes())
            }
        }
        return true
    }

    private static func isCompactMicroTable(_ table: Element, needs: DocNeeds) -> Bool {
        guard let rows = ownRows(table, needs: needs), !rows.isEmpty else { return true }
        var textRows = 0
        for row in rows {
            var textCols = 0
            for cell in elements(row) {
                let tag = cell.tagNameNormal()
                guard tag == "td" || tag == "th" else { continue }
                if look(of: cell, tag: tag, needs: needs).contains(.hidden) { continue }
                if !isEmptyOrSpacerCell(cell, needs: needs) {
                    textCols += 1
                    if textCols > 1 { return false }
                }
            }
            if textCols > 0 {
                textRows += 1
                if textRows > 2 { return false }
            }
        }
        return true
    }

    private static func compactDataCellLength(_ cell: Element, needs: DocNeeds, allowMicroTables: Bool, allowImages: Bool = false) -> Int? {
        var length = 0, visited = 0, stack: [Node] = cell.getChildNodes()
        while let node = stack.popLast() {
            visited += 1
            guard visited <= 128 else { return nil }
            if let text = node as? TextNode {
                for scalar in text.getWholeText().unicodeScalars where !isSpace(scalar.value) && !isInvisible(scalar.value) {
                    length += 1
                }
                guard length <= longestCell else { return nil }
            } else if let element = node as? Element {
                let tag = element.tagNameNormal()
                if look(of: element, tag: tag, needs: needs).contains(.hidden) { continue }
                if tag == "script" || tag == "style" { continue }
                if tag == "img" {
                    guard allowImages || isDecorativeOrSpacerImage(element) else { return nil }
                    continue
                }
                if tag == "table" {
                    guard allowMicroTables, isCompactMicroTable(element, needs: needs) else { return nil }
                } else if forbiddenInCompactCell.contains(tag) {
                    return nil
                }
                stack.append(contentsOf: element.getChildNodes())
            }
        }
        return length
    }

    private static func wrapperRowCells(_ row: Element, needs: DocNeeds) -> [TableCell]? {
        let visibleCells = elements(row).filter {
            let tag = $0.tagNameNormal()
            return (tag == "td" || tag == "th") && !look(of: $0, tag: tag, needs: needs).contains(.hidden)
        }
        guard visibleCells.count == 1 else { return nil }
        let wrapper = visibleCells[0]
        if needs.span {
            for key in ["rowspan", "colspan"] where (Int((try? wrapper.attr(key)) ?? "1") ?? 1) > 1 { return nil }
        }
        var innerTable: Element?
        for node in wrapper.getChildNodes() {
            if let text = node as? TextNode {
                if text.getWholeText().unicodeScalars.contains(where: { !isSpace($0.value) && !isInvisible($0.value) }) { return nil }
            } else if let element = node as? Element {
                let tag = element.tagNameNormal()
                if look(of: element, tag: tag, needs: needs).contains(.hidden) || tag == "style" || tag == "script" { continue }
                guard tag == "table", innerTable == nil else { return nil }
                innerTable = element
            }
        }
        guard let innerTable else { return nil }
        for child in elements(innerTable) where child.tagNameNormal() == "caption" { return nil }
        guard let innerRows = ownRows(innerTable, needs: needs), innerRows.count == 1 else { return nil }
        let rawCells = elements(innerRows[0]).filter {
            let tag = $0.tagNameNormal()
            return (tag == "td" || tag == "th") && !look(of: $0, tag: tag, needs: needs).contains(.hidden)
        }
        guard (2...maximumTableColumns).contains(rawCells.count) else { return nil }
        var kept: [TableCell] = []
        var filled = 0
        for cell in rawCells {
            if needs.span {
                for key in ["rowspan", "colspan"] where (Int((try? cell.attr(key)) ?? "1") ?? 1) > 1 { return nil }
            }
            if isEmptyOrSpacerCell(cell, needs: needs) { continue }
            guard let length = compactDataCellLength(cell, needs: needs, allowMicroTables: true) else { return nil }
            if length > 0 { filled += 1 }
            kept.append(TableCell(element: cell, header: cell.tagNameNormal() == "th", span: 1))
        }
        guard (2...maximumTableColumns).contains(kept.count), filled >= 2 else { return nil }
        return kept
    }

    private static func wrapperRowGrid(_ row: Element, needs: DocNeeds) -> (rows: [[TableCell]], columns: Int, consumed: [Element])? {
        var parent = row.parent()
        while let current = parent, current.tagNameNormal() != "table" { parent = current.parent() }
        guard let table = parent, let allRows = ownRows(table, needs: needs),
              let startIndex = allRows.firstIndex(where: { $0 === row }) else { return nil }
        guard let firstCells = wrapperRowCells(row, needs: needs) else { return nil }
        let columnCount = firstCells.count
        var rows: [[TableCell]] = [firstCells]
        var consumed: [Element] = [row]
        for candidate in allRows[(startIndex + 1)...] {
            guard rows.count < maximumTableRows else { break }
            guard let cells = wrapperRowCells(candidate, needs: needs), cells.count == columnCount else { break }
            rows.append(cells)
            consumed.append(candidate)
        }
        guard rows.count >= 2 else { return nil }
        return (rows, columnCount, consumed)
    }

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
        var found: [(tr: Element, cells: [(cell: Element, header: Bool)])] = [], cells = 0, filled = 0, richRows = 0
        for tr in trs {
            var row: [(cell: Element, header: Bool)] = [], rowFilled = 0
            for cell in elements(tr) {
                let tag = cell.tagNameNormal()
                guard tag == "td" || tag == "th" else { continue }
                guard let length = compactDataCellLength(cell, needs: needs, allowMicroTables: true, allowImages: true) else { return nil }
                cells += 1
                if length > 0 { filled += 1; rowFilled += 1 }
                row.append((cell, tag == "th"))
            }
            if row.isEmpty { continue }
            if rowFilled >= 2 { richRows += 1 }
            found.append((tr, row))
        }
        guard richRows >= 2, filled * 2 >= cells else { return nil }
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

    private static func isSquareMonogram(_ element: Element, traits: Look) -> Bool {
        guard traits.contains(.monogramBox) else { return false }
        var width = (try? element.attr("width")).flatMap(pixels)
        var height = (try? element.attr("height")).flatMap(pixels)
        if width == nil || height == nil, let style = try? element.attr(Bytes.k_style), !style.isEmpty {
            let declared = declaredSize(style)
            width = width ?? declared.width
            height = height ?? declared.height
        }
        guard let width, let height, (24...56).contains(width), abs(width - height) <= 4 else { return false }
        let raw = collapse((try? element.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...2).contains(raw.count) && raw.allSatisfy { $0.isASCII && $0.isUppercase }
    }

    private static func compactRowCells(_ row: Element, needs: DocNeeds, allowingHeadings: Bool = false) -> [Element]? {
        let cells = elements(row).filter { ["td", "th"].contains($0.tagNameNormal()) }
        guard (2...maximumTableColumns).contains(cells.count) else { return nil }
        var kept: [Element] = []
        for cell in cells {
            let cellTag = cell.tagNameNormal()
            let cellTraits = look(of: cell, tag: cellTag, needs: needs)
            if cellTraits.contains(.hidden) || (cellTag == "td" && isSquareMonogram(cell, traits: cellTraits)) { continue }
            if needs.span {
                for key in ["rowspan", "colspan"] where (Int((try? cell.attr(key)) ?? "1") ?? 1) > 1 { return nil }
            }
            if isEmptyOrSpacerCell(cell, needs: needs) { continue }
            var length = 0, count = 0, nodes = cell.getChildNodes()
            while let node = nodes.popLast() {
                count += 1
                guard count <= 128 else { return nil }
                if let text = node as? TextNode {
                    for scalar in text.getWholeText().unicodeScalars where !isSpace(scalar.value) && !isInvisible(scalar.value) { length += 1 }
                    guard length <= 120 else { return nil }
                } else if let element = node as? Element {
                    let tag = element.tagNameNormal()
                    if look(of: element, tag: tag, needs: needs).contains(.hidden) { continue }
                    if tag == "img" {
                        guard isDecorativeOrSpacerImage(element) else { return nil }
                        continue
                    }
                    if tag == "table" {
                        guard !allowingHeadings, isCompactMicroTable(element, needs: needs) else { return nil }
                    }
                    let allowedHeading = allowingHeadings && panelHeadings.contains(tag)
                    guard (!layoutInCell.contains(tag) || tag == "table" || allowedHeading),
                          tag != "br", tag != "script", tag != "style" else { return nil }
                    nodes.append(contentsOf: element.getChildNodes())
                }
            }
            if length > 0 { kept.append(cell) }
        }
        return (2...4).contains(kept.count) ? kept : nil
    }

    static func listMarker(_ text: String) -> (number: Int?, length: Int)? {
        if let first = text.utf8.first, first < 128 {
            switch first {
            case 40, 42, 45, 48...57, 97...122: break
            default: return nil
            }
        }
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

    static func startsWithMarker(_ text: String) -> Bool {
        guard let marker = listMarker(text) else { return false }
        return text.unicodeScalars.dropFirst(marker.length).first == " "
    }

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

    private static func lines(_ runs: [MailTextRun]) -> [[MailTextRun]] {
        var out: [[MailTextRun]] = [[]]
        for run in runs { if run.text == "\n" { out.append([]) } else { out[out.count - 1].append(run) } }
        return out.filter { !$0.isEmpty }
    }

    private static func item(_ runs: [MailTextRun]) -> MailTextBlock? {
        let text = plainText(runs)
        guard let marker = listMarker(text) else { return nil }
        let rest = text.unicodeScalars.dropFirst(marker.length)
        guard rest.first == " ", rest.contains(where: { !CharacterSet.whitespaces.contains($0) }) else { return nil }
        return MailTextBlock(kind: .item(ordered: marker.number != nil, depth: 0, number: marker.number), runs: dropping(marker.length, from: runs))
    }

    static func listsFromLines(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out: [MailTextBlock] = []
        out.reserveCapacity(blocks.count)
        var i = 0
        while i < blocks.count {
            let block = blocks[i]
            guard case .paragraph = block.kind else { out.append(block); i += 1; continue }
            let text = plainText(block.runs).trimmingCharacters(in: .whitespaces)
            let marker = listMarker(text)
            if let marker, marker.length == text.unicodeScalars.count, i + 1 < blocks.count,
               case .paragraph = blocks[i + 1].kind, !plainText(blocks[i + 1].runs).isEmpty {
                out.append(MailTextBlock(kind: .item(ordered: marker.number != nil, depth: 0, number: marker.number), runs: blocks[i + 1].runs))
                i += 2
                continue
            }
            if marker != nil || block.runs.contains(where: { $0.text == "\n" }) {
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
            }
            out.append(block)
            i += 1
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

    static func picturesWithoutRepeatedLinks(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out = blocks
        for index in out.indices {
            guard case .picture(var picture) = out[index].kind, let link = picture.link, !picture.alt.isEmpty else { continue }
            let neighbours = [index - 1, index + 1].filter { out.indices.contains($0) }
            let alt = picture.alt.lowercased()
            func same(_ other: URL) -> Bool {
                other == link || (other.host != nil && other.host == link.host && other.decodedPathWithoutTrailingSlashes.count > 1 && other.decodedPathWithoutTrailingSlashes == link.decodedPathWithoutTrailingSlashes)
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

    private static func startsNumericValue(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        if first.isASCII && first.isNumber { return true }
        if "+-$€£~<>".contains(first) {
            return text.dropFirst().contains { $0.isASCII && $0.isNumber }
        }
        return false
    }

    static func compactLinkedMetricCards(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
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

    private static func proseWithNearbyLinks(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out = blocks
        for index in blocks.indices where blocks[index].kind == .paragraph {
            for runIndex in blocks[index].runs.indices {
                let run = blocks[index].runs[runIndex]
                guard let link = run.link else { continue }
                let length = run.text.utf8.count
                let wholeParagraph = blocks[index].runs.count == 1
                let host = link.host?.lowercased()
                func hasLabel(_ block: MailTextBlock, maxLength: Int = 50, requireBold: Bool = false) -> Bool {
                    switch block.kind {
                    case .paragraph, .heading: break
                    default: return false
                    }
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
                    let previous = out[index - 1]
                    let exactNearby = wholeParagraph && !run.style.contains(.bold) && length >= 4
                        && out[max(0, index - 3)..<index].reversed().prefix { $0.kind != .rule }.contains { candidate in
                            candidate.runs.count == 1 && candidate.runs[0].link == link
                                && hasLabel(candidate, maxLength: 60, requireBold: false)
                        }
                    if exactNearby {
                        hasAlternative = true
                    } else if length >= 24 {
                        let trackedSubtitleMatch = run.style.contains(.italic)
                        hasAlternative = wholeParagraph && previous.runs.count == 1
                            && trackedSubtitleMatch
                            && hasLabel(previous, maxLength: 50, requireBold: true)
                    } else {
                        hasAlternative = false
                    }
                } else { hasAlternative = false }
                if hasAlternative { out[index].runs[runIndex].link = nil }
            }
        }
        return out
    }

    private static let finePrintNeedles: [StaticString] = ["unsubscribe", "manage preferences", "manage your preferences", "email preferences", "update your preferences",
        "update preferences", "privacy policy", "all rights reserved", "\u{00A9}", "you are receiving", "you're receiving", "you received this", "you are subscribed",
        "you're subscribed", "opt out", "opt-out", "this email was sent", "this message was sent", "view in browser", "view this email", "terms of service"]

    private static let finePrintByInitial: [[[UInt8]]] = {
        var table = Array(repeating: [[UInt8]](), count: 256)
        for phrase in finePrintNeedles {
            let bytes = phrase.withUTF8Buffer { Array($0) }
            table[Int(bytes[0])].append(bytes)
        }
        return table
    }()

    private static func isFinePrint(_ block: MailTextBlock) -> Bool {
        var length = 0
        for run in block.runs { length += run.text.utf8.count }
        guard length <= 600 else { return false }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(length)
        for run in block.runs { bytes.append(contentsOf: run.text.utf8) }
        for index in bytes.indices where (65...90).contains(bytes[index]) { bytes[index] += 32 }
        for index in bytes.indices {
            let candidates = finePrintByInitial[Int(bytes[index])]
            if candidates.contains(where: { bytes[index...].starts(with: $0) }) { return true }
        }
        return false
    }

    private static func markingFinePrint(_ blocks: [MailTextBlock], counts: inout PictureCounts) -> [MailTextBlock] {
        guard blocks.count >= 3 else { return blocks }
        let earliest = max(1, blocks.count / 2)
        var start: Int?
        for index in earliest..<blocks.count {
            if case .paragraph = blocks[index].kind, isFinePrint(blocks[index]) { start = index; break }
        }
        guard var first = start else { return blocks }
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
        while first > earliest, case .paragraph = blocks[first - 1].kind, blocks[first - 1].runs.reduce(0, { $0 + $1.text.utf8.count }) <= 80,
              blocks[first - 1].runs.allSatisfy({ $0.link == nil }) { first -= 1 }
        var out = blocks
        for index in first..<out.count {
            switch out[index].kind {
            case .paragraph, .heading: out[index].kind = .fineprint
            default: break
            }
        }
        let before = out.count
        out = Array(out[..<first]) + out[first...].filter { if case .picture = $0.kind { return false }; return true }
        counts.fineprint += before - out.count
        counts.kept -= before - out.count
        return out
    }

    private static func trimmedRuns(_ runs: [MailTextRun]) -> [MailTextRun] {
        var cleaned: [MailTextRun] = []
        cleaned.reserveCapacity(runs.count)
        var atStart = true
        for var run in runs {
            if run.text == "\n" {
                while let last = cleaned.last, last.text == " " || last.text == cellSeparator || last.text == " · " { cleaned.removeLast() }
                if !atStart { cleaned.append(run) }
                atStart = true
                continue
            }
            if run.text == cellSeparator {
                while let last = cleaned.last, last.text == " " { cleaned.removeLast() }
                if var last = cleaned.last, last.text.hasSuffix(" ") {
                    while last.text.hasSuffix(" ") { last.text.removeLast() }
                    if last.text.isEmpty { cleaned.removeLast() } else { cleaned[cleaned.count - 1] = last }
                }
                if atStart || cleaned.last?.text.hasSuffix(cellSeparator) == true { continue }
                cleaned.append(run)
                continue
            }
            if atStart {
                if run.text.hasPrefix(" ") { run.text = String(run.text.drop(while: { $0 == " " })) }
            } else if run.text.hasPrefix(" "), let last = cleaned.last,
                      last.text.hasSuffix(" ") || last.text.hasSuffix("\n") || last.text.hasSuffix(cellSeparator) {
                run.text = String(run.text.drop(while: { $0 == " " }))
            }
            if run.text.isEmpty { continue }
            atStart = false
            cleaned.append(run)
        }
        while let last = cleaned.last, last.text.allSatisfy(\.isWhitespace) || last.text == " · " { cleaned.removeLast() }
        if var last = cleaned.last, last.text.last?.isWhitespace == true {
            while last.text.last?.isWhitespace == true { last.text.removeLast() }
            cleaned[cleaned.count - 1] = last
        }
        return cleaned.contains(where: { !$0.text.isEmpty }) ? cleaned : []
    }

    #if canImport(libxml2)
    private struct ParagraphReader {
        var blocks: [MailTextBlock] = []
        var runs: [MailTextRun] = []
        var nodes = 0
        var lastLink: (text: String, url: URL)?

        static func read(_ html: String) -> [MailTextBlock]? {
            guard html.utf8.count > 64 * 1024 else { return nil }
            var input = html
            let document = input.withUTF8 { bytes -> xmlDocPtr? in
                guard let start = bytes.baseAddress, memchr(start, 38, bytes.count) == nil else { return nil }
                for i in 1..<bytes.count {
                    switch bytes[i] {
                    case 33, 63:
                        if bytes[i - 1] == 60 { return nil }
                    case 62 where bytes[i - 1] == 47: return nil
                    default: break
                    }
                }
                let options = XML_PARSE_NONET.rawValue | XML_PARSE_NOERROR.rawValue | XML_PARSE_NOWARNING.rawValue
                return xmlReadMemory(UnsafeRawPointer(start).assumingMemoryBound(to: CChar.self),
                                     Int32(bytes.count), nil, "UTF-8", Int32(options))
            }
            guard let document else { return nil }
            defer { xmlFreeDoc(document) }
            guard let root = xmlDocGetRootElement(document) else { return nil }
            if String(cString: root.pointee.name) == "html", root.pointee.properties == nil,
               root.pointee.ns == nil, root.pointee.nsDef == nil, let body = root.pointee.children,
               body.pointee.type == XML_ELEMENT_NODE, body.pointee.next == nil,
               body.pointee.properties == nil, body.pointee.ns == nil, body.pointee.nsDef == nil,
               String(cString: body.pointee.name) == "body" {
                var count = 0
                var starts: [xmlNodePtr] = []
                var node = body.pointee.children
                let chunk = 128
                while let current = node {
                    if count.isMultiple(of: chunk) { starts.append(current) }
                    count += 1
                    guard count < maximumNodes - 5 else { return nil }
                    node = current.pointee.next
                }
                if starts.count >= 4 {
                    let groups = min(4, starts.count)
                    final class Result {
                        var reader: ParagraphReader?
                    }
                    let results = (0..<groups).map { _ in Result() }
                    DispatchQueue.concurrentPerform(iterations: groups) { group in
                        let start = starts.count * group / groups
                        let end = starts.count * (group + 1) / groups
                        let stop = end == starts.count ? nil : starts[end]
                        var reader = Self()
                        var cursor: xmlNodePtr? = starts[start]
                        while let current = cursor, current != stop {
                            guard reader.visit(current, parent: "body", style: [], link: nil, depth: 2) else { return }
                            cursor = current.pointee.next
                        }
                        results[group].reader = reader
                    }
                    var total = 2
                    var merged: [MailTextBlock] = []
                    merged.reserveCapacity(count)
                    for result in results {
                        guard let part = result.reader else { return nil }
                        total += part.nodes
                        guard total < maximumNodes - 3 else { return nil }
                        merged.append(contentsOf: part.blocks)
                    }
                    return merged.isEmpty ? nil : merged
                }
            }
            var reader = Self()
            guard reader.visit(root, parent: nil, style: [], link: nil, depth: 0), !reader.blocks.isEmpty else { return nil }
            return reader.blocks
        }

        mutating func visit(_ node: xmlNodePtr, parent: String?, style: MailTextStyle, link: URL?, depth: Int) -> Bool {
            nodes += 1
            guard nodes < maximumNodes - 3, depth < maximumDepth - 2 else { return false }
            let element = node.pointee
            if element.type == XML_TEXT_NODE {
                guard let content = element.content else { return true }
                var value = MailHTMLPreparer.collapse(String(cString: content))
                if parent == "body" || parent == "html" {
                    return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                if link != nil, value.hasPrefix("http") || value.hasPrefix(" http") {
                    value = MailHTMLPreparer.displayAddress(value.trimmingCharacters(in: .whitespaces))
                }
                guard !value.isEmpty else { return true }
                let effectiveLink = value == " " ? nil : link
                if let last = runs.last, last.style == style, last.link == effectiveLink {
                    runs[runs.count - 1].text += value
                } else {
                    runs.append(.init(text: value, style: style, link: effectiveLink))
                }
                return true
            }
            guard element.type == XML_ELEMENT_NODE, element.ns == nil, element.nsDef == nil else { return false }
            let tag = String(cString: element.name)
            var nextStyle = style
            var nextLink = link
            if tag != "a", element.properties != nil { return false }
            switch tag {
            case "html": guard parent == nil else { return false }
            case "body": guard parent == nil || parent == "html" else { return false }
            case "p": guard parent == nil || parent == "body" else { return false }
            case "strong", "b", "i", "em", "span", "a":
                guard parent != nil, parent != "html", parent != "body" else { return false }
                if tag == "strong" || tag == "b" { nextStyle.insert(.bold) }
                if tag == "i" || tag == "em" { nextStyle.insert(.italic) }
                if tag == "a" {
                    guard link == nil, let attribute = element.properties?.pointee,
                          attribute.next == nil, attribute.ns == nil, String(cString: attribute.name) == "href",
                          let text = attribute.children?.pointee, text.type == XML_TEXT_NODE,
                          text.next == nil, let content = text.content else { return false }
                    let raw = String(cString: content)
                    if let lastLink, raw.utf8.elementsEqual(lastLink.text.utf8) {
                        nextLink = lastLink.url
                    } else {
                        guard !raw.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
                              let url = URL(string: raw), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
                        else { return false }
                        lastLink = (raw, url)
                        nextLink = url
                    }
                }
            default: return false
            }
            var child = element.children
            while let current = child {
                guard visit(current, parent: tag, style: nextStyle, link: nextLink, depth: depth + 1) else { return false }
                child = current.pointee.next
            }
            if tag == "p" {
                let clean = MailHTMLPreparer.trimmedRuns(runs)
                if !clean.isEmpty { blocks.append(.init(kind: .paragraph, runs: clean)) }
                runs.removeAll(keepingCapacity: true)
            }
            return true
        }
    }

    #endif

    private static func nativeText(_ root: Element, needs: DocNeeds,
                                   preserveBlankLines: Bool = false) throws -> (MailText, PictureCounts, Bool) {
        var blocks: [MailTextBlock] = [], runs: [MailTextRun] = []
        var kind = MailTextBlock.Kind.paragraph
        var hasVisible = false
        var lists: [(ordered: Bool, count: Int)] = []
        var outlookQuote = false
        var emittedRecords: Set<ObjectIdentifier> = []
        var readingColumnLabel = false
        var pendingItem: MailTextBlock.Kind?
        var counts = PictureCounts()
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
                if rest.isEmpty { return (runs, true) }
                if rest.first == " " { return (dropping(marker.length, from: runs), false) }
            }
            return (runs, false)
        }

        func flush() {
            defer { runs.removeAll(keepingCapacity: true); hasVisible = false }
            guard hasVisible else { return }
            var cleaned = trimmedRuns(runs)
            guard !cleaned.isEmpty else { return }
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

        struct SectionRule {
            let start: Int
            let top: Bool
            let bottom: Bool
        }

        enum Step {
            case enter(Node, MailTextStyle, URL?, Int, Bool, Int)
            case finish(String, MailTextBlock.Kind, SectionRule?, Bool)
            case restore(Bool, Bool?)
        }

        func walk(_ node: Node, style: MailTextStyle, link: URL?, quote: Int, pre: Bool, depth: Int) throws {
            var steps: [Step] = [.enter(node, style, link, quote, pre, depth)]
            while let step = steps.popLast() {
                switch step {
                case let .enter(node, style, link, quote, pre, depth):
                    try enter(node, style: style, link: link, quote: quote, pre: pre, depth: depth, steps: &steps)
                case let .restore(signature, paragraphBreak):
                    if signature { signatureDepth -= 1 }
                    if let paragraphBreak {
                        paragraphDepth -= 1
                        paragraphHadBreak = paragraphBreak
                    }
                case let .finish(tag, previous, section, isBlock):
                    if isBlock {
                        flush()
                        kind = previous
                        if tag == "li" { pendingItem = nil }
                        if tag == "ul" || tag == "ol" { _ = lists.popLast() }
                    } else if section != nil {
                        flush()
                    }
                    if let section {
                        let emitted = blocks.count - section.start
                        if section.top, emitted >= 2, section.start > 0, blocks[section.start - 1].kind != .rule {
                            blocks.insert(MailTextBlock(kind: .rule, runs: []), at: section.start)
                        }
                        if section.bottom, emitted >= 3, blocks.last?.kind != .rule {
                            blocks.append(MailTextBlock(kind: .rule, runs: []))
                        }
                    }
                }
            }
        }

        func promotedLeafHeadingLevel(_ element: Element, tag: String, traits: Look) -> Int? {
            guard (tag == "div" || tag == "p" || tag == "td"),
                  traits.contains(.boldWeight),
                  traits.contains(.largeHeading) || traits.contains(.mediumHeading) else { return nil }
            var text = ""
            var stack: [Node] = element.getChildNodes().reversed()
            var count = 0
            while let node = stack.popLast() {
                count += 1
                guard count <= 32 else { return nil }
                if let textNode = node as? TextNode {
                    text += textNode.getWholeText()
                    if text.utf8.count > 160 { return nil }
                } else if let child = node as? Element {
                    let childTag = child.tagNameNormal()
                    if blockTags.contains(childTag) || childTag == "td" || childTag == "th" || childTag == "a" || childTag == "img" {
                        return nil
                    }
                    stack.append(contentsOf: child.getChildNodes().reversed())
                }
            }
            let collapsed = collapse(text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard (3...120).contains(collapsed.utf8.count),
                  collapsed.contains(where: \.isLetter),
                  !startsNumericValue(collapsed) else { return nil }
            return traits.contains(.largeHeading) ? 2 : 3
        }

        func enter(_ node: Node, style: MailTextStyle, link: URL?, quote: Int, pre: Bool,
                   depth: Int, steps: inout [Step]) throws {
            if let text = node as? TextNode {
                if pre {
                    let value = stripInvisible(text.getWholeText())
                    if !value.isEmpty { append(value, style: style, link: link) }
                } else {
                    var value = collapse(text.getWholeText(), keepingFixedSpaces: preserveBlankLines)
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
            if tag == "td", !pre, quote == 0, !outlookQuote, isSquareMonogram(element, traits: traits) {
                return
            }
            let startsReplyQuote = traits.contains(.outlookReply)
                || (!outlookQuote && quote == 0 && (!blocks.isEmpty || hasVisible) && isInlineReplyDividerElement(element, tag: tag))
            let sectionTags = tag == "td" || tag == "div" || tag == "table" || tag == "section" || tag == "article"
            let hasTopRule = traits.contains(.topRule)
            let hasBottomRule = traits.contains(.bottomRule) || traits.contains(.boxRule)
            let sectionRule: SectionRule?
            if sectionTags, (hasTopRule || hasBottomRule), !inCell, !pre, quote == 0, !outlookQuote, !startsReplyQuote {
                if hasTopRule { flush() }
                sectionRule = SectionRule(start: blocks.count, top: hasTopRule, bottom: hasBottomRule)
            } else {
                sectionRule = nil
            }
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
               let grid = wrapperRowGrid(element, needs: needs),
               let found = try renderTable(rows: grid.rows, columns: grid.columns, depth: depth) {
                flush()
                for consumed in grid.consumed { emittedRecords.insert(ObjectIdentifier(consumed)) }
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
            let enteredParagraph = preserveBlankLines && tag == "p" && quote == 0 && !outlookQuote && !startsReplyQuote && !inCell && lists.isEmpty
            let previousParagraphHadBreak = paragraphHadBreak
            if enteredParagraph {
                flush()
                if !blocks.isEmpty {
                    recordBlock(MailTextBlock(kind: .paragraph, runs: []))
                }
                paragraphDepth += 1
                paragraphHadBreak = false
            }
            var quote = quote
            let isAttribution = traits.contains(.quoteHeader)
            let enteredSignature = traits.contains(.signature)
            if enteredSignature { signatureDepth += 1 }
            if enteredSignature || enteredParagraph {
                steps.append(.restore(enteredSignature, enteredParagraph ? previousParagraphHadBreak : nil))
            }
            if startsReplyQuote { outlookQuote = true }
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
            let sideBySide = traits.contains(.sideBySide)
            let isPillSpan = tag == "span" && traits.contains(.pill) && link == nil
            let isBlock = blockTags.contains(tag) || (traits.contains(.block) && !sideBySide && !traits.contains(.inlineBlock))
            if sideBySide, hasVisible {
                append(cellSeparator, style: [], link: nil)
            } else if isPillSpan, hasVisible {
                while let last = runs.last, last.text == " " { runs.removeLast() }
                if var last = runs.last, last.text.hasSuffix(" ") {
                    while last.text.hasSuffix(" ") { last.text.removeLast() }
                    if last.text.isEmpty { runs.removeLast() } else { runs[runs.count - 1] = last }
                }
                if runs.last?.text.hasSuffix(cellSeparator) != true && runs.last?.text.hasSuffix(" · ") != true {
                    append(" · ", style: [], link: nil)
                }
            } else if tag == "a", traits.contains(.inlineBlock), hasVisible,
                      let lastChar = runs.last?.text.last,
                      !lastChar.isWhitespace && lastChar != "·" && lastChar != "|" {
                append(" ", style: [], link: nil)
            }
            if isBlock {
                flush()
                if tag == "blockquote" { quote += 1 }
                else if isAttribution { quote = max(quote, 1) }
            } else if isAttribution { quote = max(quote, 1) }
            let inQuote = quote > 0 || outlookQuote
            let quotedKind = MailTextBlock.Kind.quote(depth: min(5, max(1, quote)))
            let promotedHeading = (!inQuote && !inCell && !pre && lists.isEmpty && !startsReplyQuote)
                ? promotedLeafHeadingLevel(element, tag: tag, traits: traits) : nil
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
                else if let level = promotedHeading {
                    kind = .heading(level: level)
                }
                else if tag == "ul" || tag == "ol" {
                    var start = 0
                    if tag == "ol", let s = try? element.attr("start"), let n = Int(s) { start = n - 1 }
                    lists.append((tag == "ol", start))
                    kind = inQuote ? quotedKind : .paragraph
                }
                else { kind = inQuote ? quotedKind : .paragraph }
            } else if let level = promotedHeading {
                flush()
                kind = .heading(level: level)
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
            if traits.contains(.boldWeight) { nextStyle.insert(.bold) }
            else if traits.contains(.normalWeight) { nextStyle.remove(.bold) }
            if tag == "h1" || tag == "h2" || tag == "h3" || tag == "h4" || tag == "h5" || tag == "h6" || promotedHeading != nil {
                nextStyle = inQuote ? style.union(.bold) : style
            }
            var nextLink = link
            if tag == "a" {
                nextLink = safeHref(try element.attr("href"))
            }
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
            if tag == "td" || tag == "th", hasVisible {
                while let last = runs.last, last.text == " " { runs.removeLast() }
                if runs.last?.text.hasSuffix(cellSeparator) != true {
                    append(cellSeparator, style: [], link: nil)
                }
            }
            let restoresBlock = isBlock || promotedHeading != nil
            if restoresBlock || sectionRule != nil {
                steps.append(.finish(tag, previous, sectionRule, restoresBlock))
            }
            for child in element.getChildNodes().reversed() {
                steps.append(.enter(child, nextStyle, nextLink, quote, pre || tag == "pre", depth + 1))
            }
        }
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

        func cellRuns(_ cell: Element, depth: Int, style: MailTextStyle = [], link: URL? = nil,
                      columnLabel: Bool = false) throws -> [MailTextRun] {
            var out: [MailTextRun] = []
            for block in try blocksInCell(cell, depth: depth, style: style, link: link, flat: true, columnLabel: columnLabel) {
                if !out.isEmpty { out.append(MailTextRun(text: "\n", link: nil)) }
                out.append(contentsOf: block.runs)
            }
            return out
        }

        func table(_ element: Element, depth: Int) throws -> [MailTextBlock]? {
            guard let shape = tableShape(element, needs: needs) else { return nil }
            return try renderTable(rows: shape.rows, columns: shape.columns, depth: depth)
        }

        func renderTable(rows rawRows: [[TableCell]], columns: Int, depth: Int) throws -> [MailTextBlock]? {
            var grid: [[MailTable.Cell]] = []
            for row in rawRows {
                var cells: [MailTable.Cell] = []
                for cell in row {
                    let runs = try cellRuns(cell.element, depth: depth)
                    cells.append(MailTable.Cell(runs: runs, header: cell.header))
                    for _ in 1..<max(1, cell.span) { cells.append(MailTable.Cell(runs: [], header: cell.header)) }
                }
                while cells.count < columns { cells.append(MailTable.Cell(runs: [])) }
                grid.append(Array(cells.prefix(columns)))
            }
            let words = grid.map { row in row.map { MailHTMLPreparer.plainText($0.runs).trimmingCharacters(in: .whitespaces) } }
            let used = (0..<columns).filter { column in words.contains { !$0[column].isEmpty } }
            let kept = grid.indices.filter { row in used.contains { !words[row][$0].isEmpty } }
            guard used.count >= 2, !kept.isEmpty else { return nil }
            grid = kept.map { row in used.map { grid[row][$0] } }
            let shown = kept.map { row in used.map { words[row][$0] } }
            if used.count == 2, grid.count >= 2, shown.allSatisfy({ listMarker($0[0])?.length == $0[0].unicodeScalars.count && !$0[1].isEmpty }) {
                return zip(grid, shown).map { row, text in
                    let number = listMarker(text[0])?.number
                    return MailTextBlock(kind: .item(ordered: number != nil, depth: 0, number: number), runs: row[1].runs)
                }
            }
            if !grid[0].contains(where: \.header), grid.count >= 2 {
                func cellIsBold(_ cell: MailTable.Cell) -> Bool {
                    let visible = cell.runs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    return !visible.isEmpty && visible.allSatisfy { $0.style.contains(.bold) }
                }
                let firstRowBold = grid[0].enumerated().allSatisfy { index, cell in
                    shown[0][index].isEmpty || cellIsBold(cell)
                }
                if firstRowBold {
                    let shouldMarkHeader: Bool
                    if grid.count >= 3 {
                        let nonBoldRest = grid.dropFirst().flatMap { $0 }.filter { cell in
                            let visible = cell.runs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                            return !visible.isEmpty && !visible.allSatisfy { $0.style.contains(.bold) }
                        }.count
                        let totalRest = grid.dropFirst().flatMap { $0 }.filter { cell in
                            cell.runs.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        }.count
                        shouldMarkHeader = totalRest > 0 && nonBoldRest * 2 >= totalRest
                    } else {
                        let labelsAreText = shown[0].allSatisfy { !$0.isEmpty && !startsNumericValue($0) }
                        let valuesHaveDigits = shown[1].allSatisfy { $0.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) }
                        shouldMarkHeader = labelsAreText && valuesHaveDigits
                    }
                    if shouldMarkHeader {
                        for index in grid[0].indices { grid[0][index].header = true }
                    }
                }
            }
            if used.count >= 4, grid.count >= 2,
               grid[0].allSatisfy(\.header), shown[0].allSatisfy({ !$0.isEmpty }),
               grid.dropFirst().allSatisfy({ $0.allSatisfy { !$0.header } }),
               shown[1].allSatisfy({ !$0.isEmpty }),
               kept.prefix(2).allSatisfy({ rawRows[$0].allSatisfy { $0.span == 1 } }),
               shown.dropFirst(2).allSatisfy({ !$0[0].isEmpty && $0.dropFirst().allSatisfy(\.isEmpty) }) {
                let isCompactKPI = grid.count == 2
                    && shown[1].allSatisfy { $0.utf8.count <= 48 && $0.utf8.contains(where: { $0 >= 48 && $0 <= 57 }) }
                if isCompactKPI {
                    return zip(grid[0], grid[1]).map { label, value in
                        let bold = label.runs.map { run in
                            MailTextRun(text: run.text, style: run.style.union(.bold), link: run.link)
                        }
                        var merged = bold + [MailTextRun(text: cellSeparator, link: nil)]
                        for run in value.runs {
                            if run.text == "\n" {
                                merged.append(MailTextRun(text: "\u{2003}", link: nil))
                            } else {
                                merged.append(run)
                            }
                        }
                        return MailTextBlock(kind: .item(ordered: false, depth: 0, number: nil), runs: merged)
                    }
                }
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
        let (text, pictures) = finishNative(blocks, counts: counts)
        return (text, pictures, seenQuote && !nonSignatureAfterLastQuote)
    }

    private static func cleanRules(_ blocks: [MailTextBlock]) -> [MailTextBlock] {
        var out: [MailTextBlock] = []
        out.reserveCapacity(blocks.count)
        var seenSubstantive = false
        for block in blocks {
            if case .rule = block.kind {
                guard seenSubstantive, out.last?.kind != .rule else { continue }
                out.append(block)
            } else {
                if case .picture = block.kind {
                } else {
                    seenSubstantive = true
                }
                out.append(block)
            }
        }
        while out.last?.kind == .rule { out.removeLast() }
        return out
    }

    private static func finishNative(_ blocks: [MailTextBlock], counts initial: PictureCounts) -> (MailText, PictureCounts) {
        var counts = initial
        let joined = attributionsJoinedToTheirQuotes(blocks)
        let listed = listsFromLines(joined)
        let marked = markingFinePrint(picturesWithoutRepeatedLinks(listed), counts: &counts)
        let compacted = compactLinkedMetricCards(marked)
        let cleaned = cleanRules(proseWithNearbyLinks(compacted))
        return (MailText(blocks: cleaned), counts)
    }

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
