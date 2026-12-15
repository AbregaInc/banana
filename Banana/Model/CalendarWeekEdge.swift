import Foundation

enum CalendarWeekEdge {
    static func page(start: CGFloat, offset: CGFloat, maximum: CGFloat, width: CGFloat,
                     translation: CGPoint) -> Int? {
        guard [start, offset, maximum, width, translation.x, translation.y].allSatisfy(\.isFinite),
              maximum >= 0, width > 0,
              abs(translation.x) > abs(translation.y) * 1.25 else { return nil }
        let threshold = max(44, min(72, width * 0.16))
        if start <= 2, offset <= -threshold, translation.x > 0 { return -1 }
        if start >= maximum - 2, offset >= maximum + threshold, translation.x < 0 { return 1 }
        return nil
    }
}

enum MacWeekTimedLayoutCache {
    static func rebuild<Day: Equatable, Layout>(
        days: [Day],
        date: (Day) -> Date,
        previousDays: [Date: Day],
        previousLayouts: [Date: Layout],
        makeLayout: (Day) -> Layout
    ) -> [Date: Layout] {
        Dictionary(uniqueKeysWithValues: days.map { day in
            let dayDate = date(day)
            if previousDays[dayDate] == day, let cached = previousLayouts[dayDate] {
                return (dayDate, cached)
            }
            return (dayDate, makeLayout(day))
        })
    }
}

@MainActor
final class CalendarMountSnapshot<Value> {
    private(set) var current: Value?

    func resolve(_ prepare: () -> Value) -> Value {
        if let current { return current }
        let prepared = prepare()
        current = prepared
        return prepared
    }

    func clear() { current = nil }
}
