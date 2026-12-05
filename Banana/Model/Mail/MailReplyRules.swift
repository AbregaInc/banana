#if !BANANA_PUBLIC
import Foundation

enum MailReplyRules {

    struct Recipients: Equatable, Sendable {
        var to: [MailPerson]
        var cc: [MailPerson]
    }

    static func original(in conversation: MailConversation) -> MailMessage? {
        conversation.messages.last(where: \.canReply)
    }

    static func quote(message: MailMessage, body: MailBody, subject: String, forward: Bool) -> MailDraftPart {
        let text: MailText
        switch body {
        case .text(let value, _, _), .designed(_, _, _, let value, _): text = value
        case .notOnDevice: return MailDraftPart(fragment: MailFragment(html: ""), body: .notOnDevice)
        }
        let heading = forward ? "Forwarded: " + subject + " — " + message.from.address : message.from.address + " wrote:"
        let rawBlocks = [MailTextBlock(kind: .paragraph, runs: [MailTextRun(text: heading)])] + text.blocks
        func escaped(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        let html = rawBlocks.map { "<p>" + escaped($0.runs.map(\.text).joined()) + "</p>" }.joined()
        var numbered = 0
        let quoteBlocks: [MailTextBlock] = rawBlocks.compactMap { block in
            switch block.kind {
            case .quote(let depth):
                numbered = 0
                return MailTextBlock(kind: .quote(depth: min(5, depth + 1)), runs: block.runs)
            case .item(let ordered, let depth, let number):
                let prefix: String
                if ordered {
                    numbered = number ?? (numbered + 1)
                    prefix = "\(numbered). "
                } else {
                    numbered = 0
                    let indent = depth > 0 ? String(repeating: "  ", count: min(3, depth)) : ""
                    prefix = indent + "\u{2022} "
                }
                return MailTextBlock(kind: .quote(depth: 1),
                                     runs: [MailTextRun(text: prefix, link: nil)] + block.runs)
            case .rule, .picture:
                numbered = 0
                return nil
            default:
                numbered = 0
                guard !block.runs.isEmpty else { return nil }
                return MailTextBlock(kind: .quote(depth: 1), runs: block.runs)
            }
        }
        return MailDraftPart(fragment: MailFragment(html: "<blockquote>" + html + "</blockquote>"),
                             body: .text(MailText(blocks: quoteBlocks), quoteStartsAt: quoteBlocks.isEmpty ? nil : 0, notices: []))
    }

    static func recipients(for kind: MailDraftKind, original: MailMessage,
                           myAddresses: Set<String>) -> Recipients {
        switch kind {
        case .new, .toAddress, .forward:
            return Recipients(to: [], cc: [])
        case .reply:
            return cleaned(to: answered(original, myAddresses), cc: [], myAddresses)
        case .replyAll:
            return cleaned(to: answered(original, myAddresses) + original.to, cc: original.cc, myAddresses)
        }
    }

    private static func answered(_ message: MailMessage, _ mine: Set<String>) -> [MailPerson] {
        if message.isMine || isMine(message.from, mine) { return message.to }
        return message.replyTo.isEmpty ? [message.from] : message.replyTo
    }

    private static func isMine(_ person: MailPerson, _ mine: Set<String>) -> Bool {
        person.isMe || mine.contains(person.address.lowercased())
    }

    private static func cleaned(to: [MailPerson], cc: [MailPerson], _ mine: Set<String>) -> Recipients {
        var seen: Set<String> = []
        func keep(_ people: [MailPerson]) -> [MailPerson] {
            people.filter { person in
                guard !isMine(person, mine) else { return false }
                return seen.insert(person.address.lowercased()).inserted
            }
        }
        let kept = keep(to)
        return Recipients(to: kept, cc: keep(cc))
    }

    static func subject(for kind: MailDraftKind, original: String) -> String {
        switch kind {
        case .new:
            return ""
        case .toAddress(_, let subject):
            return subject ?? ""
        case .reply, .replyAll:
            return prefixed("Re:", counting: ["re:"], original)
        case .forward:
            return prefixed("Fwd:", counting: ["fwd:", "fw:"], original)
        }
    }

    private static func prefixed(_ prefix: String, counting spellings: [String], _ subject: String) -> String {
        var rest = Substring(subject.trimmingCharacters(in: .whitespacesAndNewlines))
        var stripped = true
        while stripped {
            stripped = false
            for spelling in spellings where rest.lowercased().hasPrefix(spelling) {
                rest = Substring(rest.dropFirst(spelling.count).trimmingCharacters(in: .whitespaces))
                stripped = true
                break
            }
        }
        return rest.isEmpty ? prefix : prefix + " " + rest
    }
}

#endif
