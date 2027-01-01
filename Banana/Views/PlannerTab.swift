import SwiftUI

#if os(macOS)
enum MacWeekSpan: Int, CaseIterable, Identifiable {
    case twoDays = 2
    case threeDays = 3
    case fourDays = 4
    case fiveDays = 5
    case sixDays = 6
    case sevenDays = 7

    var id: Int { rawValue }
    var title: String { isAlignedWeek ? "Week" : "\(rawValue) Days" }

    var isAlignedWeek: Bool { self == .sevenDays }
}
#endif

struct PlannerTab: View, Equatable {
    @AppStorage("planMode") private var mode: PlanMode = .day
    @State private var rendersContent = AppVisibility.shared.rendersContent
    @AppStorage(PlannerTab.legacyLayoutKey) private var legacyLayout = "calendar"
    #if os(macOS)
    private static let legacyLayoutKey = "macWeekLayout"
    #else
    private static let legacyLayoutKey = "mobileWeekLayout"
    #endif

    static func == (_ lhs: PlannerTab, _ rhs: PlannerTab) -> Bool { true }

    var body: some View {
        let _ = RenderStats.note("PlannerTab")

        Group {
        if rendersContent {
            switch mode.retiringAgendaLayout(legacyLayout == "agenda") {
            case .day:
                #if os(macOS)
                MacWeekView(dayMode: true)
                #else
                WeekView(dayMode: true)
                #endif
            case .week:
                #if os(macOS)
                MacWeekView()
                #else
                WeekView()
                #endif
            }
        } else {
            Color.clear
        }
        }
        .onReceive(AppVisibility.shared.$rendersContent.removeDuplicates()) { rendersContent = $0 }
        .onAppear {
            guard legacyLayout == "agenda" else { return }
            mode = mode.retiringAgendaLayout(true)
            legacyLayout = "calendar"
        }
    }
}

struct PlanPeriodMenu: View {
    let dates: String
    var datesPlace = DatesPlace.beside
    var fills = false
    var labelWidth: CGFloat?
    var visibleDays: Int? = nil
    enum DatesPlace: Hashable { case beside, under, hidden }
    @AppStorage("planMode") private var mode: PlanMode = .day
    #if os(macOS)
    @AppStorage("macWeekSpan") private var span: MacWeekSpan = .sevenDays
    static let identifier = "mac.planner.view"
    static let choices: [Choice] = [.day, .days(3), .days(5), .week]
    #else
    static let identifier = "plan.mode"
    static let choices: [Choice] = [.day, .week]
    #endif

    enum Choice: Hashable { case day, days(Int), week }

    private var choice: Binding<Choice> {
        Binding {
            #if os(macOS)
            if mode == .week, !span.isAlignedWeek { return .days(span.rawValue) }
            #endif
            return mode == .day ? .day : .week
        } set: { new in
            mode = new == .day ? .day : .week
            #if os(macOS)
            switch new {
            case .day: break
            case .days(let n): span = MacWeekSpan(rawValue: n) ?? .sevenDays
            case .week: span = .sevenDays
            }
            #endif
        }
    }

    private var pagingHint: String {
        guard mode == .week, let visibleDays, visibleDays < 7 else { return "" }
        return "\(visibleDays) days visible. Previous and Next move one week."
    }

    private func name(_ choice: Choice) -> String {
        switch choice {
        case .day: PlanMode.day.title
        case .days(let n): "\(n) days"
        case .week: PlanMode.week.title
        }
    }

    var body: some View {
        PageTitleMenu(title: name(choice.wrappedValue), subtitle: datesPlace != .hidden && !dates.isEmpty ? dates : nil,
                      identifier: Self.identifier, fills: fills, labelWidth: labelWidth,
                      centersSubtitle: datesPlace == .under) {
            Picker("View", selection: choice) {
                ForEach(Self.choices, id: \.self) { Text(name($0)).tag($0) }
            }
            .pickerStyle(.inline)
        }
        .environment(\.layoutClass, datesPlace == .under ? .compact : .regular)
        .accessibilityValue(dates)
        .accessibilityHint(pagingHint)
        #if os(macOS)
        .help("Day, several days or week (D, 2–7, W)")
        #endif
    }
}

struct PlanStepButton: View {
    let delta: Int
    let days: Int
    var framed = false
    var showsPlanShortcut = true
    let step: (Int) -> Void

    var body: some View {
        let labels = PlanTopRow.stepLabels(days: days)
        let name = delta < 0 ? labels.previous : labels.next
        Button { step(delta) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .foregroundStyle(.primary)
                .frame(width: framed ? 44 : nil, height: framed ? 44 : nil)
                #if os(macOS)
                .frame(minWidth: 28, minHeight: 28)
                #endif
                .contentShape(Rectangle())
        }
        .tint(.primary)
        .help(showsPlanShortcut ? PlanPaging.help(name, key: delta < 0 ? "K" : "J") : name)
        .accessibilityLabel(name)
        .accessibilityIdentifier(delta < 0 ? "plan.previous" : "plan.next")
    }
}

struct PlanTodayButton: View {
    var framed = false
    var showsPlanShortcut = true
    var width: CGFloat?
    let toCurrent: () -> Void

    var body: some View {
        Button { toCurrent() } label: {
            Text("Today")
                .padding(.horizontal, framed && width == nil ? DS.Space.m : 0)
                .frame(width: width)
                .frame(minHeight: framed ? 44 : nil)
                #if os(macOS)
                .frame(minWidth: 44, minHeight: 28)
                #endif
                .contentShape(Rectangle())
        }
        .help(showsPlanShortcut ? PlanPaging.help("Go to today", key: "T") : "Go to today")
        .accessibilityIdentifier("plan.today")
    }
}

#if os(macOS)
struct MacPeriodPagingControls: View {
    let days: Int
    let anchorPrimary: String
    var anchorSecondary: String? = nil
    let fullRangeHelp: String
    let offset: Int
    var canGoForward = true
    var allowsCurrentAction = false
    var dateIdentifier = "plan.dateRange"
    var selectedDate: Date? = nil
    var earliestDate: Date? = nil
    var latestDate: Date? = nil
    var onPickDate: ((Date) -> Void)? = nil
    var datePickerRequested: Binding<Bool>? = nil
    let step: (Int) -> Void
    let toCurrent: () -> Void

    @State private var internalPopover = false
    @State private var hoveredAnchor = false
    @State private var hoveredStep: Int?
    @State private var hoveredToday = false

    private var showsPlanShortcuts: Bool { dateIdentifier == "plan.dateRange" }
    private var cue: PlanPaging.TodayCue { PlanPaging.todayCue(offset: offset) }
    private var labels: (previous: String, next: String) { PlanTopRow.stepLabels(days: days) }

    private var popoverPresented: Binding<Bool> {
        datePickerRequested ?? $internalPopover
    }

    private var anchorAccessibleLabel: String {
        guard let anchorSecondary, !anchorSecondary.isEmpty else { return anchorPrimary }
        return "\(anchorPrimary) \(anchorSecondary)"
    }

    private var todayHelp: String {
        if cue == .current && allowsCurrentAction {
            return showsPlanShortcuts ? PlanPaging.help("Scroll to now", key: "T") : "Scroll to now"
        }
        return showsPlanShortcuts ? PlanPaging.help("Go to today", key: "T") : "Go to today"
    }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            anchorControl
            pagingCapsule
        }
        .buttonStyle(.borderless)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var anchorControl: some View {
        if let selectedDate, let onPickDate {
            let pickerSelection = Binding<Date>(
                get: { selectedDate },
                set: { onPickDate($0) }
            )
            Button {
                popoverPresented.wrappedValue.toggle()
            } label: {
                anchorLabel(showsChevron: true)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 36)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(hoveredAnchor ? Color.primary.opacity(0.06) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .onHover { hoveredAnchor = $0 }
            .popover(isPresented: popoverPresented, arrowEdge: .bottom) {
                MacDatePopoverContent(
                    selection: pickerSelection,
                    earliest: earliestDate,
                    latest: latestDate
                ) {
                    popoverPresented.wrappedValue = false
                }
            }
            .help(showsPlanShortcuts
                  ? "\(fullRangeHelp) \u{2014} Jump to date (G)"
                  : "\(fullRangeHelp) \u{2014} Pick a date")
            .accessibilityLabel(anchorAccessibleLabel)
            .accessibilityValue(fullRangeHelp)
            .accessibilityIdentifier(dateIdentifier)
        } else {
            anchorLabel(showsChevron: false)
                .padding(.horizontal, 4)
                .frame(minHeight: 36)
                .help(fullRangeHelp)
                .accessibilityLabel(anchorAccessibleLabel)
                .accessibilityValue(fullRangeHelp)
                .accessibilityIdentifier(dateIdentifier)
        }
    }

    private func anchorLabel(showsChevron: Bool) -> some View {
        HStack(spacing: 4) {
            anchorTitleText
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .truncationMode(.tail)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(DS.Palette.quietText)
            }
        }
    }

    private var anchorTitleText: Text {
        let primary = Text(anchorPrimary)
            .font(.title3.weight(.bold))
            .foregroundStyle(.primary)
        guard let anchorSecondary, !anchorSecondary.isEmpty else { return primary }
        let secondary = Text(" \(anchorSecondary)")
            .font(.title3.weight(.regular))
            .foregroundStyle(.secondary)
        return primary + secondary
    }

    private var pagingCapsule: some View {
        HStack(spacing: 0) {
            stepButton(delta: -1, symbol: "chevron.left", name: labels.previous, key: "K", enabled: true)
            capsuleDivider
            todayButton
            capsuleDivider
            stepButton(delta: 1, symbol: "chevron.right", name: labels.next, key: "J", enabled: canGoForward)
        }
        .frame(height: 36)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var capsuleDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 1, height: 16)
            .accessibilityHidden(true)
    }

    private func stepButton(delta: Int, symbol: String, name: String, key: String, enabled: Bool) -> some View {
        Button { step(delta) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(enabled ? .primary : .quaternary)
                .frame(width: 28, height: 36)
                .background(hoveredStep == delta && enabled ? Color.primary.opacity(0.06) : Color.clear)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .onHover { inside in hoveredStep = inside ? delta : (hoveredStep == delta ? nil : hoveredStep) }
        .help(showsPlanShortcuts ? PlanPaging.help(name, key: key) : name)
        .accessibilityLabel(name)
        .accessibilityIdentifier(delta < 0 ? "plan.previous" : "plan.next")
    }

    private var todayButton: some View {
        let isEnabled = cue != .current || allowsCurrentAction
        return Button { toCurrent() } label: {
            HStack(spacing: 3) {
                if cue == .back {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 10, weight: .bold))
                }
                Text("Today")
                    .font(.system(size: 13, weight: cue == .current ? .medium : .semibold))
                if cue == .forward {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .bold))
                }
            }
            .foregroundStyle(cue == .current ? DS.Palette.quietText : DS.Palette.link)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .frame(minWidth: 54)
            .frame(height: 36)
            .background(hoveredToday && isEnabled ? Color.primary.opacity(0.06) : Color.clear)
            .contentShape(Rectangle())
        }
        .disabled(!isEnabled)
        .onHover { hoveredToday = $0 }
        .help(todayHelp)
        .accessibilityLabel(cue == .current && allowsCurrentAction ? "Scroll to now" : "Today")
        .accessibilityIdentifier("plan.today")
    }
}

struct MacPlanModeSwitch: View {
    let dates: String
    var compact = false

    @AppStorage("planMode") private var mode: PlanMode = .day
    @AppStorage("macWeekSpan") private var span: MacWeekSpan = .sevenDays
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredDay = false
    @State private var hoveredWeek = false

    private static let spanChoices: [MacWeekSpan] = [.threeDays, .fiveDays, .sevenDays]

    private var weekSegmentLabel: String {
        span.isAlignedWeek ? "Week" : span.title
    }

    private var compactLabel: String {
        mode == .day ? "Day" : weekSegmentLabel
    }

    private var activePillFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92)
    }

    private var activePillShadow: Color {
        colorScheme == .dark ? .clear : Color.black.opacity(0.09)
    }

    var body: some View {
        if compact {
            compactMenu
        } else {
            segmentedCapsule
        }
    }

    private var segmentedCapsule: some View {
        HStack(spacing: 2) {
            daySegment
            weekSegment
        }
        .padding(3)
        .frame(height: 36)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PlanPeriodMenu.identifier)
        .accessibilityValue(dates)
    }

    private var daySegment: some View {
        let active = mode == .day
        return Button {
            mode = .day
        } label: {
            Text("Day")
                .font(.system(size: 13, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.primary : DS.Palette.quietText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    Capsule()
                        .fill(active ? activePillFill : (hoveredDay ? Color.primary.opacity(0.05) : Color.clear))
                        .shadow(color: active ? activePillShadow : .clear, radius: 2, y: 0.5)
                )
                .contentShape(Capsule())
        }
        .onHover { hoveredDay = $0 }
        .help("Day view (D)")
        .accessibilityIdentifier("plan.mode.day")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    @ViewBuilder
    private var weekSegment: some View {
        if mode == .week {
            Menu {
                spanMenuItems
            } label: {
                weekSegmentFace(active: true)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .onHover { hoveredWeek = $0 }
            .help("Choose visible days (3, 5, W)")
            .accessibilityLabel(weekSegmentLabel)
            .accessibilityValue(dates)
            .accessibilityIdentifier("plan.mode.week")
            .accessibilityAddTraits(.isSelected)
        } else {
            Button {
                mode = .week
            } label: {
                weekSegmentFace(active: false)
            }
            .buttonStyle(.plain)
            .contextMenu { spanMenuItems }
            .onHover { hoveredWeek = $0 }
            .help("Week view (W)")
            .accessibilityLabel("Week")
            .accessibilityValue(dates)
            .accessibilityIdentifier("plan.mode.week")
        }
    }

    private func weekSegmentFace(active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(weekSegmentLabel)
                .font(.system(size: 13, weight: active ? .semibold : .medium))
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(active ? Color.primary.opacity(0.6) : DS.Palette.quietText)
        }
        .foregroundStyle(active ? Color.primary : DS.Palette.quietText)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.leading, 12)
        .padding(.trailing, 9)
        .frame(height: 30)
        .background(
            Capsule()
                .fill(active ? activePillFill : (hoveredWeek ? Color.primary.opacity(0.05) : Color.clear))
                .shadow(color: active ? activePillShadow : .clear, radius: 2, y: 0.5)
        )
        .contentShape(Capsule())
    }

    private var compactMenu: some View {
        Menu {
            Button {
                mode = .day
            } label: {
                menuRow(title: "Day", selected: mode == .day)
            }
            Divider()
            spanMenuItems
        } label: {
            HStack(spacing: 4) {
                Text(compactLabel)
                    .font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.6))
            }
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(height: 36)
        .fixedSize(horizontal: true, vertical: false)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
        .help("Day, several days, or week (D, 2–7, W)")
        .accessibilityLabel(compactLabel)
        .accessibilityValue(dates)
        .accessibilityIdentifier(PlanPeriodMenu.identifier)
    }

    @ViewBuilder
    private var spanMenuItems: some View {
        ForEach(Self.spanChoices) { choice in
            Button {
                mode = .week
                span = choice
            } label: {
                menuRow(title: choice.title, selected: mode == .week && span == choice)
            }
        }
    }

    @ViewBuilder
    private func menuRow(title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }
}
#else
struct PlanPagingToolbar<Accessory: View>: ToolbarContent {
    let days: Int
    let dates: String
    var visibleDays: Int? = nil
    let day: Date
    let isCurrent: Bool
    let step: (Int) -> Void
    let toCurrent: () -> Void
    @ViewBuilder let accessory: Accessory

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            PlanStepButton(delta: -1, days: days, step: step)
            PlanStepButton(delta: 1, days: days, step: step)
            PlanPeriodShortcut(day: day, isCurrent: isCurrent, toCurrent: toCurrent)
        }
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItemGroup(placement: .topBarLeading) {
            PlanPeriodMenu(dates: dates, datesPlace: .under, fills: true, labelWidth: 152, visibleDays: visibleDays)
            HStack(spacing: DS.Space.s) { accessory }.fixedSize()
        }
    }
}

struct PlanPagingRow<Period: View>: View {
    let days: Int
    let step: (Int) -> Void
    @ViewBuilder var period: Period

    var body: some View {
        HStack(spacing: 0) {
            PlanStepButton(delta: -1, days: days, framed: true, step: step)
            period.frame(minHeight: 44)
            PlanStepButton(delta: 1, days: days, framed: true, step: step)
        }
        .font(.body.weight(.medium))
        .background { Color.clear.glassEffect(.regular, in: .capsule) }
    }
}

struct PlanPeriodShortcut: View {
    let day: Date
    let isCurrent: Bool
    var glass = false
    let toCurrent: () -> Void

    private static let size = CGSize(width: 76, height: 44)
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let grows = typeSize.isAccessibilitySize
        ZStack {
            Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            if isCurrent {
                WeatherChip(day: day, buttonSize: Self.size, grows: grows, glass: glass)
            } else {
                PlanTodayButton(framed: true, width: grows ? nil : Self.size.width, toCurrent: toCurrent)
                    .glassEffect(glass ? .regular.interactive() : .identity, in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .frame(width: grows ? nil : Self.size.width, height: grows ? nil : Self.size.height)
        .frame(minWidth: Self.size.width, minHeight: Self.size.height)
        .fixedSize(horizontal: grows, vertical: grows)
    }
}
#endif

struct PlanModePicker: View {
    var fills = false
    var widest: CGFloat = 204
    @AppStorage("planMode") private var mode: PlanMode = .day

    var body: some View {
        PageSwitch(label: "View", selection: $mode, choices: PlanMode.allCases, title: \.title, fills: fills, widest: widest)
    }
}

struct PlanAgendaToggle: View {
    @Binding var agenda: PlanDayAgenda

    var body: some View {
        if agenda.hasRoom {
            Toggle(isOn: $agenda.requested) {
                Label("Agenda", systemImage: "list.bullet")
            }
            .accessibilityIdentifier("plan.agenda.toggle")
        }
    }
}

struct PlanAgendaPanel: ViewModifier {
    @Binding var agenda: PlanDayAgenda
    let dayMode: Bool
    let items: [Occurrence]
    let tint: (Occurrence) -> Color
    let activate: (Occurrence) -> Void
    @Environment(\.planPanelOccupied) private var occupied
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width = 0.0

    func body(content: Content) -> some View {
        let fits = PlanDayAgenda.fits(width: width, day: dayMode, occupied: occupied,
                                      accessibilityText: typeSize.isAccessibilitySize)
        HStack(spacing: 0) {
            content.frame(maxWidth: .infinity)
            if fits, agenda.requested {
                Divider()
                VStack(spacing: 0) {
                    HStack {
                        Text("Agenda").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { agenda.requested = false } label: {
                            Image(systemName: "xmark")
                                .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close agenda")
                    }
                    .padding(.leading, DS.Space.l)
                    .padding(.trailing, DS.Space.xs)
                    Divider()
                    List(items.sorted(by: Occurrence.planningOrder)) { item in
                        if opens(item) {
                            Button { activate(item) } label: { row(item) }
                                .buttonStyle(.plain)
                        } else {
                            row(item)
                        }
                    }
                    .listStyle(.plain)
                    .overlay {
                        if items.isEmpty { ContentUnavailableView("Nothing scheduled", systemImage: "calendar") }
                    }
                }
                .frame(width: 302)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("plan.agenda")
            }
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width = $0 }
        .onChange(of: fits, initial: true) { _, fits in
            if agenda.hasRoom != fits { agenda.hasRoom = fits }
        }
    }

    private func opens(_ item: Occurrence) -> Bool {
        if item.pendingWriteID != nil { return item.syncState == .failed }
        switch item.behavior {
        case .task: return item.reminderID != nil
        case .event, .allDay: return item.meeting?.eventID != nil
        case .cue: return item.routineID != nil
        case .alarm, .block: return false
        }
    }

    private func row(_ item: Occurrence) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: item.skipped ? "xmark.circle" : item.completed ? "checkmark.circle.fill" : item.icon)
                .foregroundStyle(tint(item))
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(item.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if item.behavior == .allDay {
                    Text("All day").font(.subheadline).foregroundStyle(.secondary)
                } else if item.hasScheduledTime {
                    Text(item.end.map { TimeRangeText.compact(item.start, $0) } ?? TimeRangeText.time(item.start))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let sync = item.syncState { EventSyncBadge(state: sync) }
        }
        .padding(.vertical, DS.Space.xs)
        .frame(minHeight: DS.Row.minHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(CalendarEventAccessibility.state(of: item))
    }
}
