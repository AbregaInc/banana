import Foundation

typealias AppItemID = String

typealias SeriesID = String

enum OccurrenceSyncState: String, Codable, Hashable, Sendable {
    case syncing
    case failed

    var symbolName: String {
        switch self {
        case .syncing: return "arrow.triangle.2.circlepath"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }
}

enum OccurrenceSource: String, Codable, Hashable {
    case external
    case derived
    case authored
}

enum OccurrenceBehavior: String, Codable, Hashable {
    case event
    case cue
    case task
    case block
    case alarm
    case allDay
}

enum ScheduleMode: String, Codable, Hashable {
    case fixed
    case derived
    case flexible
}

enum WritePolicy: String, Codable, Hashable {
    case busy
    case free
    case none
}

struct TimeWindow: Codable, Hashable {
    var start: Date
    var end: Date
}

struct OccurrenceConstraints: Codable, Hashable {
    var duration: TimeInterval
    var window: TimeWindow?
    var deadline: Date?
    var priority: Int = 3
    var frequencyPerWeek: Int?
}

struct OccurrenceSchedule: Codable, Hashable {
    var mode: ScheduleMode
    var moveable: Bool = false
    var constraints: OccurrenceConstraints?
}

struct Occurrence: Identifiable {
    var id: AppItemID
    var seriesID: SeriesID?
    var slotID: String?

    var source: OccurrenceSource
    var behavior: OccurrenceBehavior
    var schedule: OccurrenceSchedule
    var writePolicy: WritePolicy = .busy

    var title: String
    var icon: String
    var tint: RoutineColor

    var start: Date
    var end: Date?
    var hasScheduledTime: Bool = true
    var skipped: Bool = false
    var completed: Bool = false
    var completedAt: Date?
    var overrideDayKey: String?
    var overdue: Bool = false

    var isOverdueReminder: Bool { behavior == .task && overdue && !completed }

    var isUntimedCue: Bool { behavior == .cue && !hasScheduledTime }

    var isRepeatingTask: Bool { behavior == .task && id.split(separator: ":").count == 3 }

    var instanceDue: Date? { behavior == .task ? ReminderRollover.instanceDue(occurrenceID: id) : nil }

    var canBeMarkedMissed: Bool { isOverdueReminder && instanceDue != nil }

    var routineID: UUID?
    var externalEventID: String?
    var reminderID: String?
    var reminderExternalID: String?
    var meeting: MeetingInfo?
    var travel: TravelLegDetail?
    var syncState: OccurrenceSyncState?
    var pendingWriteID: UUID?
    var missed: ReminderMissed?
    var waitingFor: String?

    var showsAsFree: Bool { meeting?.showsAsFree == true }

    var planBusyInterval: DateInterval? {
        if blocksWholeDay, let end, end > start { return DateInterval(start: start, end: end) }
        guard hasScheduledTime, !skipped, resolvedEnd > start else { return nil }
        let isMeeting = source == .external && behavior == .event && !showsAsFree && meeting?.calendarBlocksTime != false
        guard isMeeting || (isWritable && writePolicy == .busy) else { return nil }
        return DateInterval(start: start, end: resolvedEnd)
    }

    var blocksWholeDay: Bool { behavior == .allDay && !showsAsFree && meeting?.calendarBlocksTime != false && !skipped }

    static func planningOrder(_ first: Self, _ second: Self) -> Bool {
        if first.start != second.start { return first.start < second.start }
        return first.id < second.id
    }

    var resolvedEnd: Date { end ?? start.addingTimeInterval(behavior == .event ? 1800 : 600) }

    var isWritable: Bool {
        let isFlexibleWork = (behavior == .task || behavior == .block)
            && schedule.mode == .flexible
        let isDerivedBusyBlock = source == .derived
            && behavior == .block
            && schedule.mode == .derived
        return source != .external
            && (isFlexibleWork || isDerivedBusyBlock)
            && writePolicy != .none
            && hasScheduledTime
            && !skipped
            && !completed
    }

    var occurrenceKey: String? {
        guard let seriesID, let slotID else { return nil }
        return "\(seriesID)|\(slotID)|\(overrideDayKey ?? Occurrence.dayKey(start))"
    }

    static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static func dayKey(_ date: Date) -> String { dayKeyFormatter.string(from: date) }

    static func makeID(series: SeriesID, slot: String, day: Date) -> AppItemID {
        "\(series):\(slot):\(dayKey(day))"
    }
}

extension Occurrence: Codable {}

extension Occurrence: Hashable {}

struct PlanAttentionIndex {
    private(set) var overdueReminderOffsets: [Int] = []
    private(set) var reminderOffsets: [String: [Int]] = [:]
    var overdueReminders: Int { overdueReminderOffsets.count }
    private(set) var cueOffsets: [Int] = []
    #if BANANA_MODULE_FOOD
    private(set) var openReminderOffsets: [Int] = []
    #endif

    init(_ occurrences: [Occurrence]) {
        for offset in occurrences.indices {
            if let id = occurrences[offset].reminderID { reminderOffsets[id, default: []].append(offset) }
            switch occurrences[offset].behavior {
            case .task where !occurrences[offset].completed:
                if occurrences[offset].isOverdueReminder { overdueReminderOffsets.append(offset) }
                #if BANANA_MODULE_FOOD
                openReminderOffsets.append(offset)
                #endif
            case .cue where occurrences[offset].hasScheduledTime
                && !occurrences[offset].completed && !occurrences[offset].skipped:
                cueOffsets.append(offset)
            default:
                continue
            }
        }
    }

    #if BANANA_MODULE_FOOD
    func containsOpenReminder(named title: String, in occurrences: [Occurrence]) -> Bool {
        openReminderOffsets.contains { occurrences[$0].title.localizedCaseInsensitiveCompare(title) == .orderedSame }
    }
    #endif

    func forEachDueRoutine(in occurrences: [Occurrence], routines: [Routine], now: Date,
                           _ visit: (Occurrence, Routine) -> Void) {
        for offset in cueOffsets {
            let occurrence = occurrences[offset]
            guard ActionItems.routineDueSince(start: occurrence.start, hasTime: occurrence.hasScheduledTime,
                                              completed: occurrence.completed, skipped: occurrence.skipped,
                                              now: now) != nil,
                  let routine = routines.first(where: { $0.id == occurrence.routineID }),
                  routine.cueType == .custom || routine.cueType == .workout else { continue }
            visit(occurrence, routine)
        }
    }
}

extension PlanSearchIndex {
    init(_ occurrences: [Occurrence]) {
        self.init(
            occurrences,
            start: \.start,
            title: \.title,
            address: { $0.meeting?.address },
            searchDetails: { $0.meeting?.searchDetails },
            isAvailabilityOnly: { $0.meeting?.isAvailabilityOnly ?? true }
        )
    }
}

struct PlanSearchSnapshot: @unchecked Sendable {
    let occurrences: [Occurrence]
    let index: PlanSearchIndex

    func select(_ query: String, limit: Int, now: Date = Date(), calendar: Calendar = .current) -> [Occurrence] {
        index.select(query, in: occurrences, limit: limit, now: now, calendar: calendar)
    }
}
