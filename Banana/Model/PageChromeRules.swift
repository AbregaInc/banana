import Foundation

enum ReviewSubject: String, CaseIterable, Identifiable, Codable, Sendable {
    case fitness, sleep, food, listening
    var id: String { rawValue }

    var title: String {
        switch self {
        case .fitness: "Fitness"
        case .sleep: "Sleep"
        case .food: "Food"
        case .listening: "Listening"
        }
    }

    var symbol: String {
        switch self {
        case .fitness: "figure.run"
        case .sleep: "bed.double.fill"
        case .food: "fork.knife"
        case .listening: "headphones"
        }
    }

    static func ordered(for section: AppSection) -> [ReviewSubject] {
        guard let first = section.reviewSubject else { return allCases }
        return [first] + allCases.filter { $0 != first }
    }
}

extension AppSection {
    var reviewSubject: ReviewSubject? {
        switch self {
        case .workouts, .trends: .fitness
        case .sleep: .sleep
        case .nutrition: .food
        case .library: .listening
        case .plan, .mail, .notes, .routines, .settings, .review, .assistant: nil
        }
    }
}

enum ReviewSpan: String, CaseIterable, Identifiable, Codable, Sendable {
    case week, month, year
    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var granularity: RhythmGranularity {
        switch self {
        case .week: .week
        case .month: .month
        case .year: .year
        }
    }

    #if BANANA_MODULE_WORKOUTS
    var trendWindow: TrendWindow { TrendWindow(granularity) }
    #endif
}

enum DateLineWording {
    static func parts(current: String, dates: String, isCurrent: Bool) -> (name: String, dates: String?) {
        isCurrent ? (current, dates) : (dates, nil)
    }

    static func step(forSwipe translation: CGFloat) -> Int {
        translation < 0 ? 1 : -1
    }
}

enum ReviewMath {
    static func perDay(_ items: [(date: Date, value: Double)], from start: Date, to end: Date,
                       calendar: Calendar = .current) -> [(day: Date, value: Double)] {
        var totals: [Date: Double] = [:]
        for item in items where item.date >= start && item.date < end {
            totals[calendar.startOfDay(for: item.date), default: 0] += item.value
        }
        var days: [(day: Date, value: Double)] = []
        var day = calendar.startOfDay(for: start)
        while day < end {
            days.append((day, totals[day] ?? 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return days
    }

    static func averageOfLoggedDays(_ values: [Double]) -> Double? {
        let logged = values.filter { $0 > 0 }
        return logged.isEmpty ? nil : logged.reduce(0, +) / Double(logged.count)
    }

    static func monthlyAverages(_ days: [(day: Date, value: Double)],
                                calendar: Calendar = .current) -> [(day: Date, value: Double)] {
        let grouped = Dictionary(grouping: days) { calendar.dateInterval(of: .month, for: $0.day)?.start ?? $0.day }
        return grouped.map { (day: $0.key, value: averageOfLoggedDays($0.value.map(\.value)) ?? 0) }
            .sorted { $0.day < $1.day }
    }

    static func clock(minutes: Double) -> String { DS.duration(minutes: minutes) }
}

enum AddKind: String, CaseIterable, Identifiable, Sendable {
    case event, reminder, alarm
    case recentMeal, describeMeal, searchFood, scanFood, mealPhotos, mealByHand, groceries, supplement
    case recordNote, writeNote
    case podcast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .event: "Event"
        case .reminder: "Reminder"
        case .alarm: "Alarm"
        case .recentMeal: "Recent meals"
        case .describeMeal: "Describe"
        case .searchFood: "Search"
        case .scanFood: "Scan"
        case .mealPhotos: "Photos"
        case .mealByHand: "By hand"
        case .groceries: "Groceries"
        case .supplement: "Something you take"
        case .recordNote: "Record"
        case .writeNote: "Write"
        case .podcast: "Podcast"
        }
    }

    var symbol: String {
        switch self {
        case .event: "calendar.badge.plus"
        case .reminder: "checklist"
        case .alarm: "alarm"
        case .recentMeal: "clock.arrow.circlepath"
        case .describeMeal: "text.bubble"
        case .searchFood: "magnifyingglass"
        case .scanFood: "barcode.viewfinder"
        case .mealPhotos: "photo.on.rectangle.angled"
        case .mealByHand: "list.bullet.rectangle"
        case .groceries: "cart"
        case .supplement: "pills"
        case .recordNote: "mic.fill"
        case .writeNote: "square.and.pencil"
        case .podcast: "antenna.radiowaves.left.and.right"
        }
    }

    var section: AppSection {
        switch self {
        case .event, .reminder, .alarm: .plan
        case .recentMeal, .describeMeal, .searchFood, .scanFood, .mealPhotos, .mealByHand, .groceries, .supplement: .nutrition
        case .recordNote, .writeNote: .notes
        case .podcast: .library
        }
    }

    var nutritionSection: String? {
        switch self {
        case .recentMeal, .describeMeal, .searchFood, .scanFood, .mealPhotos, .mealByHand, .groceries: "Food"
        case .supplement: "Taken"
        default: nil
        }
    }

    var identifier: String {
        switch self {
        case .event: "mobile.week.add.event"
        case .reminder: "mobile.week.newTask"
        case .alarm: "mobile.week.add.alarm"
        case .recentMeal: "wellness.recentMeals"
        case .describeMeal: "wellness.textMeal"
        case .searchFood: "wellness.searchFood"
        case .scanFood: "wellness.barcodeMeal"
        case .mealPhotos: "wellness.photoMeal"
        case .mealByHand: "wellness.manualMeal"
        case .groceries: "add.groceries"
        case .supplement: "add.supplement"
        case .recordNote: "notes.capture"
        case .writeNote: "notes.write"
        case .podcast: "add.podcast"
        }
    }

    static func groups(for current: AppSection) -> [(section: AppSection, kinds: [AddKind])] {
        let order: [AppSection] = [.plan, .nutrition, .notes, .library]
        let sections = order.contains(current) ? [current] + order.filter { $0 != current } : order
        return sections.map { section in (section, allCases.filter { $0.section == section }) }
    }
}

enum BodyPage: String, CaseIterable, Sendable {
    case workouts = "Workouts", food = "Food", taken = "Taken"

    static func choices(wide: Bool) -> [BodyPage] { wide ? [.workouts, .food] : allCases }

    init(section: AppSection, nutritionSection: String?, wide: Bool = false) {
        if section.tabBarHome == .nutrition {
            self = !wide && nutritionSection == BodyPage.taken.rawValue ? .taken : .food
        } else {
            self = .workouts
        }
    }

    var section: AppSection { self == .workouts ? .workouts : .nutrition }

    var nutritionSection: String? { self == .workouts ? nil : rawValue }

    func title(wide: Bool) -> String { wide && self == .food ? AppSection.nutrition.title : rawValue }

    static let title = "Body"
    static let symbol = "heart.fill"

    static func holds(_ section: AppSection) -> Bool { section == .workouts || section == .nutrition }
}
