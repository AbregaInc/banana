#if BANANA_MODULE_FOOD
import Foundation

struct AssistantNutritionSurface: Codable, Equatable {
    var revision: Int
    var metric: Metric
    var start: String
    var end: String
    var weekdaysOnly: Bool
    var compare: Bool
    var search: String
    var selectedDay: String?
    var draftMealID: String?
    var draftDate: String?
    var draftID: String? = nil
    var spokenRevision: Int? = nil
    var touchID: String? = nil

    enum MealReview: Equatable {
        case chart
        case draft(MealEntry, Date, UUID)
        case saved(MealEntry)
        case unavailable
    }

    var hasMealReview: Bool { draftID != nil || draftMealID != nil }

    func mealReview(in meals: [MealEntry]) -> MealReview {
        guard hasMealReview else { return .chart }
        guard let operation = draftID.flatMap(UUID.init(uuidString:)) else { return .unavailable }
        if let saved = meals.first(where: { $0.id == operation }) { return .saved(saved) }
        guard let id = draftMealID.flatMap(UUID.init(uuidString:)),
              let meal = meals.first(where: { $0.id == id }),
              let draftDate, let date = try? AssistantNutrition.date(draftDate) else { return .unavailable }
        return .draft(meal, date, operation)
    }

    func spokenResult(since previous: Self?, allowed: Bool, containsMeal: (UUID) -> Bool) -> String? {
        guard allowed, spokenRevision == revision, revision > (previous?.revision ?? 0), (try? AssistantNutrition.validate(self)) != nil else { return nil }
        if draftID != nil || draftDate != nil || draftMealID != nil {
            guard let raw = draftID, let draft = UUID(uuidString: raw),
                  let source = draftMealID, let meal = UUID(uuidString: source),
                  draft != (previous?.draftID).flatMap(UUID.init(uuidString:)),
                  containsMeal(meal), !containsMeal(draft) else { return nil }
            return "There’s a meal draft to review."
        }
        return "Your \(metric.title.lowercased()) chart is ready."
    }

    enum Metric: String, Codable, CaseIterable {
        case protein, calories, carbs, fat
        var title: String {
            switch self { case .protein: "Protein"; case .calories: "Calories"; case .carbs: "Carbohydrates"; case .fat: "Fat" }
        }
        var unit: String { self == .calories ? "kcal" : "g" }
        func value(_ macros: NutritionMacros) -> Double {
            switch self { case .protein: macros.proteinGrams; case .calories: macros.calories; case .carbs: macros.carbohydrateGrams; case .fat: macros.fatGrams }
        }
    }
}

enum AssistantNutrition {
    static func comparisonMessage(_ days: [Day], surface: AssistantNutritionSurface) -> String? {
        guard surface.compare, days.allSatisfy({ $0.previous == nil }) else { return nil }
        return surface.weekdaysOnly || !surface.search.isEmpty
            ? "No matching meals in the previous period."
            : "No meals logged in the previous period."
    }

    static func summary(_ days: [AssistantNutrition.Day], surface: AssistantNutritionSurface) -> String {
        let logged = days.filter { $0.value != nil }
        let total = logged.compactMap(\.value).reduce(0, +)
        let start = (try? AssistantNutrition.date(surface.start)) ?? Date()
        let end = (try? AssistantNutrition.date(surface.end)) ?? start
        let range = (start..<max(end, start)).formatted(.interval.month(.abbreviated).day())
        guard !logged.isEmpty else {
            return (surface.search.isEmpty ? "No meals logged" : "No matching meals") + " · " + range
        }
        return "\(total.formatted(.number.precision(.fractionLength(0...1)))) \(surface.metric.unit) · \(logged.count) of \(days.count) days logged · \(range)"
    }

    struct Day: Identifiable {
        var id: String
        var date: Date
        var isVisible: Bool
        var value: Double?
        var previousDate: Date
        var previous: Double?
        var meals: [MealEntry]
        var previousMeals: [MealEntry]
    }

    static func sampleCounts(_ series: [Day], matching isSample: (MealEntry) -> Bool) -> (current: Int, prior: Int) {
        let current = series.lazy.filter(\.isVisible).flatMap(\.meals).count(where: isSample)
        let prior = series.lazy.flatMap(\.previousMeals).count(where: isSample)
        return (current, prior)
    }

    static func calendar(_ zone: TimeZone = .current) -> Calendar { AssistantLocalDay.calendar(zone) }
    static func key(_ date: Date, calendar: Calendar = calendar()) -> String { AssistantLocalDay.key(date, calendar: calendar) }
    static func date(_ text: String, calendar: Calendar = calendar()) throws -> Date { try AssistantLocalDay.date(text, calendar: calendar) }

    static func resolve(_ value: AssistantNutritionSurface, period: String?, now: Date = Date(), calendar: Calendar = calendar()) throws -> AssistantNutritionSurface {
        guard let period else { return value }
        var value = value
        let today = calendar.startOfDay(for: now)
        let month = calendar.date(from: calendar.dateComponents([.year, .month], from: today))!
        let start: Date, end: Date
        switch period {
        case "this_month": start = month; end = today
        case "last_month":
            start = calendar.date(byAdding: .month, value: -1, to: month)!
            end = calendar.date(byAdding: .day, value: -1, to: month)!
        case "this_week": start = calendar.dateInterval(of: .weekOfYear, for: today)!.start; end = today
        case "last_week":
            let current = calendar.dateInterval(of: .weekOfYear, for: today)!.start
            start = calendar.date(byAdding: .day, value: -7, to: current)!
            end = calendar.date(byAdding: .day, value: -1, to: current)!
        case "last_7_days": start = calendar.date(byAdding: .day, value: -6, to: today)!; end = today
        case "last_30_days": start = calendar.date(byAdding: .day, value: -29, to: today)!; end = today
        default: throw AssistantFailure(message: "That nutrition period is not supported.")
        }
        value.start = key(start, calendar: calendar); value.end = key(end, calendar: calendar)
        return value
    }

    static func validate(_ value: AssistantNutritionSurface, calendar: Calendar = calendar()) throws {
        let start = try date(value.start, calendar: calendar)
        let end = try date(value.end, calendar: calendar)
        guard !dates(from: start, through: end, calendar: calendar).isEmpty, value.search.count <= 120 else {
            throw AssistantFailure(message: "Choose a nutrition range of one to 93 days and a shorter search.")
        }
        if let selected = value.selectedDay {
            let day = try date(selected, calendar: calendar)
            guard day >= start, day <= end,
                  !value.weekdaysOnly || !calendar.isDateInWeekend(day) else {
                throw AssistantFailure(message: "Select a day in the visible chart.")
            }
        }
        if let id = value.draftMealID {
            guard UUID(uuidString: id) != nil, let day = value.draftDate else {
                throw AssistantFailure(message: "Choose a meal and date for the draft.")
            }
            _ = try date(day, calendar: calendar)
        }
    }

    static func days(_ surface: AssistantNutritionSurface, meals: [MealEntry], calendar: Calendar = calendar()) -> [Day] {
        timeline(surface, meals: meals, calendar: calendar).filter(\.isVisible)
    }

    private static func dates(from start: Date, through end: Date, calendar: Calendar) -> [Date] {
        var dates = [Date]()
        var date = calendar.startOfDay(for: start)
        while date <= end {
            guard dates.count < 93, let next = calendar.dateInterval(of: .day, for: date)?.end, next > date else { return [] }
            dates.append(date)
            date = next
        }
        return dates
    }

    static func timeline(_ surface: AssistantNutritionSurface, meals: [MealEntry], calendar: Calendar = calendar()) -> [Day] {
        guard let start = try? date(surface.start, calendar: calendar),
              let end = try? date(surface.end, calendar: calendar), start <= end else { return [] }
        let current = dates(from: start, through: end, calendar: calendar)
        guard !current.isEmpty, let upper = calendar.dateInterval(of: .day, for: end)?.end else { return [] }
        var lower = current[0]
        var prior = [Date]()
        for _ in current {
            lower = calendar.startOfDay(for: lower.addingTimeInterval(-1))
            prior.append(lower)
        }
        let matches = GenericFoodCatalog.nameFilter(surface.search)
        let filtered = meals.filter { meal in
            guard meal.date >= lower, meal.date < upper else { return false }
            return surface.search.isEmpty || matches(meal.name) || meal.items.contains { matches($0.name) }
        }
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        return zip(current, prior.reversed()).map { day, earlier in
            let visible = !surface.weekdaysOnly || !calendar.isDateInWeekend(day)
            let entries = visible ? (groups[day] ?? []).sorted { $0.date < $1.date } : []
            let previous = surface.weekdaysOnly && calendar.isDateInWeekend(earlier) ? [] : groups[earlier] ?? []
            return Day(id: key(day, calendar: calendar), date: day, isVisible: visible,
                       value: entries.isEmpty ? nil : entries.reduce(0) { $0 + surface.metric.value($1.totals) },
                       previousDate: earlier,
                       previous: previous.isEmpty ? nil : previous.reduce(0) { $0 + surface.metric.value($1.totals) },
                       meals: entries, previousMeals: previous)
        }
    }

}
#endif
