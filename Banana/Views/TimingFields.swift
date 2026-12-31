import SwiftUI

struct TimingFields: View {
    @Binding var anchor: TimingAnchor?
    @Binding var time: Date
    var others: [TimingAnchor.Moment] = []
    var showsOwnTime = true
    var dateOnly = false
    var modeLabel = "When"

    private enum Mode: String, CaseIterable, Identifiable {
        case time = "At a time", around = "Relative"
        var id: String { rawValue }
    }

    static let minuteChoices = TimingAnchor.minuteChoices

    private var mode: Binding<Mode> {
        Binding(get: { anchor == nil ? .time : .around },
                set: { anchor = $0 == .time ? nil : (anchor ?? TimingAnchor(moment: .workout)) })
    }

    private var moments: [TimingAnchor.Moment] {
        var list: [TimingAnchor.Moment] = [.workout, .wake, .meal(MealTextPart.breakfast.rawValue), .meal(MealTextPart.lunch.rawValue),
                                           .meal(MealTextPart.dinner.rawValue), .meal(nil)] + others
        if let current = anchor?.moment, !list.contains(current) {
            list.append(current)
        }
        return list
    }

    var body: some View {
        Picker(modeLabel, selection: mode) {
            ForEach(Mode.allCases) { Text(dateOnly && $0 == .time ? "Date only" : $0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("timing.mode")
        if let current = anchor {
            Picker("Based on", selection: Binding(get: { current.moment }, set: { anchor?.moment = $0 })) {
                ForEach(moments, id: \.self) { Text(Self.name($0)).tag($0) }
            }
            .tint(.secondary)
            .accessibilityIdentifier("timing.moment")
            #if os(macOS)
            Picker("Timing", selection: Binding(get: { current.relation }, set: { anchor?.relation = $0 })) {
                Text("After").tag(TimingAnchor.Relation.after)
                Text("Before").tag(TimingAnchor.Relation.before)
            }
            .pickerStyle(.segmented)
            #else
            LabeledContent("Timing") {
                Picker("Before or after", selection: Binding(get: { current.relation }, set: { anchor?.relation = $0 })) {
                    Text("After").tag(TimingAnchor.Relation.after)
                    Text("Before").tag(TimingAnchor.Relation.before)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 180)
            }
            #endif
            Picker(current.relation == .before ? "Before by" : "After by",
                   selection: Binding(get: { current.minutes }, set: { anchor?.minutes = $0 })) {
                ForEach(Self.minuteChoices, id: \.self) { minutes in
                    Text(minutes == 0 ? (current.relation == .before ? "Just before" : "Right away")
                                      : AnchoredTiming.duration(minutes)).tag(minutes)
                }
            }
            .tint(.secondary)
            .accessibilityIdentifier("timing.minutes")
            Toggle(dateOnly ? "Fallback to due date" : "Fallback to usual time",
                   isOn: Binding(get: { current.fallback == .usualTime }, set: { anchor?.fallback = $0 ? .usualTime : .skip }))
            if current.fallback == .usualTime, showsOwnTime {
                TimeField("Usual time", selection: $time)
            }
        } else if showsOwnTime {
            TimeField("Time", selection: $time)
        }
    }

    static func name(_ moment: TimingAnchor.Moment) -> String {
        switch moment {
        case .workout: return "Workout"
        case .wake: return "Waking"
        case .meal(let raw): return raw.flatMap(MealTextPart.init(rawValue:))?.title ?? "First meal"
        case .reminder(_, let title): return title
        case .dose(_, let name): return name
        case .event(let words): return words.first.map { "\u{201C}\($0)\u{201D}" } ?? "Event"
        }
    }
}

#if BANANA_MODULE_FOOD
extension AnchoredTimingHub {
    func timeText(_ supplement: SupplementSchedule, on day: Date = Date(), now: Date = Date(),
                  calendar: Calendar = .current) -> String {
        let usual = calendar.date(bySettingHour: supplement.safeHour, minute: supplement.safeMinute, second: 0,
                                  of: day) ?? day
        let clock = usual.formatted(date: .omitted, time: .shortened)
        guard let anchor = supplement.anchor else { return clock }
        guard calendar.isDate(day, inSameDayAs: now) else { return AnchoredTiming.label(anchor) }
        switch due(supplement, now: now, calendar: calendar) {
        case .at(let date):
            let at = date.formatted(date: .omitted, time: .shortened)
            return date == usual ? at : "\(AnchoredTiming.label(anchor)) \u{00B7} \(at)"
        case .waiting(let label): return label
        case .skipped: return "Not today"
        }
    }

    static func otherMoments(excluding id: UUID?, supplements: [SupplementSchedule]) -> [TimingAnchor.Moment] {
        supplements.filter { $0.id != id }.map { .dose(id: $0.id, name: $0.name) }
    }
}
#endif
