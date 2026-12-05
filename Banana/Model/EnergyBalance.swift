#if BANANA_MODULE_FOOD
import Foundation

struct EnergyBalance: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case gathering
        case measured
        case doesNotAddUp
    }

    var status: Status
    var headline: String
    var detail: String?

    var weighIns: Int
    var weighInSpanDays: Int
    var fullyLoggedDays: Int
    var energyDays: Int

    var burnedPerDay: Double?
    var weightChangePerDay: Double?
    var impliedIntakePerDay: Double?
    var loggedPerDay: Double?
    var coverage: Double?
}

extension EnergyBalance {
    static let windowDays = 28
    static let minWeighInSpanDays = 21
    static let minWeighIns = 8
    static let minFullyLoggedDays = 10
    static let minEnergyDays = 21
    static let kcalPerKg = 7_700.0
    static let fullyLoggedShare = 0.7
    static let minPlausibleIntake = 1_000.0
    static let plausibleCoverage = 0.4...1.6

    static func compute(meals: [MealEntry], weightKg: [MetricPoint], activeKcal: [MetricPoint],
                        restingKcal: [MetricPoint], now: Date = Date(), calendar: Calendar = .current,
                        imperial: Bool = MetricKind.imperial, locale: Locale = .current) -> EnergyBalance? {
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -windowDays, to: today) else { return nil }
        func day(_ date: Date) -> Int? {
            guard let d = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day,
                  (0..<windowDays).contains(d) else { return nil }
            return d
        }
        func daily(_ points: [MetricPoint]) -> [Int: Double] {
            var totals: [Int: Double] = [:]
            for point in points { if let d = day(point.date) { totals[d, default: 0] += point.value } }
            return totals
        }

        var readings: [Int: [Double]] = [:]
        for point in weightKg where point.value > 0 {
            if let d = day(point.date) { readings[d, default: []].append(point.value) }
        }
        let weights = readings.mapValues { $0.reduce(0, +) / Double($0.count) }

        let active = daily(activeKcal), resting = daily(restingKcal)
        let burned = active.keys.sorted().compactMap { d in resting[d].map { active[d]! + $0 } }

        var logged: [Int: Double] = [:]
        for meal in meals { if let d = day(meal.date) { logged[d, default: 0] += meal.totals.calories } }
        let loggedDays = logged.keys.sorted().compactMap { logged[$0] }.filter { $0 > 0 }
        let full = fullyLogged(loggedDays)

        guard let first = weights.keys.min(), let last = weights.keys.max(),
              !loggedDays.isEmpty, !burned.isEmpty else { return nil }

        var balance = EnergyBalance(status: .gathering, headline: "", weighIns: weights.count,
                                    weighInSpanDays: last - first + 1, fullyLoggedDays: full.count,
                                    energyDays: burned.count)
        if let line = progressLine(balance) {
            balance.headline = line
            return balance
        }

        let slope = theilSenSlope(weights.keys.sorted().map { (x: Double($0), y: weights[$0]!) })
        let burnedPerDay = mean(burned)
        let implied = burnedPerDay + slope * kcalPerKg
        let loggedPerDay = mean(full)
        let coverage = implied > 0 ? loggedPerDay / implied : nil
        balance.burnedPerDay = burnedPerDay
        balance.weightChangePerDay = slope
        balance.impliedIntakePerDay = implied
        balance.loggedPerDay = loggedPerDay
        balance.coverage = coverage

        if implied >= minPlausibleIntake, let coverage, plausibleCoverage.contains(coverage) {
            balance.status = .measured
            balance.headline = headline(coverage: coverage)
            balance.detail = detail(burned: burnedPerDay, weightChangePerDay: slope, implied: implied,
                                    logged: loggedPerDay, imperial: imperial, locale: locale)
        } else {
            balance.status = .doesNotAddUp
            balance.headline = "Your logs and your weight don\u{2019}t add up"
            let logsFarShort = implied >= minPlausibleIntake && (coverage ?? 0) < plausibleCoverage.lowerBound
            balance.detail = logsFarShort
                ? "Your logs come to far less than your weight says you eat \u{2014} days only partly logged, or a swing in water weight, can do this."
                : "Your weight says you eat less than seems likely \u{2014} most often because the Watch missed some of what you burned."
        }
        return balance
    }

    static func fullyLogged(_ days: [Double]) -> [Double] {
        guard let median = median(days) else { return [] }
        return days.filter { $0 >= median * fullyLoggedShare }
    }

    static func theilSenSlope(_ points: [(x: Double, y: Double)]) -> Double {
        var slopes: [Double] = []
        for i in points.indices {
            for j in points.indices where j > i && points[j].x != points[i].x {
                slopes.append((points[j].y - points[i].y) / (points[j].x - points[i].x))
            }
        }
        return median(slopes) ?? 0
    }

    static func progressLine(_ balance: EnergyBalance) -> String? {
        if balance.weighInSpanDays < minWeighInSpanDays {
            let days = balance.weighInSpanDays == 1 ? "1 day" : "\(balance.weighInSpanDays) days"
            return "Needs \(minWeighInSpanDays / 7) weeks of weigh-ins \u{2014} \(days) so far"
        }
        if balance.weighIns < minWeighIns {
            return "Needs \(minWeighIns) weigh-ins in \(windowDays / 7) weeks \u{2014} \(balance.weighIns) so far"
        }
        if balance.fullyLoggedDays < minFullyLoggedDays {
            return "Needs \(minFullyLoggedDays) fully logged days \u{2014} \(balance.fullyLoggedDays) so far"
        }
        if balance.energyDays < minEnergyDays {
            return "Needs the Watch\u{2019}s energy on most days \u{2014} \(balance.energyDays) of the last \(windowDays) so far"
        }
        return nil
    }

    static func headline(coverage: Double) -> String {
        let percent = Int((coverage * 20).rounded()) * 5
        if percent == 100 { return "Your logs match what your weight says you eat" }
        if percent > 100 {
            return "Your logs come to about \(percent)% of what your weight says you eat \u{2014} they run high, or the Watch undercounts"
        }
        return "Your logs cover about \(percent)% of what your weight says you eat"
    }

    static func detail(burned: Double, weightChangePerDay: Double, implied: Double, logged: Double,
                       imperial: Bool, locale: Locale) -> String {
        func kcal(_ value: Double) -> String {
            (Int((value / 10).rounded()) * 10).formatted(.number.locale(locale))
        }
        let perWeek = weightChangePerDay * 7 * (imperial ? 2.204_622_6 : 1)
        let tenths = (perWeek * 10).rounded() / 10
        let weight: String
        if tenths == 0 {
            weight = "weight steady"
        } else {
            let amount = abs(tenths).formatted(.number.precision(.fractionLength(1)).locale(locale))
            weight = "weight \(tenths < 0 ? "down" : "up") \(amount) \(imperial ? "lb" : "kg") a week"
        }
        return "Over \(windowDays / 7) weeks: about \(kcal(burned)) kcal a day burned, \(weight) \u{2014} "
            + "so about \(kcal(implied)) eaten; you logged \(kcal(logged)) on fully logged days."
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}

#if DEBUG
extension EnergyBalance {
    enum Preview: String, CaseIterable, Sendable {
        case measured
        case over
        case off
        case gathering

        static func requested(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Preview? {
            guard let i = arguments.firstIndex(of: "--energy-balance") else { return nil }
            if i + 1 < arguments.count, let named = Preview(rawValue: arguments[i + 1]) { return named }
            return .measured
        }

        struct Sample {
            var meals: [MealEntry]
            var weightKg: [MetricPoint]
            var activeKcal: [MetricPoint]
            var restingKcal: [MetricPoint]
        }

        func sample(now: Date = Date(), calendar: Calendar = .current) -> Sample {
            let today = calendar.startOfDay(for: now)
            func date(_ daysAgo: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
                let day = calendar.date(byAdding: .day, value: -daysAgo, to: today) ?? today
                return calendar.date(byAdding: .minute, value: hour * 60 + minute, to: day) ?? day
            }
            func noise(_ d: Double) -> Double { sin(d * 12.9898) * 0.5 + sin(d * 4.1414) * 0.5 }
            func item(_ name: String, _ serving: String, _ kcal: Double) -> MealItem {
                MealItem(name: name, serving: serving,
                         macros: .init(calories: kcal, proteinGrams: kcal * 0.25 / 4,
                                       carbohydrateGrams: kcal * 0.45 / 4, fatGrams: kcal * 0.30 / 9),
                         confidence: 0.9)
            }
            let scale = self == .over ? 1.36 : 1
            let breakfasts = [("Oatmeal with banana", "1 bowl", 390.0), ("Eggs and toast", "2 eggs", 430.0),
                              ("Greek yogurt and granola", "1 cup", 370.0)]
            let lunches = [("Chicken grain bowl", "1 bowl", 640.0), ("Turkey sandwich", "1", 580.0),
                           ("Salmon salad", "1 plate", 610.0)]
            let dinners = [("Pasta with pesto", "1 plate", 810.0), ("Steak and potatoes", "1 plate", 850.0),
                           ("Tofu stir-fry", "1 bowl", 745.0)]

            var meals: [MealEntry] = []
            var weight: [MetricPoint] = [], active: [MetricPoint] = [], resting: [MetricPoint] = []
            for daysAgo in 1...EnergyBalance.windowDays {
                let d = Double(daysAgo)
                let weighs = self == .gathering ? daysAgo <= 9 : daysAgo % 5 != 2
                if weighs {
                    weight.append(MetricPoint(date: date(daysAgo), value: 80.6 + d * 0.3 / 7 + 0.35 * noise(d)))
                }
                if self == .off {
                    active.append(MetricPoint(date: date(daysAgo), value: 180 + 40 * noise(d + 3)))
                    resting.append(MetricPoint(date: date(daysAgo), value: 760 + 60 * noise(d + 7)))
                } else {
                    active.append(MetricPoint(date: date(daysAgo), value: 640 + 110 * noise(d + 3)))
                    resting.append(MetricPoint(date: date(daysAgo), value: 1_810 + 20 * noise(d + 7)))
                }
                if [8, 16, 23].contains(daysAgo) { continue }
                let partial = [4, 11, 19].contains(daysAgo)
                let menu = daysAgo % 3
                let slot = daysAgo * 10
                func meal(_ offset: Int, _ hour: Int, _ minute: Int, _ food: (String, String, Double)) -> MealEntry {
                    MealEntry(id: Self.id(slot + offset), date: date(daysAgo, hour, minute),
                              items: [item(food.0, food.1, (food.2 * scale).rounded())], source: .text)
                }
                meals.append(meal(1, 8, 0, breakfasts[menu]))
                if partial { continue }
                meals.append(meal(2, 12, 45, lunches[(menu + 1) % 3]))
                meals.append(meal(3, 19, 15, dinners[(menu + 2) % 3]))
            }
            return Sample(meals: meals, weightKg: weight, activeKcal: active, restingKcal: resting)
        }

        private static func id(_ slot: Int) -> UUID {
            UUID(uuidString: String(format: "EB000000-0000-4000-8000-%012d", slot))!
        }
    }
}
#endif
#endif
