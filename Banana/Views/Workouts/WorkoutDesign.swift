#if BANANA_MODULE_WORKOUTS
import SwiftUI

enum WorkoutMetrics {
    static let cardRadius: CGFloat = DS.Radius.card
    static let rowPadding: CGFloat = DS.Space.m
    static let cardPadding: CGFloat = DS.Space.l
    static let sectionSpacing: CGFloat = 20
    static let listRowSpacing: CGFloat = 8
    static let chartHeight: CGFloat = 180
    static let heroGlyphSize: CGFloat = 44
    static let rowGlyphSize: CGFloat = 40

    static let rowTitleWidth: CGFloat = 200
    static let rowVisualWidth: CGFloat = 130
    static let rowVisualHeight: CGFloat = 40
    static let rowMetricColumnWidths: [CGFloat] = [64, 80, 84, 66]
    static let rowMetricSpacing: CGFloat = 16

    static let navColumnMaxWidth: CGFloat = 640
    static let listContentMaxWidth: CGFloat = 1040
    static let detailContentMaxWidth: CGFloat = 900
}

enum WorkoutType {
    static let sectionLabel = Font.headline
    static let groupHeader = Font.subheadline.weight(.semibold)
    static let groupHeaderDetail = Font.caption
    static let rowTitle = Font.body.weight(.semibold)
    static let rowSubtitle = Font.caption
    static let rowMetricValue = Font.callout.weight(.medium).monospacedDigit()
    static let rowMetricLabel = DS.Typeface.small(.semibold)
    static let stripValue = Font.title3.weight(.semibold).monospacedDigit()
    static let stripLabel = Font.caption2.weight(.semibold)
    static let heroActivity = Font.title2.weight(.bold)
    static let heroWhen = Font.subheadline
    static let chartTitle = Font.subheadline.weight(.semibold)
    static let badge = Font.caption2.weight(.semibold)
}

enum WorkoutPalette {
    static let accent = DS.Palette.accent
    static let heartRate = Color.red
    static let speed = Color.cyan
    static let elevation = Color.green
    static let cadence = Color.mint
    static let derivedCadence = Color.mint
    static let power = Color.yellow
    static let strideLength = Color.indigo
    static let verticalOscillation = Color.purple
    static let groundContact = Color.teal
    static let strokeRate = Color.blue
    static let motionSignature = Color.indigo
    static let spectrogramLow = Color.blue
    static let spectrogramHigh = DS.Palette.accent
    static let good = DS.Palette.success
    static let bad = DS.Palette.danger
    static let neutral = Color.secondary
    static let healthSource = Color.pink
    static let routeGradient: [Color] = [.blue, .cyan, .green, .yellow, .orange]
    static let handPathEffortGradient: [Color] = [
        Color(red: 0.09, green: 0.09, blue: 0.28),
        Color(red: 0.42, green: 0.10, blue: 0.46),
        Color(red: 0.78, green: 0.18, blue: 0.35),
        Color(red: 0.98, green: 0.56, blue: 0.16),
        Color(red: 1.00, green: 0.92, blue: 0.45),
    ]

    static func effortColor(at fraction: Double) -> Color {
        let stops = handPathEffortGradient
        guard let first = stops.first else { return motionSignature }
        guard stops.count > 1 else { return first }
        let clamped = min(max(fraction, 0), 1)
        let scaled = clamped * Double(stops.count - 1)
        let low = Int(scaled)
        let high = min(low + 1, stops.count - 1)
        return stops[low].mix(with: stops[high], by: scaled - Double(low))
    }
}

enum WorkoutActivityKind {
    case running, walking, cycling, hiking, rowing, poolSwim, openWaterSwim, strength, yoga, other

    init(activity: String) {
        let a = activity.lowercased()
        if a.contains("pool swim") {
            self = .poolSwim
        } else if a.contains("open water") || a.contains("swim") {
            self = .openWaterSwim
        } else if a.contains("run") {
            self = .running
        } else if a.contains("walk") {
            self = .walking
        } else if a.contains("cycl") || a.contains("bike") {
            self = .cycling
        } else if a.contains("hik") {
            self = .hiking
        } else if a.contains("row") {
            self = .rowing
        } else if a.contains("strength") || a.contains("lift") {
            self = .strength
        } else if a.contains("yoga") {
            self = .yoga
        } else {
            self = .other
        }
    }

    var systemImage: String {
        switch self {
        case .running: "figure.run"
        case .walking: "figure.walk"
        case .cycling: "figure.outdoor.cycle"
        case .hiking: "figure.hiking"
        case .rowing: "figure.rower"
        case .poolSwim: "figure.pool.swim"
        case .openWaterSwim: "figure.open.water.swim"
        case .strength: "dumbbell.fill"
        case .yoga: "figure.yoga"
        case .other: "figure.mixed.cardio"
        }
    }

    var isSwim: Bool { self == .poolSwim || self == .openWaterSwim }
    var usesLaps: Bool { self == .poolSwim }
    var usesPace: Bool { !isSwim && self != .cycling }

    var hasFootstepPeriodicity: Bool { self == .running || self == .walking || self == .hiking }

    var routeIsExpected: Bool {
        switch self {
        case .running, .walking, .cycling, .hiking, .rowing, .openWaterSwim: true
        case .poolSwim, .strength, .yoga, .other: false
        }
    }
}

#if DEBUG
enum WorkoutDetailSection: String {
    case hero, route, charts, splits, comparison, motion, signals

    static func requested(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> WorkoutDetailSection? {
        guard let i = arguments.firstIndex(of: "--detail-section"), i + 1 < arguments.count else { return nil }
        return WorkoutDetailSection(rawValue: arguments[i + 1])
    }
}
#endif
#endif
