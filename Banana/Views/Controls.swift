import SwiftUI

struct AppButtonStyle: PrimitiveButtonStyle {
    enum Kind { case primary, secondary, quiet, inline }
    enum Size { case page, regular, small }

    var kind: Kind
    var size: Size = .regular
    var fill: Color = DS.Palette.accent
    var label: Color = DS.Palette.onAccent
    var outline: Color?
    var cornerRadius: CGFloat? = nil
    var fullWidth: Bool? = nil

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let expands = fullWidth ?? (size == .page)
        let button = Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .multilineTextAlignment(.center)
                .lineLimit(size == .small ? 1 : nil)
                .fixedSize(horizontal: size == .small, vertical: false)
                .frame(maxWidth: expands ? .infinity : nil)
                .frame(minHeight: labelHeight)
        }
        .controlSize(size == .page ? .large : size == .small ? .small : .regular)
        .buttonBorderShape(cornerRadius.map { ButtonBorderShape.roundedRectangle(radius: $0) } ?? .capsule)

        switch kind {
        case .primary:
            #if os(macOS)
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label
                    .multilineTextAlignment(.center)
                    .lineLimit(size == .small ? 1 : nil)
                    .fixedSize(horizontal: size == .small || !expands, vertical: false)
                    .frame(maxWidth: expands ? .infinity : nil)
            }
            .buttonStyle(MacPrimaryButtonStyle(
                size: size,
                fill: destructive ? DS.Palette.danger : fill,
                label: destructive ? Color.white : label,
                outline: outline,
                cornerRadius: cornerRadius
            ))
            #else
            let resolved = DS.FilledControl(destructive ? DS.Palette.danger : fill)
            button
                .buttonStyle(.borderedProminent)
                .tint(resolved.background)
                .foregroundStyle(destructive ? Color.white : resolved.foreground)
                .fontWeight(.semibold)
                .overlay {
                    if let outline {
                        RoundedRectangle(cornerRadius: cornerRadius ?? 1_000, style: .continuous)
                            .strokeBorder(outline, lineWidth: 1).allowsHitTesting(false)
                    }
                }
            #endif
        case .secondary:
            #if os(macOS)
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label
                    .multilineTextAlignment(.center)
                    .lineLimit(size == .small ? 1 : nil)
                    .fixedSize(horizontal: size == .small || !expands, vertical: false)
                    .frame(maxWidth: expands ? .infinity : nil)
            }
            .buttonStyle(MacSecondaryButtonStyle(
                size: size,
                destructive: destructive,
                cornerRadius: cornerRadius
            ))
            #else
            button.buttonStyle(.bordered)
            #endif
        case .quiet:
            button.buttonStyle(.borderless).foregroundStyle(.secondary)
        case .inline:
            #if os(macOS)
            button.buttonStyle(.link)
            #else
            button.buttonStyle(.borderless)
            #endif
        }
    }

    private var labelHeight: CGFloat? {
        #if os(iOS)
        switch (kind, size) {
        case (.quiet, _): DS.Row.minHeight
        case (.inline, _), (_, .small), (_, .page): nil
        default: 30
        }
        #else
        nil
        #endif
    }
}

#if os(macOS)
private struct MacPrimaryButtonStyle: ButtonStyle {
    let size: AppButtonStyle.Size
    let fill: Color
    let label: Color
    let outline: Color?
    let cornerRadius: CGFloat?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let radius = cornerRadius ?? (size == .page ? 8 : size == .small ? 6 : 7)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let verticalPadding: CGFloat = switch size {
        case .page: cornerRadius != nil ? 12 : 6
        case .regular: 5
        case .small: 3
        }
        let horizontalPadding: CGFloat = switch size {
        case .page: 16
        case .regular: 14
        case .small: 10
        }
        let minHeight: CGFloat = switch size {
        case .page: cornerRadius != nil ? 44 : 34
        case .regular: 28
        case .small: 24
        }
        let font: Font = switch size {
        case .page: cornerRadius != nil ? .body.weight(.semibold) : .system(size: 13, weight: .semibold)
        case .regular: .system(size: 13, weight: .semibold)
        case .small: .system(size: 12, weight: .semibold)
        }
        #if DEBUG
        let quietSnapshot = ProcessInfo.processInfo.arguments.contains("--snapshot-quietly")
        let isInactive = activeState == .inactive && !quietSnapshot
        #else
        let isInactive = activeState == .inactive
        #endif
        let activeFill = isInactive
            ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.primary.opacity(0.10))
            : fill
        let activeLabel = isInactive ? Color.primary.opacity(0.72) : label

        configuration.label
            .font(font)
            .foregroundStyle(isEnabled ? activeLabel : Color.primary.opacity(0.42))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minHeight: minHeight)
            .background {
                if isEnabled {
                    shape.fill(activeFill)
                        .overlay {
                            if configuration.isPressed {
                                shape.fill(Color.black.opacity(0.16))
                            } else if hovered && !isInactive {
                                shape.fill(Color.white.opacity(0.08))
                            }
                        }
                } else {
                    shape.fill(Color.primary.opacity(0.10))
                }
            }
            .overlay {
                if let outline {
                    shape.strokeBorder(outline, lineWidth: 1)
                } else if !isEnabled {
                    shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}

private struct MacSecondaryButtonStyle: ButtonStyle {
    let size: AppButtonStyle.Size
    let destructive: Bool
    let cornerRadius: CGFloat?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let radius = cornerRadius ?? (size == .page ? 8 : size == .small ? 6 : 7)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let verticalPadding: CGFloat = switch size {
        case .page: cornerRadius != nil ? 12 : 6
        case .regular: 5
        case .small: 3
        }
        let horizontalPadding: CGFloat = switch size {
        case .page: 14
        case .regular: 14
        case .small: 10
        }
        let minHeight: CGFloat = switch size {
        case .page: cornerRadius != nil ? 44 : 34
        case .regular: 28
        case .small: 24
        }
        let font: Font = switch size {
        case .page: .system(size: 13, weight: .medium)
        case .regular: .system(size: 13, weight: .medium)
        case .small: .system(size: 12, weight: .medium)
        }
        let baseFill: Color = colorScheme == .dark
            ? Color.white.opacity(configuration.isPressed ? 0.20 : (hovered ? 0.16 : 0.11))
            : Color.primary.opacity(configuration.isPressed ? 0.14 : (hovered ? 0.10 : 0.065))
        let borderColor: Color = colorScheme == .dark
            ? Color.white.opacity(0.16)
            : Color.primary.opacity(0.14)
        let textColor: Color = destructive
            ? (colorScheme == .dark ? Color(red: 1.0, green: 0.54, blue: 0.50) : Color(red: 0.78, green: 0.12, blue: 0.12))
            : .primary

        configuration.label
            .font(font)
            .foregroundStyle(isEnabled ? textColor : Color.primary.opacity(0.38))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minHeight: minHeight)
            .background(shape.fill(isEnabled ? baseFill : Color.primary.opacity(0.05)))
            .overlay(shape.strokeBorder(borderColor, lineWidth: 0.5))
            .contentShape(shape)
            .onHover { hovered = $0 }
    }
}
#endif

extension PrimitiveButtonStyle where Self == AppButtonStyle {
    static var primary: AppButtonStyle { AppButtonStyle(kind: .primary) }
    static var primaryPage: AppButtonStyle { AppButtonStyle(kind: .primary, size: .page) }
    static var primarySmall: AppButtonStyle { AppButtonStyle(kind: .primary, size: .small) }
    static var secondary: AppButtonStyle { AppButtonStyle(kind: .secondary) }
    static var secondaryPage: AppButtonStyle { AppButtonStyle(kind: .secondary, size: .page) }
    static var secondarySmall: AppButtonStyle { AppButtonStyle(kind: .secondary, size: .small) }
    static var quiet: AppButtonStyle { AppButtonStyle(kind: .quiet) }
    static var inline: AppButtonStyle { AppButtonStyle(kind: .inline, size: .small) }
}

extension View {
    func iconButton() -> some View {
        #if os(macOS)
        buttonStyle(.plain)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        #else
        buttonStyle(.borderless)
            .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
            .contentShape(Rectangle())
        #endif
    }
}

struct ChoiceChip<Label: View>: View {
    @Binding var isOn: Bool
    var size: ControlSize = .small
    var neutralSelection = false
    @ViewBuilder var label: Label

    var body: some View {
        if neutralSelection {
            toggle
                .tint(.primary)
                .fontWeight(isOn ? .semibold : .regular)
        } else {
            toggle
        }
    }

    private var toggle: some View {
        Toggle(isOn: $isOn) { label }
            .toggleStyle(.button)
            .buttonBorderShape(.capsule)
            .controlSize(size)
    }
}

struct Tag: View {
    let text: String
    var systemImage: String?
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, DS.Space.hair)
        .background(tint.opacity(DS.Tint.soft), in: Capsule())
    }
}

enum WeekdaySelection {
    static func toggled<Day: Hashable>(_ day: Day, in selection: Set<Day>, allowsEmpty: Bool) -> Set<Day> {
        guard canToggle(day, in: selection, allowsEmpty: allowsEmpty) else { return selection }
        var next = selection
        if next.contains(day) { next.remove(day) } else { next.insert(day) }
        return next
    }

    static func canToggle<Day: Hashable>(_ day: Day, in selection: Set<Day>, allowsEmpty: Bool) -> Bool {
        allowsEmpty || !(selection.count == 1 && selection.contains(day))
    }
}

struct TimeField: View {
    private let title: String
    @Binding private var selection: Date
    private let range: ClosedRange<Date>?

    init(_ title: String, selection: Binding<Date>) {
        self.title = title
        _selection = selection
        range = nil
    }

    init(_ title: String, selection: Binding<Date>, in range: ClosedRange<Date>) {
        self.title = title
        _selection = selection
        self.range = range
    }

    func wheels() -> TimeField {
        var copy = self
        copy.showsWheels = true
        return copy
    }

    private var showsWheels = false

    var body: some View {
        #if os(macOS)
        if let range {
            DatePicker(title, selection: FiveMinuteGrid.binding($selection), in: range, displayedComponents: .hourAndMinute)
        } else {
            DatePicker(title, selection: FiveMinuteGrid.binding($selection), displayedComponents: .hourAndMinute)
        }
        #else
        if showsWheels {
            FiveMinuteTimeWheel(selection: $selection, mode: .hourAndMinuteOnly, style: .wheels,
                                minimum: range?.lowerBound, maximum: range?.upperBound)
                .frame(height: 216)
                .accessibilityLabel(title)
        } else {
            LabeledContent(title) {
                FiveMinuteTimeWheel(selection: $selection, mode: .hourAndMinuteOnly, style: .compact,
                                    minimum: range?.lowerBound, maximum: range?.upperBound)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
        #endif
    }
}

#if os(macOS)
struct MacDatePopoverContent: View {
    @Binding var selection: Date
    var earliest: Date? = nil
    var latest: Date? = nil
    var onSelect: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme
    @State private var displayedMonth: Date
    @State private var hoveredDay: Date?
    @State private var hoveredHeader: HeaderHover?

    private enum HeaderHover { case prev, today, next }

    init(selection: Binding<Date>, earliest: Date? = nil, latest: Date? = nil, onSelect: @escaping () -> Void = {}) {
        _selection = selection
        self.earliest = earliest
        self.latest = latest
        self.onSelect = onSelect
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: selection.wrappedValue)
        _displayedMonth = State(initialValue: cal.date(from: comps) ?? selection.wrappedValue)
    }

    private var calendar: Calendar { Calendar.current }

    private var weekdaySymbols: [String] {
        let base = calendar.veryShortWeekdaySymbols
        let first = max(0, calendar.firstWeekday - 1)
        return (0..<7).map { base[(first + $0) % 7] }
    }

    private var monthDays: [Date?] {
        guard let range = calendar.range(of: .day, in: .month, for: displayedMonth),
              let firstOfMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: displayedMonth)) else {
            return []
        }
        let weekday = calendar.component(.weekday, from: firstOfMonth)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: leading)
        for day in range {
            cells.append(calendar.date(byAdding: .day, value: day - 1, to: firstOfMonth))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        return cells
    }

    private func isAllowed(_ day: Date) -> Bool {
        let startOfDay = calendar.startOfDay(for: day)
        if let earliest, startOfDay < calendar.startOfDay(for: earliest) { return false }
        if let latest, startOfDay > calendar.startOfDay(for: latest) { return false }
        return true
    }

    private func pick(_ day: Date) {
        let dayParts = calendar.dateComponents([.year, .month, .day], from: day)
        let timeParts = calendar.dateComponents([.hour, .minute, .second], from: selection)
        var merged = DateComponents()
        merged.year = dayParts.year
        merged.month = dayParts.month
        merged.day = dayParts.day
        merged.hour = timeParts.hour
        merged.minute = timeParts.minute
        merged.second = timeParts.second
        var updated = calendar.date(from: merged) ?? day
        if let earliest, updated < earliest { updated = earliest }
        if let latest, updated > latest { updated = latest }
        selection = updated
        onSelect()
    }

    private func stepMonth(_ delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: displayedMonth) {
            displayedMonth = next
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 4) {
                Text(displayedMonth, format: .dateTime.month(.wide).year())
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Button { stepMonth(-1) } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.secondary : Color.primary.opacity(0.72))
                        .frame(width: 24, height: 24)
                        .background(hoveredHeader == .prev ? Color.primary.opacity(0.08) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredHeader = $0 ? .prev : (hoveredHeader == .prev ? nil : hoveredHeader) }
                .accessibilityLabel("Previous month")
                let todayAllowed = isAllowed(Date())
                Button("Today") {
                    let today = Date()
                    let comps = calendar.dateComponents([.year, .month], from: today)
                    displayedMonth = calendar.date(from: comps) ?? today
                    if isAllowed(today) { pick(today) }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(todayAllowed ? Color(nsColor: .linkColor) : Color.secondary.opacity(0.4))
                .disabled(!todayAllowed)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(hoveredHeader == .today && todayAllowed ? Color.primary.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onHover { hoveredHeader = $0 ? .today : (hoveredHeader == .today ? nil : hoveredHeader) }
                Button { stepMonth(1) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.secondary : Color.primary.opacity(0.72))
                        .frame(width: 24, height: 24)
                        .background(hoveredHeader == .next ? Color.primary.opacity(0.08) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredHeader = $0 ? .next : (hoveredHeader == .next ? nil : hoveredHeader) }
                .accessibilityLabel("Next month")
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 2), count: 7), spacing: 2) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, sym in
                    Text(sym)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(colorScheme == .dark ? Color.secondary : Color.primary.opacity(0.70))
                        .frame(width: 30, height: 20)
                }
                ForEach(Array(monthDays.enumerated()), id: \.offset) { _, cell in
                    if let day = cell {
                        let selected = calendar.isDate(day, inSameDayAs: selection)
                        let today = calendar.isDateInToday(day)
                        let allowed = isAllowed(day)
                        let hovered = hoveredDay.map { calendar.isDate($0, inSameDayAs: day) } ?? false
                        Button {
                            if allowed { pick(day) }
                        } label: {
                            Text("\(calendar.component(.day, from: day))")
                                .font(.system(size: 12.5, weight: selected || today ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(selected ? DS.FilledControl.action.foreground : (today ? DS.Palette.accent : (allowed ? Color.primary : Color.secondary.opacity(0.35))))
                                .frame(width: 28, height: 28)
                                .background(
                                    selected
                                        ? DS.FilledControl.action.background
                                        : (hovered && allowed ? Color.primary.opacity(0.08) : Color.clear),
                                    in: Circle()
                                )
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!allowed)
                        .onHover { isHovering in
                            if isHovering {
                                hoveredDay = day
                            } else if hoveredDay.map({ calendar.isDate($0, inSameDayAs: day) }) == true {
                                hoveredDay = nil
                            }
                        }
                        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    } else {
                        Color.clear.frame(width: 28, height: 28)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 246)
        .onChange(of: selection) { _, updated in
            let comps = calendar.dateComponents([.year, .month], from: updated)
            if let month = calendar.date(from: comps) {
                displayedMonth = month
            }
        }
    }
}

private struct MacDatePickerButton: View {
    @Binding var selection: Date
    var earliest: Date? = nil
    var latest: Date? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isEnabled ? (open ? DS.Palette.accent : .secondary) : Color.secondary.opacity(0.45))
                Text(selection, format: .dateTime.month(.abbreviated).day().year())
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.55))
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                open
                    ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.18 : 0.10)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        open
                            ? DS.Palette.accent
                            : (hovered && isEnabled ? Color.primary.opacity(0.24) : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.11)),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityValue(selection.formatted(date: .abbreviated, time: .omitted))
        .accessibilityHint("Opens calendar")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            MacDatePopoverContent(selection: $selection, earliest: earliest, latest: latest) {
                open = false
            }
        }
    }
}
#endif

struct DateField: View {
    private let title: String
    @Binding private var selection: Date
    private let earliest: Date?
    private let latest: Date?

    init(_ title: String, selection: Binding<Date>, from earliest: Date? = nil, upTo latest: Date? = nil) {
        self.title = title
        _selection = selection
        self.earliest = earliest
        self.latest = latest
    }

    var body: some View {
        #if os(macOS)
        LabeledContent(title) {
            MacDatePickerButton(selection: $selection, earliest: earliest, latest: latest)
        }
        #else
        Group {
            if let earliest, let latest {
                DatePicker(title, selection: $selection, in: earliest...latest, displayedComponents: .date)
            } else if let earliest {
                DatePicker(title, selection: $selection, in: earliest..., displayedComponents: .date)
            } else if let latest {
                DatePicker(title, selection: $selection, in: ...latest, displayedComponents: .date)
            } else {
                DatePicker(title, selection: $selection, displayedComponents: .date)
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        #endif
    }
}

struct MomentField: View {
    private let title: String
    @Binding private var selection: Date
    private let earliest: Date?
    private let latest: Date?

    init(_ title: String, selection: Binding<Date>, from earliest: Date? = nil, upTo latest: Date? = nil) {
        self.title = title
        _selection = selection
        self.earliest = earliest
        self.latest = latest
    }

    var body: some View {
        #if os(macOS)
        LabeledContent(title) {
            HStack(alignment: .center, spacing: 6) {
                MacDatePickerButton(selection: $selection, earliest: earliest, latest: latest)
                    .offset(y: 1)
                if let earliest, let latest {
                    DatePicker("", selection: FiveMinuteGrid.binding($selection), in: earliest...latest,
                               displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .accessibilityLabel("\(title) time")
                } else if let earliest {
                    DatePicker("", selection: FiveMinuteGrid.binding($selection), in: earliest...,
                               displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .accessibilityLabel("\(title) time")
                } else if let latest {
                    DatePicker("", selection: FiveMinuteGrid.binding($selection), in: ...latest,
                               displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .accessibilityLabel("\(title) time")
                } else {
                    DatePicker("", selection: FiveMinuteGrid.binding($selection),
                               displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .accessibilityLabel("\(title) time")
                }
            }
        }
        #else
        LabeledContent(title) {
            FiveMinuteTimeWheel(selection: $selection, mode: .fullDate, style: .compact,
                                minimum: earliest, maximum: latest)
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        #endif
    }
}

extension FiveMinuteGrid {
    static func binding(_ date: Binding<Date>) -> Binding<Date> {
        Binding(get: { date.wrappedValue },
                set: { date.wrappedValue = stepped(from: date.wrappedValue, to: $0) })
    }
}

enum ClockTime {
    private static let day = Date(timeIntervalSinceReferenceDate: 0)

    static func date(minutes: Int, calendar: Calendar = .current) -> Date {
        let minutes = min(max(minutes, 0), 24 * 60 - 1)
        return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0,
                             of: calendar.startOfDay(for: day)) ?? day
    }

    static func minutes(of date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    static func stored(_ date: Date, in range: ClosedRange<Int>? = nil, calendar: Calendar = .current) -> Int {
        let picked = minutes(of: date, calendar: calendar)
        guard let range else { return picked }
        return min(max(picked, range.lowerBound), range.upperBound)
    }

    static func range(_ minutes: ClosedRange<Int>, calendar: Calendar = .current) -> ClosedRange<Date> {
        date(minutes: minutes.lowerBound, calendar: calendar) ... date(minutes: minutes.upperBound, calendar: calendar)
    }

    static func binding(_ minutes: Binding<Int>, in range: ClosedRange<Int>? = nil) -> Binding<Date> {
        Binding(get: { date(minutes: minutes.wrappedValue) },
                set: { minutes.wrappedValue = stored($0, in: range) })
    }
}

struct NotesField: View {
    let title: String
    @Binding var text: String
    var hasSectionTitle = false

    var body: some View {
        Group {
            if hasSectionTitle {
                #if os(macOS)
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Add notes")
                            .foregroundStyle(DS.Palette.quietText)
                            .allowsHitTesting(false)
                    }
                    TextField(title, text: $text, axis: .vertical)
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .accessibilityLabel(Text(title))
                }
                #else
                TextField(title, text: $text, prompt: Text("Add notes"), axis: .vertical)
                    .labelsHidden()
                    .accessibilityLabel(Text(title))
                #endif
            } else {
                TextField(title, text: $text, axis: .vertical)
            }
        }
        .lineLimit(2...8)
    }
}

extension View {
    @ViewBuilder func editingFormStyle() -> some View {
        #if os(macOS)
        self.formStyle(.grouped).formControls()
        #else
        self.formStyle(.grouped).readableColumn().formControls()
        #endif
    }

    func formControls() -> some View {
        #if os(macOS)
        toggleStyle(.switch).tint(DS.Palette.accent)
        #else
        tint(DS.Palette.accent)
        #endif
    }

    func floatingCapsule() -> some View {
        glassEffect(.regular, in: .capsule)
    }
}

struct PaletteDismissIcon: View {
    var size: CGFloat = 13
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let glyph = colorScheme == .dark ? Color(white: 0.14) : Color.white
        let fill = colorScheme == .dark ? Color(white: 0.64) : Color(white: 0.43)
        Image(systemName: "xmark.circle.fill")
            .font(.system(size: size))
            .symbolRenderingMode(.palette)
            .foregroundStyle(glyph, fill)
    }
}

struct RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            #if os(iOS)
            .foregroundStyle(Color(uiColor: .tertiaryLabel))
            #else
            .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
            #endif
            .accessibilityHidden(true)
    }
}

struct InlineEditorSections<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            ForEach(sections: content()) { section in
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    if !section.header.isEmpty {
                        VStack(alignment: .leading) { section.header }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .padding(.horizontal, DS.Space.l)
                    }
                    VStack(alignment: .leading, spacing: DS.Space.m) { section.content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DS.Space.l)
                        .padding(.vertical, DS.Space.m)
                        .dsCard()
                    if !section.footer.isEmpty {
                        VStack(alignment: .leading) { section.footer }
                            .font(.footnote).foregroundStyle(.secondary)
                            .padding(.horizontal, DS.Space.l)
                    }
                }
            }
        }
        .textFieldStyle(.plain)
        .formControls()
    }
}

struct WeatherSymbol: View {
    let name: String
    init(_ name: String) { self.name = name }

    var body: some View {
        let styles = WeatherSymbolLayers.parts(of: name).map(Self.color) + [DS.Palette.Weather.cloud, DS.Palette.Weather.cloud]
        Image(systemName: name)
            .symbolRenderingMode(.palette)
            .foregroundStyle(styles[0], styles[1], styles[2])
    }

    private static func color(_ part: WeatherSymbolLayers.Part) -> Color {
        switch part {
        case .cloud: DS.Palette.Weather.cloud
        case .light: DS.Palette.Weather.light
        case .wet: DS.Palette.Weather.wet
        }
    }
}
