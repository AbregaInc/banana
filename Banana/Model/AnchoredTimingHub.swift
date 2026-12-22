import Combine
import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

@MainActor
final class AnchoredTimingHub: ObservableObject {
    static let shared = AnchoredTimingHub()

    @Published private(set) var version = 0

    private var watches: Set<AnyCancellable> = []
    private var started = false
    #if BANANA_MODULE_WORKOUTS
    private weak var health: HealthKitStore?
    #endif
    private var pendingRefresh: Task<Void, Never>?

    #if BANANA_MODULE_WORKOUTS
    func start(health: HealthKitStore) {
        guard !started else { return }
        started = true
        self.health = health
        health.$workouts.dropFirst().sink { [weak self] _ in self?.refreshSoon() }.store(in: &watches)
        FitnessStore.shared.$summaries.dropFirst().sink { [weak self] _ in self?.refreshSoon() }.store(in: &watches)
        watchTheRest()
    }
    #else
    func start() {
        guard !started else { return }
        started = true
        watchTheRest()
    }
    #endif

    private func watchTheRest() {
        #if BANANA_MODULE_FOOD
        WellnessStore.shared.$meals.dropFirst().sink { [weak self] _ in self?.refreshSoon() }.store(in: &watches)
        WellnessStore.shared.$supplementLogs.dropFirst().sink { [weak self] _ in self?.refreshSoon() }.store(in: &watches)
        WellnessStore.shared.$supplements.dropFirst().sink { [weak self] _ in self?.refreshSoon() }.store(in: &watches)
        #endif
        OccurrenceStore.shared.$occurrences.dropFirst().sink { [weak self] _ in self?.refreshSoon() }.store(in: &watches)
        ModuleStore.shared.$fitnessEligible.dropFirst().sink { [weak self] allowed in
            if !allowed { self?.announcedWorkouts.removeAll() }
            self?.refreshSoon()
        }.store(in: &watches)
        ModuleStore.shared.$choice.dropFirst().removeDuplicates().sink { [weak self] _ in self?.refreshSoon() }.store(in: &watches)
        refreshSoon()
    }

    private var announcedWorkouts: [(start: Date, end: Date)] = []

    func workoutEnded(start: Date? = nil, end: Date? = nil) {
        if let start, let end, end > start { announcedWorkouts.append((start, end)) }
        Task { @MainActor [weak self] in
            #if BANANA_MODULE_FOOD
            await WellnessStore.shared.whenLoaded()
            #endif
            #if BANANA_MODULE_WORKOUTS
            await FitnessStore.shared.whenLoaded()
            #endif
            self?.refresh()
        }
    }

    func refreshSoon() {
        pendingRefresh?.cancel()
        pendingRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    func refresh(now: Date = Date()) {
        version &+= 1
        cachedSignals = nil
        #if BANANA_MODULE_FOOD
        ringTaken(now: now)
        #endif
    }

    private struct SignalsCacheKey: Equatable {
        let version: Int
        let calendarIdentifier: Calendar.Identifier
        let timeZoneIdentifier: String
        let dayStart: Date
        let nowSecond: Int64
    }
    private var cachedSignals: (key: SignalsCacheKey, signals: AnchoredTiming.Signals)?

    func signals(now: Date = Date(), calendar: Calendar = .current) -> AnchoredTiming.Signals {
        let today = calendar.startOfDay(for: now)
        let cacheKey = SignalsCacheKey(
            version: version,
            calendarIdentifier: calendar.identifier,
            timeZoneIdentifier: calendar.timeZone.identifier,
            dayStart: today,
            nowSecond: Int64(now.timeIntervalSinceReferenceDate)
        )
        if let cachedSignals, cachedSignals.key == cacheKey {
            return cachedSignals.signals
        }

        var signals = AnchoredTiming.Signals()
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
        let isToday: (Date) -> Bool = { $0 >= today && $0 < dayEnd }

        #if BANANA_MODULE_WORKOUTS
        let fromHealth = (health?.workouts ?? []).map { (start: $0.start, end: $0.end) }
        let fromWatch = FitnessStore.shared.summaries.compactMap { summary in
            summary.end.map { (start: summary.start, end: $0) }
        }
        #else
        let fromHealth: [(start: Date, end: Date)] = [], fromWatch: [(start: Date, end: Date)] = []
        #endif
        let ticked = AnchoredTiming.tickedWorkouts(OccurrenceStore.shared.occurrences.compactMap { task in
            guard task.behavior == .task, task.completed, let done = task.completedAt,
                  AnchorSuggestions.isWorkout(task.title) else { return nil }
            return (start: task.hasScheduledTime ? task.start : nil, done: done)
        })
        signals.workouts = AnchoredTiming.todaysWorkouts(fromHealth + fromWatch + announcedWorkouts + ticked,
                                                         now: now, calendar: calendar)
        #if BANANA_MODULE_WORKOUTS
        signals.wake = health?.trends.nights.last { isToday($0.wake) && $0.wake <= now }?.wake
        #endif

        #if BANANA_MODULE_FOOD
        if FeatureAccessStore.fitnessAllowed {
            let wellness = WellnessStore.shared
            signals.meals = wellness.meals.filter { isToday($0.date) && $0.date <= now }
                .map { ($0.date, AnchoredTiming.mealPart(at: $0.date, calendar: calendar)) }
            signals.usualMeals = Self.usualMealMinutes(wellness.meals, now: now, calendar: calendar)
            for log in wellness.supplementLogs where log.status == .taken && isToday(log.date) {
                signals.taken[log.supplementID] = min(signals.taken[log.supplementID] ?? log.date, log.date)
            }
            for supplement in wellness.supplements {
                signals.doseTimes[supplement.id] = calendar.date(bySettingHour: supplement.safeHour,
                                                                 minute: supplement.safeMinute, second: 0, of: today)
            }
        }
        #else
        _ = today
        #endif

        let occurrences = OccurrenceStore.shared.occurrences.filter { isToday($0.start) }
        for task in occurrences where task.behavior == .task {
            let keys = [task.reminderExternalID, task.title.lowercased()].compactMap { $0 }
            if task.completed, let at = task.completedAt {
                for key in keys where signals.ticked[key] == nil { signals.ticked[key] = at }
            }
            if let due = task.schedule.constraints?.deadline, task.hasScheduledTime || due > today {
                for key in keys where signals.reminderTimes[key] == nil { signals.reminderTimes[key] = due }
            }
        }
        signals.events = occurrences.filter { $0.behavior == .event && $0.hasScheduledTime }
            .map { ($0.title, $0.start, $0.end ?? $0.start) }
        signals.plannedWorkout = Self.plannedWorkout(occurrences, routines: RoutineStore.shared.routines, now: now)
        cachedSignals = (cacheKey, signals)
        return signals
    }

    static func plannedWorkout(_ occurrences: [Occurrence], routines: [Routine], now: Date) -> Date? {
        let workoutCues = Set(routines.filter { $0.cueType == .workout }.map(\.id))
        return occurrences.filter { occurrence in
            guard occurrence.hasScheduledTime, !occurrence.completed, !occurrence.skipped else { return false }
            if let routine = occurrence.routineID, workoutCues.contains(routine) { return true }
            return (occurrence.behavior == .task || occurrence.behavior == .event)
                && AnchorSuggestions.isWorkout(occurrence.title)
        }.map(\.start).min()
    }

    #if BANANA_MODULE_FOOD
    static func usualMealMinutes(_ meals: [MealEntry], now: Date, calendar: Calendar) -> [MealTextPart: Int] {
        let since = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        var byPart: [MealTextPart: [Int]] = [:]
        for meal in meals where meal.date >= since && meal.date < calendar.startOfDay(for: now) {
            let minutes = calendar.component(.hour, from: meal.date) * 60 + calendar.component(.minute, from: meal.date)
            byPart[AnchoredTiming.mealPart(at: meal.date, calendar: calendar), default: []].append(minutes)
        }
        return byPart.compactMapValues { values in
            guard values.count >= 3 else { return nil }
            return values.sorted()[values.count / 2]
        }
    }

    func due(_ supplement: SupplementSchedule, now: Date = Date(), calendar: Calendar = .current) -> AnchoredTiming.Due {
        let usual = calendar.date(bySettingHour: supplement.safeHour, minute: supplement.safeMinute, second: 0,
                                  of: now) ?? now
        guard let anchor = supplement.anchor else { return .at(usual) }
        return AnchoredTiming.due(anchor, usual: usual, signals: signals(now: now, calendar: calendar), now: now,
                                  calendar: calendar)
    }

    func dueDate(_ supplement: SupplementSchedule, now: Date = Date()) -> Date? {
        if case .at(let date) = due(supplement, now: now) { return date }
        return nil
    }

    private func notificationID(_ id: UUID, _ day: Date) -> String { SupplementSchedule.reminderID(id, on: day) }
    private static let rungKey = "anchoredTiming.rungAt"

    private func ringTaken(now: Date) {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        let calendar = Calendar.current
        let wellness = WellnessStore.shared
        var rungAt = (UserDefaults.standard.dictionary(forKey: Self.rungKey) as? [String: Double]) ?? [:]
        let ahead = DoseReminderPlan.daysAhead(reminders: wellness.supplements.filter(\.enabled).count)
        let foodOn = ModuleStore.shared.includes(.food)
        for supplement in wellness.supplements {
            NotificationWrites.removePending(SupplementSchedule.reminderIDs(supplement.id, from: now))
            guard supplement.enabled, foodOn else { continue }
            let marked = wellness.supplementStatus(supplement.id, on: now) != nil
            for offset in 0...ahead {
                guard let day = calendar.date(byAdding: .day, value: offset, to: now) else { continue }
                let id = notificationID(supplement.id, day)
                let usual = calendar.date(bySettingHour: supplement.safeHour, minute: supplement.safeMinute,
                                          second: 0, of: day) ?? day
                var when: Date?
                var body = supplement.dose.isEmpty ? "Supplement reminder" : "Scheduled dose: \(supplement.dose)"
                guard let anchor = supplement.anchor else {
                    if let at = DoseReminderPlan.fixedTime(usual: usual, isToday: offset == 0, marked: marked, now: now) {
                        ring(id, supplement.name, body, at: at, center: center, calendar: calendar)
                    }
                    continue
                }
                if offset == 0 {
                    guard !marked else { continue }
                    let rang = rungAt[id].map { Date(timeIntervalSince1970: $0) <= now } ?? false
                    switch due(supplement, now: now) {
                    case .at(let date):
                        if date > now { when = date } else if !rang { when = now.addingTimeInterval(2) }
                        if date != usual { body = AnchoredTiming.label(anchor) + body.prefixedDot }
                    case .waiting:
                        when = anchor.fallback == .usualTime && usual > now ? usual : nil
                    case .skipped:
                        when = nil
                    }
                    if let when { rungAt[id] = when.timeIntervalSince1970 }
                } else if anchor.fallback == .usualTime {
                    when = usual
                }
                guard let when else { continue }
                ring(id, supplement.name, body, at: when, center: center, calendar: calendar)
            }
        }
        let today = calendar.startOfDay(for: now).timeIntervalSince1970
        rungAt = rungAt.filter { $0.value >= today }
        UserDefaults.standard.set(rungAt, forKey: Self.rungKey)
        #endif
    }
    #endif
}

#if canImport(UserNotifications) && BANANA_MODULE_FOOD
private extension AnchoredTimingHub {
    func ring(_ id: String, _ title: String, _ body: String, at when: Date,
              center: UNUserNotificationCenter, calendar: Calendar) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = DoseReminders.category
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: when)
        NotificationWrites.add(UNNotificationRequest(identifier: id, content: content,
                                                     trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
    }
}
#endif

private extension String {
    var prefixedDot: String { isEmpty ? "" : " \u{00B7} " + self }
}
