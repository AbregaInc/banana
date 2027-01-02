import Foundation

enum LinkPolicy {
    static let schemes: Set<String> = ["http", "https", "mailto"]

    static func allowed(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), schemes.contains(scheme) else { return nil }
        let text = url.absoluteString
        guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0.properties.isWhitespace })
        else { return nil }
        if scheme == "mailto" { return text.count > "mailto:".count ? url : nil }
        guard let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func whatsAppChat(_ url: URL?) -> URL? {
        guard let url, url.absoluteString.wholeMatch(of: #/whatsapp:\/\/send\?phone=[0-9]{1,15}/#) != nil else { return nil }
        return url
    }

    static func web(_ url: URL?) -> URL? {
        guard let url = allowed(url), url.scheme?.lowercased() != "mailto" else { return nil }
        return url
    }

    static func filtered(_ text: AttributedString) -> AttributedString {
        var out = text
        for run in text.runs where run.link != nil && allowed(run.link) == nil { out[run.range].link = nil }
        return out
    }
}
