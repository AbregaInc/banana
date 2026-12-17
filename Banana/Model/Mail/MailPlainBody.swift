#if !BANANA_PUBLIC
import Foundation

enum MailPlainBody {
    static let narrowestWrap = 60
    static let widestWrap = 100

    private struct Line {
        var depth: Int
        var text: Substring
        var width: Int
        var isBlank: Bool { text.isEmpty }
        var opening: Substring { text.drop(while: { $0 == " " }) }
        var isIndented: Bool { text.first == " " }
    }

    private struct Logical {
        var text: String
        var marker: (written: String, number: Int?)?
        var asWritten: String { marker.map { $0.written + " " + text } ?? text }
    }

    static func blocks(_ value: String) -> [MailTextBlock] {
        let normalized = value.replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(line)
        let wraps = wrapColumns(lines)
        var blocks: [MailTextBlock] = []
        var start = 0
        while start < lines.count {
            guard !lines[start].isBlank else { start += 1; continue }
            var end = start + 1
            while end < lines.count, !lines[end].isBlank, lines[end].depth == lines[start].depth { end += 1 }
            blocks += chunk(lines[start..<end], wrap: wraps[lines[start].depth])
            start = end
        }
        return blocks.isEmpty ? [MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: "")])] : blocks
    }

    private static func line(_ raw: Substring) -> Line {
        var rest = raw
        var depth = 0
        while case let opening = rest.drop(while: { $0 == " " }), opening.first == ">" {
            depth += 1
            rest = opening.dropFirst()
        }
        if depth > 0, rest.first == " " { rest = rest.dropFirst() }
        var content = rest
        while let last = content.last, last.isWhitespace { content = content.dropLast() }
        return Line(depth: depth, text: content, width: raw.count - (rest.count - content.count))
    }

    private static func wrapColumns(_ lines: [Line]) -> [Int: Int] {
        var breaks: [Int: [(width: Int, word: Int)]] = [:]
        for index in lines.indices.dropLast() {
            let line = lines[index], next = lines[index + 1]
            guard line.width <= widestWrap, line.text.contains(" "), !next.isBlank, next.depth == line.depth,
                  listMarker(next.opening) == nil else { continue }
            breaks[line.depth, default: []].append((line.width, next.opening.prefix { !$0.isWhitespace }.count))
        }
        var wraps: [Int: Int] = [:]
        for (depth, found) in breaks {
            var best = (wrap: 0, support: 0)
            for wrap in narrowestWrap...widestWrap {
                let support = found.reduce(0) { $0 + ($1.width <= wrap && $1.width + 1 + $1.word > wrap ? 1 : 0) }
                if support > best.support { best = (wrap, support) }
            }
            if best.support > 0 { wraps[depth] = best.wrap }
        }
        return wraps
    }

    private static func chunk(_ lines: ArraySlice<Line>, wrap: Int?) -> [MailTextBlock] {
        let depth = lines.first?.depth ?? 0
        let aligned = lines.contains(where: isAligned)
        if depth == 0, aligned {
            return [MailTextBlock(kind: .preformatted, runs: [MailTextRun(text: lines.map { String($0.text) }.joined(separator: "\n"))])]
        }
        let wrap = aligned ? nil : wrap
        var logical: [Logical] = []
        var previous: Line?
        for line in lines {
            let marker = listMarker(line.opening)
            if let wrap, let previous, let last = logical.indices.last, marker == nil,
               continues(previous, with: line, wrap: wrap, inItem: logical[last].marker != nil) {
                logical[last].text += " " + line.opening
            } else if let marker {
                let written = String(line.opening.prefix(marker.length))
                logical.append(Logical(text: line.opening.dropFirst(marker.length).trimmingCharacters(in: .whitespaces),
                                       marker: (written, marker.number)))
            } else {
                logical.append(Logical(text: String(line.text)))
            }
            previous = line
        }
        guard depth == 0 else {
            return [MailTextBlock(kind: .quote(depth: depth), runs: [MailTextRun(text: logical.map(\.asWritten).joined(separator: "\n"))])]
        }
        let listed = logical.filter { $0.marker != nil }.count >= 2
        var blocks: [MailTextBlock] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: paragraph.joined(separator: "\n"))]))
            paragraph = []
        }
        for line in logical {
            if listed, let marker = line.marker {
                flush()
                blocks.append(MailTextBlock(kind: .item(ordered: marker.number != nil, depth: 0, number: marker.number),
                                            runs: [MailTextRun(text: line.text)]))
            } else {
                paragraph.append(line.asWritten)
            }
        }
        flush()
        return blocks
    }

    private static func continues(_ previous: Line, with next: Line, wrap: Int, inItem: Bool) -> Bool {
        guard previous.width <= wrap, previous.text.contains(where: { $0.isLetter || $0.isNumber }),
              next.opening.contains(where: { $0.isLetter || $0.isNumber }),
              !next.isIndented || inItem, !startsRecord(previous.opening), !startsRecord(next.opening),
              case let word = next.opening.prefix(while: { !$0.isWhitespace }),
              previous.opening.contains(" ") || word.first?.isLowercase == true && !word.contains("://") && !word.contains("@")
        else { return false }
        return previous.width + 1 + word.count > wrap
    }

    private static func listMarker(_ text: Substring) -> (number: Int?, length: Int)? {
        let candidate = String(text.prefix(8))
        guard MailHTMLPreparer.startsWithMarker(candidate), let marker = MailHTMLPreparer.listMarker(candidate),
              marker.number != nil || marker.length == 1 else { return nil }
        return marker
    }

    private static let headerFields: Set<String> = ["from", "to", "cc", "bcc", "date", "sent", "subject", "reply-to"]

    private static func startsRecord(_ text: Substring) -> Bool {
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        guard let label = words.first, label.count >= 2, label.count <= 25, label.last == ":",
              label.first?.isLetter == true, label.dropLast().allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return false }
        if headerFields.contains(label.dropLast().lowercased()) { return true }
        guard let value = words.dropFirst().first else { return true }
        return words.count <= 3 || value.contains("://") || value.contains("@")
            || value.first.map { $0.isNumber || "$€£¥<+(".contains($0) } == true
    }

    private static func isAligned(_ line: Line) -> Bool {
        let body = line.opening
        if body.contains("\t") { return true }
        if body.unicodeScalars.contains(where: { (0x2500...0x257F).contains($0.value) }) { return true }
        return body.contains("   ")
    }
}
#endif
