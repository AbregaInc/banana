#if BANANA_MODULE_PODCASTS
import Foundation

struct ParsedFeed: Sendable {
    var title: String
    var author: String?
    var artworkURL: URL?
    var episodes: [Episode]
}

enum FeedError: LocalizedError {
    case network(String)
    case notXML
    case noEpisodes

    var errorDescription: String? {
        switch self {
        case .network(let m): return "Couldn't load the feed: \(m)"
        case .notXML: return "That URL didn't return a valid podcast feed."
        case .noEpisodes: return "That feed has no playable episodes."
        }
    }
}

enum FeedParser {
    static let maximumBytes = 16 * 1024 * 1024
    static let maximumItems = 20_000

    enum FeedResult: Sendable {
        case unchanged
        case fresh(ParsedFeed, etag: String?, lastModified: String?)
    }

    static func load(_ url: URL, etag: String? = nil, lastModified: String? = nil,
                     session: URLSession = .shared) async throws -> FeedResult {
        let data: Data
        let response: URLResponse
        do {
            var request = URLRequest(url: url)
            request.setValue("Banana/1.0", forHTTPHeaderField: "User-Agent")
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
            request.timeoutInterval = 30
            (data, response) = try await PublisherDownload.read(request, session: session, limit: maximumBytes)
        } catch {
            throw FeedError.network(error.localizedDescription)
        }
        let http = response as? HTTPURLResponse
        if http?.statusCode == 304 { return .unchanged }
        if let http, !(200..<300).contains(http.statusCode) {
            throw FeedError.network("The server returned HTTP \(http.statusCode). Try again later.")
        }
        let feed = try await Task.detached(priority: .userInitiated) {
            try parse(data)
        }.value
        return .fresh(feed,
                      etag: http?.value(forHTTPHeaderField: "ETag"),
                      lastModified: http?.value(forHTTPHeaderField: "Last-Modified"))
    }

    static func parse(_ data: Data) throws -> ParsedFeed {
        guard data.count <= maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
        let delegate = RSSDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let parsed = parser.parse()
        if delegate.overBudget { throw URLError(.dataLengthExceedsMaximum) }
        guard parsed else { throw FeedError.notXML }
        guard !delegate.episodes.isEmpty else { throw FeedError.noEpisodes }
        return ParsedFeed(
            title: delegate.channelTitle.trimmed.isEmpty ? "Untitled Podcast" : delegate.channelTitle.trimmed,
            author: delegate.channelAuthor.trimmed.nilIfEmpty,
            artworkURL: delegate.channelImageURL.flatMap(URL.init(string:)),
            episodes: delegate.episodes
        )
    }
}

private final class RSSDelegate: NSObject, XMLParserDelegate {
    fileprivate var overBudget = false
    private var remaining = FeedParser.maximumBytes
    private var items = 0
    private let dateParser = DateParsing()
    private func admit(_ count: Int, _ parser: XMLParser) -> Bool {
        guard count <= remaining else { overBudget = true; parser.abortParsing(); return false }
        remaining -= count
        return true
    }

    var channelTitle = ""
    var channelAuthor = ""
    var channelImageURL: String?

    var episodes: [Episode] = []

    private var element = ""
    private var text = ""
    private var insideItem = false
    private var insideImage = false

    private var itemTitle = ""
    private var itemAudioURL: String?
    private var itemGUID: String?
    private var itemPubDate: String?
    private var itemDuration: String?
    private var itemSeason: String?
    private var itemEpisode: String?
    private var itemSummary = ""
    private var itemImageURL: String?
    private var itemTranscripts: [EpisodeTranscriptSource] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        guard admit(elementName.utf8.count + attributeDict.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }, parser) else { return }
        element = elementName
        text = ""

        if elementName == "transcript" || elementName.hasSuffix(":transcript") {
            if itemTranscripts.count < 64, let rawURL = attributeDict["url"], let url = URL(string: rawURL) {
                let source = EpisodeTranscriptSource(
                    url: url,
                    type: attributeDict["type"],
                    language: attributeDict["language"]
                )
                if Self.transcriptRank(source.type, url: rawURL) < Int.max,
                   !itemTranscripts.contains(source) {
                    itemTranscripts.append(source)
                }
            }
            return
        }

        switch elementName {
        case "item":
            items += 1
            guard items <= FeedParser.maximumItems else { overBudget = true; parser.abortParsing(); return }
            insideItem = true
            itemTitle = ""; itemAudioURL = nil; itemGUID = nil
            itemPubDate = nil; itemDuration = nil; itemSeason = nil
            itemEpisode = nil; itemSummary = ""; itemImageURL = nil
            itemTranscripts = []
        case "image":
            insideImage = true
        case "enclosure":
            if let url = attributeDict["url"],
               (attributeDict["type"]?.hasPrefix("audio") ?? true) {
                itemAudioURL = url
            }
        case "itunes:image":
            if let href = attributeDict["href"] {
                if insideItem { itemImageURL = href } else { channelImageURL = channelImageURL ?? href }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if admit(string.utf8.count, parser) { text += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if admit(CDATABlock.count, parser), let s = String(data: CDATABlock, encoding: .utf8) { text += s }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmed

        if insideItem {
            switch elementName {
            case "title": itemTitle = value
            case "guid": itemGUID = value
            case "pubDate": itemPubDate = value
            case "itunes:duration": itemDuration = value
            case "itunes:season": itemSeason = value
            case "itunes:episode": itemEpisode = value
            case "description", "itunes:summary":
                if itemSummary.isEmpty { itemSummary = value }
            case "item":
                finishItem()
                insideItem = false
            default: break
            }
        } else {
            switch elementName {
            case "title": if channelTitle.isEmpty { channelTitle = value }
            case "itunes:author": if channelAuthor.isEmpty { channelAuthor = value }
            case "url": if insideImage, channelImageURL == nil { channelImageURL = value }
            case "image": insideImage = false
            default: break
            }
        }
        text = ""
    }

    private func finishItem() {
        guard let urlString = itemAudioURL, let audioURL = URL(string: urlString) else { return }
        let id = (itemGUID?.nilIfEmpty) ?? urlString
        let transcripts = itemTranscripts.sorted {
            Self.transcriptRank($0.type, url: $0.url.absoluteString)
                < Self.transcriptRank($1.type, url: $1.url.absoluteString)
        }
        let episode = Episode(
            id: id,
            title: itemTitle.nilIfEmpty ?? "Untitled Episode",
            audioURL: audioURL,
            pubDate: itemPubDate.flatMap(dateParser.rfc822),
            duration: itemDuration.flatMap(DateParsing.duration),
            season: itemSeason.flatMap { Int($0) },
            episodeNumber: itemEpisode.flatMap { Int($0) },
            summary: itemSummary.nilIfEmpty,
            transcriptURL: transcripts.first?.url,
            transcriptSources: transcripts
        )
        episodes.append(episode)
    }

    static func transcriptRank(_ type: String?, url: String) -> Int {
        let t = (type ?? "").lowercased()
        let u = url.lowercased()
        if t.contains("json") || u.hasSuffix(".json") { return 0 }
        if t.contains("vtt") || u.hasSuffix(".vtt") { return 1 }
        if t.contains("srt") || t.contains("subrip") || u.hasSuffix(".srt") { return 2 }
        return Int.max
    }
}

private final class DateParsing {
    private static let patterns = [
        "EEE, dd MMM yyyy HH:mm:ss Z",
        "EEE, dd MMM yyyy HH:mm:ss zzz",
        "dd MMM yyyy HH:mm:ss Z",
        "EEE, dd MMM yyyy HH:mm Z",
    ]

    private lazy var formatters: [DateFormatter] = Self.patterns.map { pattern in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter
    }

    func rfc822(_ string: String) -> Date? {
        let trimmed = string.trimmed
        for formatter in formatters {
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }

    static func duration(_ string: String) -> Double? {
        let trimmed = string.trimmed
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":").map { Double($0) ?? 0 }
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        return Double(trimmed)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
