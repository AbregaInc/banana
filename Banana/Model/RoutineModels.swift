import Foundation
import SwiftUI

enum Autonomy: String, Codable, Hashable {
    case auto
    case nudge
    case manual

    var level: RoutineWording.Level { RoutineWording.Level(rawValue: rawValue) ?? .manual }
    var label: String { RoutineWording.label(level) }
    var tint: Color { self == .auto ? .green : self == .nudge ? .blue : .purple }

    static func `default`(for kind: RoutineTriggerKind) -> Autonomy {
        switch kind {
        case .earliestMeeting, .workoutStart: return .auto
        case .time, .calendarMatch, .wakeUp: return .nudge
        case .manual: return .manual
        }
    }
}

enum RoutineTriggerKind: String, Codable, Hashable {
    case time
    case earliestMeeting
    case workoutStart
    case wakeUp
    case calendarMatch
    case manual
}

extension RoutineTriggerKind {
    var module: AppModule? { self == .workoutStart ? AppModule.owner(of: .workoutStartTrigger) : nil }

    func isOn(in choice: ModuleChoice) -> Bool { module.map(choice.includes) ?? true }
}

enum RoutineColor: String, Codable, Hashable, CaseIterable {
    case orange, blue, green, indigo, purple, pink, gray
    var color: Color {
        switch self {
        case .orange: return .orange; case .blue: return .blue; case .green: return .green
        case .indigo: return .indigo; case .purple: return .purple; case .pink: return .pink
        case .gray:  return Color(uiColor: .systemGray)
        }
    }
}

enum RoutineGroup: String, Codable, Hashable, CaseIterable {
    case morning, day, evening
    var label: String { rawValue.capitalized }
}

enum CueType: String, Codable, Hashable, CaseIterable {
    case wake, workout, windDown, sleep, custom

    var isBuiltIn: Bool { self != .custom }

    var module: AppModule? { makeRoutine().triggerKind.module }

    var title: String {
        switch self {
        case .wake:     return "Wake"
        case .workout:  return "Workout"
        case .windDown: return "Wind down"
        case .sleep:    return "Sleep"
        case .custom:   return "Custom"
        }
    }

    var blurb: String {
        switch self {
        case .wake:     return "Wakes you before your first meeting"
        case .workout:  return "Starts when a workout begins"
        case .windDown: return "An evening cue at a set time"
        case .sleep:    return "A manual wind-to-sleep with a fade timer"
        case .custom:   return "A cue you configure from scratch"
        }
    }

    var icon: String {
        switch self {
        case .wake:     return "sunrise.fill"
        case .workout:  return "figure.run"
        case .windDown: return "moon.fill"
        case .sleep:    return "moon.zzz.fill"
        case .custom:   return "circle.fill"
        }
    }

    var accent: RoutineColor {
        switch self {
        case .wake:     return .orange
        case .workout:  return .pink
        case .windDown: return .purple
        case .sleep:    return .indigo
        case .custom:   return .blue
        }
    }

    func makeRoutine() -> Routine {
        switch self {
        case .wake:
            return Routine(name: "Wake", icon: icon, color: .orange, triggerKind: .earliestMeeting,
                           hour: 6, minute: 30, autonomy: .auto, sourceLabel: "Not set",
                           slot: .wake, group: .morning, cueType: .wake)
        case .workout:
            return Routine(name: "Workout", icon: icon, color: .pink, triggerKind: .workoutStart,
                           hour: 7, minute: 0, autonomy: .auto, sourceLabel: "Not set",
                           slot: .workout, group: .morning, cueType: .workout)
        case .windDown:
            return Routine(name: "Wind down", icon: icon, color: .purple, triggerKind: .time,
                           hour: 21, minute: 0, autonomy: .nudge, sourceLabel: "Not set",
                           group: .evening, cueType: .windDown)
        case .sleep:
            return Routine(name: "Sleep", icon: icon, color: .indigo, triggerKind: .manual,
                           hour: 22, minute: 30, autonomy: .manual, sourceLabel: "Not set",
                           slot: .sleep, sleepTimerMinutes: 45, group: .evening, cueType: .sleep)
        case .custom:
            return Routine(name: "New cue", icon: icon, color: .blue, triggerKind: .time,
                           hour: 12, minute: 0, autonomy: .nudge, sourceLabel: "Not set",
                           group: .day, cueType: .custom)
        }
    }

    static func inferred(trigger: RoutineTriggerKind, slot: SourceSlot?, name: String) -> CueType {
        if trigger == .earliestMeeting { return .wake }
        if trigger == .workoutStart { return .workout }
        if slot == .sleep || name.lowercased() == "sleep" { return .sleep }
        if name.lowercased() == "wind down" { return .windDown }
        return .custom
    }
}

struct CueSlot: Codable, Hashable, Identifiable {
    var id: String = UUID().uuidString
    var weekdays: [Int] = []
    var hour: Int
    var minute: Int
}

struct Routine: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var icon: String
    var color: RoutineColor
    var triggerKind: RoutineTriggerKind
    var hour: Int = 7
    var minute: Int = 0
    var weekdays: [Int] = []
    var autonomy: Autonomy
    var sourceLabel: String
    var podcastIDs: [UUID] = []
    var musicItem: MusicWakeItem?
    var slot: SourceSlot?
    var sleepTimerMinutes: Int?
    var group: RoutineGroup = .day
    var enabled: Bool = true
    var matchKeywords: [String] = []
    var leadMinutes: Int = 0
    var extraSlots: [CueSlot] = []
    var cueType: CueType = .custom

    var durationMinutes: Int = 45

    var nominalMinutes: Int { hour * 60 + minute }

    var effectiveSlots: [(id: String, weekdays: [Int], hour: Int, minute: Int)] {
        [("main", weekdays, hour, minute)] + extraSlots.map { ($0.id, $0.weekdays, $0.hour, $0.minute) }
    }

    var triggerDescription: String {
        switch triggerKind {
        case .time:
            let t = String(format: "%d:%02d", hour == 0 ? 12 : (hour > 12 ? hour - 12 : hour), minute)
            let ampm = hour < 12 ? "AM" : "PM"
            let days = weekdays.isEmpty ? "every day" : Routine.weekdayLabel(weekdays)
            return "\(t) \(ampm) · \(days)"
        case .earliestMeeting: return "Before your first meeting"
        case .workoutStart:    return "When a workout starts"
        case .wakeUp:          return WakeFollowing.describe(minutesAfter: leadMinutes)
        case .calendarMatch:
            let kw = matchKeywords.isEmpty ? "matching events" : matchKeywords.joined(separator: ", ")
            return leadMinutes > 0 ? "\(leadMinutes)m before: \(kw)" : "With calendar: \(kw)"
        case .manual:          return "Manual"
        }
    }

    static func weekdayLabel(_ days: [Int]) -> String {
        let set = Set(days)
        if set == [2, 3, 4, 5, 6] { return "weekdays" }
        if set == [1, 7] { return "weekends" }
        let names = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return days.sorted().compactMap { names[safe: $0] }.joined(separator: " ")
    }
}

extension Routine {
    private enum LegacyKeys: String, CodingKey { case podcastID }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Cue"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "circle.fill"
        color = try c.decodeIfPresent(RoutineColor.self, forKey: .color) ?? .blue
        triggerKind = try c.decodeIfPresent(RoutineTriggerKind.self, forKey: .triggerKind) ?? .manual
        durationMinutes = try c.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 45
        hour = try c.decodeIfPresent(Int.self, forKey: .hour) ?? 7
        minute = try c.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        weekdays = try c.decodeIfPresent([Int].self, forKey: .weekdays) ?? []
        autonomy = try c.decodeIfPresent(Autonomy.self, forKey: .autonomy) ?? .manual
        sourceLabel = try c.decodeIfPresent(String.self, forKey: .sourceLabel) ?? "Not set"
        podcastIDs = try c.decodeIfPresent([UUID].self, forKey: .podcastIDs) ?? []
        if podcastIDs.isEmpty,
           let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
           let single = try? legacy.decodeIfPresent(UUID.self, forKey: .podcastID) {
            podcastIDs = [single]
        }
        musicItem = try c.decodeIfPresent(MusicWakeItem.self, forKey: .musicItem)
        slot = try c.decodeIfPresent(SourceSlot.self, forKey: .slot)
        sleepTimerMinutes = try c.decodeIfPresent(Int.self, forKey: .sleepTimerMinutes)
        group = try c.decodeIfPresent(RoutineGroup.self, forKey: .group) ?? .day
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        matchKeywords = try c.decodeIfPresent([String].self, forKey: .matchKeywords) ?? []
        leadMinutes = try c.decodeIfPresent(Int.self, forKey: .leadMinutes) ?? 0
        extraSlots = try c.decodeIfPresent([CueSlot].self, forKey: .extraSlots) ?? []
        cueType = try c.decodeIfPresent(CueType.self, forKey: .cueType)
            ?? CueType.inferred(trigger: triggerKind, slot: slot, name: name)
    }
}

struct DayMoment: Identifiable {
    let routine: Routine
    let time: Date?
    let status: Status
    var id: UUID { routine.id }

    enum Status { case done, active, upcoming, manual }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension Routine {
    var defaultKind: String { cueType == .custom ? "custom:" + name : cueType.rawValue }

    func isUntouchedDefault(among templates: [Routine]) -> Bool {
        templates.contains { template in
            var copy = self
            copy.id = template.id
            return copy == template
        }
    }

    func isUntouchedApartFromSwitch(among templates: [Routine]) -> Bool {
        var on = self
        on.enabled = true
        return on.isUntouchedDefault(among: templates)
    }

    func isUntouchedApartFromTime(among templates: [Routine]) -> Bool {
        templates.contains { template in
            var copy = self
            copy.id = template.id
            copy.hour = template.hour
            copy.minute = template.minute
            return copy == template
        }
    }

    static func redundantDefaults(in routines: [Routine], templates: [Routine], order: [UUID: Int64],
                                  answeredBeforeSignIn answered: Set<UUID> = []) -> Set<UUID> {
        RedundantDefaults.ids(among: routines.map { routine in
            RedundantDefaults.Candidate(id: routine.id, kind: routine.defaultKind,
                                        untouched: routine.isUntouchedDefault(among: templates), order: order[routine.id],
                                        answeredSignedOut: answered.contains(routine.id) && routine.isUntouchedApartFromTime(among: templates))
        })
    }
}
