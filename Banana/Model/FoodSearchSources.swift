#if BANANA_MODULE_FOOD
import Foundation

enum FoodSearchSources {
    struct Local: Sendable {
        var brand: FoodSearch.Brand?
        var food: [String]
        var foods: [FoodSearch.Result]
        var products: [FoodSearch.Result]
    }

    static let foodsShown = 15
    static let foodsLooked = 40

    static func local(_ query: String, index: FoodSearch.BrandIndex) -> Local {
        let found = FoodSearch.brand(in: query, index: index) { phrase in
            FoodSearch.names(phrase, among: FoodDatabase.search(phrase, limit: 5))
        }
        let food = found?.food ?? FoodSearch.words(query)
        let head = FoodSearch.head(of: query, brand: found?.brand)
        let generic = found.map { $0.food.joined(separator: " ") } ?? query
        var split = FoodSearch.split(FoodDatabase.search(generic, limit: foodsLooked), brand: nil, head: head, limit: foodsShown)
        if let brand = found?.brand {
            split.products = FoodSearch.split(FoodDatabase.search(query, limit: foodsLooked), brand: brand, head: head,
                                              limit: foodsShown).products
        }
        return Local(brand: found?.brand, food: food, foods: split.foods, products: split.products)
    }

    static func online(_ query: String, brand: FoodSearch.Brand?, food: [String]) async throws -> [FoodSearch.Result] {
        guard let url = FoodSearch.onlineURL(query, brand: brand) else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Banana/1.0 (+https://bananatheapp.com)",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return FoodSearch.products(fromSearch: data, food: food, brand: brand)
    }

    static func portions(_ referenceID: String) -> [FoodPortion] {
        guard !referenceID.hasPrefix("off:"), !referenceID.hasPrefix(MyFoods.referencePrefix) else { return [] }
        return FoodDatabase.food(id: referenceID)?.portions ?? []
    }

    static func brandIndex() async -> FoodSearch.BrandIndex { await BrandIndexHolder.shared.index() }

    private actor BrandIndexHolder {
        static let shared = BrandIndexHolder()
        private var loaded: FoodSearch.BrandIndex?

        func index() async -> FoodSearch.BrandIndex {
            if let loaded { return loaded }
            let built = await Task.detached(priority: .userInitiated) {
                FoodSearch.BrandIndex(brands: FoodDatabase.brands(), brandWords: FoodDatabase.brandWords())
            }.value
            loaded = built
            return built
        }
    }
}

enum FoodSearchPicks {
    private static let key = "foodSearchPicks.v1"
    private static var store: LegacyKVS { .shared }
    static let kept = 300

    private static var all: [String: [String: Int]] {
        (store.dictionary(forKey: key) as? [String: [String: Int]])
            ?? (UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Int]]) ?? [:]
    }

    static func picks(for query: String) -> [String: Int] { all[FoodSearch.key(query)] ?? [:] }

    static func record(query: String, referenceID: String) {
        let words = FoodSearch.key(query)
        guard !words.isEmpty, !referenceID.isEmpty else { return }
        var picks = all
        picks[words, default: [:]][referenceID, default: 0] += 1
        if picks.count > kept, let drop = picks.keys.first(where: { $0 != words }) { picks[drop] = nil }
        store.set(picks, forKey: key)
        UserDefaults.standard.set(picks, forKey: key)
        SyncReport.changed(spaceType, [words])
    }

    static let spaceType = "food.searchPick"

    static var everything: [String: [String: Int]] { all }

    static func adoptFromSpace(_ changes: [String: [String: Int]?]) {
        var picks = all
        for (query, counts) in changes { picks[query] = counts }
        while picks.count > kept, let drop = picks.keys.first(where: { changes[$0] == nil }) ?? picks.keys.first {
            picks[drop] = nil
        }
        store.set(picks, forKey: key)
        UserDefaults.standard.set(picks, forKey: key)
    }
}
#endif
