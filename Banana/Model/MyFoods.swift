#if BANANA_MODULE_FOOD
import Foundation

struct MyFood: Codable, Hashable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable { case barcode, label }

    struct Use: Codable, Hashable, Sendable {
        var at: Date
        var grams: Double
    }

    var id = UUID()
    var name: String
    var barcode: String?
    var per100g: NutritionMacros
    var servingLabel: String
    var servingGrams: Double
    var packageGrams: Double?
    var servingStated = true
    var numbers = MyFoods.numbersRevision
    var source: Source
    var addedAt = Date()
    var uses: [Use] = []
    var standsFor: [String] = []
    var bought: [Date] = []

    private enum CodingKeys: String, CodingKey {
        case id, name, barcode, per100g, servingLabel, servingGrams, packageGrams, source, addedAt, standsFor
        case servingStated, numbers, bought
    }

    var reference: FoodReference {
        FoodReference(id: MyFoods.referencePrefix + id.uuidString, name: name, per100g: per100g)
    }

    var lastUsed: Date? { uses.last?.at }
    var lastBought: Date { bought.last ?? addedAt }

    init(id: UUID = UUID(), name: String, barcode: String? = nil, per100g: NutritionMacros, servingLabel: String,
         servingGrams: Double, packageGrams: Double? = nil, servingStated: Bool = true, source: Source,
         addedAt: Date = Date(), uses: [Use] = [], standsFor: [String] = [], bought: [Date] = []) {
        self.id = id
        self.name = name
        self.barcode = barcode
        self.per100g = per100g
        self.servingLabel = servingLabel
        self.servingGrams = servingGrams
        self.packageGrams = packageGrams
        self.servingStated = servingStated
        self.source = source
        self.addedAt = addedAt
        self.uses = uses
        self.standsFor = standsFor
        self.bought = bought
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        barcode = try c.decodeIfPresent(String.self, forKey: .barcode)
        per100g = try c.decode(NutritionMacros.self, forKey: .per100g)
        servingLabel = try c.decodeIfPresent(String.self, forKey: .servingLabel) ?? "1 serving"
        servingGrams = try c.decodeIfPresent(Double.self, forKey: .servingGrams) ?? 100
        packageGrams = try c.decodeIfPresent(Double.self, forKey: .packageGrams)
        source = (try? c.decodeIfPresent(Source.self, forKey: .source)) ?? .label
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        standsFor = try c.decodeIfPresent([String].self, forKey: .standsFor) ?? []
        bought = try c.decodeIfPresent([Date].self, forKey: .bought) ?? []
        servingStated = try c.decodeIfPresent(Bool.self, forKey: .servingStated) ?? true
        numbers = try c.decodeIfPresent(Int.self, forKey: .numbers) ?? 1
    }
}

enum MyFoods {
    static let referencePrefix = "myfood:"
    static let keptUses = 20
    static let halfLife: Double = 45
    static let purchaseHalfLife: Double = 10
    static let justBoughtDays: Double = 21
    static let keptPurchases = 20

    static func key(_ name: String) -> String {
        GroundedFoodEstimate.words(name).sorted().joined(separator: " ")
    }

    static func food(name: String, barcode: String?, servingLabel: String, servingGrams: Double,
                     perServing: NutritionMacros, packageGrams: Double? = nil, source: MyFood.Source) -> MyFood? {
        guard servingGrams > 0, perServing.calories >= 0 else { return nil }
        let factor = 100 / servingGrams
        return MyFood(name: name, barcode: barcode,
                      per100g: NutritionMacros(calories: perServing.calories * factor,
                                               proteinGrams: perServing.proteinGrams * factor,
                                               carbohydrateGrams: perServing.carbohydrateGrams * factor,
                                               fatGrams: perServing.fatGrams * factor),
                      servingLabel: servingLabel, servingGrams: servingGrams, packageGrams: packageGrams, source: source)
    }

    static func food(product: BarcodeProduct) -> MyFood? {
        guard let macros = product.macros, macros.calories > 0,
              let (label, grams) = serving(product.serving) else { return nil }
        guard var food = food(name: product.name, barcode: product.barcode, servingLabel: label, servingGrams: grams,
                              perServing: macros, packageGrams: product.packageGrams, source: .barcode) else { return nil }
        if let per100g = product.per100g { food.per100g = per100g }
        food.servingStated = product.servingStated ?? true
        return food
    }

    static let numbersRevision = 3

    static func reconciled(_ food: MyFood, with fresh: MyFood) -> MyFood? {
        var fixed = fresh
        fixed.id = food.id
        fixed.name = food.name
        fixed.barcode = food.barcode ?? fresh.barcode
        fixed.addedAt = food.addedAt
        fixed.standsFor = food.standsFor
        fixed.uses = food.uses
        fixed.source = food.source
        fixed.packageGrams = fresh.packageGrams ?? food.packageGrams
        fixed.numbers = numbersRevision
        let same = close(food.per100g, fixed.per100g) && abs(food.servingGrams - fixed.servingGrams) < 0.01
            && food.servingStated == fixed.servingStated && food.packageGrams == fixed.packageGrams
        return same ? nil : fixed
    }

    static func fingerprint(_ food: MyFood) -> String {
        "\(food.id.uuidString)|\(Int((food.per100g.calories * 10).rounded()))|\(Int((food.servingGrams * 10).rounded()))|\(food.servingStated)"
    }

    static func repaired(_ item: MealItem, from old: MyFood, to new: MyFood) -> MealItem? {
        guard let reference = item.reference, reference.id == old.reference.id,
              close(reference.per100g, old.per100g), !close(old.per100g, new.per100g) else { return nil }
        var fixed = item
        fixed.reference = new.reference
        if let grams = item.grams, close(item.macros, old.reference.macros(grams: grams)) {
            fixed.macros = new.reference.macros(grams: grams)
        }
        return fixed
    }

    private static func close(_ a: NutritionMacros, _ b: NutritionMacros) -> Bool {
        abs(a.calories - b.calories) < 0.5 && abs(a.proteinGrams - b.proteinGrams) < 0.1
            && abs(a.carbohydrateGrams - b.carbohydrateGrams) < 0.1 && abs(a.fatGrams - b.fatGrams) < 0.1
    }

    static func serving(_ text: String) -> (label: String, grams: Double)? {
        let lower = text.lowercased()
        guard let range = lower.range(of: #"(\d+(?:\.\d+)?)\s*(?:g|grams?)\b"#, options: .regularExpression) else { return nil }
        let digits = lower[range].prefix { $0.isNumber || $0 == "." }
        guard let grams = Double(digits), grams > 0 else { return nil }
        let before = lower.components(separatedBy: "(").first?
            .replacingOccurrences(of: #"(\d+(?:\.\d+)?)\s*(?:g|grams?)\b"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces) ?? ""
        return (before.isEmpty ? "\(Int(grams.rounded())) g" : before, grams)
    }

    static func food(label: ParsedNutritionLabel, name: String, barcode: String?) -> MyFood {
        MyFood(name: name, barcode: barcode, per100g: label.per100g, servingLabel: label.servingLabel,
               servingGrams: label.servingGrams, packageGrams: label.packageGrams, source: .label)
    }

    static func uses(in meals: [MealEntry]) -> [UUID: [MyFood.Use]] {
        var out: [UUID: [MyFood.Use]] = [:]
        for meal in meals {
            for item in meal.items {
                guard let id = item.reference?.id, id.hasPrefix(referencePrefix),
                      let uuid = UUID(uuidString: String(id.dropFirst(referencePrefix.count))),
                      let grams = item.grams, grams > 0 else { continue }
                out[uuid, default: []].append(MyFood.Use(at: meal.date, grams: grams))
            }
        }
        return out.mapValues { Array($0.sorted { $0.at < $1.at }.suffix(keptUses)) }
    }

    static func noting(_ food: MyFood, standsFor name: String) -> MyFood {
        var food = food
        let key = key(name)
        let shared = GroundedFoodEstimate.words(name).intersection(GroundedFoodEstimate.words(food.name))
        if !key.isEmpty, !shared.isEmpty, key != Self.key(food.name), !food.standsFor.contains(key) {
            food.standsFor.append(key)
        }
        return food
    }

    static func typicalGrams(_ food: MyFood, now: Date = Date()) -> Double? {
        let weighted = food.uses.filter { $0.grams > 0 }
            .map { (grams: $0.grams, weight: recency($0.at, now: now)) }
            .sorted { $0.grams < $1.grams }
        let total = weighted.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var running = 0.0
        for item in weighted {
            running += item.weight
            if running >= total / 2 { return item.grams }
        }
        return weighted.last?.grams
    }

    private static func recency(_ date: Date, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(date)) / 86_400
        return pow(0.5, days / halfLife)
    }

    static func rank(_ food: MyFood, now: Date = Date()) -> Double {
        let used = food.uses.reduce(0) { $0 + recency($1.at, now: now) }
        let purchases = food.bought.isEmpty ? [food.addedAt] : food.bought
        let bought = purchases.reduce(0) { $0 + pow(0.5, max(0, now.timeIntervalSince($1)) / 86_400 / purchaseHalfLife) }
        return used + 0.5 * bought
    }

    static func purchased(_ food: MyFood, at date: Date = Date(), calendar: Calendar = .current) -> MyFood {
        var food = food
        guard !food.bought.contains(where: { calendar.isDate($0, inSameDayAs: date) }) else { return food }
        food.bought = Array((food.bought + [date]).sorted().suffix(keptPurchases))
        return food
    }

    static func justBought(_ foods: [MyFood], now: Date = Date()) -> [MyFood] {
        foods.filter { food in
            let since = now.timeIntervalSince(food.lastBought) / 86_400
            guard since >= 0, since <= justBoughtDays else { return false }
            return (food.lastUsed ?? .distantPast) < food.lastBought
        }
        .sorted { $0.lastBought > $1.lastBought }
    }

    static func ranked(_ foods: [MyFood], now: Date = Date()) -> [MyFood] {
        foods.sorted { rank($0, now: now) > rank($1, now: now) }
    }

    static func usualNames(_ foods: [MyFood], limit: Int = 12, now: Date = Date()) -> [String] {
        let fresh = Set(justBought(foods, now: now).map(\.id))
        return Array(ranked(foods.filter { !$0.uses.isEmpty || fresh.contains($0.id) }, now: now).prefix(limit).map(\.name))
    }

    static func match(_ name: String, in foods: [MyFood], now: Date = Date()) -> MyFood? {
        let key = key(name)
        guard !key.isEmpty else { return nil }
        let candidates = foods.filter { food in
            food.standsFor.contains(key) || Self.key(food.name) == key
                || (GroundedFoodEstimate.covers(query: name, name: food.name)
                    && GroundedFoodEstimate.namesTheKind(query: name, product: food.name))
        }
        return candidates.max { a, b in
            let aExact = a.standsFor.contains(key) || Self.key(a.name) == key
            let bExact = b.standsFor.contains(key) || Self.key(b.name) == key
            if aExact != bExact { return !aExact }
            return rank(a, now: now) < rank(b, now: now)
        }
    }

    static func foodMatch(_ food: MyFood) -> FoodMatch {
        FoodMatch(reference: food.reference, category: "My foods", portions: measures(food))
    }

    static func measures(_ food: MyFood) -> [FoodPortion] {
        var portions: [FoodPortion] = []
        if food.servingStated, food.servingGrams > 0 {
            portions.append(FoodPortion(label: servingMeasure(food.servingLabel), grams: food.servingGrams))
        }
        if let package = food.packageGrams, package > 0, package != food.servingGrams || !food.servingStated {
            portions.append(FoodPortion(label: "1 package", grams: package))
        }
        return portions
    }

    static func servingMeasure(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, BarcodeProductLookup.grams(in: trimmed) == nil else { return "1 serving" }
        return trimmed.first?.isNumber == true ? trimmed : "1 \(trimmed)"
    }

    static func food(id: String, in foods: [MyFood]) -> FoodMatch? {
        guard id.hasPrefix(referencePrefix), let uuid = UUID(uuidString: String(id.dropFirst(referencePrefix.count))),
              let food = foods.first(where: { $0.id == uuid }) else { return nil }
        return foodMatch(food)
    }

    static func item(name: String, quantity: String, in foods: [MyFood], now: Date = Date()) -> MealItem? {
        guard let food = match(name, in: foods, now: now) else { return nil }
        let measures = foodMatch(food).portions
        let stated = PortionGrams.grams(FoodPhrase.quantity(quantity), portions: measures, food: name)
        if stated == nil, !food.servingStated, typicalGrams(food, now: now) == nil { return nil }
        let grams = stated ?? typicalGrams(food, now: now) ?? food.servingGrams
        let serving = stated != nil ? quantity : (typicalGrams(food, now: now) != nil ? "your usual" : food.servingLabel)
        return MealItem(name: GroundedFoodEstimate.displayName(name),
                        serving: GroundedFoodEstimate.serving(serving, grams: grams),
                        macros: food.reference.macros(grams: grams), confidence: 1.0, grams: grams,
                        reference: food.reference)
    }

    static func grams(estimated: Double?, usual: Double?) -> Double? {
        guard let usual else { return estimated }
        guard let estimated, estimated > 0 else { return usual }
        return (0.5...2).contains(estimated / usual) ? usual : estimated
    }
}

enum ScanCorrection {
    enum Target: Equatable {
        case item(UUID)
        case ask
    }

    static func target(foodName: String, standsFor: [String] = [], items: [(id: UUID, name: String)]) -> Target {
        guard !items.isEmpty else { return .ask }
        if items.count == 1 { return .item(items[0].id) }
        let remembered = items.filter { standsFor.contains(MyFoods.key($0.name)) }
        if remembered.count == 1 { return .item(remembered[0].id) }
        let scored = score(foodName: foodName, standsFor: standsFor, items: items).filter(\.isKind)
        guard let best = scored.first else { return .ask }
        if scored.count == 1 || scored[1].overlap < best.overlap { return .item(best.id) }
        return .ask
    }

    static func ranked(foodName: String, standsFor: [String] = [], items: [(id: UUID, name: String)]) -> [UUID] {
        score(foodName: foodName, standsFor: standsFor, items: items).map(\.id)
    }

    private struct Score {
        var id: UUID
        var isKind: Bool
        var overlap: Int
    }

    private static func score(foodName: String, standsFor: [String], items: [(id: UUID, name: String)]) -> [Score] {
        let foodWords = significant(GroundedFoodEstimate.words(foodName))
            .union(standsFor.flatMap { $0.split(separator: " ").map(String.init) })
        let foodKinds = Set(foodWords.compactMap(kind))
        let scored = items.map { item -> Score in
            let words = significant(GroundedFoodEstimate.words(item.name))
            let head = GroundedFoodEstimate.headNoun(item.name)
            let isKind = head.map { foodWords.contains($0) || kind($0).map(foodKinds.contains) == true } ?? false
            return Score(id: item.id, isKind: isKind, overlap: words.intersection(foodWords).count)
        }
        return scored.enumerated().sorted { a, b in
            if a.element.isKind != b.element.isKind { return a.element.isKind }
            if a.element.overlap != b.element.overlap { return a.element.overlap > b.element.overlap }
            return a.offset < b.offset
        }.map(\.element)
    }

    private static func significant(_ words: Set<String>) -> Set<String> { words.filter { $0.count > 1 } }

    private static let kinds: [String: Set<String>] = [
        "pasta": ["pasta", "gnocchi", "noodle", "spaghetti", "penne", "ravioli", "tortellini", "macaroni", "mac",
                  "fettuccine", "linguine", "rigatoni", "fusilli", "orzo", "lasagna", "lasagne", "ramen", "udon"],
        "bread": ["bread", "toast", "bagel", "bun", "roll", "tortilla", "wrap", "pita", "naan", "baguette", "sourdough"],
        "cereal": ["cereal", "granola", "oat", "oatmeal", "muesli", "porridge"],
        "yogurt": ["yogurt", "yoghurt", "skyr"],
        "snack": ["chip", "crisp", "cracker", "pretzel"],
        "rice": ["rice", "risotto", "pilaf"],
        "dumpling": ["dumpling", "gyoza", "potsticker", "wonton", "bao"],
        "soup": ["soup", "stew", "chili", "broth"],
    ]

    private static func kind(_ word: String) -> String? {
        kinds.first { $0.value.contains(word) }?.key
    }

    static let step = 0.25

    static func item(food: MyFood, grams: Double, id: UUID = UUID()) -> MealItem {
        MealItem(id: id, name: food.name, serving: FoodSearch.serving(amount(grams: grams, of: food)),
                 macros: food.reference.macros(grams: grams), confidence: 1.0, grams: grams, reference: food.reference)
    }

    static func amount(grams: Double, of food: MyFood) -> FoodSearch.Amount {
        if food.servingStated, food.servingGrams > 0, grams > 0 {
            let count = grams / food.servingGrams
            let quarters = (count * 4).rounded() / 4
            if quarters >= 0.25, abs(quarters - count) <= count * 0.02 {
                let serving = FoodPortion(label: MyFoods.servingMeasure(food.servingLabel), grams: food.servingGrams)
                return FoodSearch.Amount(count: quarters, unit: .portion(serving))
            }
        }
        return FoodSearch.Amount(count: grams.rounded(), unit: .grams)
    }

    static func startingGrams(photoServings: Double?, food: MyFood, estimatedGrams: Double?, now: Date = Date()) -> Double {
        if food.servingStated, let photoServings, photoServings > 0 { return photoServings * food.servingGrams }
        if let usual = MyFoods.typicalGrams(food, now: now) { return usual }
        if let estimatedGrams, estimatedGrams > 0 { return estimatedGrams }
        return food.servingStated ? food.servingGrams : 0
    }
}
#endif
