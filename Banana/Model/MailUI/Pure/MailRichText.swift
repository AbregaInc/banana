#if !BANANA_PUBLIC
import SwiftUI

enum MailRichText {

    static let bullet = "\u{2022} "

    static let fonts = EnvironmentValues().fontResolutionContext

    struct Mark: Equatable {
        enum Kind: Equatable {
            case bullet
            case number(Int)
            case quote(Int)
        }
        var kind: Kind
        var length: Int
    }

    static func mark(of line: String) -> Mark? {
        let characters = Array(line)
        guard let first = characters.first else { return nil }
        if (first == "\u{2022}" || first == "-"), characters.count >= 2, characters[1] == " " {
            return Mark(kind: .bullet, length: 2)
        }
        if first == ">" {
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
            return Mark(kind: .number(number), length: digits + 2)
        }
        return nil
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
        case .bullet: kind = .item(ordered: false, depth: 0, number: nil)
        case .number(let number): kind = .item(ordered: true, depth: 0, number: number)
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
        var numbered = 0
        for (index, block) in text.blocks.enumerated() {
            if index > 0 { out.append(AttributedString("\n")) }
            var mark = ""
            switch block.kind {
            case .item(let ordered, _, let number):
                if ordered {
                    numbered = number ?? (numbered + 1)
                    mark = "\(numbered). "
                } else {
                    numbered = 0
                    mark = bullet
                }
            case .quote(let depth):
                numbered = 0
                mark = String(repeating: ">", count: max(depth, 1)) + " "
            case .rule:
                numbered = 0
                mark = "---"
            default:
                numbered = 0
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
        if isBold || isItalic { piece.font = Font.body.bold(isBold).italic(isItalic) }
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
