import Foundation

enum ActionItems {
    struct Counts: Equatable, Sendable {
        var plan = 0
        var food = 0
        var taken = 0

        var nutrition: Int { food + taken }
        var total: Int { plan + food + taken }
    }

    struct Icon {
        private(set) var value: Int?
        mutating func update(_ counts: Counts, mail: Int, mailEnabled: Bool) -> Int? {
            let next = counts.total + (mailEnabled ? max(0, mail) : 0)
            guard next != value else { return nil }
            value = next
            return next
        }
    }

    #if BANANA_MODULE_FOOD
    static func food(_ items: [MealInboxItem]) -> Int {
        items.filter(foodNeedsAttention).count
    }

    static func foodNeedsAttention(_ item: MealInboxItem) -> Bool {
        item.state == .awaitingNote || item.state == .proposed || item.state == .failed
    }
    #endif

    static func routineDueSince(start: Date, hasTime: Bool, completed: Bool, skipped: Bool, now: Date = Date()) -> Date? {
        hasTime && !completed && !skipped && start <= now ? start : nil
    }

    #if BANANA_MODULE_FOOD
    static func dosesDue(_ supplements: [SupplementSchedule], marked: (UUID) -> Bool,
                        due: ((SupplementSchedule) -> Date?)? = nil,
                        now: Date = Date(), calendar: Calendar = .current) -> Int {
        supplements.filter { supplement in
            dueSince(supplement, marked: marked(supplement.id), due: due.map { $0(supplement) } ?? usual(supplement, now, calendar),
                     now: now) != nil
        }.count
    }

    static func dueSince(_ supplement: SupplementSchedule, marked: Bool, due: Date?, now: Date = Date()) -> Date? {
        guard supplement.enabled, !marked, let due, due <= now else { return nil }
        return due
    }
    #endif

    static func dueText(since: Date, now: Date = Date()) -> String {
        now.timeIntervalSince(since) < 60
            ? "Due now"
            : "Due since \(since.formatted(date: .omitted, time: .shortened))"
    }

    #if BANANA_MODULE_FOOD
    private static func usual(_ supplement: SupplementSchedule, _ now: Date, _ calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: supplement.safeHour, minute: supplement.safeMinute, second: 0, of: now)
    }
    #endif
}
