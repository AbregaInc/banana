#if BANANA_MODULE_PODCASTS
import Foundation

struct PodcastSearchResult: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let author: String
    let feedURL: URL
    let artworkURL: URL?
}

enum PodcastSearchError: LocalizedError, Equatable, Sendable {
    case httpStatus(Int)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return "Podcast search returned HTTP \(code). Try again later."
        case .invalidResponse:
            return "Podcast search returned an invalid response. Try again later."
        }
    }
}

enum PodcastSearch {
    private struct Response: Decodable { let results: [Item] }
    private struct Item: Decodable {
        let collectionId: Int?
        let collectionName: String?
        let artistName: String?
        let feedUrl: String?
        let artworkUrl600: String?
        let artworkUrl100: String?
    }

    static func search(_ term: String, session: URLSession = .shared) async throws -> [PodcastSearchResult] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "limit", value: "25"),
        ]
        guard let url = comps.url else { return [] }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw PodcastSearchError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw PodcastSearchError.httpStatus(http.statusCode)
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)

        return decoded.results.compactMap { item in
            guard let id = item.collectionId,
                  let feed = item.feedUrl.flatMap(URL.init(string:)) else { return nil }
            return PodcastSearchResult(
                id: id,
                title: item.collectionName ?? "Untitled Podcast",
                author: item.artistName ?? "",
                feedURL: feed,
                artworkURL: (item.artworkUrl600 ?? item.artworkUrl100).flatMap(URL.init(string:))
            )
        }
    }
}
#endif
