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
struct MacPeriodPagingControls<Mode: View>: View {
    let days: Int
    let dates: String
    let isCurrent: Bool
    var canGoForward = true
    var dateIdentifier = "plan.dateRange"
    var forecastDay: Date?
    let step: (Int) -> Void
    let toCurrent: () -> Void
    @ViewBuilder var mode: Mode

    private var showsPlanShortcuts: Bool { dateIdentifier == "plan.dateRange" }
    private static var shortcutSize: CGSize { CGSize(width: 56, height: 28) }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            HStack(spacing: DS.Space.xs) {
                PlanStepButton(delta: -1, days: days, showsPlanShortcut: showsPlanShortcuts, step: step)
                VStack(spacing: 0) {
                    mode
                    Text(dates)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.middle)
                        .help(dates)
                        .accessibilityIdentifier(dateIdentifier)
                }
                .frame(maxWidth: .infinity)
                PlanStepButton(delta: 1, days: days, showsPlanShortcut: showsPlanShortcuts, step: step)
                    .disabled(!canGoForward)
            }
            ZStack {
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                if isCurrent, let forecastDay {
                    WeatherChip(day: forecastDay, buttonSize: Self.shortcutSize)
                } else {
                    PlanTodayButton(showsPlanShortcut: showsPlanShortcuts, width: Self.shortcutSize.width, toCurrent: toCurrent)
                        .disabled(isCurrent)
                }
            }
            .frame(width: Self.shortcutSize.width, height: Self.shortcutSize.height)
        }
        .buttonStyle(.borderless)
        .accessibilityElement(children: .contain)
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
