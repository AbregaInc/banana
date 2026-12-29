#if !BANANA_PUBLIC
import SwiftUI

enum MailRichText {

    static let bullet = "\u{2022} "

    #if os(macOS)
    static let editorStyle = Font.TextStyle.body
    #else
    static let editorStyle = Font.TextStyle.callout
    #endif
    static let editorFont = Font.system(editorStyle)

    static let fonts = EnvironmentValues().fontResolutionContext

    struct Mark: Equatable {
        enum Kind: Equatable {
            case bullet
            case number(Int)
            case quote(Int)
        }
        var kind: Kind
        var length: Int
        var depth = 0

        var listDepth: Int? {
            if case .quote = kind { return nil }
            return depth
        }
    }

    static func mark(of line: String) -> Mark? {
        var depth = 0
        var content = line[...]
        while depth < MailList.maxDepth {
            if content.hasPrefix(MailList.indent) { content = content.dropFirst(MailList.indent.count) }
            else if content.first == "\t" { content = content.dropFirst() }
            else { break }
            depth += 1
        }
        let indent = line.distance(from: line.startIndex, to: content.startIndex)
        guard let first = content.first else { return nil }
        let characters = Array(content)
        if (first == "\u{2022}" || first == "-"), characters.count >= 2, characters[1] == " " {
            return Mark(kind: .bullet, length: indent + 2, depth: depth)
        }
        if depth == 0, first == ">" {
            var index = 0
            var depth = 0
            while index < characters.count {
                if characters[index] == ">" {
                    depth += 1
                    index += 1
                } else if characters[index] == " ", index + 1 < characters.count, characters[index + 1] == ">" {
                    index += 1
                } else {
                    break
                }
            }
            if index < characters.count, characters[index] == " " { index += 1 }
            return Mark(kind: .quote(min(depth, MailBodyHTML.maxQuoteDepth)), length: index)
        }
        var digits = 0
        while digits < min(3, characters.count), let value = characters[digits].wholeNumberValue,
              characters[digits].isASCII, (0...9).contains(value) {
            digits += 1
        }
        if digits > 0, characters.count > digits + 1, characters[digits] == ".", characters[digits + 1] == " " {
            let number = Int(String(characters[0..<digits])) ?? 1
            return Mark(kind: .number(number), length: indent + digits + 2, depth: depth)
        }
        return nil
    }

    static func hasNoWords(_ text: AttributedString) -> Bool {
        let characters = text.characters
        var start = characters.startIndex
        while start < characters.endIndex {
            let rest = characters[start...]
            let prefix = rest.prefix(16).prefix(while: { !$0.isNewline })
            let skip = mark(of: String(prefix))?.length ?? 0
            var position = rest.index(start, offsetBy: skip)
            while position < characters.endIndex {
                let character = characters[position]
                if !character.isWhitespace && character != "\u{FFFC}" { return false }
                position = characters.index(after: position)
                if character.isNewline { break }
            }
            start = position
        }
        return true
    }

    static func text(_ attributed: AttributedString) -> MailText {
        guard !attributed.characters.isEmpty else { return MailText(blocks: []) }
        var lines: [[MailTextRun]] = [[]]
        for run in attributed.runs {
            let piece = String(attributed[run.range].characters)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{FFFC}", with: "")
            let style = style(of: run)
            let link = MailBodyHTML.safeLink(run.link)
            for (index, segment) in piece.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if index > 0 { lines.append([]) }
                if !segment.isEmpty {
                    lines[lines.count - 1].append(MailTextRun(text: String(segment), style: style, link: link))
                }
            }
        }
        return MailText(blocks: lines.map(block))
    }

    private static func style(of run: AttributedString.Runs.Run) -> MailTextStyle {
        var style: MailTextStyle = []
        if let font = run.font {
            let traits = font.resolve(in: fonts)
            if traits.isBold { style.insert(.bold) }
            if traits.isItalic { style.insert(.italic) }
        }
        if let intent = run.inlinePresentationIntent {
            if intent.contains(.stronglyEmphasized) { style.insert(.bold) }
            if intent.contains(.emphasized) { style.insert(.italic) }
        }
        if run.underlineStyle != nil { style.insert(.underline) }
        return style
    }

    private static func block(_ line: [MailTextRun]) -> MailTextBlock {
        let plain = line.map(\.text).joined()
        guard let mark = mark(of: plain) else {
            return MailTextBlock(kind: .paragraph, runs: merged(line))
        }
        let kind: MailTextBlock.Kind
        switch mark.kind {
        case .bullet: kind = .item(ordered: false, depth: mark.depth, number: nil)
        case .number(let number): kind = .item(ordered: true, depth: mark.depth, number: number)
        case .quote(let depth): kind = .quote(depth: depth)
        }
        return MailTextBlock(kind: kind, runs: merged(dropping(mark.length, from: line)))
    }

    private static func dropping(_ count: Int, from runs: [MailTextRun]) -> [MailTextRun] {
        var left = count
        var out: [MailTextRun] = []
        for run in runs {
            if left >= run.text.count {
                left -= run.text.count
                continue
            }
            var kept = run
            kept.text = String(run.text.dropFirst(left))
            left = 0
            out.append(kept)
        }
        return out
    }

    private static func merged(_ runs: [MailTextRun]) -> [MailTextRun] {
        var out: [MailTextRun] = []
        for run in runs where !run.text.isEmpty {
            if var last = out.last, last.style == run.style, last.link == run.link {
                last.text += run.text
                out[out.count - 1] = last
            } else {
                out.append(run)
            }
        }
        return out
    }

    static func attributed(_ text: MailText) -> AttributedString {
        var out = AttributedString()
        var list = MailList()
        for (index, block) in text.blocks.enumerated() {
            if index > 0 { out.append(AttributedString("\n")) }
            var mark = ""
            switch block.kind {
            case .item(let ordered, let depth, let number):
                mark = list.marker(ordered: ordered, depth: depth, number: number, bullet: bullet)
            case .quote(let depth):
                list = MailList()
                mark = String(repeating: ">", count: max(depth, 1)) + " "
            case .rule:
                list = MailList()
                mark = "---"
            default:
                list = MailList()
            }
            out.append(AttributedString(mark))
            for run in block.runs {
                out.append(attributed(run, bold: block.isHeading))
            }
        }
        return out
    }

    private static func attributed(_ run: MailTextRun, bold: Bool) -> AttributedString {
        var piece = AttributedString(run.text)
        let isBold = bold || run.style.contains(.bold)
        let isItalic = run.style.contains(.italic)
        if isBold || isItalic { piece.font = editorFont.bold(isBold).italic(isItalic) }
        if run.style.contains(.underline) { piece.underlineStyle = .single }
        if let link = MailBodyHTML.safeLink(run.link) { piece.link = link }
        return piece
    }
}

private extension MailTextBlock {
    var isHeading: Bool {
        if case .heading = kind { return true }
        return false
    }
}

extension MailBodyHTML {
    static func html(from attributed: AttributedString) -> String {
        html(MailRichText.text(attributed))
    }

    static func plain(from attributed: AttributedString) -> String {
        plain(MailRichText.text(attributed))
    }
}

#endif
