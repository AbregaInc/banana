#if !BANANA_PUBLIC
import Foundation

enum MailAuthRules {

    static let googleServerID = "mx.google.com"

    static func authenticatedDomain(headers: [(String, String)], fromDomain: String) -> String? {
        guard case .results(let results) = firstHeader(pairs: headers) else { return nil }
        return authenticatedDomain(results: results, fromDomain: fromDomain)
    }

    static func authenticatedDomain(headers: MessageHeaders, fromDomain: String) -> String? {
        guard case .results(let results) = firstHeader(of: headers) else { return nil }
        return authenticatedDomain(results: results, fromDomain: fromDomain)
    }

    static func dmarcAgrees(headers: MessageHeaders, with domain: String) -> Bool {
        switch firstHeader(of: headers) {
        case .absent:
            return true
        case .cut:
            return false
        case .results(let results):
            let want = normalizedDomain(domain)
            var organization: String?
            for result in results where result.method == "dmarc" {
                guard let named = result.properties["header.from"].map(normalizedDomain), !named.isEmpty else { return false }
                if named == want { continue }
                guard result.verdict == "pass", isAligned(named, with: want),
                      organization == nil || organization == named else { return false }
                organization = named
            }
            guard let organization else { return true }
            return results.contains { candidate in
                guard candidate.verdict == "pass" else { return false }
                let identity: String?
                switch candidate.method {
                case "dkim":
                    identity = candidate.properties["header.d"]
                        ?? candidate.properties["header.i"].flatMap { domainAfterLastAt($0) }
                case "spf":
                    identity = candidate.properties["smtp.mailfrom"].map { domainAfterLastAt($0) ?? $0 }
                default:
                    return false
                }
                guard let identity else { return false }
                let verified = normalizedDomain(identity)
                return isAuthenticationDomain(verified) && isAligned(organization, with: verified)
            }
        }
    }

    static func unsubscribeSigningDomain(headers: MessageHeaders, fromDomain: String) -> String? {
        guard headers.isComplete, case .results(let results) = firstHeader(of: headers) else { return nil }
        let signatures = headers.fields.filter { MessageHeaders.fold($0.name) == "dkim-signature" }
        for result in results where result.method == "dkim" && result.verdict == "pass" {
            let signing = result.properties["header.d"] ?? result.properties["header.i"].flatMap { domainAfterLastAt($0) }
            guard let domain = signing.map(normalizedDomain), isAligned(domain, with: normalizedDomain(fromDomain)),
                  let selector = result.properties["header.s"], !selector.isEmpty,
                  let fingerprint = result.properties["header.b"], fingerprint.count >= 8 else { continue }
            let matches = signatures.compactMap { field -> [String: String]? in
                guard !field.wasCut, let tags = signatureTags(field.value),
                      tags["d"].map(normalizedDomain) == domain,
                      tags["s"]?.lowercased() == selector.lowercased(),
                      let signature = tags["b"], signature.count > fingerprint.count,
                      signature.hasPrefix(fingerprint) else { return nil }
                return tags
            }
            guard matches.count == 1, let signed = matches[0]["h"] else { continue }
            let names = Set(signed.lowercased().split(separator: ":").map(String.init))
            if names.isSuperset(of: ["from", "list-unsubscribe", "list-unsubscribe-post"]) { return domain }
        }
        return nil
    }

    private static func signatureTags(_ value: String) -> [String: String]? {
        var tags: [String: String] = [:]
        for field in value.split(separator: ";") {
            let tag = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard tag.count == 2 else { return nil }
            let name = tag[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let text = tag[1].filter { !$0.isWhitespace }
            guard !name.isEmpty, tags.updateValue(text, forKey: name) == nil else { return nil }
        }
        return tags
    }

    private enum First {
        case absent
        case cut
        case results([Result])
    }

    private static func firstHeader(pairs: [(String, String)]) -> First {
        guard let first = pairs.first(where: { isAuthenticationResults($0.0) }) else { return .absent }
        return read(first.1, cut: first.1.utf8.count >= MessageHeaders.maxValueBytes)
    }

    private static func firstHeader(of headers: MessageHeaders) -> First {
        guard let first = headers.field("Authentication-Results") else { return .absent }
        return read(first.value, cut: first.wasCut)
    }

    private static func read(_ value: String, cut: Bool) -> First {
        guard serverID(of: value) == googleServerID else { return cut && value.isEmpty ? .cut : .absent }
        return cut ? .cut : .results(parse(value))
    }

    private static func authenticatedDomain(results: [Result], fromDomain: String) -> String? {
        let from = normalizedDomain(fromDomain)
        guard !from.isEmpty else { return nil }

        for result in results where result.method == "dmarc" && result.verdict == "pass" {
            if let named = result.properties["header.from"], normalizedDomain(named) == from {
                return from
            }
        }
        for result in results where result.method == "dkim" && result.verdict == "pass" {
            let signing = result.properties["header.d"]
                ?? result.properties["header.i"].flatMap { domainAfterLastAt($0) }
            if let signing {
                let domain = normalizedDomain(signing)
                if isAligned(domain, with: from) { return domain }
            }
        }
        for result in results where result.method == "spf" && result.verdict == "pass" {
            if let mailFrom = result.properties["smtp.mailfrom"] {
                let domain = normalizedDomain(domainAfterLastAt(mailFrom) ?? mailFrom)
                if isAligned(domain, with: from) { return domain }
            }
        }
        return nil
    }

    private static func domainAfterLastAt(_ value: String) -> String? {
        value.lastIndex(of: "@").map { String(value[value.index(after: $0)...]) }
    }

    private struct Result {
        let method: String
        let verdict: String
        let properties: [String: String]
    }

    private static func isAuthenticationResults(_ name: String) -> Bool {
        MessageHeaders.fold(name) == "authentication-results"
    }

    private static func serverID(of value: String) -> String {
        let head = segments(of: value).first ?? ""
        let word = head.split(whereSeparator: { $0 == " " || $0 == "\t" }).first ?? ""
        return word.lowercased()
    }

    private static func parse(_ value: String) -> [Result] {
        var results: [Result] = []
        for segment in segments(of: value).dropFirst() {
            let words = tightenEquals(segment).split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = words.first, let equals = first.firstIndex(of: "=") else { continue }
            let method = first[..<equals].lowercased()
            let verdict = first[first.index(after: equals)...].lowercased()
            var properties: [String: String] = [:]
            for word in words.dropFirst() {
                guard let eq = word.firstIndex(of: "="), word.contains(".") else { continue }
                let key = word[..<eq].lowercased()
                if properties[key] == nil {
                    properties[key] = unquote(String(word[word.index(after: eq)...]))
                }
            }
            results.append(Result(method: method, verdict: verdict, properties: properties))
        }
        return results
    }

    private static func segments(of value: String) -> [String] {
        var segments: [String] = []
        var current = String.UnicodeScalarView()
        var depth = 0
        var inQuote = false
        var escaped = false
        for scalar in value.unicodeScalars {
            if escaped { escaped = false; if depth == 0 { current.append(scalar) }; continue }
            if scalar == "\\" { escaped = true; continue }
            if inQuote {
                if scalar == "\"" { inQuote = false }
                current.append(scalar)
                continue
            }
            switch scalar {
            case "(":
                depth += 1
            case ")" where depth > 0:
                depth -= 1
                if depth == 0 { current.append(" ") }
            case _ where depth > 0:
                break
            case "\"":
                inQuote = true
                current.append(scalar)
            case ";":
                segments.append(String(current))
                current = String.UnicodeScalarView()
            case "\r", "\n":
                current.append(" ")
            default:
                current.append(scalar)
            }
        }
        segments.append(String(current))
        return segments
    }

    private static func tightenEquals(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var inQuote = false
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar == "\"" { inQuote.toggle() }
            if !inQuote, scalar == " " || scalar == "\t" {
                pendingSpace = true
                continue
            }
            if pendingSpace {
                if scalar != "=", out.last != "=" { out.append(" ") }
                pendingSpace = false
            }
            out.append(scalar)
        }
        return String(out)
    }

    private static func unquote(_ text: String) -> String {
        guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return text }
        return String(text.dropFirst().dropLast())
    }

    private static func normalizedDomain(_ domain: String) -> String {
        var d = domain.trimmingCharacters(in: .whitespaces).lowercased()
        while d.hasSuffix(".") { d.removeLast() }
        return d
    }

    private static func isAligned(_ domain: String, with from: String) -> Bool {
        isAuthenticationDomain(domain) && (domain == from || from.hasSuffix("." + domain))
    }

    private static func isAuthenticationDomain(_ domain: String) -> Bool {
        guard domain.contains("."), !domain.hasPrefix("."), !domain.contains("..") else { return false }
        for byte in domain.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."):
                continue
            default:
                return false
            }
        }
        return true
    }
}

#endif
