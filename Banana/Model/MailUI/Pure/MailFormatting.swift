#if !BANANA_PUBLIC
import SwiftUI

enum MailParagraphKind: Equatable, Sendable {
    case bullet, number, quote

    init(_ kind: MailRichText.Mark.Kind) {
        switch kind {
        case .bullet: self = .bullet
        case .number: self = .number
        case .quote: self = .quote
        }
    }
}

struct MailFormatState: Equatable {
    var bold = false
    var italic = false
    var underline = false
    var link: URL?
    var paragraph: MailParagraphKind?
    var hasSelection = false
    var canIndent = false
    var canOutdent = false
}

enum MailLinkStatus: Equatable, Sendable {
    case responded, missing, restricted, redirected, unknown

    init(code: Int) {
        switch code {
        case 200...299: self = .responded
        case 404, 410: self = .missing
        case 401, 403: self = .restricted
        case 301, 302, 303, 307, 308: self = .redirected
        default: self = .unknown
        }
    }

    var title: String {
        switch self {
        case .responded: "Site responded"
        case .missing: "Page not found"
        case .restricted: "Access restricted"
        case .redirected: "Redirected. Destination unchecked."
        case .unknown: "Couldn’t verify link"
        }
    }
}

enum MailFormatting {

    enum Trait: Sendable, CaseIterable {
        case bold, italic, underline

        var chordKey: Character {
            switch self {
            case .bold: "b"
            case .italic: "i"
            case .underline: "u"
            }
        }
    }

    static func state(of text: AttributedString, in selection: AttributedTextSelection,
                      fonts: Font.Context = MailRichText.fonts) -> MailFormatState {
        var state = MailFormatState()
        switch selection.indices(in: text) {
        case .insertionPoint(let point):
            apply(selection.typingAttributes(in: text), to: &state, fonts: fonts)
            state.link = point < text.endIndex ? text[point..<text.characters.index(after: point)].link : text.runs.last?.link
        case .ranges(let ranges):
            state.hasSelection = ranges.ranges.contains { !$0.isEmpty }
            var bold = true, italic = true, underline = true
            var link: URL?
            var linkAll = true
            var seen = false
            for container in selection.attributes(in: text) {
                seen = true
                var one = MailFormatState()
                apply(container, to: &one, fonts: fonts)
                bold = bold && one.bold
                italic = italic && one.italic
                underline = underline && one.underline
                if let found = one.link {
                    if let link, link != found { linkAll = false }
                    link = link ?? found
                } else {
                    linkAll = false
                }
            }
            if seen {
                state.bold = bold
                state.italic = italic
                state.underline = underline
                state.link = linkAll ? link : nil
            } else {
                apply(selection.typingAttributes(in: text), to: &state, fonts: fonts)
            }
        }
        let touched = lines(of: text, selection: selection)
        if let mark = touched.first?.mark {
            state.paragraph = MailParagraphKind(mark.kind)
            if let items = listItems(touched, in: text) {
                state.canIndent = items.canIndent
                state.canOutdent = items.canOutdent
            }
        }
        return state
    }

    private static func apply(_ container: AttributeContainer, to state: inout MailFormatState, fonts: Font.Context) {
        if let font = container.font {
            let traits = font.resolve(in: fonts)
            state.bold = traits.isBold
            state.italic = traits.isItalic
        }
        state.underline = container.underlineStyle != nil
        state.link = container.link
    }

    static func toggle(_ trait: Trait, in text: inout AttributedString, selection: inout AttributedTextSelection,
                       fonts: Font.Context = MailRichText.fonts) {
        let now = state(of: text, in: selection, fonts: fonts)
        switch trait {
        case .bold:
            let on = !now.bold
            text.transformAttributes(in: &selection) { container in
                container.font = (container.font ?? MailRichText.editorFont).bold(on)
            }
        case .italic:
            let on = !now.italic
            text.transformAttributes(in: &selection) { container in
                container.font = (container.font ?? MailRichText.editorFont).italic(on)
            }
        case .underline:
            let on = !now.underline
            text.transformAttributes(in: &selection) { container in
                container.underlineStyle = on ? .single : nil
            }
        }
    }

    static func linkTarget(in text: AttributedString, selection: AttributedTextSelection) -> AttributedTextSelection {
        guard case .insertionPoint(let point) = selection.indices(in: text) else { return selection }
        for (url, range) in text.runs[\.link] where url != nil {
            if range.contains(point) || (point == text.endIndex && range.upperBound == point) {
                return AttributedTextSelection(range: range)
            }
        }
        return selection
    }

    static func clearFormatting(in text: inout AttributedString, selection: inout AttributedTextSelection) {
        guard case .ranges(let ranges) = selection.indices(in: text) else { return }
        text.transform(updating: &selection) { edited in
            for range in ranges.ranges.reversed() {
                edited[range].font = nil
                edited[range].underlineStyle = nil
                edited[range].inlinePresentationIntent = nil
                edited[range].foregroundColor = nil
                edited[range].backgroundColor = nil
                edited[range].strikethroughStyle = nil
            }
        }
    }

    static func pastePlain(_ value: String, in text: inout AttributedString, selection: inout AttributedTextSelection) {
        guard !value.isEmpty else { return }
        text.replaceSelection(&selection, with: AttributedString(value))
        text.transformAttributes(in: &selection) { $0 = AttributeContainer() }
    }

    static func applyLink(_ url: URL?, label: String, in text: inout AttributedString,
                          selection: inout AttributedTextSelection) {
        guard !hasSelectedText(text, selection) else {
            setLink(url, in: &text, selection: &selection)
            return
        }
        guard let url = MailBodyHTML.safeLink(url) else { return }
        let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
        var attributes = selection.typingAttributes(in: text)
        attributes.link = url
        let inserted = AttributedString(title.isEmpty ? url.absoluteString : title, attributes: attributes)
        text.replaceSelection(&selection, with: inserted)
        text.transformAttributes(in: &selection) { $0.link = nil }
    }

    static func setLink(_ url: URL?, in text: inout AttributedString, selection: inout AttributedTextSelection) {
        guard hasSelectedText(text, selection) else { return }
        if let url, MailBodyHTML.safeLink(url) == nil { return }
        guard case .ranges(let ranges) = selection.indices(in: text) else { return }
        text.transform(updating: &selection) { edited in
            for range in ranges.ranges.reversed() { edited[range].link = url }
        }
    }

    static func hasSelectedText(_ text: AttributedString, _ selection: AttributedTextSelection) -> Bool {
        if case .ranges(let ranges) = selection.indices(in: text) { return ranges.ranges.contains { !$0.isEmpty } }
        return false
    }

    static func selectedText(_ text: AttributedString, _ selection: AttributedTextSelection) -> String {
        guard case .ranges(let ranges) = selection.indices(in: text) else { return "" }
        return ranges.ranges.map { String(text[$0].characters) }.joined()
    }

    @discardableResult
    static func insertLink(_ url: URL, in text: inout AttributedString,
                           selection: inout AttributedTextSelection) -> Bool {
        guard let safe = MailBodyHTML.safeLink(url), ["http", "https"].contains(safe.scheme?.lowercased() ?? "") else { return false }
        if hasSelectedText(text, selection) {
            setLink(safe, in: &text, selection: &selection)
            return true
        }
        let point: AttributedString.Index
        switch selection.indices(in: text) {
        case .insertionPoint(let index): point = index
        case .ranges: point = text.endIndex
        }
        var target = AttributedTextSelection(insertionPoint: point)
        var attributes = selection.typingAttributes(in: text)
        attributes.link = nil
        var inserted = AttributedString()
        if let previous = text.characters[..<point].last, !previous.isWhitespace {
            inserted += AttributedString(" ", attributes: attributes)
        }
        var address = AttributedString(safe.absoluteString, attributes: attributes)
        address.link = safe
        inserted += address
        inserted += AttributedString(" ", attributes: attributes)
        text.replaceSelection(&target, with: inserted)
        selection = target
        return true
    }

    static func insertTimes(_ lines: String, in text: inout AttributedString,
                            selection: inout AttributedTextSelection) {
        guard !lines.isEmpty else { return }
        let point: AttributedString.Index
        switch selection.indices(in: text) {
        case .insertionPoint(let index): point = index
        case .ranges(let ranges): point = ranges.ranges.last?.upperBound ?? text.endIndex
        }
        var target = AttributedTextSelection(insertionPoint: point)
        var attributes = selection.typingAttributes(in: text)
        attributes.link = nil
        let prefix = point == text.startIndex || text.characters[..<point].last?.isNewline == true ? "" : "\n"
        let suffix = text.characters[point...].first?.isNewline == true ? "" : "\n"
        text.replaceSelection(&target, with: AttributedString(prefix + lines + suffix, attributes: attributes))
        selection = target
    }

    static func link(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let mail = text.lowercased().hasPrefix("mailto:")
        let bareEmail = !text.contains(where: { "/?#".contains($0) }) && MailAddressRules.isValid(text)
        if mail || bareEmail {
            if !mail { text = "mailto:" + text }
            guard let url = MailBodyHTML.safeLink(URL(string: text)),
                  let recipients = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path,
                  !recipients.isEmpty,
                  recipients.split(separator: ",", omittingEmptySubsequences: false)
                    .allSatisfy({ MailAddressRules.isValid(String($0)) }) else { return nil }
            return url
        }
        let explicit = text.lowercased().hasPrefix("https://") || text.lowercased().hasPrefix("http://")
        if !explicit { text = "https://" + text }
        guard !text.contains("\\"), let url = MailBodyHTML.safeLink(URL(string: text)),
              let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost,
              url.user() == nil, url.password() == nil,
              explicit || host.contains(".") || host.contains(":"),
              url.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        if !host.contains(":") {
            let name = host.hasSuffix(".") ? host.dropLast() : host[...]
            let labels = name.split(separator: ".", omittingEmptySubsequences: false)
            guard !name.isEmpty, name.utf8.count <= 253, labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            }) else { return nil }
        }
        return url
    }

    static func linkCheckRequest(for url: URL) -> URLRequest? {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host() != nil, url.user() == nil, url.password() == nil else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        return request
    }

    static func looksLikeAnAddress(_ words: String) -> Bool {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return false }
        return text.contains("://") || text.contains("@") || text.contains(".")
    }

    struct Line: Equatable {
        var start: Int
        var text: String
        let mark: MailRichText.Mark?

        init(start: Int, text: String) {
            self.start = start
            self.text = text
            mark = MailRichText.mark(of: text)
        }
    }

    static func lines(of text: AttributedString, selection: AttributedTextSelection) -> [Line] {
        let characters = Array(text.characters)
        let count = characters.count
        func offset(_ index: AttributedString.Index) -> Int { text.characters.distance(from: text.startIndex, to: index) }
        var first = 0, last = 0
        switch selection.indices(in: text) {
        case .insertionPoint(let index):
            first = offset(index); last = first
        case .ranges(let ranges):
            guard let low = ranges.ranges.first, let high = ranges.ranges.last else { return [] }
            first = offset(low.lowerBound); last = offset(high.upperBound)
            if last > first, last > 0, characters[last - 1] == "\n" { last -= 1 }
        }
        first = min(max(first, 0), count)
        last = min(max(last, first), count)
        var start = first
        while start > 0, characters[start - 1] != "\n" { start -= 1 }
        var lines: [Line] = []
        while true {
            var end = start
            while end < count, characters[end] != "\n" { end += 1 }
            lines.append(Line(start: start, text: String(characters[start..<end])))
            if end >= last || end >= count { break }
            start = end + 1
        }
        return lines
    }

    enum ListMove: Hashable, Sendable {
        case indent, outdent

        static func swipe(_ translation: CGSize) -> Self? {
            guard abs(translation.width) >= 32, abs(translation.width) >= 2 * abs(translation.height) else { return nil }
            return translation.width > 0 ? .indent : .outdent
        }
    }

    private struct ListItems {
        let rows: [Line]
        let canIndent: Bool
        let canOutdent: Bool
    }

    private static func listItems(_ touched: [Line], in text: AttributedString) -> ListItems? {
        guard let first = touched.first, let depth = first.mark?.listDepth,
              let last = touched.last, let tail = last.mark?.listDepth,
              touched.allSatisfy({ $0.mark?.listDepth != nil }) else { return nil }
        let chars = text.characters
        var rows = touched
        var nextOffset = last.start + last.text.count + 1
        var end = chars.index(chars.startIndex, offsetBy: nextOffset - 1)
        while end < chars.endIndex, tail < MailList.maxDepth {
            let start = chars.index(after: end)
            end = chars[start...].firstIndex(of: "\n") ?? chars.endIndex
            let line = Line(start: nextOffset, text: String(chars[start..<end]))
            guard let child = line.mark?.listDepth, child > tail else { break }
            rows.append(line)
            nextOffset += line.text.count + 1
        }
        let depths = rows.compactMap { $0.mark?.listDepth }
        let minimum = depths.min() ?? depth
        return ListItems(rows: rows, canIndent: !depths.contains(MailList.maxDepth), canOutdent: minimum > 0)
    }

    static func moveList(_ move: ListMove, in text: inout AttributedString,
                         selection: inout AttributedTextSelection) {
        let touched = lines(of: text, selection: selection)
        guard let items = listItems(touched, in: text),
              move == .indent ? items.canIndent : items.canOutdent else { return }
        let delta = move == .indent ? 1 : -1
        rewrite(items.rows, in: &text, selection: &selection) { _, line in
            guard let mark = line.mark else { return "" }
            let marker = line.text.prefix(mark.length).drop(while: { $0 == " " || $0 == "\t" })
            return MailList.prefix(mark.depth + delta) + marker
        }
        renumber(in: &text, selection: &selection)
    }

    private static func renumber(in text: inout AttributedString, selection: inout AttributedTextSelection) {
        guard let line = lines(of: text, selection: selection).first, line.mark?.listDepth != nil else { return }
        let chars = text.characters
        var offset = line.start
        var start = chars.index(chars.startIndex, offsetBy: offset)
        while start > chars.startIndex {
            let stop = chars.index(before: start)
            let from = chars[..<stop].lastIndex(of: "\n").map { chars.index(after: $0) } ?? chars.startIndex
            let previous = String(chars[from..<stop])
            guard MailRichText.mark(of: previous)?.listDepth != nil else { break }
            offset -= previous.count + 1
            start = from
        }
        var list = MailList()
        var changes: [(Line, String)] = []
        while start < chars.endIndex {
            let end = chars[start...].firstIndex(of: "\n") ?? chars.endIndex
            let row = Line(start: offset, text: String(chars[start..<end]))
            guard let mark = row.mark, let depth = mark.listDepth else { break }
            let ordered = mark.kind != .bullet
            let prefix = list.marker(ordered: ordered, depth: depth)
            if ordered, !row.text.hasPrefix(prefix) { changes.append((row, prefix)) }
            if end == chars.endIndex { break }
            start = chars.index(after: end)
            offset += row.text.count + 1
        }
        if !changes.isEmpty {
            rewrite(changes.map(\.0), in: &text, selection: &selection) { index, _ in changes[index].1 }
        }
    }

    private static func rewrite(_ rows: [Line], in text: inout AttributedString,
                                selection: inout AttributedTextSelection, prefix: (Int, Line) -> String) {
        var caret = collapsedCaret(in: text, selection)
        text.transform(updating: &selection) { edited in
            for (index, row) in rows.enumerated().reversed() {
                let count = row.mark?.length ?? 0
                let marker = prefix(index, row)
                let at = edited.index(edited.startIndex, offsetByCharacters: row.start)
                let end = edited.index(at, offsetByCharacters: count)
                edited.replaceSubrange(at..<end, with: AttributedString(marker))
                if let old = caret, old >= row.start {
                    caret = max(row.start + marker.count, old + marker.count - count)
                }
            }
        }
        if let caret {
            selection = AttributedTextSelection(insertionPoint: text.index(text.startIndex, offsetByCharacters: caret))
        }
    }

    static func toggle(_ kind: MailParagraphKind, in text: inout AttributedString,
                       selection: inout AttributedTextSelection) {
        let touched = lines(of: text, selection: selection)
        guard !touched.isEmpty else { return }
        let removing = touched.allSatisfy { $0.mark.map { MailParagraphKind($0.kind) } == kind }
        rewrite(touched, in: &text, selection: &selection) { index, line in
            guard !removing else { return "" }
            let depth = kind == .quote ? 0 : line.mark?.depth ?? 0
            return MailList.prefix(depth) + newMark(kind, number: index + 1)
        }
        if kind != .quote && !removing { renumber(in: &text, selection: &selection) }
    }

    private static func newMark(_ kind: MailParagraphKind, number: Int) -> String {
        switch kind {
        case .bullet: return MailRichText.bullet
        case .number: return "\(number). "
        case .quote: return "> "
        }
    }

    private static func collapsedCaret(in text: AttributedString, _ selection: AttributedTextSelection) -> Int? {
        guard case .insertionPoint(let index) = selection.indices(in: text) else { return nil }
        return text.characters.distance(from: text.startIndex, to: index)
    }

    @discardableResult
    static func continueAfterReturn(from old: AttributedString, text: inout AttributedString,
                                    selection: inout AttributedTextSelection) -> Bool {
        let before = Array(old.characters)
        let after = Array(text.characters)
        let inserted = after.count - before.count
        guard inserted >= 1 else { return false }
        var at = 0
        while at < before.count, before[at] == after[at] { at += 1 }
        if inserted == 1, at > 0, after[at - 1] == "\n", collapsedCaret(in: text, selection) == at {
            at -= 1
        }
        guard at < after.count, after[at] == "\n",
              Array(after[(at + inserted)...]) == Array(before[at...]) else { return false }
        guard !after[(at + 1)..<(at + inserted)].contains("\n") else { return false }
        let typedAfter = inserted - 1

        var start = at
        while start > 0, after[start - 1] != "\n" { start -= 1 }
        let line = String(after[start..<at])
        guard let mark = MailRichText.mark(of: line) else { return false }

        if line.count == mark.length {
            var prefix = ""
            if mark.depth > 0 {
                prefix = MailList.prefix(mark.depth - 1) + line.drop(while: { $0 == " " || $0 == "\t" })
                var cursor = start
                while cursor > 0 {
                    let stop = cursor - 1
                    cursor = stop
                    while cursor > 0, after[cursor - 1] != "\n" { cursor -= 1 }
                    let previous = String(after[cursor..<stop])
                    guard let parent = MailRichText.mark(of: previous), let depth = parent.listDepth else { break }
                    if depth < mark.depth {
                        if depth == mark.depth - 1 { prefix = String(previous.prefix(parent.length)) }
                        break
                    }
                }
            }
            text.transform(updating: &selection) { edited in
                let from = edited.index(edited.startIndex, offsetByCharacters: start)
                let end = edited.index(from, offsetByCharacters: mark.length + 1)
                edited.replaceSubrange(from..<end, with: AttributedString(prefix))
            }
            selection = AttributedTextSelection(
                insertionPoint: text.index(text.startIndex, offsetByCharacters: start + prefix.count + typedAfter))
            if !prefix.isEmpty { renumber(in: &text, selection: &selection) }
            return true
        }
        let next: String
        switch mark.kind {
        case .bullet: next = String(line.prefix(mark.length))
        case .number(let number): next = MailList.prefix(mark.depth) + "\(number + 1). "
        case .quote: next = String(line.prefix(mark.length))
        }
        text.transform(updating: &selection) { edited in
            edited.insert(AttributedString(next), at: edited.index(edited.startIndex, offsetByCharacters: at + 1))
        }
        selection = AttributedTextSelection(
            insertionPoint: text.index(text.startIndex, offsetByCharacters: at + 1 + next.count + typedAfter))
        if case .number = mark.kind, before[at...].contains("\n") {
            renumber(in: &text, selection: &selection)
        }
        return true
    }
}

#endif
