#if BANANA_MODULE_FOOD
import Foundation
import os

struct SupplementCatalogEntry: Equatable, Identifiable, Sendable {
    var id: String
    var brand: String
    var product: String
    var ingredients: [String]
    var dose: String = ""

    var displayName: String { BarcodeProductLookup.combinedName(brand: brand, product: product) }

    var ingredientSummary: String {
        guard !ingredients.isEmpty else { return "" }
        let shown = ingredients.prefix(4).joined(separator: " · ")
        let rest = ingredients.count - min(4, ingredients.count)
        return rest > 0 ? "\(shown) +\(rest) more" : shown
    }
}

enum SupplementCatalogSearch {
    private static let log = Logger(subsystem: "com.boris.banana", category: "supplement-search")
    private static let requestTimeout: TimeInterval = 12
    private static let userAgent = "Banana/1.0 (+https://bananatheapp.com)"

    enum Outcome: Equatable {
        case results([SupplementCatalogEntry])
        case none
        case networkError
    }

    static func searchURL(for query: String, limit: Int = 20) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return nil }
        var components = URLComponents(string: "https://api.ods.od.nih.gov/dsld/v9/search-filter")
        components?.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "status", value: "1"),
            URLQueryItem(name: "size", value: String(limit)),
        ]
        return components?.url
    }

    static func search(_ query: String) async -> Outcome {
        guard let url = searchURL(for: query) else { return .none }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                log.notice("dsld name search: unexpected status")
                return .networkError
            }
            let entries = parseSearchResponse(data)
            return entries.isEmpty ? .none : .results(entries)
        } catch {
            return .networkError
        }
    }

    static func parseSearchResponse(_ data: Data) -> [SupplementCatalogEntry] {
        guard let decoded = try? JSONDecoder().decode(SearchResponse.self, from: data) else { return [] }
        return decoded.hits.compactMap { hit in
            let product = (hit.source.fullName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !product.isEmpty else { return nil }
            return SupplementCatalogEntry(
                id: hit.id,
                brand: (hit.source.brandName ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                product: product,
                ingredients: activeIngredients(hit.source.allIngredients))
        }
    }

    static func activeIngredients(_ rows: [SearchResponse.Ingredient]?) -> [String] {
        guard let rows else { return [] }
        var found: [String] = []
        for row in rows {
            let category = (row.category ?? "").lowercased()
            guard !excipientCategories.contains(where: category.contains) else { continue }
            let name = (row.ingredientGroup?.isEmpty == false ? row.ingredientGroup : row.name) ?? ""
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !found.contains(trimmed) { found.append(trimmed) }
        }
        return found
    }

    private static let excipientCategories = [
        "non-nutrient", "complex carbohydrate", "other ingredient",
    ]

    static func withDose(_ entry: SupplementCatalogEntry) async -> SupplementCatalogEntry {
        guard let url = URL(string: "https://api.ods.od.nih.gov/dsld/v9/label/\(entry.id)") else { return entry }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return entry }
        var filled = entry
        filled.dose = BarcodeProductLookup.dsldServingPhrase(data)
        return filled
    }

    struct SearchResponse: Decodable {
        struct Ingredient: Decodable {
            let name: String?
            let ingredientGroup: String?
            let category: String?
        }
        struct Source: Decodable {
            let fullName: String?
            let brandName: String?
            let allIngredients: [Ingredient]?
        }
        struct Hit: Decodable {
            let id: String
            let source: Source
            enum CodingKeys: String, CodingKey { case id = "_id", source = "_source" }
        }
        let hits: [Hit]
    }
}
#endif
