import SwiftUI

enum MeetingPlatform: String, Codable, Hashable {
    case zoom, meet, teams, webex, calcom, whereby, gotomeeting, bluejeans, chime, ringcentral
    case jitsi, skype, discord, slack, around, eightByEight, hangouts, facetime, gong, generic

    var label: String {
        switch self {
        case .zoom: return "Zoom";           case .meet: return "Meet"
        case .teams: return "Teams";         case .webex: return "Webex"
        case .calcom: return "Cal.com";      case .whereby: return "Whereby"
        case .gotomeeting: return "GoTo";    case .bluejeans: return "BlueJeans"
        case .chime: return "Chime";         case .ringcentral: return "RingCentral"
        case .jitsi: return "Jitsi";         case .skype: return "Skype"
        case .discord: return "Discord";     case .slack: return "Slack"
        case .around: return "Around";       case .eightByEight: return "8x8"
        case .hangouts: return "Hangouts";   case .facetime: return "FaceTime"
        case .gong: return "Gong";           case .generic: return "Video"
        }
    }

    var tint: Color {
        switch self {
        case .zoom:  return Color(red: 0.15, green: 0.47, blue: 0.98)
        case .meet:  return Color(red: 0.00, green: 0.60, blue: 0.33)
        case .teams: return Color(red: 0.38, green: 0.40, blue: 0.65)
        case .webex: return Color(red: 0.00, green: 0.66, blue: 0.55)
        case .facetime: return .green
        default:     return .accentColor
        }
    }

    static func classify(_ url: URL) -> MeetingPlatform {
        let h = (url.host ?? "").lowercased()
        let words = h.split(whereSeparator: { $0 == "." || $0 == "-" })
        for entry in hosts where entry.domains.contains(where: { h == $0 || h.hasSuffix("." + $0) })
            || entry.anywhere.map { word in words.contains { $0.hasPrefix(word) } } == true {
            return entry.platform
        }
        return .generic
    }

    private static let hosts: [(domains: [String], anywhere: String?, platform: MeetingPlatform)] = [
        (["zoom.us", "zoomgov.com"], nil, .zoom),
        (["meet.google.com"], nil, .meet),
        (["teams.microsoft.com", "teams.live.com"], nil, .teams),
        (["webex.com"], nil, .webex),
        (["cal.com"], nil, .calcom),
        (["whereby.com"], nil, .whereby),
        (["gotomeeting.com", "gotomeet.me", "goto.com"], nil, .gotomeeting),
        (["bluejeans.com"], nil, .bluejeans),
        (["chime.aws", "ch022.on.aws"], nil, .chime),
        (["ringcentral.com", "rcvideo.com"], nil, .ringcentral),
        (["meet.jit.si"], "jitsi", .jitsi),
        (["skype.com"], nil, .skype),
        (["discord.gg", "discord.com"], nil, .discord),
        (["slack.com"], nil, .slack),
        (["around.co"], nil, .around),
        (["8x8.vc", "8x8.com"], nil, .eightByEight),
        (["hangouts.google.com"], nil, .hangouts),
        (["facetime.apple.com"], nil, .facetime),
        (["gong.io", "join.gong.io"], nil, .gong),
    ]

    static func mayNameAPlatform(_ text: String) -> Bool {
        let lower = text.lowercased()
        return hostMarkers.contains { lower.contains($0) }
    }

    private static let hostMarkers: [String] = hosts.flatMap { $0.domains + ($0.anywhere.map { [$0] } ?? []) }
}

enum MeetingLink {
    static func detect(location: String?, notes: String?, url: URL?) -> (platform: MeetingPlatform, url: URL)? {
        let key = DetectionKey(location: location, notes: notes, url: url?.absoluteString)
        if let known = memo.value(for: key) { return known.found }
        let found = scan(location: location, notes: notes, url: url)
        memo.store(Detection(found: found), for: key)
        return found
    }

    private static func scan(location: String?, notes: String?, url: URL?) -> (platform: MeetingPlatform, url: URL)? {
        let locationURLs = location.map(urls(in:)) ?? []
        var candidates: [URL] = locationURLs
        if let url { candidates.append(contentsOf: urls(in: url.absoluteString)) }
        if let notes, candidates.map(joinRank).max() ?? 0 < Self.bestRank, MeetingPlatform.mayNameAPlatform(notes) {
            candidates.append(contentsOf: urls(in: notes))
        }

        var best: URL?
        var bestRank = 0
        for candidate in candidates {
            let rank = joinRank(candidate)
            if rank > bestRank {
                bestRank = rank
                best = candidate
            }
        }
        if let best { return (MeetingPlatform.classify(best), best) }

        if let location, let u = locationURLs.first, hasPath(u), !isAsset(u),
           (u.scheme == "http" || u.scheme == "https"),
           location.trimmingCharacters(in: .whitespacesAndNewlines).count < u.absoluteString.count + 24 {
            return (.generic, u)
        }
        return nil
    }

    static func joinRank(_ url: URL) -> Int {
        let platform = MeetingPlatform.classify(url)
        guard platform != .generic else { return 0 }
        if isAsset(url) { return 0 }
        if isUtilityPage(url) { return 1 }
        if hasJoinShapedPath(url, platform) { return bestRank }
        if hasPath(url) { return 3 }
        return 2
    }

    static let bestRank = 4

    static func isAsset(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "bmp", "tif", "tiff",
            "css", "js", "woff", "woff2", "ttf", "otf", "pdf", "mp4", "mov"].contains(ext) { return true }
        let path = url.decodedPathWithoutTrailingSlashes.lowercased()
        return ["/static/", "/assets/", "/asset/", "/images/", "/image/", "/img/",
                "/media/", "/logo", "/icon", "/favicon"].contains { path.contains($0) }
    }

    static func isUtilityPage(_ url: URL) -> Bool {
        let path = url.decodedPathWithoutTrailingSlashes.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let first = path.split(separator: "/").first.map(String.init) ?? ""
        return ["download", "test", "support", "signin", "sign-in", "login", "pricing", "about",
                "privacy", "terms", "contact", "client", "docs", "help", "account", "profile",
                "feature", "features", "blog", "buy", "billing"].contains(first)
    }

    static func hasJoinShapedPath(_ url: URL, _ platform: MeetingPlatform) -> Bool {
        let path = url.decodedPathWithoutTrailingSlashes.lowercased()
        switch platform {
        case .zoom:
            return path.hasPrefix("/j/") || path.hasPrefix("/w/") || path.hasPrefix("/s/")
                || path.hasPrefix("/my/") || path.contains("/wc/join")
        case .meet:
            return path.range(of: #"^/[a-z]{3}-[a-z]{4}-[a-z]{3}$"#, options: .regularExpression) != nil
                || path.hasPrefix("/lookup/")
        case .teams:
            return path.contains("/meetup-join") || path.contains("/meet/")
        case .webex:
            return path.contains("/meet/") || path.contains("/join/") || path.contains("j.php")
        case .chime:
            return path.contains("/join")
        case .gotomeeting, .bluejeans, .ringcentral, .whereby, .jitsi, .around, .eightByEight:
            return hasPath(url)
        default:
            return false
        }
    }

    static func hasPath(_ u: URL) -> Bool { let p = u.decodedPathWithoutTrailingSlashes; return !p.isEmpty && p != "/" }

    private static let linkDetector: NSDataDetector? = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func urls(in text: String) -> [URL] {
        guard let d = linkDetector else { return [] }
        let ns = text as NSString
        return d.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { LinkPolicy.web($0.url) }
    }

    private struct DetectionKey: Hashable {
        let location: String?
        let notes: String?
        let url: String?
    }

    private struct Detection {
        let found: (platform: MeetingPlatform, url: URL)?
    }

    private static let memo = DetectionMemo<DetectionKey, Detection>(limit: 4_000)
}

final class DetectionMemo<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Key: Value] = [:]
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func value(for key: Key) -> Value? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    func store(_ value: Value, for key: Key) {
        lock.lock(); defer { lock.unlock() }
        if values.count >= limit { values.removeAll(keepingCapacity: true) }
        values[key] = value
    }
}
