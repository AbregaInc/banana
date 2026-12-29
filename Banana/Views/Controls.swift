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

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let button = Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .multilineTextAlignment(.center)
                .lineLimit(size == .small ? 1 : nil)
                .fixedSize(horizontal: size == .small, vertical: false)
                .frame(maxWidth: size == .page ? .infinity : nil)
                .frame(minHeight: labelHeight)
        }
        .controlSize(size == .page ? .large : size == .small ? .small : .regular)
        .buttonBorderShape(cornerRadius.map { ButtonBorderShape.roundedRectangle(radius: $0) } ?? .capsule)

        switch kind {
        case .primary:
            button
                .buttonStyle(.borderedProminent)
                .tint(destructive ? DS.Palette.danger : fill)
                .foregroundStyle(destructive ? Color.white : label)
                .fontWeight(.semibold)
                .overlay {
                    if let outline {
                        RoundedRectangle(cornerRadius: cornerRadius ?? 1_000, style: .continuous)
                            .strokeBorder(outline, lineWidth: 1).allowsHitTesting(false)
                    }
                }
        case .secondary:
            button.buttonStyle(.bordered)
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
        buttonStyle(.borderless)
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
        }
        #endif
    }
}

struct MomentField: View {
    private let title: String
    @Binding private var selection: Date
    private let earliest: Date?

    init(_ title: String, selection: Binding<Date>, from earliest: Date? = nil) {
        self.title = title
        _selection = selection
        self.earliest = earliest
    }

    var body: some View {
        #if os(macOS)
        if let earliest {
            DatePicker(title, selection: FiveMinuteGrid.binding($selection), in: earliest...,
                       displayedComponents: [.date, .hourAndMinute])
        } else {
            DatePicker(title, selection: FiveMinuteGrid.binding($selection), displayedComponents: [.date, .hourAndMinute])
        }
        #else
        LabeledContent(title) {
            FiveMinuteTimeWheel(selection: $selection, mode: .fullDate, style: .compact, minimum: earliest)
        }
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
                TextField(title, text: $text, prompt: Text(""), axis: .vertical)
                    .labelsHidden()
                    .accessibilityLabel(Text(title))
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

struct RowChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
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
