import Foundation

enum EventWhere {
    static func link(in text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(" ") else { return nil }
        if value.lowercased().hasPrefix("http://") || value.lowercased().hasPrefix("https://") {
            guard let url = URL(string: value), let host = url.host, !host.isEmpty else { return nil }
            return value
        }
        let host = value.split(separator: "/", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
        guard host.contains("."), host.range(of: #"^[a-z0-9.-]+\.[a-z]{2,}$"#, options: .regularExpression) != nil else { return nil }
        let meetingHosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com", "facetime.apple.com"]
        if value.contains("/") || meetingHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return value }
        return nil
    }
}
