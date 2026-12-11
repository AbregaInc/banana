import Foundation

enum AppSection: String, Codable, CaseIterable, Identifiable {
    case plan, mail, workouts, sleep, trends, nutrition, notes, routines, library, review, assistant, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .plan: "Plan"
        case .mail:
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            FeatureAccessStore.network.allows("whatsapp") ? "Messages" : "Email"
            #else
            "Email"
            #endif
        case .workouts: "Workouts"
        case .sleep: "Sleep"
        case .trends: "Trends"
        case .nutrition: "Food"
        case .notes: "Notes"
        case .routines: "Routines"
        case .library: "Library"
        case .review: "Review"
        case .assistant: "Assistant"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .plan: "calendar"
        case .mail: "envelope.fill"
        case .workouts: "figure.run"
        case .sleep: "bed.double.fill"
        case .trends: "chart.line.uptrend.xyaxis"
        case .nutrition: "fork.knife"
        case .notes: "quote.bubble.fill"
        case .routines: "repeat"
        case .library: "headphones"
        case .review: "chart.bar.fill"
        case .assistant: "bubble.left.and.bubble.right.fill"
        case .settings: "gearshape.fill"
        }
    }

    var outlineSymbol: String { symbol.replacingOccurrences(of: ".fill", with: "") }

    static let iOSTabs: [AppSection] = [.plan, .mail, .workouts, .nutrition, .notes, .library]

    var tabBarHome: AppSection {
        switch self {
        case .sleep, .trends, .review: .workouts
        case .routines, .assistant, .settings: .plan
        default: self
        }
    }

    var sidebarHome: AppSection {
        switch self {
        case .sleep, .trends: .review
        default: self
        }
    }

    static let sidebar: [AppSection] = [.plan, .mail, .workouts, .nutrition, .notes, .routines, .library, .review, .assistant, .settings]
    static var macSidebar: [AppSection] {
        #if BANANA_AI
        sidebar.filter { $0 != .settings && $0 != .assistant }
        #else
        sidebar.filter { $0 != .settings }
        #endif
    }

    static func chosen(_ id: ID?, current: AppSection) -> AppSection {
        id.flatMap(AppSection.init(rawValue:)) ?? current
    }

    static var macShortcuts: [AppSection] { Array(macSidebar.filter { $0 != .settings }.prefix(9)) }

    init?(legacyRawValue: String) {
        switch legacyRawValue {
        case "rhythm": self = .workouts
        default: return nil
        }
    }
}
