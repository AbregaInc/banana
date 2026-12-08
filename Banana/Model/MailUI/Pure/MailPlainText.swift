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
        var numbered = 0
        return text.blocks.map { block -> String in
            let line = MailAttributedText.plain(block.runs)
            switch block.kind {
            case .quote(let depth):
                numbered = 0
                return String(repeating: ">", count: max(depth, 1)) + " " + line
            case .item(let ordered, _, let number):
                if ordered {
                    numbered = number ?? (numbered + 1)
                    return "\(numbered). " + line
                }
                numbered = 0
                return "- " + line
            default:
                numbered = 0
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
