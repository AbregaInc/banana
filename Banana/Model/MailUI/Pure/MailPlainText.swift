#if !BANANA_PUBLIC
import Foundation

enum MailPlainText {

    static func text(_ string: String) -> MailText {
        guard !string.isEmpty else { return MailText(blocks: []) }
        let lines = string.split(separator: "\n", omittingEmptySubsequences: false)
        return MailText(blocks: lines.map { line in
            MailTextBlock(kind: .paragraph, runs: line.isEmpty ? [] : [MailTextRun(text: String(line))])
        })
    }

    static func string(_ text: MailText) -> String {
        var list = MailList()
        return text.blocks.map { block -> String in
            let line = MailAttributedText.plain(block.runs)
            switch block.kind {
            case .quote(let depth):
                list = MailList()
                return String(repeating: ">", count: max(depth, 1)) + " " + line
            case .item(let ordered, let depth, let number):
                return list.marker(ordered: ordered, depth: depth, number: number) + line
            default:
                list = MailList()
                return line
            }
        }.joined(separator: "\n")
    }

    static func firstLine(_ string: String) -> String {
        for line in string.split(separator: "\n") {
            let collapsed = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !collapsed.isEmpty { return collapsed }
        }
        return ""
    }

    static func isBlank(_ string: String) -> Bool {
        string.allSatisfy(\.isWhitespace)
    }
}

#endif
