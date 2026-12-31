#if !BANANA_PUBLIC
import Foundation

struct MailtoLink: Equatable, Sendable {
    var to: [MailPerson] = []
    var cc: [MailPerson] = []
    var bcc: [MailPerson] = []
    var subject: String = ""
    var body: String = ""

    static func parse(_ url: URL) -> MailtoLink? {
        guard url.scheme?.lowercased() == "mailto" else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var result = MailtoLink()
        result.to = people(from: components.path)
        for item in components.queryItems ?? [] {
            let value = item.value ?? ""
            switch item.name.lowercased() {
            case "to":
                result.to = merging(result.to, people(from: value))
            case "cc":
                result.cc = merging(result.cc, people(from: value))
            case "bcc":
                result.bcc = merging(result.bcc, people(from: value))
            case "subject":
                if result.subject.isEmpty { result.subject = value }
            case "body":
                if result.body.isEmpty { result.body = value }
            default:
                break
            }
        }
        return result
    }

    private static func people(from raw: String) -> [MailPerson] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return trimmed
            .split(separator: ",")
            .compactMap { piece -> MailPerson? in
                let token = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { return nil }
                if let open = token.lastIndex(of: "<"), let close = token.lastIndex(of: ">"), open < close {
                    let address = String(token[token.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard MailAddressRules.isValid(address) else { return nil }
                    let rawName = String(token[..<open]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
                    return MailPerson(name: rawName.isEmpty ? nil : rawName, address: address, isMe: false, isKnown: false, fromTheirMail: false)
                }
                if MailAddressRules.isValid(token) {
                    return MailPerson(name: nil, address: token, isMe: false, isKnown: false, fromTheirMail: false)
                }
                return nil
            }
    }

    private static func merging(_ existing: [MailPerson], _ incoming: [MailPerson]) -> [MailPerson] {
        var seen = Set(existing.map { $0.address.lowercased() })
        var out = existing
        for person in incoming where seen.insert(person.address.lowercased()).inserted {
            out.append(person)
        }
        return out
    }
}
#endif
