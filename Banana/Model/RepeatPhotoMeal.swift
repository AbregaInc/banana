#if BANANA_MODULE_FOOD
import Foundation

enum RepeatPhotoMeal {
    static let threshold: Float = 0.60

    static let ratio: Float = 0.80

    static let suggestionRatio: Float = 0.82

    static let lookback: TimeInterval = 120 * 86_400

    static let tie: Float = 0.01

    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return .infinity }
        var sum: Float = 0
        for i in a.indices {
            let d = a[i] - b[i]
            sum += d * d
        }
        return sum.squareRoot()
    }

    static func mealDistance(_ a: [[Float]], _ b: [[Float]]) -> Float {
        guard !a.isEmpty, !b.isEmpty else { return .infinity }
        func farthest(_ from: [[Float]], _ to: [[Float]]) -> Float {
            from.map { print in to.map { distance(print, $0) }.min() ?? .infinity }.max() ?? .infinity
        }
        return max(farthest(a, b), farthest(b, a))
    }

    static func isCandidate(_ meal: MealEntry, now: Date) -> Bool {
        !meal.items.isEmpty && !meal.photoIDs.isEmpty && now.timeIntervalSince(meal.date) <= lookback
    }

    static func sameMeal(_ a: MealEntry, _ b: MealEntry) -> Bool {
        if a.id == b.id { return true }
        func key(_ text: String) -> String? {
            let key = RepeatMeal.normalized(text)
            return key.count >= 3 ? key : nil
        }
        if let name = key(a.name), name == key(b.name) { return true }
        if let note = key(a.note), note == key(b.note) { return true }
        let foods = { (meal: MealEntry) in Set(meal.items.map { RepeatMeal.normalized($0.name) }) }
        return !a.items.isEmpty && foods(a) == foods(b)
    }

    static func sameKind(_ a: MealEntry, _ b: MealEntry) -> Bool {
        if sameMeal(a, b) { return true }
        let (x, y) = (saidWords(a), saidWords(b))
        guard !x.isEmpty, !y.isEmpty else { return false }
        return 2 * x.intersection(y).count >= min(x.count, y.count)
    }

    static func saidWords(_ meal: MealEntry) -> Set<String> {
        GroundedFoodEstimate.words(meal.name + " " + meal.note)
            .filter { $0.count > 2 }
            .subtracting(mealWords)
    }

    private static let mealWords: Set<String> = ["breakfast", "brunch", "lunch", "dinner", "supper", "snack", "meal",
                                                 "bowl", "dish", "plate", "cup", "cups", "tsp", "tbsp", "slice",
                                                 "slices", "piece", "pieces", "half", "fat", "non", "also", "each", "some"]

    struct Nearest {
        var meal: MealEntry
        var distance: Float
        var nextDifferent: Float?
    }

    static func nearest(_ prints: [[Float]], among candidates: [(meal: MealEntry, prints: [[Float]])],
                        alike: (MealEntry, MealEntry) -> Bool = sameMeal) -> Nearest? {
        let scored = candidates
            .map { (meal: $0.meal, distance: mealDistance(prints, $0.prints)) }
            .filter { $0.distance.isFinite }
        guard let closest = scored.map(\.distance).min(),
              let best = scored.filter({ $0.distance <= closest + tie }).max(by: { $0.meal.date < $1.meal.date })
        else { return nil }
        let different = scored.filter { !alike($0.meal, best.meal) }.map(\.distance).min()
        return Nearest(meal: best.meal, distance: best.distance, nextDifferent: different)
    }

    static func match(_ prints: [[Float]], candidates: [(meal: MealEntry, prints: [[Float]])],
                      now: Date = Date()) -> (meal: MealEntry, distance: Float)? {
        match(prints, candidates: candidates, now: now, alike: sameMeal, ratio: ratio)
    }

    static func suggestion(_ prints: [[Float]], candidates: [(meal: MealEntry, prints: [[Float]])],
                           now: Date = Date()) -> String? {
        match(prints, candidates: candidates, now: now, alike: sameKind, ratio: suggestionRatio)
            .flatMap { suggestedWords($0.meal) }
    }

    private static func match(_ prints: [[Float]], candidates: [(meal: MealEntry, prints: [[Float]])], now: Date,
                              alike: (MealEntry, MealEntry) -> Bool, ratio: Float) -> (meal: MealEntry, distance: Float)? {
        let eligible = candidates.filter { isCandidate($0.meal, now: now) && $0.prints.count == $0.meal.photoIDs.count }
        guard let near = nearest(prints, among: eligible, alike: alike), near.distance < threshold else { return nil }
        if let next = near.nextDifferent, near.distance >= ratio * next { return nil }
        return (near.meal, near.distance)
    }

    static func suggestedWords(_ past: MealEntry) -> String? {
        [past.note, past.name]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    static func wordsAgree(_ note: String, with past: MealEntry) -> Bool {
        let said = GroundedFoodEstimate.words(note).filter { $0.count > 2 }
        guard !said.isEmpty else { return true }
        let theirs = GroundedFoodEstimate.words(([past.name, past.note] + past.items.map(\.name)).joined(separator: " "))
        return !said.isDisjoint(with: theirs)
    }

    static func proposal(copying past: MealEntry, calendar: Calendar = .current) -> MealProposal {
        let items = past.items.map { old -> MealItem in
            var copy = old
            copy.id = UUID()
            return copy
        }
        let name = past.name.isEmpty ? GroundedFoodEstimate.mealName("", items: items) : past.name
        let estimate = MealEstimate(estimator: GroundedFoodEstimate.version, from: .repeatedPhoto,
                                    foods: items.map { EstimatedFood($0, amount: .repeated) })
        return MealProposal(name: name, items: items, warnings: [warning(for: past, calendar: calendar)],
                            estimator: GroundedFoodEstimate.version, estimate: estimate, repeatOf: past.id)
    }

    static func warning(for past: MealEntry, calendar: Calendar = .current) -> String {
        "Looks like your \(past.date.formatted(.dateTime.weekday(.wide).month().day())) \(mealWord(at: past.date, calendar: calendar))"
    }

    static func mealWord(at date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<11: "breakfast"
        case 11..<15: "lunch"
        case 17..<22: "dinner"
        default: "meal"
        }
    }

    static func notTheSame(_ item: MealInboxItem) -> MealInboxItem {
        var item = item
        item.notTheSame = true
        item.state = .ready
        item.proposal = nil
        item.failure = nil
        return item
    }
}
#endif
