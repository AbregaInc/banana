import SwiftUI

struct EventSchedulingPicker<Value: Hashable>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isEnabled) private var isEnabled
    let title: LocalizedStringKey
    @Binding var selection: Value
    let choices: [Value]
    let label: (Value) -> Text

    private var picker: some View {
        Picker(title, selection: $selection) {
            ForEach(choices, id: \.self) { choice in
                label(choice).tag(choice)
            }
        }
    }

    var body: some View {
        #if os(iOS)
        if !isEnabled || dynamicTypeSize.isAccessibilitySize || !choices.contains(selection) {
            picker
        } else {
            Menu {
                picker.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: DS.Space.xs) {
                    Text(title)
                        .foregroundStyle(.primary)
                    Spacer(minLength: DS.Space.s)
                    label(selection)
                        .foregroundStyle(DS.Palette.quietText)
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DS.Palette.quietText)
                        .accessibilityHidden(true)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: DS.Row.minHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .listRowInsets(.vertical, DS.Space.xs)
            .accessibilityLabel(Text(title))
            .accessibilityValue(label(selection))
        }
        #else
        picker
        #endif
    }
}

struct RepeatPicker: View {
    @Binding var recurrence: EventRecurrence
    let start: Date
    let isAllDay: Bool
    var identifier = "event"

    @State private var customOpen = false
    private let calendar = Calendar.current

    private var value: EventRepeat? { recurrence.repeatValue }

    var body: some View {
        EventSchedulingPicker(title: "Repeat", selection: presetBinding, choices: EventRepeatPreset.allCases) {
            Text(title(for: $0))
        }
        .accessibilityIdentifier("\(identifier).recurrence")
        .onAppear {
            if EventRepeat.preset(of: recurrence) == .custom { customOpen = true }
        }

        if case .unsupported = recurrence {
            Text("Custom rule. Pick another to replace.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        if customOpen, let value {
            customRows(value)
        }

        if let value, value.frequency == .weekly {
            WeekdayToggleRow(selection: weekdaysBinding, identifier: identifier)
            if let aligned = value.alignedStart(start, calendar: calendar) {
                Text("Starts \(aligned.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))), the first of these days.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }

        if let value {
            endRows(value)
            if customOpen || value.interval != 1 {
                Text(value.cadence(start: start, calendar: calendar))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("\(identifier).repeatSummary")
            }
        }
    }

    private var presetBinding: Binding<EventRepeatPreset> {
        Binding(
            get: { customOpen ? .custom : EventRepeat.preset(of: recurrence) },
            set: { choice in
                if choice == EventRepeat.preset(of: recurrence), !customOpen { return }
                customOpen = choice == .custom
                switch choice {
                case .custom:
                    if value == nil { recurrence = EventRepeat.preset(.weekly, start: start, calendar: calendar) }
                case .never:
                    recurrence = .none
                default:
                    guard case .rule(var fresh) = EventRepeat.preset(choice, start: start, calendar: calendar) else { return }
                    fresh.end = value?.end ?? .never
                    recurrence = .rule(fresh)
                }
            })
    }

    private func title(for preset: EventRepeatPreset) -> String {
        switch preset {
        case .never: return "Never"
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .yearly: return "Yearly"
        case .custom: return "Custom\u{2026}"
        }
    }

    @ViewBuilder private func customRows(_ value: EventRepeat) -> some View {
        Picker("Frequency", selection: Binding(
            get: { value.frequency },
            set: { frequency in
                update { rule in
                    rule.frequency = frequency
                    if frequency == .weekly, rule.weekdays.isEmpty {
                        rule.weekdays = [EventRepeat.Weekday(of: start, calendar: calendar)]
                    }
                    if frequency != .weekly { rule.weekdays = [] }
                    if frequency != .monthly { rule.monthly = nil }
                }
            })) {
            Text("Daily").tag(EventRepeat.Frequency.daily)
            Text("Weekly").tag(EventRepeat.Frequency.weekly)
            Text("Monthly").tag(EventRepeat.Frequency.monthly)
            Text("Yearly").tag(EventRepeat.Frequency.yearly)
        }
        .accessibilityIdentifier("\(identifier).repeatFrequency")

        Stepper(value: Binding(get: { value.interval }, set: { interval in update { $0.interval = interval } }),
                in: 1...99) {
            Text(value.interval == 1 ? "Every \(value.frequency.unit)" : "Every \(value.interval) \(value.frequency.unit)s")
        }
        .accessibilityIdentifier("\(identifier).repeatInterval")

        if value.frequency == .monthly {
            Picker("On", selection: Binding(
                get: { value.monthly ?? .dayOfMonth(calendar.component(.day, from: start)) },
                set: { mode in update { $0.monthly = mode } })) {
                ForEach(monthlyChoices, id: \.self) { mode in
                    Text(monthlyLabel(mode)).tag(mode)
                }
            }
        }
    }

    private var monthlyChoices: [EventRepeat.MonthlyMode] {
        let day = calendar.component(.day, from: start)
        let weekday = EventRepeat.Weekday(of: start, calendar: calendar)
        var choices: [EventRepeat.MonthlyMode] = [.dayOfMonth(day), .weekdayOrdinal(ordinal: min((day - 1) / 7 + 1, 5), weekday: weekday)]
        if let days = calendar.range(of: .day, in: .month, for: start), day + 7 > days.count {
            choices.append(.weekdayOrdinal(ordinal: -1, weekday: weekday))
        }
        return choices
    }

    private func monthlyLabel(_ mode: EventRepeat.MonthlyMode) -> String {
        let text = EventRepeat(frequency: .monthly, monthly: mode).summary(start: start, calendar: calendar)
        return text.replacingOccurrences(of: "Every month on ", with: "")
    }

    private enum EndKind: Hashable { case never, onDate, afterCount }

    @ViewBuilder private func endRows(_ value: EventRepeat) -> some View {
        EventSchedulingPicker(
            title: "End repeat",
            selection: Binding(
                get: {
                    switch value.end {
                    case .never: return EndKind.never
                    case .onDate: return .onDate
                    case .afterCount: return .afterCount
                    }
                },
                set: { kind in
                    update { rule in
                        switch kind {
                        case .never: rule.end = .never
                        case .onDate:
                            rule.end = .onDate(calendar.date(byAdding: .month, value: 3, to: start) ?? start)
                        case .afterCount: rule.end = .afterCount(10)
                        }
                    }
                }
            ),
            choices: [EndKind.never, .onDate, .afterCount]
        ) { kind in
            switch kind {
            case .never: Text("Never")
            case .onDate: Text("On a date")
            case .afterCount: Text("After")
            }
        }
        .accessibilityIdentifier("\(identifier).recurrenceEnds")

        switch value.end {
        case .never:
            EmptyView()
        case .onDate(let lastDay):
            DateField("Last day", selection: Binding(
                get: { lastDay },
                set: { day in update { $0.end = .onDate(day) } }),
                from: start)
                .accessibilityIdentifier("\(identifier).recurrenceEnd")
        case .afterCount(let count):
            Stepper(value: Binding(get: { count }, set: { number in update { $0.end = .afterCount(number) } }),
                    in: 1...999) {
                Text(count == 1 ? "Once" : "\(count) times")
            }
        }
    }

    private var weekdaysBinding: Binding<Set<EventRepeat.Weekday>> {
        Binding(
            get: { value?.weekdays ?? [] },
            set: { days in
                guard !days.isEmpty else { return }
                update { $0.weekdays = days }
            })
    }

    private func update(_ change: (inout EventRepeat) -> Void) {
        guard var rule = value else { return }
        change(&rule)
        recurrence = .rule(rule)
    }
}

struct WeekdayToggleRow: View {
    @Binding var selection: Set<EventRepeat.Weekday>
    var identifier = "event"
    var allowsEmpty = false
    @Environment(\.isEnabled) private var isEnabled
    private let calendar = Calendar.current

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            ForEach(EventRepeat.Weekday.ordered(for: calendar)) { day in
                let on = selection.contains(day)
                Button {
                    selection = WeekdaySelection.toggled(day, in: selection, allowsEmpty: allowsEmpty)
                } label: {
                    Text(calendar.veryShortWeekdaySymbols[day.rawValue - 1])
                        .font(.subheadline.weight(on ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        #if os(iOS)
                        .frame(minHeight: 44)
                        #else
                        .frame(minHeight: 28)
                        #endif
                        .foregroundStyle(on ? DS.FilledControl.action.foreground : Color.primary)
                        .background(on ? DS.FilledControl.action.background : Color.primary.opacity(DS.Tint.subtle),
                                    in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.weekdaySymbols[day.rawValue - 1])
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("\(identifier).repeatDay.\(day.code)")
                .disabled(!WeekdaySelection.canToggle(day, in: selection, allowsEmpty: allowsEmpty))
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .opacity(isEnabled ? 1 : 0.5)
    }
}
