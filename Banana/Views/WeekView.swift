import SwiftUI
import Combine
#if os(iOS)
import UIKit
#endif
#if os(macOS)
import AppKit
#endif

@MainActor
private final class CalendarPageLoading: ObservableObject {
    @Published private(set) var active = false

    func set(_ value: Bool) {
        if active != value { active = value }
    }
}

private struct CalendarRefreshStatus<Content: View>: View {
    @ObservedObject var loading: CalendarPageLoading
    @ViewBuilder var content: (Bool) -> Content

    var body: some View { content(loading.active) }
}

private struct CalendarUntimedLabel: View {
    let occurrence: Occurrence
    let tint: Color
    var fillsRow = false
    var height: CGFloat = 24
    var inList = false

    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish

    private var symbol: String? {
        if let sync = occurrence.syncState { return sync.symbolName }
        let allDaySymbol = occurrence.fillsTopRow ? "calendar.badge.clock" : nil
        return occurrence.calendarStatus().symbol(distinguish: distinguish,
            fallback: occurrence.sitsInTopRow ? allDaySymbol : occurrence.icon)
    }

    var body: some View {
        let busy = occurrence.fillsTopRow
        let free = occurrence.lastsADayOrLonger ? occurrence.showsAsFree : occurrence.behavior == .allDay && !busy
        let weight: Font.Weight = busy ? .semibold : .medium
        HStack(spacing: DS.Space.xs) {
            Capsule()
                .fill(tint)
                .frame(width: DS.Event.spineWidth, height: min(16, height - 6))
            if let symbol {
                Image(systemName: symbol)
                    .accessibilityHidden(true)
            }
            Text(occurrence.title)
                .lineLimit(inList ? nil : 1)
                .strikethrough(occurrence.completed || occurrence.skipped, color: .secondary)
        }
        .font(inList ? .subheadline.weight(weight) : DS.Typeface.small(weight))
        .foregroundStyle(.primary)
        .padding(.horizontal, inList ? DS.Space.s : 6)
        .frame(maxWidth: fillsRow ? .infinity : nil, minHeight: height, alignment: .leading)
        .background(tint.opacity(busy ? DS.Event.fill : DS.Event.quietFill), in: Capsule())
        .overlay {
            if free { Capsule().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
        }
        .contentShape(Rectangle())
    }
}

enum GridDraftSelection {
    static func rangeLabel(start: Date, durationMinutes: Int, calendar: Calendar = .current) -> String {
        let end = calendar.date(byAdding: .minute, value: durationMinutes, to: start)
            ?? start.addingTimeInterval(TimeInterval(durationMinutes * 60))
        return "\(start.formatted(.dateTime.hour().minute())) – \(end.formatted(.dateTime.hour().minute()))"
    }
}

@MainActor
func untimedMomentIsDue(_ occurrence: Occurrence, routines: [Routine], signals: CalendarSignals,
                        now: Date = Date()) -> Bool {
    guard occurrence.isUntimedCue else { return false }
    let followsWorkout = routines.first { $0.id == occurrence.routineID }?.triggerKind == .workoutStart
    return UntimedMoments.shows(start: occurrence.start, completed: occurrence.completed,
                                skipped: occurrence.skipped,
                                workedOut: followsWorkout && signals.didWorkout(on: occurrence.start), now: now)
}

enum DayColumn {
    static func visibleInterval(of occurrence: Occurrence,
                                on day: Date,
                                calendar: Calendar = .current) -> DateInterval {
        let dayStart = calendar.startOfDay(for: day)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
            ?? dayStart.addingTimeInterval(86_400)
        let start = min(max(occurrence.start, dayStart), dayEnd)
        let end = max(min(occurrence.resolvedEnd, dayEnd), start)
        return DateInterval(start: start, end: end)
    }

    static func occurrences(_ occurrences: [Occurrence],
                            on day: Date,
                            calendar: Calendar = .current) -> [Occurrence] {
        let range = CalendarDayRange(day: day, calendar: calendar)
        return occurrences.filter {
            range.contains(start: $0.start, end: $0.resolvedEnd, timed: $0.hasScheduledTime)
        }
    }
}

enum CalendarLaneAllocator {
    struct Placement: Equatable, Identifiable {
        var id: String { occurrence.id }
        let occurrence: Occurrence
        let lane: Int
        let laneCount: Int
        var laneSpan: Int = 1
        var conflict = false
    }

    static func placements(_ occurrences: [Occurrence]) -> [Placement] {
        let plan = CalendarLanePlan.make(occurrences.map {
            .init(id: $0.id, start: $0.start, end: $0.resolvedEnd)
        })
        return plan.map {
            Placement(occurrence: occurrences[$0.index], lane: $0.lane, laneCount: $0.laneCount, laneSpan: $0.laneSpan)
        }
    }

}

private struct Stripes: View {
    let color: Color
    var spacing: CGFloat = 5

    var body: some View {
        Canvas { context, size in
            var x = -size.height
            let path = Path { p in
                while x < size.width + size.height {
                    p.move(to: CGPoint(x: x, y: size.height))
                    p.addLine(to: CGPoint(x: x + size.height, y: 0))
                    x += spacing
                }
            }
            context.stroke(path, with: .color(color), lineWidth: 1)
        }
        .drawingGroup()
        .accessibilityHidden(true)
    }
}

private struct BlockedDayFill: View {
    let color: Color

    var body: some View {
        ZStack {
            color.opacity(DS.Tint.fill)
            Stripes(color: color.opacity(DS.Tint.strong), spacing: 8)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var blockedDayBase: Color? = nil
}

private struct BlockedDayBase: ViewModifier {
    @Environment(\.blockedDayBase) private var base
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let base {
            content.background(base, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content
        }
    }
}

private extension View {
    func blockedDayBase(cornerRadius: CGFloat) -> some View {
        modifier(BlockedDayBase(cornerRadius: cornerRadius))
    }
}

private struct TravelBand: View {
    let minutes: Int
    let height: CGFloat
    var detail: TravelLegDetail? = nil
    var isReturn = false

    private var icon: String { detail?.mode.systemImage ?? (isReturn ? "house" : "figure.walk.motion") }
    private var text: String {
        if let detail { return isReturn ? "\(detail.minutes) min home" : detail.summary }
        return "\(minutes) min"
    }
    private var tint: Color { DS.Palette.travel }

    private var symbol: some View {
        Image(systemName: icon)
            .font(DS.Typeface.small(.semibold))
    }

    private func label(_ value: String) -> some View {
        HStack(spacing: 3) {
            symbol
            Text(value).lineLimit(1)
        }
        .fixedSize()
    }

    private var minutesText: String {
        "\(detail?.minutes ?? minutes) min"
    }

    var body: some View {
        #if DEBUG
        let _ = RenderStats.note("TravelBand.\(isReturn ? "home" : "there").\(detail?.mode.rawValue ?? "none").\(detail?.placeName ?? "")")
        #endif
        ViewThatFits(in: .horizontal) {
            if height >= 22 && text != minutesText {
                label(text)
            }
            if height >= DS.Typeface.minimumSize + 2 {
                label(minutesText)
                Text(minutesText).fixedSize()
            }
            symbol
        }
        .font(DS.Typeface.small(.medium).monospacedDigit())
        .foregroundStyle(.primary)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: height >= 22 ? .leading : .center)
        .background(tint.opacity(DS.Tint.subtle), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
        .blockedDayBase(cornerRadius: 3)
        .allowsHitTesting(false)
        .accessibilityLabel(isReturn ? "Travel home, \(minutesText)" : "Travel, \(text)")
    }
}

enum GridOpeningHour {
    static var current: Int {
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return 9 }
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--calendar-opening-hour"), args.indices.contains(index + 1),
           let hour = Int(args[index + 1]), (0...23).contains(hour) { return hour }
        #endif
        return Calendar.current.component(.hour, from: Date())
    }
}

func sourceCalendarColor(_ occ: Occurrence, colors: [String: String]) -> Color? {
    guard occ.behavior == .event || occ.behavior == .allDay,
          let id = occ.meeting?.calendarID,
          let hex = colors[id] else { return nil }
    return calendarTint(hex)
}

private extension CalendarLaneAllocator.Placement {
    var laneInput: CalendarLanePlan.MobileItem {
        CalendarLanePlan.MobileItem(id: id, start: occurrence.start, end: occurrence.resolvedEnd,
                                    lane: lane, laneCount: laneCount, laneSpan: laneSpan)
    }
}

private func calendarConflicts(_ placements: [CalendarLaneAllocator.Placement]) -> Set<String> {
    CalendarConflict.identifiers(inStartOrder: placements.lazy.compactMap { placement in
        placement.occurrence.planBusyInterval.map { (placement.id, $0) }
    })
}

private struct CalendarGridProposal {
    let slot: CalendarEditSlot
    let original: Occurrence

    init?<Day>(slot: CalendarEditSlot?, days: [Day], date: KeyPath<Day, Date>,
               items: KeyPath<Day, [Occurrence]>, visible: Range<Int>? = nil) {
        guard let slot, days.indices.contains(where: { index in
            (visible?.contains(index) ?? true) && Calendar.current.isDate(days[index][keyPath: date], inSameDayAs: slot.start)
        }) else { return nil }
        for day in days {
            if let item = day[keyPath: items].first(where: {
                $0.behavior == .event && $0.hasScheduledTime &&
                    slot.moves($0.meeting?.eventID, from: $0.start, until: $0.resolvedEnd)
            }) {
                self.slot = slot
                original = item
                return
            }
        }
        return nil
    }

    func items(_ existing: [Occurrence], on day: Date) -> [Occurrence]? {
        guard var preview = slot.projecting(existing, on: day, calendar: .current, original: original,
            move: { item, start, end in
                item.start = start
                item.end = end
                item.meeting?.start = start
                item.meeting?.end = end
            }) else { return nil }
        preview.sort(by: Occurrence.planningOrder)
        return preview
    }
}

struct OverflowCluster: Identifiable {
    let start: Date
    let hidden: Int
    let items: [Occurrence]
    var id: Date { start }
}

struct PendingEventDelete: Identifiable {
    let meeting: MeetingInfo
    let recurring: Bool
    var id: String { meeting.id }
}

struct PendingEventMove: Identifiable {
    let meeting: MeetingInfo
    let occurrenceID: String
    let newStart: Date
    var id: String { "\(meeting.id)-\(newStart.timeIntervalSince1970)" }
}

#if os(macOS)
struct MacWeekView: View {
    private let calendarScope = ShellCalendarScope.shared
    @ObservedObject private var booking = BookingCenter.shared
    private var occurrences: OccurrenceStore { .shared }
    @EnvironmentObject private var routines: RoutineStore
    @Environment(\.weekSmartStore) private var installedSmartStore
    private var smart: SmartScheduleStore {
        guard let store = installedSmartStore.store else {
            preconditionFailure("MacWeekView requires the installed SmartScheduleStore")
        }
        return store
    }

    @AppStorage("macWeekSpan") private var weekSpan: MacWeekSpan = .sevenDays
    private let dayMode: Bool
    @State private var dayAgenda = PlanDayAgenda()
    @State private var showingDatePicker = false
    @Environment(\.inspectedPlanID) private var inspectedPlanID
    @Environment(\.planEditPreview) private var editPreview
    private var selectedEventID: String? { eventSheet?.googleMeeting.id ?? inspectedPlanID }
    private var activeSlot: CalendarEditSlot? {
        guard let slot = editPreview?.slot, slot.eventID == selectedEventID else { return nil }
        return slot
    }

    init(dayMode: Bool = false) {
        self.dayMode = dayMode
        let initialOffset: Int
        if Self.restoresAnchorDay,
           let stored = UserDefaults.standard.string(forKey: MacSessionRestore.planAnchorDayKey),
           let anchor = MacSessionRestore.decodedAnchorDay(stored) {
            let storedSpan = MacWeekSpan(rawValue: UserDefaults.standard.integer(forKey: "macWeekSpan")) ?? .sevenDays
            initialOffset = Self.periodOffset(to: anchor, dayMode: dayMode, weekSpan: storedSpan)
        } else {
            initialOffset = 0
        }
        _weekOffset = State(initialValue: initialOffset)
    }

    private static var restoresAnchorDay: Bool {
        #if PI_DEVELOPMENT
        false
        #elseif DEBUG
        let args = ProcessInfo.processInfo.arguments
        return !args.contains("--ui-audit")
            && !args.contains("--snapshot-app-store")
            && !args.contains("--ui-preview")
            && !MailKeyDriver.requested
        #else
        true
        #endif
    }

    private var visibleDayCount: Int { dayMode ? 1 : weekSpan.rawValue }

    @State private var mountedDays: [MacWeekDay]?
    private struct VisibleLayout {
        let placements: [MacWeekPlacement]
        let overflow: [OverflowCluster]
        let clustered: Set<String>
    }
    private typealias PreparedWeekMount = (days: [MacWeekDay], timedLayouts: [Date: TimedLayout])
    @State private var mountSnapshot = CalendarMountSnapshot<PreparedWeekMount>()
    private var resolvedMount: PreparedWeekMount {
        mountSnapshot.resolve {
            let resolvedDays = makeDays(occurrences.occurrences)
            let layouts = Self.reuseTimedLayouts
                ? Dictionary(uniqueKeysWithValues: resolvedDays.map { ($0.date, Self.makeTimedLayout(for: $0)) })
                : [:]
            return (resolvedDays, layouts)
        }
    }
    private var days: [MacWeekDay] {
        mountedDays ?? resolvedMount.days
    }
    @State private var preparedTimedLayouts: [Date: TimedLayout] = [:]
    private static let reuseTimedLayouts: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--calendar-recompute-layout")
        #else
        true
        #endif
    }()

    @State private var visibleSmartRevision = 0
    @State private var editing: Routine?
    @State private var movingOccurrence: Occurrence?
    @State private var inspectingCue: Occurrence?
    @State private var addingExtraFor: Routine?
    @State private var afterSheet: (() -> Void)?
    @State private var failedWriteToResolve: UUID?
    @Environment(\.alarmStore) private var alarmsRef
    @State private var draggingEventID: String?
    @State private var dragOffsetY: CGFloat = 0
    @State private var dragDayShift: Int = 0
    @State private var pendingRecurringMove: PendingEventMove?
    @State private var moveError: String?
    @State private var moveState = CalendarEventMoveState()
    @State private var deletingMeeting: PendingEventDelete?
    @State private var mountedOverdueReminders: [Occurrence]?
    private var overdueReminders: [Occurrence] {
        mountedOverdueReminders ?? occurrences.overdueTasks
    }
    @ObservedObject private var signals = CalendarSignals.shared
    @State private var remindersExpanded = false
    @State private var untimedOverflowDay: Date?
    @ObservedObject private var attention = PlanAttention.shared
    @State private var reschedulingTask: Occurrence?
    @State private var editingTask: Occurrence?
    @State private var eventSheet: CalendarEventSheet?
    @State private var newEventRequest: MacNewEventRequest?
    @State private var showingNewTask = false
    @State private var newTaskDue: Date?
    @State private var showingAlarms = false
    @State private var draftSelection: MacGridSelection?
    @State private var weekOffset = 0
    @State private var loading = CalendarPageLoading()
    @State private var nativeInitialOffset: CGFloat?
    @State private var macGridFocus: CalendarGridFocus?

    private var macTitleToReveal: CalendarTitleFrame? {
        let proposed = activeSlot == nil ? nil : editPreview?.focus
        guard let focus = proposed ?? macGridFocus, let day = days.first(where: { Calendar.app.isDate($0.date, inSameDayAs: focus.time) })
        else { return nil }
        return CalendarTitleFrame(request: focus.id, top: gridY(for: focus.time, on: day.date), height: 42)
    }
    @State private var didSetInitialScroll = false
    @AppStorage("macDayScrollOffset") private var persistedDayScrollOffset: Double = -1
    @State private var scrollBookkeeping = MacGridScrollBookkeeping()
    #if DEBUG
    @State private var didOpenDebugSheet = false
    #endif

    @State private var secondaryZone: TimeZone?
    private static let primaryGutterWidth: CGFloat = 58
    private static let secondaryGutterWidth: CGFloat = 60
    private var timeGutterWidth: CGFloat { Self.primaryGutterWidth + (secondaryZone == nil ? 0 : Self.secondaryGutterWidth) }
    private let hourHeight: CGFloat = 58
    private let dayHeaderHeight: CGFloat = 30
    private var allDayHeight: CGFloat {
        switch days.map({ untimedItems($0).count }).max() ?? 0 {
        case ...1: 28
        case 2: 48
        default: 64
        }
    }
    private let reminderRowHeight: CGFloat = 34
    private let maxVisibleReminderRows = 3

    private var gridHeight: CGFloat { hourHeight * 24 }

    var body: some View {
        let _ = RenderStats.note("MacWeekView")
        let _ = visibleSmartRevision

        NavigationStack {
            VStack(spacing: 0) {
                PlanPromptCard()
                if dayMode { ReminderTimingOffers().padding(.vertical, DS.Space.xs) }
                dayHeaders
                if hasReminderRows {
                    Divider()
                    reminderRows
                }
                if hasUntimedItems {
                    Divider()
                    allDayRow
                }
                Divider()
                GeometryReader { geometry in
                    let viewportWidth = geometry.size.width
                    TimelineView(.everyMinute) { timeline in
                        let now = CalendarNowLine.minute(of: timeline.date)
                        let tiles = macViewportItems(width: geometry.size.width, now: now)
                        let nowOverlay = macNowOverlay(width: geometry.size.width, now: now, items: tiles)
                        let extent = tiles.reduce(gridHeight) { bottom, item in
                            max(bottom, CalendarTitleFrame.extent(grid: gridHeight, frame: item.frame,
                                                                  protectsTitle: item.protectsTitle))
                        }
                        CalendarMacCollectionViewport(
                            items: tiles,
                            contentSize: CGSize(width: geometry.size.width, height: extent),
                            background: AnyView(timeGrid()),
                            backgroundKey: macViewportBackgroundKey(),
                            overlay: nowOverlay.view,
                            overlayKey: nowOverlay.key,
                            initialOffset: nativeInitialOffset ?? openingScrollOffset(),
                            titleToReveal: macTitleToReveal,
                            activeID: CalendarEventDragFeedback.experimentalEnabled ? nil : draggingEventID,
                            onOffset: { scrollBookkeeping.offset = $0.rounded() },
                            onScrollEnd: { persistDayScrollPosition() },
                            slotActions: { nativeSlotActions(at: $0, width: viewportWidth) })
                    }
                }
                .preference(key: PlanGutterWidth.self, value: timeGutterWidth)
                .accessibilityIdentifier("mac.week.timeGrid")
                #if DEBUG
                if Self.observationAuditEnabled {
                    HStack {
                        Button("Change audit palette") {
                            var colors = smart.calendarColorHex
                            colors["stress-observation-audit"] = colors["stress-observation-audit"] == "FF0000" ? "00FF00" : "FF0000"
                            smart.injectPreviewCalendarColors(colors)
                        }
                        .accessibilityIdentifier("calendar.audit.changePalette")
                        Button("Republish audit palette") {
                            smart.injectPreviewCalendarColors(smart.calendarColorHex)
                        }
                        .accessibilityIdentifier("calendar.audit.repeatPalette")
                        Text(smart.calendarColorHex["stress-observation-audit"] ?? "unset")
                            .accessibilityIdentifier("calendar.audit.palette")
                        Text(String(RenderStats.lifetimeCount("MacWeekView")))
                            .accessibilityIdentifier("calendar.audit.renderCount")
                        Text("native")
                            .accessibilityIdentifier("calendar.audit.hoverPolicy")
                        Text(CalendarEventDragFeedback.experimentalEnabled ? "local" : "parent")
                            .accessibilityIdentifier("calendar.audit.dragPolicy")
                        Text(CalendarEventAccessibility.enabled ? "grouped" : "children")
                            .accessibilityIdentifier("calendar.audit.eventAccessibilityPolicy")
                        Text(String(persistedDayScrollOffset))
                            .accessibilityIdentifier("calendar.audit.savedDayOffset")
                        if PendingCalendarWriteStore.auditLocalWriteFailureEnabled {
                            Text("Local writes disabled")
                                .accessibilityIdentifier("calendar.audit.localWriteFailure")
                        }
                    }.padding(8)
                }
                #endif
            }
            .background(Color(uiColor: .systemBackground))
            .modifier(PlanAgendaPanel(agenda: $dayAgenda, dayMode: dayMode, items: days.first?.items ?? [],
                                      tint: { blockTint(for: $0) }, activate: activate))
            .navigationTitle(dateRangeTitle)
            .toolbar(removing: .title)
            .macToolbarLeading { plannerPaging }
            .macToolbarStatus { plannerStatus }
            .macToolbarActions { plannerActions }
            .sheet(item: $eventSheet) {
                CalendarEventSheetView(sheet: $0) {
                    Task {
                        await smart.refreshAgenda()
                        await occurrences.recompute()
                    }
                }
            }
            .confirmationDialog(
                deletingMeeting.map { "Delete “\($0.meeting.title)”?" } ?? "Delete event?",
                isPresented: Binding(get: { deletingMeeting != nil },
                                     set: { if !$0 { deletingMeeting = nil } }),
                titleVisibility: .visible
            ) {
                if deletingMeeting?.recurring == true {
                    Button("Delete this event only", role: .destructive) {
                        if let d = deletingMeeting {
                            ToastCenter.shared.deferDelete(d.meeting, span: .thisEvent, smart: smart)
                        }
                        deletingMeeting = nil
                    }
                    Button("Delete this and all future", role: .destructive) {
                        if let d = deletingMeeting {
                            ToastCenter.shared.deferDelete(d.meeting, span: .futureEvents, smart: smart)
                        }
                        deletingMeeting = nil
                    }
                } else {
                    Button("Delete", role: .destructive) {
                        if let d = deletingMeeting {
                            ToastCenter.shared.deferDelete(d.meeting, span: .thisEvent, smart: smart)
                        }
                        deletingMeeting = nil
                    }
                }
                Button("Cancel", role: .cancel) { deletingMeeting = nil }
            }
            .modifier(CalendarMoveDialogsModifier(
                pendingRecurringMove: $pendingRecurringMove,
                moveState: $moveState,
                moveError: $moveError,
                smart: smart,
                occurrences: occurrences
            ))
            .sheet(item: $movingOccurrence, onDismiss: runAfterSheet) { occurrence in
                OccurrenceTimeSheet(title: "Move \(occurrence.title)", initial: occurrence.start) { newStart in
                    if let key = occurrence.occurrenceKey {
                        ExceptionStore.shared.reschedule(key, to: newStart)
                        Task { await occurrences.recompute() }
                    } else if let meeting = occurrence.meeting {
                        afterSheet = {
                            if smart.meetingRecurs(meeting) {
                                pendingRecurringMove = PendingEventMove(meeting: meeting,
                                                                        occurrenceID: occurrence.id,
                                                                        newStart: newStart)
                            } else {
                                CalendarMoveCoordinator.commitMove(
                                    meeting, occurrenceID: occurrence.id, to: newStart, span: .thisEvent,
                                    moveState: $moveState, moveError: $moveError,
                                    smart: smart, occurrences: occurrences
                                )
                            }
                        }
                    }
                }
            }
            .modifier(CalendarSharedSheetsModifier(
                editing: $editing,
                inspectingCue: $inspectingCue,
                addingExtraFor: $addingExtraFor,
                reschedulingTask: $reschedulingTask,
                editingTask: $editingTask,
                afterCueSheet: $afterSheet,
                smart: smart,
                occurrences: occurrences,
                routines: routines,
                onMoveCue: { movingOccurrence = $0 }
            ))
            .modifier(CalendarFailedWriteDialogModifier(
                failedWriteToResolve: $failedWriteToResolve,
                occurrences: occurrences
            ))
            .onAdd(.event, .reminder, .alarm) { kind in
                switch kind {
                case .event:
                    newEventRequest = MacNewEventRequest(start: defaultNewEventStart(), durationMinutes: 60, phrase: PageChrome.shared.takeEventPhrase())
                case .reminder:
                    newTaskDue = defaultNewEventStart()
                    showingNewTask = true
                default: showingAlarms = true
                }
            }
            .sheet(item: $newEventRequest) { request in
                NewCalendarEventSheet(
                    initialStart: request.start,
                    initialDurationMinutes: request.durationMinutes, initialPhrase: request.phrase
                )
            }
            .sheet(isPresented: $showingNewTask, onDismiss: { newTaskDue = nil }) {
                NewTaskSheet(initialDue: newTaskDue)
            }
            .sheet(isPresented: $showingAlarms) { OneOffAlarmSheet().toastHost() }
        }
        .onChange(of: calendarScope.calendarIDs) { _, _ in rebuild(occurrences.occurrences) }
        .onAppear {
            rebuild(occurrences.occurrences)
            setInitialScrollPosition()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--mac-new-event"), !didOpenDebugSheet {
                didOpenDebugSheet = true
                newEventRequest = MacNewEventRequest(start: defaultNewEventStart(), durationMinutes: 60)
            }
            #endif
        }
        .task {
            #if DEBUG
            guard !ProcessInfo.processInfo.arguments.contains("--ui-audit") else { return }
            #endif
            async let rollingRefresh: Void = occurrences.recomputeIfStale()
            async let windowRefresh: Void = refreshVisibleWeek()
            _ = await (rollingRefresh, windowRefresh)
        }
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--offscreen-recompute-regression") else { return }
            try? await Task.sleep(for: .seconds(4))
            for round in 0..<20 where !Task.isCancelled {
                occurrences.republishWithOffscreenChange(round: round)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        #endif
        .onReceive(occurrences.$occurrences.dropFirst().receive(on: RunLoop.main)) { _ in
            rebuild(occurrences.occurrences)
            Task { await refreshVisibleWeek() }
        }
        .onReceive(occurrences.$planningWindowRevision) { _ in
            rebuild(occurrences.occurrences)
        }
        .onReceive(smart.$flightLegs.dropFirst()) { _ in
            DispatchQueue.main.async { updateSecondaryZone() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .seconds(0.5), scheduler: RunLoop.main)) { _ in
            updateSecondaryZone()
        }
        .onReceive(MacNavigator.shared.$offeredSlots.dropFirst()) { slots in
            guard let first = slots.first?.start,
                  let firstDay = days.first?.date, let lastDay = days.last?.date,
                  !(firstDay...Calendar.current.date(byAdding: .day, value: 1, to: lastDay)!).contains(first)
            else { return }
            DispatchQueue.main.async { MacCommandCenter.shared.perform(.goTo(first)) }
        }
        .onReceive(ToastCenter.shared.$hiddenIDs.dropFirst()) { _ in
            DispatchQueue.main.async { rebuild(occurrences.occurrences) }
        }
        .onReceive(smart.$calendarColorHex.removeDuplicates().dropFirst()) { _ in
            visibleSmartInputChanged()
        }
        .onReceive(smart.$commuteLegs.removeDuplicates().dropFirst()) { _ in
            visibleSmartInputChanged()
        }
        .onReceive(occurrences.$travelBands.dropFirst()) { next in
            let shown = planningWindowRange(visibleStart: visibleWeekStart)
            guard next.differs(from: occurrences.travelBands, from: shown.start, to: shown.end) else { return }
            visibleSmartInputChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: .macNewEventRequested)) { _ in
            newEventRequest = MacNewEventRequest(start: defaultNewEventStart(), durationMinutes: 60)
        }
        .onReceive(NotificationCenter.default.publisher(for: .macNewTaskRequested)) { _ in
            showingNewTask = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .macCalendarAction)) { note in
            guard let action = note.object as? MacCalendarAction else { return }
            switch action {
            case .today: moveToCurrentWeek()
            case .nextPeriod: moveWeek(1)
            case .previousPeriod: moveWeek(-1)
            case .pickDate: showingDatePicker.toggle()
            case .goTo(let date): moveWeek(periodOffset(to: date) - weekOffset)
            case .newEvent:
                newEventRequest = MacNewEventRequest(start: defaultNewEventStart(), durationMinutes: 60)
            case .newTask: showingNewTask = true
            case .shareAvailability: MacNavigator.shared.toggleAvailability()
            default: break
            }
        }
        .onReceive(PlanOpenRequests.shared.$pending) { pending in
            guard let pending else { return }
            Task { @MainActor in
                guard PlanOpenRequests.shared.take(pending) else { return }
                await openFromPush(pending)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .macForceRefreshRequested)) { _ in
            Task { await smart.refreshCalendar(); await occurrences.recompute() }
        }
        .onChange(of: weekSpan) {
            draftSelection = nil
            weekOffset = 0
            persistAnchorDay()
            rebuild(occurrences.occurrences)
            Task { await refreshVisibleWeek() }
        }
        .onReceive(
            smart.$settings
                .map(\.weekStartWeekday)
                .removeDuplicates()
                .dropFirst()
        ) { _ in
            draftSelection = nil
            rebuild(occurrences.occurrences)
            Task { await refreshVisibleWeek() }
        }
        .onDisappear { persistDayScrollPosition() }
        .background {
            MacHorizontalPeriodSwipe { moveWeek($0) }
        }
    }

    #if DEBUG
    private static let observationAuditEnabled = ScaleStress.days != nil
        && ProcessInfo.processInfo.arguments.contains("--calendar-observation-audit")
    private static let observationControlEnabled = ProcessInfo.processInfo.arguments.contains("--calendar-observation-control")
    #endif

    private func visibleSmartInputChanged() {
        #if DEBUG
        if Self.observationControlEnabled {
            rebuild(occurrences.occurrences)
            return
        }
        #endif
        visibleSmartRevision &+= 1
    }

    private var plannerPaging: some View {
        let start = days.first?.date ?? visibleWeekStart
        let anchor = PlanPaging.anchorTitle(start: start, days: visibleDayCount, calendar: .app)
        let dates = PlanPaging.dates(start: start, days: visibleDayCount, calendar: .app)
        return MacPeriodPagingControls(
            days: visibleDayCount,
            anchorPrimary: anchor.primary,
            anchorSecondary: anchor.secondary,
            fullRangeHelp: dates,
            offset: weekOffset,
            allowsCurrentAction: true,
            selectedDate: start,
            onPickDate: { picked in
                moveWeek(periodOffset(to: picked) - weekOffset)
            },
            datePickerRequested: $showingDatePicker,
            step: moveWeek,
            toCurrent: moveToCurrentWeek
        )
    }

    @ViewBuilder private var plannerStatus: some View {
        if let weatherDay = dayMode ? days.first?.date : (days.contains(where: \.isToday) ? Date() : nil) {
            WeatherChip(day: weatherDay)
        }
        CalendarRefreshStatus(loading: loading) { active in
            if active { ProgressView().controlSize(.small) }
        }
    }

    private var plannerActions: some View {
        let start = days.first?.date ?? visibleWeekStart
        let dates = PlanPaging.dates(start: start, days: visibleDayCount, calendar: .app)
        return HStack(spacing: DS.Space.s) {
            ViewThatFits(in: .horizontal) {
                MacPlanModeSwitch(dates: dates)
                MacPlanModeSwitch(dates: dates, compact: true)
            }
            MoreMenu(identifier: "mac.planner.more") {
                PlanAgendaToggle(agenda: $dayAgenda)
                BookingShareButton()
                Button { MacNavigator.shared.toggleAvailability() } label: {
                    Label("Share availability", systemImage: "calendar.badge.checkmark")
                }
                .help("Share availability (S)")
                Button { NotificationCenter.default.post(name: .macForceRefreshRequested, object: nil) } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .help("Share and refresh")
        }
    }

    private func overflowList(_ cluster: OverflowCluster, dismiss: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(cluster.items.count) events · \(cluster.start.formatted(.dateTime.weekday().month().day()))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(cluster.items) { item in
                        Button {
                            dismiss()
                            activate(item)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.completed ? "checkmark.circle.fill" : item.icon)
                                    .foregroundStyle(blockTint(for: item))
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).lineLimit(1)
                                    Text(item.start.formatted(.dateTime.hour().minute()))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 12)
                            }
                            .contentShape(Rectangle())
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { occurrenceMenu(item) }
                    }
                }
            }
            .frame(height: min(400, CGFloat(cluster.items.count) * 48))
        }
        .frame(width: 320)
        .padding(.bottom, 6)
    }

    private var dayHeaders: some View {
        GeometryReader { geometry in
            let dayWidth = availableDayWidth(in: geometry.size.width)
            let proposal = CalendarGridProposal(slot: activeSlot, days: days, date: \.date, items: \.items)
            HStack(spacing: 0) {
                zoneHeader.frame(width: timeGutterWidth, height: dayHeaderHeight, alignment: .bottom)
                ForEach(days) { day in
                    let overflow = timedLayout(for: day, width: dayWidth, proposal: proposal).overflow
                    let more = overflow.reduce(0) { $0 + $1.hidden }
                    HStack(spacing: DS.Space.xs) {
                        Text(day.date.formatted(.dateTime.weekday(dayWidth < 88 && more > 0 ? .narrow : .abbreviated)))
                            .lineLimit(1)
                            .font(day.isToday ? DS.Typeface.dayHeaderToday : DS.Typeface.dayHeader)
                            .foregroundStyle(day.isToday ? Color.primary : DS.Palette.quietText)
                        Text(day.date.formatted(.dateTime.day()))
                            .font(DS.Typeface.dayHeaderToday)
                            .monospacedDigit()
                            .foregroundStyle(day.isToday ? DS.FilledControl.action.foreground : Color.primary)
                            .frame(width: 22, height: 22)
                            .background(day.isToday ? DS.FilledControl.action.background : Color.clear, in: Circle())
                        if !overflow.isEmpty {
                            CalendarOverflowButton { dismiss in
                                overflowList(OverflowCluster(start: day.date,
                                    hidden: more,
                                    items: overflow.flatMap(\.items)), dismiss: dismiss)
                            } label: {
                                Text("+\(more)")
                                    .font(.caption.monospacedDigit())
                            }
                            .buttonStyle(.plain)
                            .help("Show overlapping events")
                            .accessibilityLabel("\(more) more events on \(day.date.formatted(.dateTime.weekday(.wide).month().day()))")
                            .accessibilityIdentifier("mac.week.overflow.\(Self.dayIDFormatter.string(from: day.date))")
                        }
                    }
                    .frame(width: dayWidth, height: dayHeaderHeight)
                    .background(day.isToday ? DS.Palette.todayWash : Color.clear)
                    .help(day.scheduleSummary)
                    .overlay(alignment: .trailing) { verticalSeparator }
                    .accessibilityIdentifier("mac.week.day.\(Self.dayIDFormatter.string(from: day.date))")
                }
            }
        }
        .frame(height: dayHeaderHeight)
        .background(Color(uiColor: .systemBackground))
    }

    private var allDayRow: some View {
        GeometryReader { geometry in
            let dayWidth = availableDayWidth(in: geometry.size.width)
            HStack(spacing: 0) {
                gutterLabel("No time")
                ForEach(days) { day in
                    let untimed = AllDayEvents.busyFirst(untimedItems(day), blocks: \.fillsTopRow)
                    let fitting = AllDayEvents.fitting(untimed, limit: 2)
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        ForEach(fitting.shown) { occurrence in
                            allDayChip(occurrence)
                        }
                        if fitting.more > 0 {
                            Button { untimedOverflowDay = day.date } label: {
                                Text("+\(fitting.more) more")
                                    .font(DS.Typeface.eventMeta)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, DS.Space.xs)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Show all \(untimed.count)")
                            .accessibilityIdentifier("mac.week.allDay.more")
                            .popover(isPresented: Binding(get: { untimedOverflowDay == day.date },
                                                          set: { if !$0 { untimedOverflowDay = nil } }),
                                     arrowEdge: .bottom) {
                                VStack(alignment: .leading, spacing: DS.Space.xs) {
                                    Text(day.date.formatted(.dateTime.weekday(.wide).month().day()))
                                        .font(DS.Typeface.eventMeta)
                                        .foregroundStyle(.secondary)
                                    ForEach(untimed) { allDayChip($0) }
                                }
                                .padding(DS.Space.m)
                                .frame(width: 260)
                            }
                        }
                    }
                    .padding(DS.Space.xs)
                    .frame(width: dayWidth, height: allDayHeight, alignment: .topLeading)
                    .background(day.isToday ? DS.Palette.todayWash : Color.clear)
                    .overlay(alignment: .trailing) { verticalSeparator }
                }
            }
        }
        .frame(height: allDayHeight)
        .background(Color(uiColor: .systemBackground))
    }

    private func gutterLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(DS.Typeface.eyebrow)
            .tracking(DS.Typeface.eyebrowTracking)
            .foregroundStyle(DS.Palette.quietText)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: timeGutterWidth - DS.Space.s, alignment: .trailing)
            .padding(.trailing, DS.Space.s)
            .padding(.top, DS.Space.s)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private var reminderRows: some View {
        GeometryReader { geometry in
            let dayWidth = availableDayWidth(in: geometry.size.width)
            HStack(spacing: 0) {
                gutterLabel("To do")
                ForEach(days) { day in
                    let line = reminderLine(day)
                    let folded = !remindersExpanded && line.count > maxVisibleReminderRows
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 3) {
                            ForEach(folded ? Array(line.prefix(maxVisibleReminderRows - 1)) : line) { occurrence in
                                if occurrence.isUntimedCue {
                                    allDayChip(occurrence)
                                        .frame(minHeight: reminderRowHeight, alignment: .leading)
                                } else {
                                    reminderRow(occurrence)
                                }
                            }
                            if day.isToday, attention.count > 0 {
                                PlanAttentionChips(desktop: true, onOpenRoutine: { inspectingCue = $0 })
                                    .frame(maxWidth: .infinity, minHeight: reminderRowHeight - 3, alignment: .leading)
                            }
                            if folded || (remindersExpanded && line.count > maxVisibleReminderRows) {
                                Button {
                                    withAnimation(.snappy(duration: 0.2)) { remindersExpanded.toggle() }
                                } label: {
                                    Text(folded ? "+\(line.count - (maxVisibleReminderRows - 1)) more" : "Fewer")
                                        .frame(maxWidth: .infinity, minHeight: reminderRowHeight - 3, alignment: .leading)
                                        .padding(.leading, 6)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.inline)
                                .accessibilityIdentifier("mac.week.reminders.more")
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 5)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: dayWidth, height: reminderRowsHeight, alignment: .topLeading)
                    .background(day.isToday ? DS.Palette.todayWash : Color.clear)
                    .overlay(alignment: .trailing) { verticalSeparator }
                }
            }
        }
        .frame(height: reminderRowsHeight)
        .background(Color(uiColor: .systemBackground))
        .accessibilityIdentifier("mac.week.reminders")
    }

    private static let reusesGridColumns: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--calendar-reuse-columns")
        #else
        false
        #endif
    }()

    private struct MacViewportTravelBand: Equatable, Hashable {
        let y: CGFloat
        let height: CGFloat
        let minutes: Int
        let detail: TravelLegDetail?
    }

    private static func quantizeHalfPoint(_ value: CGFloat) -> CGFloat {
        (value * 2).rounded() / 2
    }

    private struct MacViewportRect: Equatable, Hashable {
        let minX: CGFloat
        let minY: CGFloat
        let width: CGFloat
        let height: CGFloat

        init(_ rect: CGRect) {
            minX = MacWeekView.quantizeHalfPoint(rect.minX)
            minY = MacWeekView.quantizeHalfPoint(rect.minY)
            width = MacWeekView.quantizeHalfPoint(rect.width)
            height = MacWeekView.quantizeHalfPoint(rect.height)
        }
    }

    private struct MacViewportBackgroundDayKey: Equatable, Hashable {
        let date: Date
        let isToday: Bool
        let blockedTint: Color?
    }

    private struct MacViewportBackgroundKey: Equatable, Hashable {
        let days: [MacViewportBackgroundDayKey]
        let secondaryZoneID: String?
        let draftSelection: MacGridSelection?
        let hourHeight: CGFloat
    }

    private struct MacViewportNowColumnKey: Equatable, Hashable {
        let isToday: Bool
        let origin: CGFloat
        let width: CGFloat
        let segments: [Range<CGFloat>]
    }

    private struct MacViewportNowOverlayKey: Equatable, Hashable {
        let nowText: String?
        let nowY: CGFloat?
        let gutterWidth: CGFloat
        let columns: [MacViewportNowColumnKey]
    }

    private struct MacViewportEventContentKey: Equatable, Hashable {
        let occurrence: Occurrence
        let eventFrame: MacViewportRect
        let localFrame: MacViewportRect
        let columnWidth: CGFloat
        let dayDate: Date
        let blocked: Bool
        let outbound: MacViewportTravelBand?
        let returning: MacViewportTravelBand?
        let homeArrival: CalendarHomeArrival?
        let tint: Color
        let ribbons: [Color]
        let displayStart: Date
        let optimisticStart: Date?
        let isSaving: Bool
        let emphasis: CalendarEmphasis
        let selected: Bool
        let conflict: Bool
        let isDragging: Bool
        let dragOffsetY: CGFloat
        let dragDayShift: Int
    }

    private struct MacViewportOverflowContentKey: Equatable, Hashable {
        let start: Date
        let hidden: Int
        let items: [Occurrence]
        let itemTints: [Color]
        let columnWidth: CGFloat
    }

    private struct MacViewportNowContentKey: Equatable, Hashable {
        let isToday: Bool
        let segments: [Range<CGFloat>]
    }

    private func macViewportBackgroundKey() -> MacViewportBackgroundKey {
        return MacViewportBackgroundKey(
            days: days.map { day in
                let blockedBy = day.items.first(where: \.blocksWholeDay)
                return MacViewportBackgroundDayKey(
                    date: day.date,
                    isToday: day.isToday,
                    blockedTint: blockedBy.map { blockTint(for: $0) }
                )
            },
            secondaryZoneID: secondaryZone?.identifier,
            draftSelection: draftSelection,
            hourHeight: hourHeight
        )
    }

    private func macNowOverlay(width: CGFloat, now: Date, items: [CalendarMacViewportItem]) -> (view: AnyView, key: MacViewportNowOverlayKey) {
        let includesToday = days.contains(where: \.isToday)
        guard includesToday else {
            return (AnyView(EmptyView()), MacViewportNowOverlayKey(nowText: nil, nowY: nil, gutterWidth: timeGutterWidth, columns: []))
        }
        let columnWidth = availableDayWidth(in: width)
        let nowY = Self.quantizeHalfPoint(gridY(for: now, on: Calendar.current.startOfDay(for: now)))
        let nowText = TimeRangeText.clockOnly(now)
        let columns: [MacViewportNowColumnKey] = days.enumerated().compactMap { dayIndex, day in
            let origin = timeGutterWidth + CGFloat(dayIndex) * columnWidth
            let colRect = CGRect(x: origin, y: 0, width: columnWidth, height: gridHeight)
            let dayFrames = items.compactMap { item -> CGRect? in
                guard item.frame.intersects(colRect) else { return nil }
                return item.frame.offsetBy(dx: -origin, dy: 0)
            }
            let segments = CalendarNowLine.segments(width: columnWidth, at: nowY, avoiding: dayFrames)
            guard !segments.isEmpty else { return nil }
            return MacViewportNowColumnKey(
                isToday: day.isToday,
                origin: Self.quantizeHalfPoint(origin),
                width: Self.quantizeHalfPoint(columnWidth),
                segments: segments
            )
        }
        let key = MacViewportNowOverlayKey(
            nowText: nowText,
            nowY: nowY,
            gutterWidth: timeGutterWidth,
            columns: columns
        )
        let view = AnyView(
            ZStack(alignment: .topLeading) {
                Text(nowText)
                    .font(DS.Typeface.gutter.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .padding(.horizontal, DS.Space.xs)
                    .frame(height: 16)
                    .background(Color.primary, in: Capsule())
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .systemBackground))
                    .frame(width: timeGutterWidth - DS.Space.xs, alignment: .trailing)
                    .offset(y: max(0, nowY - 10))
                    .accessibilityLabel("Now, \(TimeRangeText.time(now))")
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    CalendarTimeRule(segments: column.segments, isToday: column.isToday)
                        .frame(width: column.width, height: 6)
                        .offset(x: column.origin, y: nowY - 3)
                }
            }
            .allowsHitTesting(false)
        )
        return (view, key)
    }

    private func macViewportItems(width: CGFloat, now: Date) -> [CalendarMacViewportItem] {
        let columnWidth = availableDayWidth(in: width)
        let quantizedColumnWidth = Self.quantizeHalfPoint(columnWidth)
        let localDrag = CalendarEventDragFeedback.experimentalEnabled
        let proposal = CalendarGridProposal(slot: activeSlot, days: days, date: \.date, items: \.items)
        return days.enumerated().flatMap { dayIndex, day in
            let layout = timedLayout(for: day, width: columnWidth, proposal: proposal)
            let placements = layout.placements
            let badgeWidth: CGFloat = layout.overflow.contains { $0.hidden > 99 } ? 50 : 38
            let inlineOverflow = !layout.overflow.isEmpty &&
                CalendarLanePlan.hasRoomForBadge(width: columnWidth, badge: badgeWidth)
            let neighbors = CalendarMacLaneNeighbors.make(placements.map {
                .init(lane: $0.lane, start: $0.occurrence.start, end: $0.occurrence.resolvedEnd,
                      displayedStart: moveState.displayStart($0.occurrence))
            })
            let dayKey = Occurrence.dayKey(day.date)
            let blocked = day.items.contains(where: \.blocksWholeDay)
            let events = zip(placements, neighbors).map { placement, neighbor in
                let laneSpace = inlineOverflow && layout.clustered.contains(placement.id) ? columnWidth - badgeWidth : columnWidth
                let span = CalendarLanePlan.horizontalSpan(width: laneSpace, inset: CalendarLanePlan.desktopInset,
                                                            lane: placement.lane, lanes: placement.laneCount, span: placement.laneSpan)
                let x = span.lowerBound
                let displayStart = moveState.displayStart(placement.occurrence)
                let y = gridY(for: displayStart, on: day.date)
                let blockWidth = span.upperBound - span.lowerBound
                let room = neighbor.nextDisplayedStart.map { gridY(for: $0, on: day.date) - y }
                let height = min(blockHeight(for: placement.occurrence, on: day.date, endingAt: neighbor.visualEnd),
                                 max(12, room ?? .greatestFiniteMagnitude))
                let eventFrame = CGRect(x: x, y: y, width: blockWidth, height: height)
                let outward: MacViewportTravelBand?
                let returning: MacViewportTravelBand?
                let homeArrival: CalendarHomeArrival?
                var top = y
                var bottom = y + height
                if let outbound = outboundBand(forGrid: placement.occurrence) {
                    let bandTop = travelBandTop(placement, among: placements, on: day.date,
                        preferred: gridY(for: outbound.leaveBy, on: day.date), neighbors: neighbors)
                    let bandHeight = max(6, gridY(for: placement.occurrence.start, on: day.date) - bandTop)
                    outward = .init(y: bandTop, height: bandHeight, minutes: outbound.minutes, detail: outbound.detail)
                    top = min(top, bandTop)
                    bottom = max(bottom, bandTop + bandHeight)
                } else { outward = nil }
                if let ret = returnLeg(forGrid: placement.occurrence), (ret.end ?? ret.start) > now {
                    let returnEnd = ret.end ?? ret.start
                    let bandTop = max(gridY(for: ret.start, on: day.date), y + height)
                    let bandHeight = max(6, gridY(for: returnEnd, on: day.date) - bandTop)
                    let mins = Int(returnEnd.timeIntervalSince(ret.start) / 60)
                    returning = .init(y: bandTop, height: bandHeight, minutes: mins, detail: ret.travel)
                    bottom = max(bottom, bandTop + bandHeight)
                    homeArrival = CalendarHomeArrival(eventStart: displayStart, departure: ret.start, arrival: ret.end, now: now)
                } else {
                    returning = nil
                    homeArrival = nil
                }
                let localFrame = CGRect(x: x, y: top, width: blockWidth, height: bottom - top)
                let frame = localFrame.offsetBy(dx: timeGutterWidth + CGFloat(dayIndex) * columnWidth, dy: 0)
                let tint = blockTint(for: placement.occurrence)
                let ribbons = EventStateStyle.ribbonColors(placement.occurrence, tint: tint, colors: smart.calendarColorHex)
                let isDragging = !localDrag && draggingEventID == placement.occurrence.id
                let contentKey = MacViewportEventContentKey(
                    occurrence: placement.occurrence,
                    eventFrame: MacViewportRect(eventFrame),
                    localFrame: MacViewportRect(localFrame),
                    columnWidth: quantizedColumnWidth,
                    dayDate: day.date,
                    blocked: blocked,
                    outbound: outward,
                    returning: returning,
                    homeArrival: homeArrival,
                    tint: tint,
                    ribbons: ribbons,
                    displayStart: displayStart,
                    optimisticStart: moveState.optimisticStart[placement.occurrence.id],
                    isSaving: moveState.isSaving(placement.occurrence.id),
                    emphasis: EventStateStyle.emphasis(placement.occurrence, now: now,
                        conflict: placement.conflict, saving: moveState.isSaving(placement.occurrence.id)),
                    selected: selectedEventID != nil && selectedEventID == placement.occurrence.meeting?.id,
                    conflict: placement.conflict,
                    isDragging: isDragging,
                    dragOffsetY: isDragging ? dragOffsetY : 0,
                    dragDayShift: isDragging ? dragDayShift : 0
                )
                return CalendarMacViewportItem(
                    id: dayKey + "|" + placement.occurrence.id,
                    frame: frame, zIndex: isDragging ? 3 : 0, protectsTitle: !isDragging,
                    contentKey: contentKey) {
                        AnyView(macPlacementLayer(placement, frame: eventFrame, outbound: outward, returning: returning,
                                                  homeArrival: homeArrival, day: day.date, width: columnWidth)
                            .frame(width: columnWidth, height: gridHeight, alignment: .topLeading)
                            .offset(x: -localFrame.minX, y: -localFrame.minY)
                            .frame(width: localFrame.width, height: localFrame.height, alignment: .topLeading)
                            .environment(\.blockedDayBase, blocked
                                ? Color(uiColor: .systemBackground) : nil))
                    }
            }
            let overflow = (inlineOverflow ? layout.overflow : []).map { cluster in
                let x = columnWidth - badgeWidth
                let contentKey = MacViewportOverflowContentKey(
                    start: cluster.start,
                    hidden: cluster.hidden,
                    items: cluster.items,
                    itemTints: cluster.items.map { blockTint(for: $0) },
                    columnWidth: quantizedColumnWidth
                )
                return CalendarMacViewportItem(
                    id: dayKey + "|overflow|" + String(describing: cluster.id),
                    frame: CGRect(x: timeGutterWidth + CGFloat(dayIndex) * columnWidth + x,
                                  y: gridY(for: cluster.start, on: day.date) + 2,
                                  width: max(1, columnWidth - x), height: 26), zIndex: 2,
                    contentKey: contentKey) {
                    AnyView(macOverflowControl(cluster)
                        .frame(width: badgeWidth, height: 26, alignment: .top).clipped())
                }
            }
            return events + overflow
        }
    }

    private func nativeSlotActions(at point: CGPoint, width: CGFloat) -> [CalendarMacSlotAction] {
        let columnWidth = availableDayWidth(in: width)
        guard columnWidth > 0, point.x >= timeGutterWidth, point.x < width,
              point.y >= 0, point.y < gridHeight else { return [] }
        let index = Int((point.x - timeGutterWidth) / columnWidth)
        guard days.indices.contains(index) else { return [] }
        let start = BookingGrid.snappedStart(on: days[index].date, atY: point.y,
            hourHeight: hourHeight, rounding: .nearest)
        let time = start.formatted(.dateTime.hour().minute())
        return [
            CalendarMacSlotAction(title: "New event at \(time)") {
                newEventRequest = MacNewEventRequest(start: start, durationMinutes: 60)
            },
            CalendarMacSlotAction(title: "New reminder at \(time)") {
                newTaskDue = start
                showingNewTask = true
            }
        ]
    }

    private func timeGrid() -> some View {
        GeometryReader { geometry in
            let dayWidth = availableDayWidth(in: geometry.size.width)
            HStack(alignment: .top, spacing: 0) {
                timeLabels()
                    .frame(width: timeGutterWidth, height: gridHeight)
                if Self.reusesGridColumns {
                    ForEach(days.indices, id: \.self) { index in
                        dayColumn(days[index], width: dayWidth)
                            .frame(width: dayWidth, height: gridHeight)
                    }
                } else {
                    ForEach(days) { day in
                        dayColumn(day, width: dayWidth)
                            .frame(width: dayWidth, height: gridHeight)
                    }
                }
            }
        }
        .frame(height: gridHeight)
    }

    private func timeLabels() -> some View {
        return HStack(spacing: 0) {
            if let secondaryZone {
                ZStack(alignment: .topLeading) {
                    Color(uiColor: .systemBackground)
                    ForEach(0..<24, id: \.self) { hour in
                        Text(TripTimeZone.label(forHour: hour, on: days.first?.date ?? Date(),
                                                primary: .current, zone: secondaryZone))
                            .font(DS.Typeface.small(design: .rounded))
                            .foregroundStyle(DS.Palette.quietText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(width: Self.secondaryGutterWidth - 6, alignment: .trailing)
                            .offset(y: max(0, CGFloat(hour) * hourHeight - 7))
                    }
                }
                .frame(width: Self.secondaryGutterWidth)
            }
            ZStack(alignment: .topLeading) {
                Color(uiColor: .systemBackground)
                ForEach(0..<24, id: \.self) { hour in
                    let y = CGFloat(hour) * hourHeight
                    Text(hourLabel(hour))
                        .font(DS.Typeface.gutter)
                        .foregroundStyle(DS.Palette.quietText)
                        .frame(width: Self.primaryGutterWidth - DS.Space.s, alignment: .trailing)
                        .offset(y: max(0, y - 7))
                }
            }
            .frame(width: Self.primaryGutterWidth)
        }
        .overlay(alignment: .trailing) { verticalSeparator }
    }

    @ViewBuilder private var zoneHeader: some View {
        if let secondaryZone {
            let date = days.first?.date ?? Date()
            HStack(spacing: 0) {
                Text(TripTimeZone.shortName(secondaryZone, at: date))
                    .foregroundStyle(DS.Palette.quietText)
                    .frame(width: Self.secondaryGutterWidth - 6, alignment: .trailing)
                    .help(secondaryZone.identifier)
                Spacer(minLength: 0)
                Text(TripTimeZone.shortName(.current, at: date))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)
                    .help(TimeZone.current.identifier)
                Spacer(minLength: 10)
            }
            .font(DS.Typeface.small(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.bottom, 6)
        } else {
            Color.clear
        }
    }

    private func updateSecondaryZone() {
        let zone = TripZoneForGrid.zone(first: days.first?.date, last: days.last?.date, legs: smart.flightLegs)
        if zone?.identifier != secondaryZone?.identifier { secondaryZone = zone }
    }

    private func dayColumn(_ day: MacWeekDay, width: CGFloat) -> some View {
        let blockedBy = day.items.first(where: \.blocksWholeDay)
        let background = (day.isToday ? DS.Palette.todayWash : Color(uiColor: .systemBackground))
            .overlay {
                if let blockedBy { BlockedDayFill(color: blockTint(for: blockedBy)) }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { updateSelection(on: day.date, from: $0) }
                    .onEnded { finishSelection(on: day.date, from: $0) }
            )
        return ZStack(alignment: .topLeading) {
            background
                .help("Click to create a one-hour event, drag to set its duration, or right-click for a reminder")

            if CalendarHourLines.experimentalCanvasEnabled {
                CalendarHourLines(hourHeight: hourHeight, hourColor: DS.Palette.gridHour,
                                  halfHourColor: DS.Palette.gridHalfHour, usesCanvas: true)
            } else {
                ForEach(0...24, id: \.self) { hour in
                    Rectangle().fill(DS.Palette.gridHour).frame(height: 1)
                        .offset(y: CGFloat(hour) * hourHeight).allowsHitTesting(false)
                }
                ForEach(0..<24, id: \.self) { hour in
                    Rectangle().fill(DS.Palette.gridHalfHour).frame(height: 1)
                        .offset(y: (CGFloat(hour) + 0.5) * hourHeight).allowsHitTesting(false)
                }
            }

            if let draftSelection,
               Calendar.current.isDate(draftSelection.day, inSameDayAs: day.date) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(DS.Palette.accent.opacity(DS.Tint.fill))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(DS.Palette.accent, lineWidth: 1.5)
                    }
                    .overlay(alignment: .topLeading) {
                        Text(draftSelection.rangeLabel)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 4).padding(.top, 2)
                    }
                    .frame(
                        width: max(8, width - 8),
                        height: max(14, CGFloat(draftSelection.durationMinutes) / 60 * hourHeight)
                    )
                    .offset(
                        x: 4,
                        y: gridY(for: draftSelection.start, on: day.date)
                    )
                    .allowsHitTesting(false)
            }

            OfferedSlotsOverlay(day: day.date, width: width, hourHeight: hourHeight)
        }
        .environment(\.blockedDayBase, blockedBy == nil ? nil : Color(uiColor: .systemBackground))
        .clipped()
        .overlay(alignment: .trailing) { verticalSeparator }
    }

    private func macOverflowControl(_ cluster: OverflowCluster) -> some View {
                CalendarOverflowButton { dismiss in
                    overflowList(cluster, dismiss: dismiss)
                } label: {
                    Text("+\(cluster.hidden)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color(nsColor: .labelColor), in: Capsule())
                        .overlay {
                            Capsule().stroke(Color(nsColor: .windowBackgroundColor).opacity(0.8),
                                             lineWidth: 0.75)
                        }
                        .shadow(color: .black.opacity(0.28), radius: 2.5, y: 1)
                }
                .buttonStyle(.plain)
                .help("\(cluster.hidden) more at this time — click to see all \(cluster.items.count)")
                .accessibilityLabel("\(cluster.hidden) more events at \(TimeRangeText.time(cluster.start))")
    }

    private func macPlacementLayer(_ placement: MacWeekPlacement, frame: CGRect,
                                   outbound: MacViewportTravelBand?, returning: MacViewportTravelBand?,
                                   homeArrival: CalendarHomeArrival?, day: Date, width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if let outbound {
                TravelBand(minutes: outbound.minutes, height: outbound.height, detail: outbound.detail)
                    .frame(width: frame.width, height: outbound.height, alignment: .topLeading)
                    .offset(x: frame.minX, y: outbound.y)
            }
            if let returning {
                TravelBand(minutes: returning.minutes, height: returning.height, detail: returning.detail, isReturn: true)
                    .frame(width: frame.width, height: returning.height, alignment: .topLeading)
                    .offset(x: frame.minX, y: returning.y)
            }
            let eventContent = occurrenceBlock(
                placement.occurrence,
                height: frame.height,
                homeArrival: homeArrival,
                showsIcon: frame.width >= DS.Event.iconMinColumnWidth, conflict: placement.conflict
            )
                .frame(
                    width: frame.width,
                    height: frame.height,
                    alignment: .topLeading
                )
            if CalendarEventDragFeedback.experimentalEnabled {
                eventContent
                    .modifier(CalendarEventDragFeedback(
                        enabled: placement.occurrence.behavior == .event && placement.occurrence.meeting != nil && placement.occurrence.pendingWriteID == nil,
                        columnWidth: width, showProgress: placement.occurrence.syncState == nil && moveState.isSaving(placement.occurrence.id),
                        finish: { finishMoveGesture(for: placement.occurrence, on: day,
                            translation: $0, columnWidth: width) }))
                    .offset(x: frame.minX,
                            y: frame.minY)
                    .animation(.snappy(duration: 0.18), value: moveState.optimisticStart[placement.occurrence.id])
            } else {
                let isDragging = draggingEventID == placement.occurrence.id
                eventContent
                .opacity(isDragging ? 0.75 : 1)
                .shadow(color: .black.opacity(isDragging ? 0.25 : 0), radius: isDragging ? 6 : 0, y: 3)
                .zIndex(isDragging ? 1 : 0)
                .overlay(alignment: .topTrailing) {
                    if placement.occurrence.syncState == nil && moveState.isSaving(placement.occurrence.id) {
                        ProgressView()
                            .controlSize(.small)
                            .padding(3)
                    }
                }
                .offset(
                    x: frame.minX
                        + (isDragging ? CGFloat(dragDayShift) * width : 0),
                    y: frame.minY
                        + (isDragging ? dragOffsetY : 0)
                )
                .animation(.snappy(duration: 0.18), value: moveState.optimisticStart[placement.occurrence.id])
                .gesture(moveGesture(for: placement.occurrence, on: day, columnWidth: width))
            }
        }
    }

    private func occurrenceBlock(_ occurrence: Occurrence, height: CGFloat, homeArrival: CalendarHomeArrival?,
                                 showsIcon: Bool, conflict: Bool) -> some View {
        let tint = blockTint(for: occurrence)
        let ribbons = EventStateStyle.ribbonColors(occurrence, tint: tint, colors: smart.calendarColorHex)
        let start = moveState.displayStart(occurrence)
        let end = start.addingTimeInterval(occurrence.resolvedEnd.timeIntervalSince(occurrence.start))
        let timeRange = occurrence.end == nil ? TimeRangeText.time(start) : TimeRangeText.compact(start, end)
        let spokenTime = homeArrival.map { timeRange + ", " + $0.spoken } ?? timeRange
        let paint = CalendarEventPaint(occurrence: occurrence, tint: tint, ribbons: ribbons,
            startText: TimeRangeText.time(start),
            timeRange: height >= DS.Event.twoLineMinHeight && homeArrival == nil ? timeRange : "",
            returnCaption: homeArrival?.time, conflict: conflict,
            selected: selectedEventID != nil && selectedEventID == occurrence.meeting?.id,
            saving: moveState.isSaving(occurrence.id))
        return CalendarPreparedArtwork(paint: paint, height: height, layout: .desktop, showsIcon: showsIcon)
        .blockedDayBase(cornerRadius: DS.Radius.block)
        .overlay(alignment: .topTrailing) {
            if let sync = occurrence.syncState { EventSyncBadge(state: sync) }
        }
        .contentShape(Rectangle())
        .onTapGesture { activate(occurrence) }
        .overlay(alignment: .topLeading) {
            if occurrence.behavior == .task, occurrence.reminderID != nil {
                Button { TaskTick.toggle(occurrence) } label: {
                    Color.clear.frame(width: 22, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(occurrence.completed ? "Mark not done" : "Mark done")
                .accessibilityLabel(occurrence.completed ? "Mark \(occurrence.title) not done" : "Mark \(occurrence.title) done")
                .accessibilityIdentifier("mac.week.task.tick.\(occurrence.reminderID ?? occurrence.id)")
            }
        }
        .contextMenu { occurrenceMenu(occurrence) }
        .help("\(occurrence.title), \(spokenTime)")
        .modifier(CalendarEventAccessibility(occurrence: occurrence,
            timeRange: spokenTime, activate: { activate(occurrence) }, conflict: conflict, selected: paint.selected))
    }

    private func allDayChip(_ occurrence: Occurrence) -> some View {
        let tint = blockTint(for: occurrence)
        return Button { activate(occurrence) } label: {
            CalendarUntimedLabel(occurrence: occurrence, tint: tint, fillsRow: true, height: 18)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(occurrence.isUntimedCue ? "\(occurrence.title), no set time" : "\(occurrence.title), \(occurrence.topRowSpokenTime)")
        .accessibilityValue(CalendarEventAccessibility.state(of: occurrence))
        .contextMenu { occurrenceMenu(occurrence) }
        .accessibilityIdentifier("mac.week.occurrence.\(occurrence.id)")
    }

    private func reminderRow(_ occurrence: Occurrence) -> some View {
        HStack(spacing: 5) {
            Button {
                TaskTick.toggle(occurrence)
            } label: {
                Image(systemName: occurrence.completed ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DS.Palette.success)
                    .frame(width: 18, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("mac.week.task.toggle.\(occurrence.reminderID ?? occurrence.id)")
            .accessibilityLabel(
                occurrence.completed
                    ? "Mark \(occurrence.title) not done"
                    : "Mark \(occurrence.title) done"
            )
            .accessibilityValue(occurrence.completed ? "Completed" : "Incomplete")

            VStack(alignment: .leading, spacing: 0) {
                Text(occurrence.title)
                    .font(DS.Typeface.eventTitle)
                    .lineLimit(1)
                    .strikethrough(occurrence.completed || occurrence.skipped, color: .secondary)
                Text(reminderDetail(occurrence))
                    .font(DS.Typeface.small(occurrence.overdue ? .semibold : .regular))
                    .foregroundStyle(occurrence.overdue ? DS.Palette.danger : Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, minHeight: reminderRowHeight, alignment: .leading)
        .background(DS.Palette.task.opacity(DS.Tint.subtle), in: Capsule())
        .contentShape(Rectangle())
        .onTapGesture { editingTask = occurrence }
        .contextMenu { occurrenceMenu(occurrence) }
        .accessibilityIdentifier("mac.week.reminder.\(occurrence.id)")
    }

    private func reminderDetail(_ occurrence: Occurrence) -> String {
        if occurrence.completed { return "Completed" }
        if occurrence.overdue {
            return OutstandingReminders.since(occurrence.schedule.constraints?.deadline ?? occurrence.start)
        }
        let when = occurrence.hasScheduledTime
            ? occurrence.start.formatted(.dateTime.hour().minute())
            : occurrence.waitingFor ?? "No time"
        guard let missed = occurrence.missed else { return when }
        return "\(when) · \(missed.text.lowercased())"
    }

    private func activate(_ occurrence: Occurrence) {
        if occurrence.sitsAmongTheHours {
            macGridFocus = CalendarGridFocus(time: occurrence.start, itemID: occurrence.meeting?.id ?? occurrence.id)
        }
        switch occurrence.behavior {
        case .task:
            editingTask = occurrence
        case .event, .allDay:
            if occurrence.syncState == .failed, let ticket = occurrence.pendingWriteID {
                failedWriteToResolve = ticket
                return
            }
            if occurrence.pendingWriteID != nil { return }
            if let meeting = occurrence.meeting {
                #if os(macOS)
                MacNavigator.shared.inspect(meeting)
                #else
                if GoogleCalendarService.isGoogleEventInfoID(meeting.eventID) {
                    eventSheet = CalendarEventSheet(googleMeeting: meeting)
                }
                #endif
            }
        case .cue:
            if occurrence.routineID != nil { inspectingCue = occurrence }
        case .block, .alarm:
            break
        }
    }

    private func routine(of occurrence: Occurrence) -> Routine? {
        routines.routines.first { $0.id == occurrence.routineID }
    }

    private func runAfterSheet() {
        afterSheet?()
        afterSheet = nil
    }

    private func replyItem(_ title: String, _ response: GoogleCalendarRSVP, ticked: Bool,
                           _ meeting: MeetingInfo) -> some View {
        Button {
            #if os(macOS)
            Task { await MacCommandCenter.shared.reply(to: meeting, with: response) }
            #else
            Task {
                do {
                    if response == .declined {
                        try await InvitationReply.decline(meeting)
                    } else {
                        try await InvitationReply.send(response, to: meeting)
                        ToastCenter.shared.notify(response.confirmation(title: meeting.title))
                    }
                } catch {
                    ToastCenter.shared.notify("Couldn\u{2019}t reply: \(error.localizedDescription)")
                }
            }
            #endif
        } label: {
            if ticked { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    @ViewBuilder private func occurrenceMenu(_ occurrence: Occurrence) -> some View {
        switch occurrence.behavior {
        case .task:
            Button { editingTask = occurrence } label: {
                Label("Edit reminder…", systemImage: "pencil")
            }
            Button {
                TaskTick.toggle(occurrence)
            } label: {
                Label(
                    occurrence.completed ? "Mark not done" : "Mark done",
                    systemImage: occurrence.completed ? "circle" : "checkmark.circle"
                )
            }
            if occurrence.canBeMarkedMissed {
                Button { Task { await occurrences.markMissed(occurrence) } } label: {
                    Label("Missed it", systemImage: "xmark.circle")
                }
            }
            Button { reschedulingTask = occurrence } label: {
                Label("Reschedule…", systemImage: "clock.arrow.circlepath")
            }
            #if BANANA_MODULE_FOOD
            if occurrence.isRepeatingTask {
                Button { AnchorSuggestionStore.shared.move(reminder: occurrence) } label: {
                    Label("Move to Taken…", systemImage: "pills")
                }
            }
            #endif
            if let id = occurrence.reminderID {
                let current = TaskDurationStore.shared.minutes(for: id)
                Menu {
                    ForEach(TaskDurationStore.options, id: \.self) { minutes in
                        Button {
                            TaskDurationStore.shared.set(id, minutes: minutes)
                            Task { await occurrences.recompute() }
                        } label: {
                            Label("\(minutes) min", systemImage: minutes == current ? "checkmark" : "")
                        }
                    }
                } label: {
                    Label("Reserve \(current) min", systemImage: "timer")
                }
            }
        case .event:
            if let meeting = occurrence.meeting {
                Button { activate(occurrence) } label: {
                    Label("Open event", systemImage: "calendar")
                }
                Button { movingOccurrence = occurrence } label: {
                    Label("Move…", systemImage: "clock.arrow.circlepath")
                }
                if let current = meeting.myResponse {
                    Menu {
                        replyItem("Yes", .accepted, ticked: current == .accepted, meeting)
                        replyItem("Maybe", .tentative, ticked: current == .tentative, meeting)
                        replyItem("No", .declined, ticked: false, meeting)
                    } label: {
                        Label("Going?", systemImage: "person.crop.circle.badge.questionmark")
                    }
                }
                Divider()
                Button(role: .destructive) {
                    if smart.meetingRecurs(meeting) {
                        deletingMeeting = PendingEventDelete(meeting: meeting, recurring: true)
                    } else {
                        ToastCenter.shared.deferDelete(meeting, span: .thisEvent, smart: smart)
                    }
                } label: {
                    Label("Delete event", systemImage: "trash")
                }
            }
        case .allDay:
            if let meeting = occurrence.meeting {
                Button { activate(occurrence) } label: {
                    Label("Open event", systemImage: "calendar")
                }
                Button { AllDayBlocking.set(meeting, busy: meeting.showsAsFree) } label: {
                    Label(meeting.showsAsFree ? "Block this day" : "Don\u{2019}t block this day",
                          systemImage: meeting.showsAsFree ? "calendar.badge.clock" : "calendar")
                }
                Button { AllDayHiding.hide(meeting) } label: {
                    Label("Hide in Banana", systemImage: "eye.slash")
                }
                if let current = meeting.myResponse {
                    Menu {
                        replyItem("Yes", .accepted, ticked: current == .accepted, meeting)
                        replyItem("Maybe", .tentative, ticked: current == .tentative, meeting)
                        replyItem("No", .declined, ticked: false, meeting)
                    } label: {
                        Label("Going?", systemImage: "person.crop.circle.badge.questionmark")
                    }
                }
            }
        case .cue:
            if occurrence.occurrenceKey != nil, !occurrence.skipped {
                Button { CueCompletion.toggle(occurrence) } label: {
                    Label(occurrence.completed ? "Mark not completed" : "Mark completed", systemImage: occurrence.completed ? "circle" : "checkmark.circle")
                }
            }
            if occurrence.id.hasPrefix("extra:") {
                Button(role: .destructive) {
                    DeleteUndo.extra(String(occurrence.id.dropFirst("extra:".count)), named: occurrence.title) {
                        await OccurrenceStore.shared.recompute()
                    }
                } label: {
                    Label("Delete this extra", systemImage: "trash")
                }
            } else if occurrence.occurrenceKey != nil {
                if occurrence.skipped {
                    Button {
                        CueSkip.restore(occurrence)
                    } label: {
                        Label("Restore", systemImage: "arrow.uturn.backward")
                    }
                } else if !occurrence.completed {
                    Button {
                        CueSkip.skip(occurrence)
                    } label: {
                        Label("Skip", systemImage: "xmark.circle")
                    }
                    if occurrence.hasScheduledTime {
                        Button { movingOccurrence = occurrence } label: {
                            Label("Move…", systemImage: "clock.arrow.circlepath")
                        }
                    }
                }
            }
            if let routine = routine(of: occurrence) {
                Button { addingExtraFor = routine } label: {
                    Label("Add another…", systemImage: "plus.circle")
                }
                Button { editing = routine } label: {
                    Label("Edit cue", systemImage: "pencil")
                }
            }
        case .alarm:
            Button(role: .destructive) {
                if let id = UUID(uuidString: String(occurrence.id.dropFirst("alarm:".count))),
                   let store = alarmsRef.store {
                    DeleteUndo.alarm(id, in: store)
                }
            } label: {
                Label("Delete", systemImage: "trash")
            }
        case .block:
            EmptyView()
        }
    }

    private func makeDays(_ all: [Occurrence]) -> [MacWeekDay] {
        let calendar = Calendar.current
        let start = visibleWeekStart
        let request = planningWindowRange(visibleStart: start)
        #if DEBUG
        let window = ProcessInfo.processInfo.arguments.contains("--ui-audit") && ScaleStress.days == nil
            ? all
            : occurrences.planningWindow(from: request.start, to: request.end)
        #else
        let window = occurrences.planningWindow(from: request.start, to: request.end)
        #endif
        let hidden = ToastCenter.shared.hiddenIDs
        let visible = PendingRemovals.visible(window, id: { $0.meeting?.eventID }, start: \.start, hiding: hidden)
        let source = ShellCalendarScope.visible(visible, in: calendarScope.calendarIDs)
        return (0..<visibleDayCount).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            let items = DayColumn.occurrences(source, on: date, calendar: calendar)
            return MacWeekDay(
                date: date,
                isToday: calendar.isDateInToday(date),
                items: items.sorted { $0.start < $1.start }
            )
        }
    }

    private func rebuild(_ all: [Occurrence]) {
        let overdue = occurrences.overdueTasks
        if overdue != mountedOverdueReminders { mountedOverdueReminders = overdue }
        let nextDays = makeDays(all)
        if nextDays != mountedDays {
            if Self.reuseTimedLayouts {
                let priorDays = mountedDays ?? mountSnapshot.current?.days ?? []
                let previousDays = Dictionary(uniqueKeysWithValues: priorDays.map { ($0.date, $0) })
                let priorLayouts = mountedDays != nil ? preparedTimedLayouts : (mountSnapshot.current?.timedLayouts ?? preparedTimedLayouts)
                preparedTimedLayouts = MacWeekTimedLayoutCache.rebuild(
                    days: nextDays,
                    date: \.date,
                    previousDays: previousDays,
                    previousLayouts: priorLayouts,
                    makeLayout: Self.makeTimedLayout(for:)
                )
            }
            mountedDays = nextDays
            mountSnapshot.clear()
            ProblemReportCenter.shared.noteCalendar(
                start: nextDays.first?.date,
                end: nextDays.last.flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0.date) },
                occurrencesByDay: nextDays.lazy.map(\.items))
        }
        updateSecondaryZone()
    }

    private func timedLayout(for day: MacWeekDay, width: CGFloat, proposal: CalendarGridProposal?) -> VisibleLayout {
        let layout: TimedLayout
        if let adjusted = proposal?.items(day.items, on: day.date) {
            layout = Self.makeTimedLayout(for: MacWeekDay(date: day.date, isToday: day.isToday, items: adjusted))
        } else if Self.reuseTimedLayouts,
           let existing = preparedTimedLayouts[day.date] ?? (mountedDays == nil ? mountSnapshot.current?.timedLayouts[day.date] : nil) {
            layout = existing
        } else {
            layout = Self.makeTimedLayout(for: day)
        }
        return layout.visible(capacity: CalendarLanePlan.desktopCapacity(width: width), selectedID: selectedEventID)
    }

    private static func makeTimedLayout(for day: MacWeekDay) -> TimedLayout {
        RenderStats.note("MacWeekTimedLayout")
        let timed = day.items.filter { $0.sitsAmongTheHours
            && !OutstandingReminders.leavesTheGrid(overdueReminder: $0.isOverdueReminder,
                                                   onToday: day.isToday, lineIsTodays: true) }
        return TimedLayout(CalendarLaneAllocator.placements(timed))
    }

    @MainActor
    private final class TimedLayout {
        let all: [MacWeekPlacement]
        let inputs: [CalendarLanePlan.MobileItem]
        let conflicts: Set<String>
        private var cached: (capacity: Int, selected: String?, result: VisibleLayout)?

        init(_ placements: [MacWeekPlacement]) {
            all = placements
            inputs = placements.map(\.laneInput)
            conflicts = calendarConflicts(placements)
        }

        func visible(capacity: Int, selectedID: String?) -> VisibleLayout {
            if let cached, cached.capacity == capacity, cached.selected == selectedID { return cached.result }
            let selected = selectedID.flatMap { id in all.firstIndex { $0.occurrence.meeting?.id == id } }
            let slots = CalendarLanePlan.revealing(selected, in: inputs,
                slots: CalendarLanePlan.slots(inputs, capacity: capacity), capacity: capacity)
            var hidden: Set<String> = []
            var placements: [MacWeekPlacement] = []
            for (item, slot) in zip(all, slots) {
                if let slot {
                    placements.append(MacWeekPlacement(occurrence: item.occurrence, lane: slot.lane,
                        laneCount: slot.count, laneSpan: slot.span, conflict: conflicts.contains(item.id)))
                } else { hidden.insert(item.id) }
            }
            let overflow: [OverflowCluster]
            if hidden.isEmpty {
                overflow = []
            } else {
                let byID = Dictionary(all.map { ($0.id, $0.occurrence) }, uniquingKeysWith: { first, _ in first })
                let groups = CalendarOverflowRules.groups(all.map {
                    .init(id: $0.id, start: $0.occurrence.start, end: $0.occurrence.resolvedEnd, title: $0.occurrence.title)
                }, hiddenIDs: hidden)
                overflow = groups.map {
                    OverflowCluster(start: $0.start, hidden: $0.hidden, items: $0.itemIDs.compactMap { byID[$0] })
                }
            }
            let layout = VisibleLayout(placements: placements, overflow: overflow,
                                       clustered: Set(overflow.flatMap { $0.items.map(\.id) }))
            cached = (capacity, selectedID, layout)
            return layout
        }
    }

    private func setInitialScrollPosition() {
        guard !didSetInitialScroll else { return }
        didSetInitialScroll = true
        let targetOffset = openingScrollOffset()
        nativeInitialOffset = targetOffset
    }

    private func openingScrollOffset() -> CGFloat {
        let usePersistedOffset: Bool
        #if DEBUG
        usePersistedOffset = dayMode && persistedDayScrollOffset >= 0
            && !ProcessInfo.processInfo.arguments.contains("--ui-audit")
        #else
        usePersistedOffset = dayMode && persistedDayScrollOffset >= 0
        #endif
        if usePersistedOffset { return CGFloat(persistedDayScrollOffset) }
        let firstVisibleHour: Int
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-audit") {
            firstVisibleHour = 7
        } else {
            let hour = Calendar.current.component(.hour, from: Date())
            firstVisibleHour = min(18, max(5, hour - 1))
        }
        #else
        let hour = Calendar.current.component(.hour, from: Date())
        firstVisibleHour = min(18, max(5, hour - 1))
        #endif
        let calendar = Calendar.current
        let earliestHour = days.flatMap { day in
            day.items.filter { $0.sitsAmongTheHours
                && !OutstandingReminders.leavesTheGrid(overdueReminder: $0.isOverdueReminder,
                    onToday: day.isToday, lineIsTodays: true) }
        }
        .map { calendar.component(.hour, from: $0.start) }
        .min()
        let openHour = min(firstVisibleHour, earliestHour ?? firstVisibleHour)
        return max(0, CGFloat(openHour) * hourHeight - 10)
    }

    private func persistDayScrollPosition() {
        guard dayMode, didSetInitialScroll else { return }
        let offset = Double(max(0, scrollBookkeeping.offset).rounded())
        if persistedDayScrollOffset != offset { persistedDayScrollOffset = offset }
    }

    private func availableDayWidth(in totalWidth: CGFloat) -> CGFloat {
        max(1, (totalWidth - timeGutterWidth) / CGFloat(visibleDayCount))
    }

    private var hasReminderRows: Bool {
        days.contains { !reminderLine($0).isEmpty || ($0.isToday && attention.count > 0) }
    }

    private var hasUntimedItems: Bool {
        days.contains { !untimedItems($0).isEmpty }
    }

    private func untimedItems(_ day: MacWeekDay) -> [Occurrence] {
        day.items.filter { occurrence in
            occurrence.sitsInTopRow || (!occurrence.hasScheduledTime && occurrence.behavior != .block
                && occurrence.behavior != .task && occurrence.behavior != .cue)
        }
    }

    private func reminderLine(_ day: MacWeekDay) -> [Occurrence] {
        OutstandingReminders.line(untimed: day.reminders, overdue: overdueReminders, isToday: day.isToday,
                                  id: \.id, due: { $0.schedule.constraints?.deadline ?? $0.start })
            + day.items.filter { untimedMomentIsDue($0, routines: routines.routines, signals: signals) }
    }

    private var reminderRowsHeight: CGFloat {
        let largestDay = days.map { reminderLine($0).count + ($0.isToday ? attention.count : 0) }.max() ?? 0
        let visibleRows = remindersExpanded && largestDay > maxVisibleReminderRows
            ? largestDay + 1
            : min(maxVisibleReminderRows, max(1, largestDay))
        return CGFloat(visibleRows) * reminderRowHeight + 10
    }

    private func leaveBy(forGrid occurrence: Occurrence) -> NotificationService.CommuteLeg? {
        guard occurrence.behavior == .event, occurrence.start > Date() else { return nil }
        return smart.commuteLegs.first { abs($0.start.timeIntervalSince(occurrence.start)) < 60 }
    }

    private func outboundBand(forGrid occurrence: Occurrence) -> (leaveBy: Date, minutes: Int, detail: TravelLegDetail?)? {
        guard occurrence.behavior == .event, occurrence.start > Date() else { return nil }
        if let block = occurrences.outboundTravel(endingAt: occurrence.start) {
            return (block.start, max(1, Int(block.resolvedEnd.timeIntervalSince(block.start) / 60)), block.travel)
        }
        return leaveBy(forGrid: occurrence).map { ($0.leaveBy, $0.travelMinutes, $0.detail) }
    }

    private func travelBandTop(_ placement: MacWeekPlacement,
                               among placements: [MacWeekPlacement],
                               on day: Date,
                               preferred: CGFloat,
                               neighbors: [CalendarMacLaneNeighbors.Result]? = nil) -> CGFloat {
        let start = moveState.displayStart(placement.occurrence)
        var top = preferred
        for (index, other) in placements.enumerated() where other.lane == placement.lane
            && other.occurrence.id != placement.occurrence.id {
            let otherStart = moveState.displayStart(other.occurrence)
            guard otherStart < start else { continue }
            let end = neighbors?[index].visualEnd ?? visualEnd(for: other, among: placements)
            let bottom = gridY(for: otherStart, on: day)
                + blockHeight(for: other.occurrence, on: day, endingAt: end)
            top = max(top, bottom)
        }
        return top
    }

    private func returnLeg(forGrid occurrence: Occurrence) -> Occurrence? {
        guard occurrence.behavior == .event, let meeting = occurrence.meeting else { return nil }
        let departure = meeting.end ?? meeting.start
        return occurrences.returnTravel(startingAt: departure)
    }

    private func moveGesture(for occ: Occurrence, on day: Date, columnWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .onChanged { value in
                guard occ.behavior == .event, occ.meeting != nil else { return }
                draggingEventID = occ.id
                dragOffsetY = value.translation.height
                dragDayShift = Int((value.translation.width / max(columnWidth, 1)).rounded())
            }
            .onEnded { value in
                guard draggingEventID == occ.id, occ.meeting != nil else { return }
                defer { draggingEventID = nil; dragOffsetY = 0; dragDayShift = 0 }
                finishMoveGesture(for: occ, on: day, translation: value.translation, columnWidth: columnWidth)
            }
    }

    private func finishMoveGesture(for occ: Occurrence, on day: Date, translation: CGSize, columnWidth: CGFloat) {
        guard let meeting = occ.meeting else { return }
        let dayShift = Int((translation.width / max(columnWidth, 1)).rounded())
        guard let newStart = draggedStart(for: occ, on: day,
                                                dy: translation.height, dayShift: dayShift),
              abs(newStart.timeIntervalSince(occ.start)) >= 60 else { return }

        if smart.meetingRecurs(meeting) {
            pendingRecurringMove = PendingEventMove(meeting: meeting,
                                                    occurrenceID: occ.id,
                                                    newStart: newStart)
        } else {
            CalendarMoveCoordinator.commitMove(
                meeting, occurrenceID: occ.id, to: newStart, span: .thisEvent,
                moveState: $moveState, moveError: $moveError,
                smart: smart, occurrences: occurrences
            )
        }
    }

    private func draggedStart(for occ: Occurrence, on _: Date, dy: CGFloat, dayShift: Int) -> Date? {
        CalendarMoveGeometry.start(original: occ.start, dayShift: dayShift,
                                   minutes: Double(dy / hourHeight) * 60, calendar: .current)
    }

    private func gridY(for date: Date, on day: Date) -> CGFloat {
        CalendarDayClockGeometry(day: day, calendar: .current, startHour: 0, hourHeight: hourHeight).y(date)
    }

    private func visualEnd(for placement: MacWeekPlacement, among placements: [MacWeekPlacement]) -> Date {
        let end = placement.occurrence.resolvedEnd
        guard let next = placements
            .filter({ $0.lane == placement.lane && $0.occurrence.start >= end })
            .min(by: { $0.occurrence.start < $1.occurrence.start }),
              next.occurrence.start.timeIntervalSince(end) <= 5 * 60
        else { return end }
        return next.occurrence.start
    }

    private func blockHeight(for occurrence: Occurrence, on day: Date, endingAt visualEnd: Date? = nil) -> CGFloat {
        var interval = DayColumn.visibleInterval(of: occurrence, on: day)
        if let visualEnd, visualEnd > interval.end {
            interval = DateInterval(start: interval.start, end: min(visualEnd, interval.end.addingTimeInterval(5 * 60)))
        }
        let clock = CalendarDayClockGeometry(day: day, calendar: .current, startHour: 0, hourHeight: hourHeight)
        let wallSpan = clock.y(interval.end) - clock.y(interval.start)
        let minimumSpan = CGFloat(15.0 / 60.0) * hourHeight
        return max(22, max(minimumSpan, wallSpan))
    }

    private func date(on day: Date, atGridY y: CGFloat) -> Date {
        CalendarDayClockGeometry(day: day, calendar: .current, startHour: 0, hourHeight: hourHeight)
            .date(atY: y, stepMinutes: 5, maxMinutes: 23 * 60 + 55)
    }

    private var visibleWeekStart: Date {
        let calendar = Calendar.app
        if dayMode {
            let today = calendar.startOfDay(for: Date())
            return calendar.date(byAdding: .day, value: weekOffset, to: today) ?? today
        }
        if weekSpan.isAlignedWeek {
            let current = calendar.dateInterval(of: .weekOfYear, for: Date())?.start
                ?? calendar.startOfDay(for: Date())
            return calendar.date(byAdding: .weekOfYear, value: weekOffset, to: current) ?? current
        }
        let today = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .day, value: weekOffset * weekSpan.rawValue, to: today) ?? today
    }

    private static func periodOffset(to date: Date, dayMode: Bool, weekSpan: MacWeekSpan) -> Int {
        let calendar = Calendar.app
        let today = calendar.startOfDay(for: Date())
        let target = calendar.startOfDay(for: date)
        if dayMode {
            return calendar.dateComponents([.day], from: today, to: target).day ?? 0
        }
        if weekSpan.isAlignedWeek {
            let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
            let targetWeek = calendar.dateInterval(of: .weekOfYear, for: target)?.start ?? target
            return calendar.dateComponents([.weekOfYear], from: thisWeek, to: targetWeek).weekOfYear ?? 0
        }
        let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        return Int((Double(days) / Double(weekSpan.rawValue)).rounded(.down))
    }

    private func periodOffset(to date: Date) -> Int {
        Self.periodOffset(to: date, dayMode: dayMode, weekSpan: weekSpan)
    }

    private func persistAnchorDay() {
        guard Self.restoresAnchorDay else { return }
        let encoded = MacSessionRestore.encodedAnchorDay(offset: weekOffset, visibleStart: visibleWeekStart)
        UserDefaults.standard.set(encoded, forKey: MacSessionRestore.planAnchorDayKey)
    }

    private func moveWeek(_ delta: Int) {
        macGridFocus = nil
        weekOffset += delta
        persistAnchorDay()
        draftSelection = nil
        rebuild(occurrences.occurrences)
        Task { await refreshVisibleWeek() }
    }

    private func openFromPush(_ target: BananaService.BookingPushTarget) async {
        if let start = target.start { moveWeek(periodOffset(to: start) - weekOffset) }
        guard !target.cancelled else { return }
        if let taskID = target.taskID {
            var task = occurrences.occurrences.first(where: {
                $0.behavior == .task && ($0.id == taskID || $0.reminderID == taskID)
            })
            if task == nil {
                await occurrences.recompute()
                task = occurrences.occurrences.first(where: {
                    $0.behavior == .task && ($0.id == taskID || $0.reminderID == taskID)
                })
            }
            guard let task else { return }
            if target.start == nil { moveWeek(periodOffset(to: task.start) - weekOffset) }
            if task.reminderID != nil { editingTask = task }
            return
        }
        guard target.eventID != nil else { return }
        var meeting = BookingPushes.meeting(for: target)
        if meeting == nil {
            await smart.refreshCalendar()
            await occurrences.recompute()
            meeting = BookingPushes.meeting(for: target)
        }
        guard let meeting else { return }
        if target.start == nil { moveWeek(periodOffset(to: meeting.start) - weekOffset) }
        if !meeting.isAllDay { macGridFocus = CalendarGridFocus(time: meeting.start, itemID: meeting.id) }
        MacNavigator.shared.inspect(meeting)
    }

    private func moveToCurrentWeek() {
        weekOffset = 0
        persistAnchorDay()
        macGridFocus = CalendarGridFocus(time: Date())
        draftSelection = nil
        rebuild(occurrences.occurrences)
        Task { await refreshVisibleWeek() }
    }

    @MainActor
    private func refreshVisibleWeek() async {
        #if DEBUG
        guard !ProcessInfo.processInfo.arguments.contains("--ui-audit") else { return }
        #endif
        let visibleStart = visibleWeekStart
        let request = planningWindowRange(visibleStart: visibleStart)
        loading.set(true)
        await occurrences.refreshPlanningWindow(from: request.start, to: request.end)
        if visibleStart == visibleWeekStart {
            rebuild(occurrences.occurrences)
            loading.set(false)
        }
    }

    private func planningWindowRange(visibleStart: Date) -> DateInterval {
        let calendar = Calendar.current
        let requestStart = dayMode
            ? (calendar.date(byAdding: .day, value: -1, to: visibleStart) ?? visibleStart)
            : visibleStart
        let requestDays = dayMode ? 4 : visibleDayCount
        let requestEnd = calendar.date(byAdding: .day, value: requestDays, to: requestStart)
            ?? requestStart.addingTimeInterval(TimeInterval(requestDays) * 86_400)
        return DateInterval(start: requestStart, end: requestEnd)
    }

    private func updateSelection(on day: Date, from value: DragGesture.Value) {
        let distance = abs(value.translation.height)
        if distance < 4 {
            draftSelection = MacGridSelection(
                day: day,
                start: BookingGrid.snappedStart(on: day, atY: value.startLocation.y,
                                                hourHeight: hourHeight, rounding: .nearest),
                durationMinutes: 60
            )
            return
        }
        let top = min(value.startLocation.y, value.location.y)
        let bottom = max(value.startLocation.y, value.location.y)
        let start = BookingGrid.snappedStart(on: day, atY: top, hourHeight: hourHeight, rounding: .down)
        let end = BookingGrid.snappedEnd(on: day, atY: bottom, hourHeight: hourHeight)
        let minutes = max(15, Int(end.timeIntervalSince(start) / 60))
        draftSelection = MacGridSelection(day: day, start: start, durationMinutes: minutes)
    }

    private func finishSelection(on day: Date, from value: DragGesture.Value) {
        updateSelection(on: day, from: value)
        guard let selection = draftSelection else { return }
        draftSelection = nil
        newEventRequest = MacNewEventRequest(
            start: selection.start,
            durationMinutes: selection.durationMinutes
        )
    }

    private enum GridRounding { case down, nearest, up }

    private func date(on day: Date, atGridY y: CGFloat, rounding: GridRounding) -> Date {
        let fifths = max(0, y) / hourHeight * 12
        let roundedFifths: CGFloat
        switch rounding {
        case .down: roundedFifths = floor(fifths)
        case .nearest: roundedFifths = fifths.rounded()
        case .up: roundedFifths = ceil(fifths)
        }
        let minutes = min(23 * 60 + 55, Int(roundedFifths) * 5)
        return CalendarDayClockGeometry(day: day, calendar: .current, startHour: 0, hourHeight: hourHeight)
            .date(forWallMinutes: minutes)
    }

    private func defaultNewEventStart() -> Date {
        let candidate = nextHalfHour()
        guard let end = Calendar.current.date(
                  byAdding: .day,
                  value: visibleDayCount,
                  to: visibleWeekStart
              ),
              candidate >= visibleWeekStart, candidate < end else {
            return Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: visibleWeekStart)
                ?? visibleWeekStart
        }
        return candidate
    }

    private func nextHalfHour(from date: Date = Date()) -> Date {
        let interval: TimeInterval = 30 * 60
        let rounded = ceil(date.timeIntervalSinceReferenceDate / interval) * interval
        return Date(timeIntervalSinceReferenceDate: rounded)
    }

    private func blockTint(for occurrence: Occurrence) -> Color {
        switch occurrence.behavior {
        case .event, .allDay: return sourceCalendarColor(occurrence, colors: smart.calendarColorHex) ?? DS.Palette.info
        case .task: return DS.Palette.task
        case .alarm: return DS.Palette.accent
        case .cue, .block: return occurrence.tint.color
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: 0, second: 0)) ?? Date()
        return date.formatted(.dateTime.hour())
    }

    private var dateRangeTitle: String {
        guard let first = days.first?.date, let last = days.last?.date else { return "This week" }
        return Self.rangeFormatter.string(from: first, to: last)
    }

    private var verticalSeparator: some View {
        Rectangle().fill(Color.primary.opacity(0.09)).frame(width: 1)
    }

    private static let rangeFormatter: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private static let dayIDFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

private final class MacGridScrollBookkeeping {
    var offset: CGFloat = 0
}

private struct MacWeekDay: Identifiable, Equatable {
    let date: Date
    let isToday: Bool
    let items: [Occurrence]
    var id: Date { date }

    var reminders: [Occurrence] {
        items.filter { $0.behavior == .task && !$0.hasScheduledTime }
    }

    var scheduleSummary: String {
        let count = items.filter {
            $0.sitsAmongTheHours && $0.behavior != .task
        }.count
        return count == 0 ? "Open" : "\(count) scheduled"
    }
}

private typealias MacWeekPlacement = CalendarLaneAllocator.Placement

private struct MacNewEventRequest: Identifiable {
    let id = UUID()
    let start: Date
    let durationMinutes: Int
    var phrase: String? = nil
}

private struct MacGridSelection: Equatable, Hashable {
    let day: Date
    let start: Date
    let durationMinutes: Int

    var rangeLabel: String { GridDraftSelection.rangeLabel(start: start, durationMinutes: durationMinutes) }
}

private struct MacHorizontalPeriodSwipe: NSViewRepresentable {
    let move: (Int) -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.move = move
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.move = move
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class MonitorView: NSView {
        var move: ((Int) -> Void)?

        private var eventMonitor: Any?
        private var swipe = CalendarMacPeriodSwipe()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.observe(event)
                return event
            }
        }

        func stopMonitoring() {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
        }

        private func observe(_ event: NSEvent) {
            guard event.window === window,
                  bounds.contains(convert(event.locationInWindow, from: nil)),
                  event.hasPreciseScrollingDeltas else { return }

            let x = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaX : event.scrollingDeltaX
            if let direction = swipe.page(x: x, y: event.scrollingDeltaY, phase: event.phase,
                                          momentum: event.momentumPhase, timestamp: event.timestamp) {
                move?(direction)
            }
        }
    }
}
#endif

#if os(iOS)
private struct MobileNewEventRequest: Identifiable {
    let id = UUID()
    let start: Date
    let durationMinutes: Int
    var phrase: String? = nil
}

private struct MobileGridSelection: Identifiable {
    let day: Date
    let start: Date
    let durationMinutes: Int
    var id: String { "\(day.timeIntervalSinceReferenceDate)-\(start.timeIntervalSinceReferenceDate)" }

    var rangeLabel: String { GridDraftSelection.rangeLabel(start: start, durationMinutes: durationMinutes) }
}

final class ScrollOffsetBox {
    var y: CGFloat = 0
}

enum MobileZoom {
    static func offset(anchorHours: CGFloat, hourHeight: CGFloat, fingersAt onScreen: CGFloat,
                       contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let maximum = max(0, contentHeight - viewportHeight)
        return min(maximum, max(0, anchorHours * hourHeight - onScreen))
    }
}

#if DEBUG && STRESS_DEVICE_AUDIT
private let calendarPressRace = ProcessInfo.processInfo.arguments.contains("--stress-calendar-press-race")
#else
private let calendarPressRace = false
#endif

private final class FingerCounter: UIGestureRecognizer {
    var onAllLifted: (() -> Void)?
    private var down = 0
    var tracksDayDrag = false
    private var startPoint: CGPoint?
    private var endPoint: CGPoint?
    private weak var movingTouch: UITouch?
    var dayTranslation: CGPoint? {
        guard let start = startPoint, let end = movingTouch?.location(in: nil) ?? endPoint else { return nil }
        return CGPoint(x: end.x - start.x, y: end.y - start.y)
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        down += touches.count
        if tracksDayDrag, down == 1, let touch = touches.first {
            movingTouch = touch
            startPoint = touch.location(in: nil)
            endPoint = nil
        } else {
            movingTouch = nil
            startPoint = nil
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let movingTouch, touches.contains(movingTouch) {
            endPoint = movingTouch.location(in: nil)
            self.movingTouch = nil
        }
        lift(touches.count)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        movingTouch = nil
        startPoint = nil
        lift(touches.count)
    }

    private func lift(_ count: Int) {
        down = max(0, down - count)
        guard down == 0 else { return }
        onAllLifted?()
        state = .failed
    }

    override func reset() {
        super.reset()
        down = 0
    }
}

struct CalendarColumnScrollConfiguration {
    var pagesBetweenDays = false
    let contentWidth: CGFloat
    let columnWidth: CGFloat
    let selectedColumn: Int
    let gutterWidth: CGFloat
    let gutter: AnyView
    let centerDay: Date
    let selectDay: (Date) -> Void
    let onHorizontalOffset: (CGFloat) -> Void
    let onColumnSettled: (Int) -> Void
}

extension UIScrollView {
    var calendarViewportHeight: CGFloat { max(0, bounds.height - adjustedContentInset.bottom) }
}

struct DirectionalDayScrollView<Content: View>: UIViewRepresentable {
    let resetToken: String
    let contentHeight: CGFloat
    let initialOffset: CGFloat
    let onHorizontalSwipe: (Bool) -> Void
    let canBeginSwipe: () -> Bool
    let onVerticalOffset: (CGFloat) -> Void
    let canBeginCreate: (CGPoint) -> Bool
    let onCreateChanged: (CGPoint, CGPoint) -> Void
    let onCreateEnded: (CGPoint, CGPoint) -> Void
    let onCreateCancelled: () -> Void
    let hourHeight: CGFloat
    let hourHeightRange: ClosedRange<CGFloat>
    let onZoomChanged: (CGFloat) -> Void
    let onZoomEnded: (CGFloat) -> Void
    var nativeItems: [CalendarViewportItem]? = nil
    var titleToReveal: CalendarTitleFrame? = nil
    var editCover: CGFloat = 0
    var week: CalendarColumnScrollConfiguration? = nil
    var preservesActiveGesture = false
    let content: Content

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            onHorizontalSwipe: onHorizontalSwipe,
            canBeginSwipe: canBeginSwipe,
            onVerticalOffset: onVerticalOffset,
            canBeginCreate: canBeginCreate,
            onCreateChanged: onCreateChanged,
            onCreateEnded: onCreateEnded,
            onCreateCancelled: onCreateCancelled)
        coordinator.onZoomChanged = onZoomChanged
        coordinator.onZoomEnded = onZoomEnded
        coordinator.hourHeightRange = hourHeightRange
        coordinator.hourHeight = hourHeight
        coordinator.week = week
        return coordinator
    }

    private func configureBottomEdge(_ view: UIScrollView, environment: EnvironmentValues) {
        view.bottomEdgeEffect.style = environment.bottomBarShell ? .soft : .automatic
        let inset = environment.bottomBarShell ? environment.toastBottomInset : 0
        if let collection = view as? CalendarDayCollectionView {
            collection.configureViewport(footer: inset, title: titleToReveal, editCover: editCover)
        } else if view.contentInset.bottom != inset {
            view.contentInset.bottom = inset
            view.verticalScrollIndicatorInsets.bottom = inset
        }
    }

    func makeUIView(context: Context) -> UIScrollView {
        context.coordinator.isUpdatingView = true
        defer { context.coordinator.isUpdatingView = false }
        let scrollView: UIScrollView = nativeItems == nil ? UIScrollView() : CalendarDayCollectionView()
        scrollView.alwaysBounceVertical = true
        scrollView.alwaysBounceHorizontal = week != nil
        configureBottomEdge(scrollView, environment: context.environment)
        scrollView.isDirectionalLockEnabled = true
        scrollView.isMultipleTouchEnabled = true
        scrollView.showsVerticalScrollIndicator = true
        scrollView.backgroundColor = .systemBackground
        scrollView.delegate = context.coordinator
        #if DEBUG
        (scrollView as? CalendarDayCollectionView)?.columnSelectionAudit = { [weak coordinator = context.coordinator] in
            coordinator?.columnSelectionAudit ?? "coordinator released"
        }
        (scrollView as? CalendarDayCollectionView)?.pageAudit = { [weak coordinator = context.coordinator, weak grid = scrollView as? CalendarDayCollectionView] in
            let visible = grid.flatMap { $0.collectionViewLayout.layoutAttributesForElements(in: $0.bounds) } ?? []
            let onScreen = visible.filter { $0.representedElementCategory == .cell && $0.frame.intersects(grid?.bounds ?? .zero) }
            let missing = onScreen.filter { grid?.cellForItem(at: $0.indexPath)?.contentConfiguration == nil }
            return ["visibleTiles": onScreen.count, "visibleTilesWithoutContent": missing.count, "page": coordinator?.resetToken ?? "", "pageTransitions": coordinator?.pageTransitions ?? 0,
             "bodyEvaluations": RenderStats.lifetimeCount("WeekView"),
             "preparedDayWindows": RenderStats.lifetimeCount("Calendar.prepareDays"),
             "pinchStarts": coordinator?.pinchStarts ?? 0, "pinchUpdates": coordinator?.pinchUpdates ?? 0,
             "pinchEndScale": coordinator?.pinchEndScale ?? 1,
             "lastDayDrag": coordinator?.lastDayDrag ?? [:], "dayGestureHistory": coordinator?.dayGestureHistory ?? [],
             "dayMotion": coordinator?.dayMotion ?? [], "auditEpoch": Date().timeIntervalSince1970,
             "auditUptime": ProcessInfo.processInfo.systemUptime]
        }
        #endif

        let host = UIHostingController(rootView: AnyView(content.id(resetToken)))
        host.view.backgroundColor = .clear
        var height: NSLayoutConstraint?
        if let collection = scrollView as? CalendarDayCollectionView, let nativeItems {
            host.view.frame = CGRect(x: 0, y: 0, width: scrollView.bounds.width, height: contentHeight)
            collection.insertSubview(host.view, at: 0)
            collection.calendarBackground = host.view
            collection.apply(nativeItems, height: contentHeight, width: week?.contentWidth, environment: context.environment,
                             preservesActiveGesture: preservesActiveGesture)
        } else {
            host.view.translatesAutoresizingMaskIntoConstraints = false
            scrollView.addSubview(host.view)
            let constraint = host.view.heightAnchor.constraint(equalToConstant: contentHeight)
            height = constraint
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                host.view.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
                constraint
            ])
        }

        let horizontalPan = UIPanGestureRecognizer(target: context.coordinator,
                                                   action: #selector(Coordinator.didPan(_:)))
        horizontalPan.cancelsTouchesInView = true
        horizontalPan.isEnabled = week == nil
        horizontalPan.maximumNumberOfTouches = 1
        horizontalPan.delegate = context.coordinator
        scrollView.addGestureRecognizer(horizontalPan)
        let createLongPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.didLongPressCreate(_:)))
        createLongPress.minimumPressDuration = 0.45
        createLongPress.allowableMovement = 10
        createLongPress.cancelsTouchesInView = false
        createLongPress.delegate = context.coordinator
        scrollView.addGestureRecognizer(createLongPress)
        if !calendarPressRace { scrollView.panGestureRecognizer.require(toFail: createLongPress) }
        if scrollView is CalendarDayCollectionView, CalendarDayCollectionView.nativeMovementEnabled {
            let eventPress = CalendarMovePressRecognizer(target: context.coordinator,
                action: #selector(Coordinator.didMoveEvent(_:)))
            eventPress.minimumPressDuration = 0.3
            eventPress.numberOfTouchesRequired = 1
            eventPress.allowableMovement = 10
            eventPress.cancelsTouchesInView = true
            eventPress.delegate = context.coordinator
            context.coordinator.eventPress = eventPress
            scrollView.addGestureRecognizer(eventPress)
            if !calendarPressRace { scrollView.panGestureRecognizer.require(toFail: eventPress) }
            (scrollView as? CalendarDayCollectionView)?.auditMove("registered")
        }
        let pinch = UIPinchGestureRecognizer(target: context.coordinator,
                                             action: #selector(Coordinator.didPinch(_:)))
        pinch.delegate = context.coordinator
        scrollView.addGestureRecognizer(pinch)
        let fingers = FingerCounter(target: nil, action: nil)
        fingers.onAllLifted = { GridZoom.gate.fingersLifted() }
        fingers.tracksDayDrag = week?.pagesBetweenDays == true
        context.coordinator.fingerCounter = fingers
        fingers.delegate = context.coordinator
        scrollView.addGestureRecognizer(fingers)
        context.coordinator.pinch = pinch
        context.coordinator.host = host
        context.coordinator.horizontalPan = horizontalPan
        context.coordinator.createLongPress = createLongPress
        context.coordinator.heightConstraint = height
        context.coordinator.resetToken = resetToken
        if let week, let collection = scrollView as? CalendarDayCollectionView {
            let gutter = UIHostingController(rootView: week.gutter)
            gutter.view.backgroundColor = .systemBackground
            gutter.view.layer.zPosition = 1000
            collection.addSubview(gutter.view)
            collection.frozenGutter = gutter.view
            collection.gutterWidth = week.gutterWidth
            context.coordinator.gutterHost = gutter
        }
        if let collection = scrollView as? CalendarDayCollectionView {
            collection.onRulerRepositioned = { [weak coordinator = context.coordinator, weak collection] offset in
                DispatchQueue.main.async {
                    if let collection, collection.contentOffset.y == offset { coordinator?.onVerticalOffset(offset) }
                }
            }
            collection.openingRulerOffset = initialOffset
            collection.prepareOpeningPosition = { [weak coordinator = context.coordinator] view in
                let maximum = max(0, view.contentSize.height - view.calendarViewportHeight)
                view.contentOffset.y = min(max(0, initialOffset), maximum)
                coordinator?.applySelectedColumn(view)
            }
        } else {
            DispatchQueue.main.async {
                scrollView.contentSize = CGSize(width: scrollView.bounds.width, height: contentHeight)
                scrollView.contentOffset.y = min(max(0, initialOffset),
                                                 max(0, contentHeight - scrollView.calendarViewportHeight))
            }
        }
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.isUpdatingView = true
        defer { context.coordinator.isUpdatingView = false }
        configureBottomEdge(scrollView, environment: context.environment)
        let previousWeek = context.coordinator.week
        context.coordinator.week = week
        context.coordinator.fingerCounter?.tracksDayDrag = week?.pagesBetweenDays == true
        if let week {
            context.coordinator.gutterHost?.rootView = week.gutter
            (scrollView as? CalendarDayCollectionView)?.gutterWidth = week.gutterWidth
        }
        context.coordinator.onHorizontalSwipe = onHorizontalSwipe
        context.coordinator.canBeginSwipe = canBeginSwipe
        context.coordinator.onVerticalOffset = onVerticalOffset
        context.coordinator.canBeginCreate = canBeginCreate
        context.coordinator.onCreateChanged = onCreateChanged
        context.coordinator.onCreateEnded = onCreateEnded
        context.coordinator.onCreateCancelled = onCreateCancelled
        context.coordinator.onZoomChanged = onZoomChanged
        context.coordinator.onZoomEnded = onZoomEnded
        context.coordinator.hourHeightRange = hourHeightRange
        if !context.coordinator.isPinching { context.coordinator.hourHeight = hourHeight }
        let previousResetToken = context.coordinator.resetToken
        let pageChanged = previousResetToken != resetToken
        let preservedOffset = scrollView.contentOffset.y
        let shift = pageChanged ? context.coordinator.interruptedDayShift(to: resetToken, from: previousWeek) : nil
        let rebasedX = shift.map { scrollView.contentOffset.x - $0 }
        #if DEBUG
        if pageChanged { context.coordinator.recordRebase("page before", in: scrollView, shift: shift) }
        #endif
        if pageChanged {
            context.coordinator.resetToken = resetToken
            if rebasedX == nil { scrollView.setContentOffset(scrollView.contentOffset, animated: false) }
            context.coordinator.pendingRoot = nil
            context.coordinator.resetColumnRequest()
        }
        let nextRoot = AnyView(content.id(resetToken))
        if !pageChanged && (scrollView.isDragging || scrollView.isDecelerating) {
            context.coordinator.pendingRoot = nextRoot
            if let collection = scrollView as? CalendarDayCollectionView, let nativeItems {
                let environment = context.environment
                context.coordinator.pendingCells = { [weak collection] in
                    collection?.apply(nativeItems, height: contentHeight, width: week?.contentWidth, environment: environment,
                                      preservesActiveGesture: preservesActiveGesture, samePage: true)
                }
            }
        } else {
            if pageChanged, week?.pagesBetweenDays != true, !UIAccessibility.isReduceMotionEnabled, let hostView = context.coordinator.host?.view {
                let transition = CATransition()
                transition.type = .push
                transition.subtype = resetToken > previousResetToken ? .fromRight : .fromLeft
                transition.duration = 0.18
                transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                let pageView = scrollView is CalendarDayCollectionView ? scrollView : hostView
                pageView.layer.add(transition, forKey: "day-page")
                #if DEBUG
                if context.coordinator.auditColumns { context.coordinator.pageTransitions += 1 }
                #endif
            }
            context.coordinator.host?.rootView = nextRoot
            if let collection = scrollView as? CalendarDayCollectionView, let nativeItems {
                collection.apply(nativeItems, height: contentHeight, width: week?.contentWidth, environment: context.environment,
                                 preservesActiveGesture: preservesActiveGesture, samePage: !pageChanged)
            }
            context.coordinator.pendingCells = nil
            context.coordinator.pendingRoot = nil
        }
        context.coordinator.heightConstraint?.constant = contentHeight
        scrollView.contentSize = CGSize(width: week?.contentWidth ?? scrollView.bounds.width, height: contentHeight)
        context.coordinator.applySelectedColumn(scrollView, preservingX: rebasedX)
        if let shift { context.coordinator.rebasePan(in: scrollView, by: shift) }
        guard pageChanged else { return }
        #if DEBUG
        context.coordinator.recordRebase("page after", in: scrollView, shift: shift)
        #endif
        let maximum = max(0, contentHeight - scrollView.calendarViewportHeight)
        let targetOffset = min(maximum, max(0, preservedOffset))
        let targetPoint = CGPoint(x: week == nil ? 0 : scrollView.contentOffset.x, y: targetOffset)
        if scrollView.contentOffset != targetPoint { scrollView.setContentOffset(targetPoint, animated: false) }
        onVerticalOffset(targetOffset)
        context.coordinator.pendingWeekPage = nil
        context.coordinator.continueDayCoastIfNeeded(in: scrollView)
    }

    static func dismantleUIView(_ uiView: UIScrollView, coordinator: Coordinator) {
        coordinator.cancelActiveEventMove()
        coordinator.eventPress?.isEnabled = false
        coordinator.week = nil
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, UICollectionViewDelegate {
        var host: UIHostingController<AnyView>?
        var gutterHost: UIHostingController<AnyView>?
        var week: CalendarColumnScrollConfiguration?
        var isUpdatingView = false
        private var pendingHorizontalOffset: CGFloat?
        private var horizontalDeliveryScheduled = false
        private let referenceHeaderPublication: Bool = {
            #if DEBUG
            ProcessInfo.processInfo.arguments.contains("--calendar-reference-header-publication")
            #else
            false
            #endif
        }()
        private func sendHorizontalOffset(_ x: CGFloat, programmatic: Bool = false) {
            guard let week else { return }
            guard (isUpdatingView || programmatic) && !referenceHeaderPublication else {
                pendingHorizontalOffset = nil
                week.onHorizontalOffset(x)
                return
            }
            pendingHorizontalOffset = x
            guard !horizontalDeliveryScheduled else { return }
            horizontalDeliveryScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.horizontalDeliveryScheduled = false
                guard let pending = self.pendingHorizontalOffset else { return }
                self.pendingHorizontalOffset = nil
                self.week?.onHorizontalOffset(pending)
            }
        }
        private var requestedColumn: Int?
        private var appliedViewportWidth: CGFloat = 0
        private var appliedColumnWidth: CGFloat = 0
        private var appliedContentWidth: CGFloat = 0
        private var dragStart = CGPoint.zero
        private var horizontalDayAnchorY: CGFloat?
        private var dragOriginDay: Date?
        private var settlingDay: Date?
        private var interruptedDay: Date?
        private var continuingFromDay: Date?
        private var panTranslationAdjustment: CGFloat = 0

        func rebasePan(in scrollView: UIScrollView, by shift: CGFloat) {
            let pan = scrollView.panGestureRecognizer
            guard pan.state == .began || pan.state == .changed else { return }
            var translation = pan.translation(in: scrollView)
            translation.x += shift
            pan.setTranslation(translation, in: scrollView)
            panTranslationAdjustment += shift
        }

        func interruptedDayShift(to page: String, from previous: CalendarColumnScrollConfiguration?) -> CGFloat? {
            if let continuingFromDay, page == Occurrence.dayKey(continuingFromDay) { return nil }
            continuingFromDay = nil
            guard let target = interruptedDay, let previous, let week,
                  page == Occurrence.dayKey(target),
                  previous.columnWidth == week.columnWidth else {
                interruptedDay = nil
                dragOriginDay = nil
                settlingDay = nil
                return nil
            }
            interruptedDay = nil
            let columns = Calendar.app.dateComponents([.day], from: previous.centerDay, to: target).day ?? 0
            let shift = CGFloat(columns) * week.columnWidth
            dragStart.x -= shift
            return shift
        }

        var pendingWeekPage: Int?
        func resetColumnRequest() { requestedColumn = nil }
        #if DEBUG
        private var columnTransitions: [String] = []
        fileprivate let auditColumns = ProcessInfo.processInfo.arguments.contains("--calendar-viewport-audit")
        fileprivate var pageTransitions = 0
        fileprivate var pinchStarts = 0
        fileprivate var pinchUpdates = 0
        fileprivate var pinchEndScale: CGFloat = 1
        fileprivate var lastDayDrag: [String: Double] = [:]
        fileprivate var dayGestureHistory: [[String: Any]] = []
        private let tracesFlicks = ProcessInfo.processInfo.arguments.contains("--calendar-flick-trace")
        private var remainingRebaseSamples = 0
        fileprivate var dayMotion: [[Double]] = []
        private var tracksDayMotion = false
        private func recordDayMotion(in view: UIScrollView) {
            guard tracesFlicks, tracksDayMotion, let week, week.pagesBetweenDays else { return }
            if dayMotion.count >= 400 { dayMotion.removeFirst(100) }
            dayMotion.append([ProcessInfo.processInfo.systemUptime, week.centerDay.timeIntervalSince1970,
                              view.contentOffset.x, view.layer.presentation()?.bounds.minX ?? view.contentOffset.x,
                              view.panGestureRecognizer.translation(in: view).x - panTranslationAdjustment, week.columnWidth])
        }
        func recordRebase(_ phase: String, in view: UIScrollView, shift: CGFloat?) {
            guard tracesFlicks else { return }
            recordDayGesture(phase, in: view)
            if shift != nil, phase == "page after" { remainingRebaseSamples = 3 }
            if let shift, !dayGestureHistory.isEmpty { dayGestureHistory[dayGestureHistory.count - 1]["shift"] = shift }
        }
        private func recordDayGesture(_ phase: String, in view: UIScrollView) {
            guard tracesFlicks, week?.pagesBetweenDays == true else { return }
            if dayGestureHistory.count == 160 { dayGestureHistory.removeFirst(80) }
            dayGestureHistory.append(["phase": phase, "time": ProcessInfo.processInfo.systemUptime,
                                      "page": resetToken, "x": view.contentOffset.x, "y": view.contentOffset.y,
                                      "dx": view.panGestureRecognizer.translation(in: view).x - panTranslationAdjustment,
                                      "origin": dragOriginDay.map { Occurrence.dayKey($0) } ?? "",
                                      "destination": settlingDay.map { Occurrence.dayKey($0) } ?? "",
                                      "center": week.map { Occurrence.dayKey($0.centerDay) } ?? ""])
        }

        private let referenceDayDeceleration =
            ProcessInfo.processInfo.arguments.contains("--calendar-reference-day-deceleration")

        private func traceColumn(_ message: @autoclosure () -> String) {
            if auditColumns && columnTransitions.count < 64 { columnTransitions.append(message()) }
        }
        var columnSelectionAudit: String {
            "transitions=\(columnTransitions);selected=\(week?.selectedColumn ?? -1);requested=\(requestedColumn ?? -1);viewport=\(appliedViewportWidth);column=\(appliedColumnWidth);content=\(appliedContentWidth)"
        }
        #endif
        func applySelectedColumn(_ scrollView: UIScrollView, preservingX: CGFloat? = nil) {
            guard let week, scrollView.bounds.width > 0 else { return }
            guard requestedColumn != week.selectedColumn
                    || appliedViewportWidth != scrollView.bounds.width
                    || appliedColumnWidth != week.columnWidth
                    || appliedContentWidth != week.contentWidth else { return }
            #if DEBUG
            traceColumn("apply selected=\(week.selectedColumn) offset=\(scrollView.contentOffset) bounds=\(scrollView.bounds) content=\(scrollView.contentSize)")
            #endif
            requestedColumn = week.selectedColumn
            appliedViewportWidth = scrollView.bounds.width
            appliedColumnWidth = week.columnWidth
            appliedContentWidth = week.contentWidth
            let x = min(max(0, preservingX ?? CGFloat(week.selectedColumn) * week.columnWidth),
                        max(0, week.contentWidth - scrollView.bounds.width))
            scrollView.setContentOffset(CGPoint(x: x, y: scrollView.contentOffset.y), animated: false)
            #if DEBUG
            traceColumn("applied target=\(x) actual=\(scrollView.contentOffset)")
            #endif
            sendHorizontalOffset(x, programmatic: true)
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            #if DEBUG
            recordDayMotion(in: scrollView)
            if remainingRebaseSamples > 0, !isUpdatingView {
                remainingRebaseSamples -= 1
                recordDayGesture("scroll after rebase", in: scrollView)
            }
            traceColumn("scroll offset=\(scrollView.contentOffset) content=\(scrollView.contentSize) bounds=\(scrollView.bounds.size) updating=\(isUpdatingView) tracking=\(scrollView.isTracking)")
            #endif
            (scrollView as? CalendarDayCollectionView)?.updatePinnedGutter()
            sendHorizontalOffset(scrollView.contentOffset.x,
                                 programmatic: !scrollView.isTracking && !scrollView.isDragging && !scrollView.isDecelerating)
        }
        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            (scrollView as? CalendarDayCollectionView)?.stopFollowingTitle()
            dragStart = scrollView.contentOffset
            horizontalDayAnchorY = nil
            dragOriginDay = nil
            panTranslationAdjustment = 0
            #if DEBUG
            remainingRebaseSamples = 0
            #endif
            guard let week, week.pagesBetweenDays else { return }
            let pan = scrollView.panGestureRecognizer
            let speed = pan.velocity(in: scrollView)
            let translation = pan.translation(in: scrollView)
            let direction = speed == .zero ? translation : speed
            let horizontal = abs(direction.x) > abs(direction.y)
            scrollView.decelerationRate = horizontal ? .fast : .normal
            let previous = settlingDay
            settlingDay = nil
            dragOriginDay = horizontal ? previous ?? week.centerDay : nil
            continuingFromDay = nil
            if horizontal, let previous, previous != week.centerDay {
                let step = previous > week.centerDay ? 1 : -1
                let x = scrollView.contentOffset.x - CGFloat(step) * week.columnWidth
                let maximum = week.contentWidth - scrollView.bounds.width
                if direction.x * CGFloat(step) < 0, x >= 0, x <= maximum,
                   let next = Calendar.app.date(byAdding: .day, value: step, to: week.centerDay) {
                    interruptedDay = next
                    week.selectDay(next)
                }
            }
            #if DEBUG
            if tracesFlicks, horizontal {
                if !tracksDayMotion { dayMotion.removeAll(keepingCapacity: true) }
                tracksDayMotion = true
                recordDayMotion(in: scrollView)
            }
            recordDayGesture("began", in: scrollView)
            if referenceDayDeceleration { scrollView.decelerationRate = .normal }
            #endif
        }
        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                      targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            guard let week else { return }
            let maximum = max(0, week.contentWidth - scrollView.bounds.width)
            var translation = scrollView.panGestureRecognizer.translation(in: scrollView)
            translation.x -= panTranslationAdjustment
            if week.pagesBetweenDays, let actual = fingerCounter?.dayTranslation { translation = actual }
            if week.pagesBetweenDays, abs(translation.x) > abs(translation.y),
               !isPinching, eventMove == nil, scrollView.panGestureRecognizer.state != .cancelled {
                horizontalDayAnchorY = dragStart.y
                targetContentOffset.pointee.y = dragStart.y
            }
            if !week.pagesBetweenDays, pendingWeekPage == nil, !isPinching, eventMove == nil, canBeginSwipe(),
               scrollView.panGestureRecognizer.state != .cancelled,
               let page = CalendarWeekEdge.page(start: dragStart.x, offset: scrollView.contentOffset.x,
                    maximum: maximum, width: scrollView.bounds.width,
                    translation: translation) {
                pendingWeekPage = page
                targetContentOffset.pointee = CGPoint(x: page > 0 ? maximum : 0, y: scrollView.contentOffset.y)
                let token = resetToken
                DispatchQueue.main.async { [weak self, weak scrollView] in
                    guard let self else { return }
                    guard self.resetToken == token, self.week != nil,
                          self.pendingWeekPage == page, !self.isPinching,
                          self.eventMove == nil, self.canBeginSwipe() else {
                        self.pendingWeekPage = nil; return
                    }
                    if let scrollView { self.onVerticalOffset(scrollView.contentOffset.y) }
                    self.onHorizontalSwipe(page > 0)
                }
                return
            }
            let current: CGFloat
            if let origin = dragOriginDay, horizontalDayAnchorY != nil {
                let delta = Calendar.app.dateComponents([.day], from: week.centerDay, to: origin).day ?? 0
                current = CGFloat(week.selectedColumn + delta)
            } else {
                current = (dragStart.x / week.columnWidth).rounded()
            }
            var proposed = (targetContentOffset.pointee.x / week.columnWidth).rounded()
            if horizontalDayAnchorY != nil,
               abs(translation.x) > 44, abs(velocity.x) > abs(velocity.y),
               velocity.x * translation.x < 0, abs(velocity.x) >= 0.3 {
                proposed = current + (velocity.x > 0 ? 1 : -1)
            }
            #if DEBUG
            recordDayGesture("released", in: scrollView)
            if auditColumns, horizontalDayAnchorY != nil {
                lastDayDrag = ["release": ProcessInfo.processInfo.systemUptime,
                               "panDX": scrollView.panGestureRecognizer.translation(in: scrollView).x - panTranslationAdjustment,
                               "from": current,
                               "proposed": proposed, "dx": translation.x, "vx": velocity.x,
                               "rate": Double(scrollView.decelerationRate.rawValue)]
            }
            #endif
            let column = min(current + 1, max(current - 1, proposed))
            if horizontalDayAnchorY != nil {
                settlingDay = Calendar.app.date(byAdding: .day, value: Int(column) - week.selectedColumn, to: week.centerDay)
            }
            targetContentOffset.pointee.x = min(max(0, column * week.columnWidth),
                                                max(0, week.contentWidth - scrollView.bounds.width))
        }
        private func settledColumn(_ scrollView: UIScrollView) {
            guard pendingWeekPage == nil, let week else { return }
            let index = Int((max(0, scrollView.contentOffset.x) / week.columnWidth).rounded())
            requestedColumn = index
            week.onColumnSettled(index)
        }
        var heightConstraint: NSLayoutConstraint?
        var resetToken = ""
        var pendingRoot: AnyView?
        var pendingCells: (() -> Void)?
        func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            (collectionView as? CalendarDayCollectionView)?.prepareForDisplay(cell, at: indexPath)
        }

        func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell,
                            forItemAt indexPath: IndexPath) {
            (collectionView as? CalendarDayCollectionView)?.endedDisplaying(cell)
        }
        var onHorizontalSwipe: (Bool) -> Void
        var canBeginSwipe: () -> Bool
        var onVerticalOffset: (CGFloat) -> Void
        var canBeginCreate: (CGPoint) -> Bool
        var onCreateChanged: (CGPoint, CGPoint) -> Void
        var onCreateEnded: (CGPoint, CGPoint) -> Void
        var onCreateCancelled: () -> Void
        fileprivate weak var fingerCounter: FingerCounter?
        weak var horizontalPan: UIPanGestureRecognizer?
        weak var createLongPress: UILongPressGestureRecognizer?
        weak var eventPress: UILongPressGestureRecognizer?
        private var eventMove: (target: CalendarViewportMove, start: CGPoint)?
        weak var pinch: UIPinchGestureRecognizer?
        private var createStart: CGPoint?
        var onZoomChanged: (CGFloat) -> Void = { _ in }
        var onZoomEnded: (CGFloat) -> Void = { _ in }
        var hourHeightRange: ClosedRange<CGFloat> = 44...160
        var hourHeight: CGFloat = 56
        private(set) var isPinching = false
        private var pinchBase: CGFloat = 56
        private var pinchAnchorHours: CGFloat = 0

        init(
            onHorizontalSwipe: @escaping (Bool) -> Void,
            canBeginSwipe: @escaping () -> Bool,
            onVerticalOffset: @escaping (CGFloat) -> Void,
            canBeginCreate: @escaping (CGPoint) -> Bool,
            onCreateChanged: @escaping (CGPoint, CGPoint) -> Void,
            onCreateEnded: @escaping (CGPoint, CGPoint) -> Void,
            onCreateCancelled: @escaping () -> Void
        ) {
            self.onHorizontalSwipe = onHorizontalSwipe
            self.canBeginSwipe = canBeginSwipe
            self.onVerticalOffset = onVerticalOffset
            self.canBeginCreate = canBeginCreate
            self.onCreateChanged = onCreateChanged
            self.onCreateEnded = onCreateEnded
            self.onCreateCancelled = onCreateCancelled
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer is FingerCounter || otherGestureRecognizer is FingerCounter { return true }
            if calendarPressRace, let pan = (createLongPress?.view as? UIScrollView)?.panGestureRecognizer,
               (gestureRecognizer === pan && otherGestureRecognizer === createLongPress ||
                otherGestureRecognizer === pan && gestureRecognizer === createLongPress) {
                return false
            }
            if gestureRecognizer === eventPress || otherGestureRecognizer === eventPress {
                if CalendarDayCollectionView.simultaneousMovementEnabled { return true }
                return gestureRecognizer === pinch || otherGestureRecognizer === pinch
            }
            guard gestureRecognizer === horizontalPan || otherGestureRecognizer === horizontalPan else { return true }
            let partner = gestureRecognizer === horizontalPan ? otherGestureRecognizer : gestureRecognizer
            return partner === (horizontalPan?.view as? UIScrollView)?.panGestureRecognizer
                || partner === createLongPress
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === eventPress {
                (gestureRecognizer.view as? CalendarDayCollectionView)?.auditMove("shouldBegin pinching=\(isPinching) gate=\(GridZoom.gate.allowsTap())")
                guard !isPinching, GridZoom.gate.allowsTap() else { return false }
                guard let collection = gestureRecognizer.view as? CalendarDayCollectionView else { return false }
                return collection.moveTarget(at: gestureRecognizer.location(in: collection)) != nil
            }
            if gestureRecognizer === createLongPress {
                if let collection = gestureRecognizer.view as? CalendarDayCollectionView,
                   collection.frozenGutter?.frame.contains(gestureRecognizer.location(in: collection)) == true {
                    return false
                }
                return canBeginCreate(gestureRecognizer.location(in: gestureRecognizer.view))
            }
            guard gestureRecognizer === horizontalPan,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            guard eventMove == nil, canBeginSwipe() else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.25
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer === eventPress {
                (gestureRecognizer.view as? CalendarDayCollectionView)?.auditMove(
                    "received at \(touch.location(in: gestureRecognizer.view)) view=\(String(describing: touch.view))")
            }
            return true
        }

        @objc func didMoveEvent(_ recognizer: UILongPressGestureRecognizer) {
            guard let collection = recognizer.view as? CalendarDayCollectionView else { return }
            let point = recognizer.location(in: collection)
            collection.auditMove("state=\(recognizer.state.rawValue) point=\(point)")
            switch recognizer.state {
            case .began:
                guard let target = collection.moveTarget(at: point) else { return }
                eventMove = (target, point)
                if CalendarDayCollectionView.localMovementFeedbackEnabled {
                    collection.beginMovePreview(target)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } else {
                    target.changed(.zero)
                }
            case .changed, .ended:
                guard let move = eventMove else { return }
                guard collection.containsMoveTarget(move.target.id) else {
                    eventMove = nil
                    collection.cancelMovePreview()
                    move.target.cancelled()
                    return
                }
                let translation = CGSize(width: point.x - move.start.x, height: point.y - move.start.y)
                if recognizer.state == .ended {
                    eventMove = nil
                    if CalendarDayCollectionView.localMovementFeedbackEnabled {
                        collection.finishMovePreview()
                        if !move.target.ended(translation) { collection.cancelMovePreview() }
                    } else {
                        _ = move.target.ended(translation)
                    }
                } else if CalendarDayCollectionView.localMovementFeedbackEnabled {
                    collection.updateMovePreview(move.target, translation: translation)
                } else {
                    move.target.changed(translation)
                }
            case .cancelled, .failed:
                let move = eventMove
                eventMove = nil
                collection.cancelMovePreview()
                move?.target.cancelled()
            default:
                break
            }
        }

        func cancelActiveEventMove() {
            (eventPress?.view as? CalendarDayCollectionView)?.cancelMovePreview()
            let move = eventMove
            eventMove = nil
            move?.target.cancelled()
        }

        @objc func didLongPressCreate(_ recognizer: UILongPressGestureRecognizer) {
            let point = recognizer.location(in: recognizer.view)
            switch recognizer.state {
            case .began:
                createStart = point
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onCreateChanged(point, point)
            case .changed:
                guard let createStart else { return }
                onCreateChanged(createStart, point)
            case .ended:
                guard let createStart else { return }
                self.createStart = nil
                onCreateEnded(createStart, point)
            case .cancelled, .failed:
                createStart = nil
                onCreateCancelled()
            default:
                break
            }
        }

        @objc func didPinch(_ recognizer: UIPinchGestureRecognizer) {
            guard let scrollView = recognizer.view as? UIScrollView, recognizer.numberOfTouches >= 2
                    || recognizer.state == .ended || recognizer.state == .cancelled else { return }
            let point = recognizer.location(in: scrollView)
            let onScreen = point.y - scrollView.contentOffset.y
            switch recognizer.state {
            case .began:
                cancelActiveEventMove()
                scrollView.panGestureRecognizer.isEnabled = false
                scrollView.panGestureRecognizer.isEnabled = true
                GridZoom.gate.pinchChanged()
                horizontalDayAnchorY = nil
                isPinching = true
                (scrollView as? CalendarDayCollectionView)?.stopFollowingTitle()
                pinchBase = hourHeight
                #if DEBUG
                if auditColumns { pinchStarts += 1 }
                #endif
                pinchAnchorHours = point.y / max(1, hourHeight)
            case .changed:
                guard isPinching else { return }
                GridZoom.gate.pinchChanged()
                let height = min(hourHeightRange.upperBound,
                                 max(hourHeightRange.lowerBound, pinchBase * recognizer.scale))
                #if DEBUG
                if auditColumns { pinchUpdates += 1 }
                #endif
                let hours = (heightConstraint?.constant ?? scrollView.contentSize.height) / max(1, hourHeight)
                hourHeight = height
                let contentHeight = hours * height
                heightConstraint?.constant = contentHeight
                scrollView.contentSize = CGSize(width: week?.contentWidth ?? scrollView.bounds.width, height: contentHeight)
                scrollView.contentOffset.y = MobileZoom.offset(anchorHours: pinchAnchorHours, hourHeight: height,
                                                               fingersAt: onScreen, contentHeight: contentHeight,
                                                               viewportHeight: scrollView.calendarViewportHeight)
                onZoomChanged(height)
            case .ended, .cancelled, .failed:
                guard isPinching else { return }
                isPinching = false
                #if DEBUG
                if auditColumns { pinchEndScale = recognizer.scale }
                #endif
                onZoomEnded(hourHeight)
                onVerticalOffset(scrollView.contentOffset.y)
            default:
                break
            }
        }

        @objc func didPan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            let translation = recognizer.translation(in: recognizer.view)
            if abs(translation.x) > 44 {
                if let scrollView = recognizer.view as? UIScrollView {
                    onVerticalOffset(scrollView.contentOffset.y)
                }
                onHorizontalSwipe(translation.x < 0)
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { finishScroll(scrollView) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            finishScroll(scrollView)
        }

        private func finishScroll(_ scrollView: UIScrollView) {
            if isUpdatingView {
                DispatchQueue.main.async { [weak self, weak scrollView] in
                    guard let self, let scrollView, !self.isUpdatingView,
                          !scrollView.isDragging, !scrollView.isDecelerating else { return }
                    self.finishScroll(scrollView)
                }
                return
            }
            guard scrollView.panGestureRecognizer.state != .changed,
                  scrollView.panGestureRecognizer.state != .began else { return }
            let destination = settlingDay
            if let destination, let week, week.pagesBetweenDays {
                let delta = Calendar.app.dateComponents([.day], from: week.centerDay, to: destination).day ?? 0
                if abs(delta) > 1,
                   let next = Calendar.app.date(byAdding: .day, value: delta > 0 ? 1 : -1, to: week.centerDay) {
                    continuingFromDay = next
                    week.selectDay(next)
                    return
                }
            }
            settlingDay = nil
            dragOriginDay = nil
            applyPendingRoot()
            if let anchor = horizontalDayAnchorY {
                #if DEBUG
                recordDayMotion(in: scrollView)
                tracksDayMotion = false
                recordDayGesture("settled", in: scrollView)
                if auditColumns { lastDayDrag["settled"] = ProcessInfo.processInfo.systemUptime }
                #endif
                horizontalDayAnchorY = nil
                let y = min(max(0, anchor), max(0, scrollView.contentSize.height - scrollView.calendarViewportHeight))
                if y != scrollView.contentOffset.y { scrollView.contentOffset.y = y }
            }
            onVerticalOffset(scrollView.contentOffset.y)
            if let destination, let week, week.pagesBetweenDays {
                if destination != week.centerDay { week.selectDay(destination) }
                else { resetColumnRequest(); applySelectedColumn(scrollView) }
            } else {
                settledColumn(scrollView)
            }
        }

        func continueDayCoastIfNeeded(in scrollView: UIScrollView) {
            guard let week, let page = continuingFromDay, page == week.centerDay,
                  let destination = settlingDay else { return }
            continuingFromDay = nil
            let column = week.selectedColumn + (destination > page ? 1 : -1)
            let target = CGPoint(x: CGFloat(column) * week.columnWidth, y: scrollView.contentOffset.y)
            scrollView.setContentOffset(target, animated: true)
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            if settlingDay != nil { finishScroll(scrollView) }
        }

        private func applyPendingRoot() {
            guard let pendingRoot else { return }
            host?.rootView = pendingRoot
            self.pendingRoot = nil
            pendingCells?()
            pendingCells = nil
        }
    }
}
#endif

struct WeekSmartStoreReference: Equatable {
    let store: SmartScheduleStore?

    init(_ store: SmartScheduleStore? = nil) { self.store = store }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.store === rhs.store }
}

private struct WeekSmartStoreKey: EnvironmentKey {
    static let defaultValue = WeekSmartStoreReference()
}

struct AlarmStoreReference: Equatable {
    let store: AlarmStore?

    init(_ store: AlarmStore? = nil) { self.store = store }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.store === rhs.store }
}

private struct AlarmStoreKey: EnvironmentKey {
    static let defaultValue = AlarmStoreReference()
}

extension EnvironmentValues {
    var weekSmartStore: WeekSmartStoreReference {
        get { self[WeekSmartStoreKey.self] }
        set { self[WeekSmartStoreKey.self] = newValue }
    }

    var alarmStore: AlarmStoreReference {
        get { self[AlarmStoreKey.self] }
        set { self[AlarmStoreKey.self] = newValue }
    }
}

#if os(iOS)
private final class HeaderScrollOffset: ObservableObject {
    private struct Position: Equatable { var x: CGFloat = 0; var stretch: CGFloat = 0 }
    @Published private var position = Position()
    var x: CGFloat {
        get { position.x }
        set { set(x: newValue, stretch: 0) }
    }
    var stretch: CGFloat { position.stretch }
    func set(x: CGFloat, stretch: CGFloat) {
        let next = Position(x: x, stretch: stretch)
        if next != position { position = next }
    }
}

private struct MobileAllDayStrip: View {
    let days: [WeekView.DayData]
    let dayWidth: CGFloat
    @ObservedObject var offset: HeaderScrollOffset
    let tint: (Occurrence) -> Color
    let onOpen: (Occurrence) -> Void
    let onBlock: (Occurrence, Bool) -> Void
    @State private var position = ScrollPosition()
    @State private var showingAll: Int?

    private static let limit = 2
    @ScaledMetric(relativeTo: .caption2) private var chipHeight: CGFloat = 18

    private func events(_ day: WeekView.DayData) -> [Occurrence] {
        AllDayEvents.busyFirst(day.items.filter(\.sitsInTopRow), blocks: \.fillsTopRow)
    }

    private var height: CGFloat {
        let counts = days.map { events($0).count }
        let chips = CGFloat(min(Self.limit, counts.max() ?? 0))
        return 6 + chips * chipHeight + max(0, chips - 1) * 2 + (counts.contains { $0 > Self.limit } ? chipHeight + 2 : 0)
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(days) { day in
                    let fitting = AllDayEvents.fitting(events(day), limit: Self.limit)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(fitting.shown) { chip($0) }
                        if fitting.more > 0 {
                            Button { showingAll = day.id } label: {
                                Text("+\(fitting.more) more")
                                    .font(DS.Typeface.small(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 3)
                                    .frame(maxWidth: .infinity, minHeight: chipHeight, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(fitting.more) more with no time")
                            .accessibilityIdentifier("allDay.more")
                            .popover(isPresented: Binding(get: { showingAll == day.id },
                                                          set: { if !$0 { showingAll = nil } })) {
                                allOf(day)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 3)
                    .frame(width: dayWidth, height: height, alignment: .topLeading)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Color(uiColor: .separator).opacity(0.35)).frame(width: 0.5)
                    }
                    .id(day.id)
                }
            }
            .scrollTargetLayout()
            .offset(x: offset.stretch)
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(true)
        .scrollPosition($position)
        .frame(height: height)
        .background(Color(uiColor: .systemBackground))
        .onChange(of: offset.x, initial: true) { _, x in
            position.scrollTo(x: x)
        }
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--all-day-more") else { return }
            try? await Task.sleep(for: .seconds(2))
            showingAll = days.first { events($0).count > Self.limit }?.id
        }
        #endif
    }

    private func allOf(_ day: WeekView.DayData) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(day.date.formatted(.dateTime.weekday(.wide).month().day()))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(events(day)) { chip($0, inList: true) }
        }
        .padding(DS.Space.m)
        .frame(minWidth: 240, maxWidth: 320, alignment: .leading)
        .presentationCompactAdaptation(.popover)
        .accessibilityIdentifier("allDay.list")
    }

    private func chip(_ occurrence: Occurrence, inList: Bool = false) -> some View {
        let color = tint(occurrence)
        let busy = occurrence.blocksWholeDay
        return Button {
            guard inList else { return onOpen(occurrence) }
            showingAll = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                onOpen(occurrence)
            }
        } label: {
            CalendarUntimedLabel(occurrence: occurrence, tint: color, fillsRow: true,
                                 height: inList ? 40 : chipHeight, inList: inList)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if occurrence.behavior == .allDay {
                Button { onBlock(occurrence, !busy) } label: {
                    Label(busy ? "Don\u{2019}t block this day" : "Block this day",
                          systemImage: busy ? "calendar" : "calendar.badge.clock")
                }
                if let meeting = occurrence.meeting {
                    Button { AllDayHiding.hide(meeting) } label: {
                        Label("Hide in Banana", systemImage: "eye.slash")
                    }
                }
            }
        }
        .accessibilityLabel(occurrence.isUntimedCue
                            ? "\(occurrence.title), no set time"
                            : "\(occurrence.title), \(occurrence.topRowSpokenTime)")
        .accessibilityValue(CalendarEventAccessibility.state(of: occurrence))
        .accessibilityIdentifier(occurrence.isUntimedCue ? "untimed.cue" : "allDay.chip")
    }
}

private struct MobileCalendarColumn {
    let day: WeekView.DayData
    let clock: CalendarDayClockGeometry
    let placements: [CalendarLaneAllocator.Placement]
    let overflowItems: [Occurrence]
}

private struct MobileCalendarOverflowButton: View {
    let date: Date
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("+\(count)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) more overlapping items")
        .accessibilityIdentifier("calendar.day.overflow.\(Occurrence.dayKey(date))")
    }
}

@MainActor
private final class MobileDayListPresentation: ObservableObject, Identifiable {
    struct Items: Equatable {
        let all: [Occurrence]
        let overflow: [Occurrence]
    }

    let id: Date
    let startsWithOverflow: Bool
    @Published var items: Items

    init(day: WeekView.DayData, overflow: [Occurrence], showsOverflow: Bool) {
        id = day.date
        startsWithOverflow = showsOverflow
        items = Items(all: day.items, overflow: overflow)
    }
}

private struct MobileDayListSheet: View {
    @ObservedObject var presentation: MobileDayListPresentation
    @State var showsOverflow: Bool
    @State private var query = ""
    let tint: (Occurrence) -> Color
    let onSelect: (Occurrence) -> Void
    let onClose: () -> Void

    var body: some View {
        let items = showsOverflow ? presentation.items.overflow : presentation.items.all
        let date = presentation.id
        let matches = items.filter { item in
            if query.isEmpty || (item.title as NSString).localizedCaseInsensitiveContains(query) { return true }
            guard let meeting = item.meeting, !meeting.isAvailabilityOnly else { return false }
            return [meeting.address, meeting.searchDetails].contains { field in
                field.map { ($0 as NSString).localizedCaseInsensitiveContains(query) } ?? false
            }
        }
        NavigationStack {
            List {
                ForEach(matches) { occurrence in
                    let canTick = occurrence.behavior == .task && occurrence.reminderID != nil && occurrence.syncState != .failed
                    HStack(spacing: 0) {
                        if canTick {
                            Button {
                                TaskTick.toggle(occurrence)
                                onClose()
                            } label: {
                                Image(systemName: occurrence.completed ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(DS.Palette.task)
                                    .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(occurrence.completed ? "Mark \(occurrence.title) not done" : "Mark \(occurrence.title) done")
                            .accessibilityIdentifier("calendar.day.tick.\(occurrence.id)")
                        }
                        Button {
                            onSelect(occurrence)
                        } label: {
                            HStack(spacing: 12) {
                                if !canTick {
                                    Circle().fill(tint(occurrence)).frame(width: 8, height: 8)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(occurrence.title).foregroundStyle(.primary).lineLimit(2)
                                    if occurrence.hasScheduledTime {
                                        Text(occurrence.start.formatted(.dateTime.hour().minute()))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(canTick ? "Edit reminder" : "")
                        .accessibilityIdentifier("calendar.day.item.\(occurrence.id)")
                    }
                }
            }
            .accessibilityIdentifier(showsOverflow ? "calendar.day.overflow.list" : "calendar.day.items.list")
            .overlay {
                if matches.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .accessibilityIdentifier("calendar.day.noMatches")
                }
            }
            .searchable(text: $query, prompt: "Find an item")
            .navigationTitle(date.formatted(.dateTime.weekday().month().day()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsOverflow {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("All items") { showsOverflow = false }
                            .accessibilityIdentifier("calendar.day.items.showAll")
                    }
                }
                SheetClose(id: "calendar.day.items.done", onClose)
            }
        }
    }
}

private struct MobileDayHeaderStrip: View {
    let columns: [MobileCalendarColumn]
    let dayWidth: CGFloat
    let selectedDay: Date
    let onSelect: (WeekView.DayData) -> Void
    let onShowItems: (MobileCalendarColumn, Bool) -> Void
    @ObservedObject var offset: HeaderScrollOffset
    @State private var position = ScrollPosition()

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(columns, id: \.day.date) { column in
                    let day = column.day
                    let selected = Calendar.current.isDate(day.date, inSameDayAs: selectedDay)
                    let count = column.overflowItems.count
                    let separate = count > 0 && dayWidth >= 88
                    let combined = count > 0 && !separate
                    let dateWidth = separate ? dayWidth - 44 : dayWidth
                    let labelOffset = separate ? min(22, (dateWidth - 26) / 2) : 0
                    let dateID = day.items.isEmpty ? "calendar.day" : "calendar.day.items"
                    HStack(spacing: 0) {
                        Button {
                            onSelect(day)
                            if !day.items.isEmpty { onShowItems(column, combined) }
                        } label: {
                            VStack(spacing: 1) {
                                Text(day.letter.uppercased())
                                    .font(DS.Typeface.small(.semibold, design: .rounded))
                                    .foregroundStyle(day.isToday ? Color.primary : DS.Palette.quietText)
                                Text(day.dayNum)
                                    .font(.system(size: 16, weight: day.isToday ? .bold : .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(day.isToday ? DS.FilledControl.action.foreground : .primary)
                                    .frame(width: 26, height: 24)
                                    .background(day.isToday ? DS.FilledControl.action.background : Color.clear, in: Circle())
                            }
                            .offset(x: labelOffset)
                            .frame(width: dateWidth, height: 44)
                            .overlay(alignment: .trailing) {
                                if combined {
                                    Text("+\(count)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .frame(width: max(0, (dayWidth - 26) / 2 - 4))
                                        .padding(.trailing, 3)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(day.weekday) \(day.dayNum), \(day.items.count) items")
                        .accessibilityValue(combined ? "\(count) more overlapping items" : "")
                        .accessibilityHint(day.items.isEmpty ? "" : combined ? "Shows overlapping items" : "Shows all of the day’s items")
                        .accessibilityIdentifier("\(combined ? "calendar.day.overflow" : dateID).\(Occurrence.dayKey(day.date))")
                        if separate {
                            MobileCalendarOverflowButton(date: day.date, count: count) {
                                onSelect(day)
                                onShowItems(column, true)
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if selected && !day.isToday {
                            Capsule().fill(DS.Palette.accent).frame(width: 18, height: 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Color(uiColor: .separator).opacity(0.35)).frame(width: 0.5)
                            .allowsHitTesting(false)
                    }
                }
            }
            .scrollTargetLayout()
            .offset(x: offset.stretch)
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(true)
        .scrollPosition($position)
        .frame(height: 44)
        .background(Color(uiColor: .systemBackground))
        .onChange(of: offset.x, initial: true) { _, x in
            position.scrollTo(x: x)
        }
    }
}
#endif

#if os(iOS)
extension CalendarMeetingCell {
    @ViewBuilder func view(open: @escaping () -> Void) -> some View {
        let button = Button(action: open) {
            Self.artwork(paint, height: size.height, label: label)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if saving { ProgressView().controlSize(.small).padding(3) }
        }
        .frame(width: size.width, height: size.height)
        .animation(.snappy(duration: 0.18), value: optimisticStart)
        .accessibilitySortPriority(sortPriority)
        .environment(\.blockedDayBase, blocked ? Color(uiColor: .systemBackground) : nil)
        if let clip { clip.view(button) } else { button }
    }

    static func artwork(_ paint: CalendarEventPaint, height: CGFloat, label: String) -> some View {
        CalendarPreparedArtwork(paint: paint, height: height, layout: .mobile)
            .blockedDayBase(cornerRadius: DS.Radius.block)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(paint.selected ? .isSelected : [])
    }
}

struct WeekView: View {
    private let calendarScope = ShellCalendarScope.shared
    @Environment(\.tabBarPlacement) private var tabBarPlacement
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.verticalBarShell) private var verticalBarShell
    @Environment(\.wideShell) private var wideShell
    @ObservedObject private var booking = BookingCenter.shared
    private var occurrences: OccurrenceStore { .shared }
    @EnvironmentObject var routines: RoutineStore
    @Environment(\.alarmStore) private var alarmsRef
    private var alarms: AlarmStore? { alarmsRef.store }
    @Environment(\.weekSmartStore) private var installedSmartStore
    private var smart: SmartScheduleStore {
        guard let store = installedSmartStore.store else {
            preconditionFailure("WeekView requires the installed SmartScheduleStore")
        }
        return store
    }
    private var weather: WeatherStore { .shared }
    @ObservedObject private var signals = CalendarSignals.shared

    var dayMode: Bool = false
    @State private var dayAgenda = PlanDayAgenda()
    @State private var showingDatePicker = false
    @Environment(\.inspectedPlanID) private var inspectedPlanID
    @Environment(\.planEditPreview) private var editPreview
    private var selectedEventID: String? { eventSheet?.googleMeeting.id ?? inspectedPlanID }
    private var activeSlot: CalendarEditSlot? {
        guard let slot = editPreview?.slot, slot.eventID == selectedEventID else { return nil }
        return slot
    }
    @State private var mountedOverdueTasks: [Occurrence]?
    private var overdueTasks: [Occurrence] {
        mountedOverdueTasks ?? occurrences.overdueTasks
    }
    @State private var showsEveryReminder = false
    @ObservedObject private var attention = PlanAttention.shared

    @State private var draggingEventID: String?
    @State private var dragOffsetY: CGFloat = 0
    @State private var dragDayShift: Int = 0
    @State private var pendingRecurringMove: PendingEventMove?
    @State private var moveError: String?
    @State private var moveState = CalendarEventMoveState()
    @State private var showBriefing = false
    @State private var showingAvailability = false
    @State private var days: [DayData] = []

    @State private var editing: Routine?
    @State private var movingOcc: Occurrence?
    @State private var reschedulingTask: Occurrence?
    @State private var editingTask: Occurrence?
    @State private var addingExtraFor: Routine?
    @State private var eventSheet: CalendarEventSheet?
    @State private var inspectingCue: Occurrence?
    @State private var afterCueSheet: (() -> Void)?

    @State private var mountedDays: [DayData]?
    @State private var mountSnapshot = CalendarMountSnapshot<(CalendarInput, [DayData])>()
    private var calendarDays: [DayData] { mountedDays ?? openingDays.1 }
    private var openingDays: (CalendarInput, [DayData]) {
        mountSnapshot.resolve {
            let input = calendarInput(mobileWindowOccurrences())
            return (input, makeMobileDays(input))
        }
    }
    private struct CalendarInput: Equatable {
        var occurrences: [Occurrence]
        var start: Date
        var today: Date
        var calendar: Calendar
    }
    @State private var preparedCalendarInput: CalendarInput?
    @State private var lastAppearanceRefresh: Date?
    @State private var mobileWeekOffset = 0
    @AppStorage("mobileWeekHourHeight") private var mobileStoredHourHeight: Double = 56
    @State private var mobileLiveHourHeight: CGFloat?
    @State private var mobileWeekScrollY = ScrollOffsetBox()
    private static let mobileHourHeights: ClosedRange<CGFloat> = 44...160
    @State private var mobileWeekLoading = CalendarPageLoading()
    @State private var mobileSelectedDay = Date()
    @State private var mobileDraftSelection: MobileGridSelection?
    @State private var newEventRequest: MobileNewEventRequest?
    @State private var failedWriteToResolve: UUID?
    @State private var showingNewTask = false
    @State private var newTaskDue: Date?
    @State private var showingAlarms = false
    @State private var mobileVisibleDayID: Int?
    @State private var mobileVisibleCount = 0
    @State private var mobileGridFocus: CalendarGridFocus?
    @State private var mobileSecondaryZone: TimeZone?
    @State private var mobileDayList: MobileDayListPresentation?
    @State private var mobileDayOverflowCount = 0
    @State private var mobileGridLaneCapacity = 1
    @State private var mobileLaneHistory = CalendarLanePlan.MobileHistory()
    @State private var mobileDayListSelection: Occurrence?
    @AppStorage("mobileDayScrollOffset") private var mobileDayScrollOffset: Double = -1
    @State private var mobileVisibleSmartRevision = 0
    @Environment(\.sectionInFront) private var sectionInFront
    @State private var mobileRebuildOwed = false

    struct DayData: Identifiable, Equatable {
        let id: Int
        let date: Date
        let weekday: String
        let dayNum: String
        let letter: String
        let isToday: Bool
        let items: [Occurrence]
        let committed: Double
        let preparedPlacements: [CalendarLaneAllocator.Placement]

        init(id: Int, date: Date, weekday: String, dayNum: String, letter: String,
             isToday: Bool, items: [Occurrence], committed: Double,
             calendarGrid: Bool = false) {
            self.id = id; self.date = date; self.weekday = weekday; self.dayNum = dayNum
            self.letter = letter; self.isToday = isToday; self.items = items
            self.committed = committed
            let calendar = Calendar.current
            let range = CalendarDayRange(day: date, calendar: calendar)
            preparedPlacements = WeekView.reuseGridLayouts
                ? CalendarLaneAllocator.placements(items.filter {
                    $0.hasScheduledTime && (!calendarGrid ||
                        ($0.sitsAmongTheHours && $0.start < range.end && $0.resolvedEnd > range.start))
                }) : []
        }
        var load: Double { min(1, committed / 16) }
        var free: Int { Int(max(0, 16 - committed).rounded()) }
    }
    private typealias GridPlacement = CalendarLaneAllocator.Placement
    private static let prepareMobileNeighbors: Bool = {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--calendar-reference-neighbors")
        #else
        true
        #endif
    }()
    private static let reuseGridLayouts: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--calendar-cache-layout")
            && !ProcessInfo.processInfo.arguments.contains("--calendar-recompute-layout")
        #else
        false
        #endif
    }()

    var body: some View {

        let _ = RenderStats.note("WeekView")
        let _ = mobileVisibleSmartRevision
        NavigationStack {
            Group {
                mobilePlanner
            }
            .dynamicTypeSize(...DS.Typeface.gridLargest)
            .modifier(PlanAgendaPanel(agenda: $dayAgenda, dayMode: dayMode,
                                      items: calendarDays.first(where: { $0.id == 1 })?.items ?? [],
                                      tint: { sourceCalendarColor($0, colors: smart.calendarColorHex) ?? $0.tint.color },
                                      activate: activateMobileItem))
            .background(Color(uiColor: .systemBackground), ignoresSafeAreaEdges: .all)
            .pageNavigationTitle("Plan")
            .modifier(CalendarMoveDialogsModifier(
                pendingRecurringMove: $pendingRecurringMove,
                moveState: $moveState,
                moveError: $moveError,
                smart: smart,
                occurrences: occurrences
            ))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(bottomBarShell && !verticalBarShell ? .hidden : .automatic, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                if bottomBarShell {
                    mobileTopRow
                        .frame(maxWidth: .infinity)
                        .anchorPreference(key: ShellPageHeaderBounds.self, value: .bounds) { [.plan: $0] }
                }
            }
            .toolbar {
                if wideShell {
                    ReviewToolbarItem(section: .plan)
                    PlanPagingToolbar(days: dayMode ? 1 : 7,
                                      dates: mobileWeekRangeTitle, visibleDays: mobileDayCount,
                                      day: dayMode ? mobileVisibleWeekStart : Date(),
                                      isCurrent: mobileWeekOffset == 0,
                                      step: { moveMobileWeek($0) }, toCurrent: { moveMobileWeekToCurrent() }) {
                        if dayMode { mobileDayOverflowSlot }
                        CalendarRefreshStatus(loading: mobileWeekLoading) { active in
                            if active { ProgressView().controlSize(.mini) }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        PadPlanDetailsButton()
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        MoreMenu(identifier: "mobile.week.more", accessibilityName: "Plan options") {
                            if booking.canShare { BookingShareButton() }
                            planMoreItems
                        }
                        .font(.title3)
                        .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                        .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .sharedBackgroundVisibility(.hidden)
                } else if verticalBarShell {
                    ToolbarItem(placement: .topBarTrailing) {
                        MoreMenu(identifier: "mobile.week.more", accessibilityName: "Plan options") {
                            if booking.canShare { BookingShareButton() }
                            planMoreItems
                        }
                    }
                    SideBarReviewItem(section: .plan)
                } else if !bottomBarShell {
                    ToolbarItem(placement: tabBarPlacement == .topBar ? .topBarLeading : .principal) {
                        PlanModePicker(widest: tabBarPlacement == .topBar ? 120 : 204)
                            .controlSize(.small)
                    }
                    .sharedBackgroundVisibility(.hidden)
                    ReviewToolbarItem(section: .plan)
                    if booking.canShare {
                        ToolbarItem(placement: .automatic) { BookingShareButton() }
                    }
                    ToolbarItem(placement: .automatic) { CalendarSearchButton() }
                    ToolbarItem(placement: .automatic) {
                        MoreMenu(identifier: "mobile.week.more") { planMoreItems }
                    }
                }
            }
            .addMenu(identifier: "mobile.week.newEvent", clearsList: false) {
                Button {
                    newEventRequest = MobileNewEventRequest(
                        start: mobileDefaultNewEventStart(),
                        durationMinutes: 60)
                } label: {
                    Label("Event", systemImage: "calendar.badge.plus")
                }
                .accessibilityIdentifier("mobile.week.add.event")
                Button {
                    newTaskDue = mobileDefaultNewEventStart()
                    showingNewTask = true
                } label: {
                    Label("Reminder", systemImage: "checklist")
                }
                .accessibilityIdentifier("mobile.week.newTask")
                Button { showingAlarms = true } label: {
                    Label("Alarm", systemImage: "alarm")
                }
                .accessibilityIdentifier("mobile.week.add.alarm")
            }
            .onAdd(.event, .reminder, .alarm) { kind in
                switch kind {
                case .event:
                    newEventRequest = MobileNewEventRequest(
                        start: mobileDefaultNewEventStart(),
                        durationMinutes: 60, phrase: PageChrome.shared.takeEventPhrase())
                case .reminder:
                    newTaskDue = mobileDefaultNewEventStart()
                    showingNewTask = true
                default: showingAlarms = true
                }
            }
            .sheet(isPresented: $showBriefing) { MorningBriefingView() }
            .sheet(isPresented: $showingAvailability) { AvailabilitySheet() }
            .onReceive(PlanOpenRequests.shared.$pending) { pending in
                guard let pending else { return }
                Task { @MainActor in
                    guard PlanOpenRequests.shared.take(pending) else { return }
                    await openFromPush(pending)
                }
            }
            .onChange(of: editingTask?.id) { _, _ in
                if let task = editingTask, task.hasScheduledTime {
                    mobileGridFocus = CalendarGridFocus(time: task.start, itemID: task.id)
                }
            }
            .sheet(item: $eventSheet) { eventDetail($0) }
            #if DEBUG
            .task {
                if ProcessInfo.processInfo.arguments.contains("--open-event") {
                    try? await Task.sleep(for: .seconds(1))
                    presentEvent(CalendarEventSheet(googleMeeting: .detailPreview))
                }
            }
            #endif
            .modifier(CalendarSharedSheetsModifier(
                editing: $editing,
                inspectingCue: $inspectingCue,
                addingExtraFor: $addingExtraFor,
                reschedulingTask: $reschedulingTask,
                editingTask: $editingTask,
                afterCueSheet: $afterCueSheet,
                smart: smart,
                occurrences: occurrences,
                routines: routines,
                onMoveCue: { movingOcc = $0 }
            ))
            .sheet(item: $movingOcc) { occ in
                OccurrenceTimeSheet(title: "Move \(occ.title)", initial: occ.start) { newStart in
                    if let key = occ.occurrenceKey { ExceptionStore.shared.reschedule(key, to: newStart) }
                    Task { await occurrences.recompute() }
                }
            }
            .sheet(item: $mobileDayList, onDismiss: activateMobileDayListSelection) { presentation in
                MobileDayListSheet(presentation: presentation, showsOverflow: presentation.startsWithOverflow,
                    tint: { sourceCalendarColor($0, colors: smart.calendarColorHex) ?? $0.tint.color },
                    onSelect: {
                        mobileDayListSelection = $0
                        mobileDayList = nil
                    },
                    onClose: { mobileDayList = nil })
            }
            .sheet(item: $newEventRequest) { request in
                NewCalendarEventSheet(
                    initialStart: request.start,
                    initialDurationMinutes: request.durationMinutes, initialPhrase: request.phrase)
            }
            .modifier(CalendarFailedWriteDialogModifier(
                failedWriteToResolve: $failedWriteToResolve,
                occurrences: occurrences
            ))
            .sheet(isPresented: $showingNewTask, onDismiss: { newTaskDue = nil }) {
                NewTaskSheet(initialDue: newTaskDue)
            }
            .sheet(isPresented: $showingAlarms) { OneOffAlarmSheet().toastHost() }
        }
        .onChange(of: calendarScope.calendarIDs) { _, _ in rebuildMobileCalendar(mobileWindowOccurrences()) }
        .onAppear {
            let _ = RenderStats.note("Calendar.appear")
            rebuildMobileCalendar(mobileWindowOccurrences())
        }
        .task {
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            let cacheBackfillValidation = arguments.contains("--day-cache-backfill-regression")
            let readOnlyCalendarValidation = arguments.contains("--day-real-calendar")
            let isVisualAudit = VisualAuditRoute.matches(arguments)
            guard !isVisualAudit || cacheBackfillValidation || readOnlyCalendarValidation
            else { return }
            #endif
            let refreshOnAppearance = lastAppearanceRefresh.map { Date().timeIntervalSince($0) >= 45 } ?? true
            let windowTask = Task { @MainActor in
                if refreshOnAppearance {
                    await refreshMobileWeek()
                    lastAppearanceRefresh = Date()
                }
            }
            #if DEBUG
            if !readOnlyCalendarValidation && !cacheBackfillValidation {
                await occurrences.recomputeIfStale(reason: "day view")
            }
            #else
            await occurrences.recomputeIfStale(reason: "day view")
            #endif
            await windowTask.value
            rebuildMobileCalendar(mobileWindowOccurrences())
        }
        .task {
            #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            guard !arguments.contains("--ui-audit"),
                  !arguments.contains("--day-real-calendar") else { return }
            #endif
            await weather.refreshIfStale()
        }
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--offscreen-recompute-regression") else { return }
            try? await Task.sleep(for: .seconds(4))
            for round in 0..<20 where !Task.isCancelled {
                occurrences.republishWithOffscreenChange(round: round)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--smart-publish-regression")
            else { return }
            try? await Task.sleep(for: .seconds(1))
            for _ in 0..<120 where !Task.isCancelled {
                smart.objectWillChange.send()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        #endif
        .onReceive(occurrences.$occurrences) { _ in
            DispatchQueue.main.async { rebuildMobileCalendar(mobileWindowOccurrences()) }
        }
        .onReceive(occurrences.$planningWindowRevision.dropFirst()) { _ in
            rebuildMobileCalendar(mobileWindowOccurrences())
        }
        .onReceive(ToastCenter.shared.$hiddenIDs.dropFirst()) { _ in
            DispatchQueue.main.async { rebuildMobileCalendar(mobileWindowOccurrences()) }
        }
        .onReceive(smart.$calendarColorHex.removeDuplicates().dropFirst()) { _ in
            smartChangedWhileMobile()
        }
        .onReceive(smart.$commuteLegs.removeDuplicates().dropFirst()) { _ in
            smartChangedWhileMobile()
        }
        .onReceive(occurrences.$travelBands.dropFirst()) { next in
            guard let shown = mobileWindowRange,
                  next.differs(from: occurrences.travelBands, from: shown.start, to: shown.end) else { return }
            smartChangedWhileMobile()
        }
        .onReceive(smart.$flightLegs.removeDuplicates().dropFirst()) { _ in
            smartChangedWhileMobile()
            DispatchQueue.main.async { updateMobileSecondaryZone() }
        }
        .onChange(of: sectionInFront) { _, inFront in
            guard inFront, mobileRebuildOwed else { return }
            mobileRebuildOwed = false
            mobileVisibleSmartRevision &+= 1
            rebuildMobileCalendar(mobileWindowOccurrences())
        }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.arguments.contains("--slow-occurrence-recompute-regression") {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("day.performance.recomputeCount")
                    .accessibilityValue("\(occurrences.performanceRecomputeCount)")
            }
        }
        #endif
        .onReceive(
            smart.$settings
                .map(\.weekStartWeekday)
                .removeDuplicates()
                .dropFirst()
        ) { _ in
                        rebuildMobileCalendar(mobileWindowOccurrences())
            Task { await refreshMobileWeek() }
        }
    }

    @ViewBuilder private var planMoreItems: some View {
        PlanAgendaToggle(agenda: $dayAgenda)
        if mobileWeekOffset == 0 {
            Button(action: moveMobileWeekToCurrent) { Label("Jump to now", systemImage: "clock") }
                .accessibilityIdentifier("plan.jump.now")
        }
        Button {
            Task { await smart.refreshCalendar(); await occurrences.recompute() }
        } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
        }
        .accessibilityIdentifier("mobile.week.refresh")
        Button { showBriefing = true } label: {
            Label("Morning briefing", systemImage: "sunrise.fill")
        }
        .accessibilityIdentifier("mobile.week.briefing")
        CopyBookingLinkButton()
        Button {
            if DeviceRole.current == .phone { showingAvailability = true }
            else { PageChrome.shared.workspacePanel = .availability }
        } label: {
            Label("Share availability", systemImage: "calendar.badge.checkmark")
        }
        .accessibilityIdentifier("mobile.week.availability")
        SetupMenuItem()
    }

    private var mobileTopRow: some View {
        Group {
            if typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Space.s) {
                        mobilePagingRow
                        mobileTopRowControls(spread: false)
                    }
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        mobilePagingRow
                        HStack(spacing: DS.Space.s) { mobileTopRowControls(spread: true) }
                    }
                }
            } else {
                HStack(spacing: DS.Space.s) {
                    mobilePagingRow
                    mobileTopRowControls(spread: false)
                }
            }
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xs)
    }

    private var mobilePagingRow: some View {
        let days = dayMode ? 1 : 7
        return PlanPagingRow(days: days, step: { moveMobileWeek($0) }) {
            PlanPeriodMenu(dates: mobileWeekRangeTitle, datesPlace: .under, fills: true, visibleDays: mobileDayCount)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func mobileTopRowControls(spread: Bool) -> some View {
        PlanPeriodShortcut(day: dayMode ? mobileVisibleWeekStart : Date(), isCurrent: mobileWeekOffset == 0,
                           glass: true, toCurrent: moveMobileWeekToCurrent)
        if dayMode { mobileDayOverflowSlot }
        if !verticalBarShell {
            if spread { Spacer(minLength: 0) }
            MoreMenu(identifier: "mobile.week.more") {
                if booking.canShare { BookingShareButton() }
                planMoreItems
            }
            .font(.title3)
            .frame(width: 44, height: 44)
            .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    private var mobilePlanner: some View {
        VStack(spacing: 0) {
            PlanPromptCard()
            if dayMode { ReminderTimingOffers().padding(.bottom, DS.Space.xs) }
            if PlanPaging.drawsDateLine(PlanPaging.shell(bottomBar: bottomBarShell, wide: wideShell)) {
                mobileWeekChrome
                Divider()
            }
            mobileCalendarGrid
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(dayMode ? "plan.surface.day" : "plan.surface.week")
    }

    private var mobileWeekChrome: some View {
        CalendarRefreshStatus(loading: mobileWeekLoading) { active in
            DateLine(current: dayMode ? "Today" : "This week", dates: mobileWeekRangeTitle,
                     isCurrent: mobileWeekOffset == 0, loading: active,
                     unit: dayMode ? "day" : "week", titleIdentifier: "mobile.day.title",
                     titleValue: dayMode ? Occurrence.dayKey(mobileVisibleWeekStart) : mobileWeekRangeTitle,
                     step: { moveMobileWeek($0) }, toCurrent: { moveMobileWeekToCurrent() }) {
                if dayMode {
                    mobileDayOverflowButton
                    WeatherChip(day: mobileVisibleWeekStart)
                } else if mobileWeekOffset == 0 {
                    WeatherChip(day: Date())
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
    }

    @ViewBuilder private var mobileCalendarGrid: some View {
        TimelineView(.everyMinute) { timeline in
            mobileWeekCalendarGrid(now: CalendarNowLine.minute(of: timeline.date))
        }
    }

    @ViewBuilder private func mobileAllDayBand(_ day: DayData?) -> some View {
        let events = AllDayEvents.busyFirst((day?.items ?? []).filter(\.sitsInTopRow),
                                            blocks: \.fillsTopRow)
        if !events.isEmpty {
            WrappingLayout(spacing: DS.Space.s, lineSpacing: DS.Space.xs + 2, fitsWidth: true) {
                ForEach(events) { allDayEventChip($0) }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.xs + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemBackground))
            .accessibilityElement(children: .contain)
            Divider()
        }
    }

    private func untimedCueChip(_ occ: Occurrence) -> some View {
        let tint = occ.tint.color
        return Button { inspectingCue = occ } label: {
            CalendarUntimedLabel(occurrence: occ, tint: tint)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let routine = routines.routines.first(where: { $0.id == occ.routineID }) { cueMenu(routine, occ) }
        }
        .accessibilityLabel("\(occ.title), no set time")
        .accessibilityValue(occ.completed ? "Completed" : occ.skipped ? "Skipped" : "Not completed")
        .accessibilityIdentifier("untimed.cue")
    }

    private func allDayEventChip(_ occ: Occurrence) -> some View {
        let tint = sourceCalendarColor(occ, colors: smart.calendarColorHex) ?? DS.Palette.info
        let busy = occ.blocksWholeDay
        return Button {
            if let meeting = occ.meeting { openEvent(meeting) }
        } label: {
            CalendarUntimedLabel(occurrence: occ, tint: tint)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if occ.behavior == .allDay, let meeting = occ.meeting {
                Button { AllDayBlocking.set(meeting, busy: !busy) } label: {
                    Label(busy ? "Don\u{2019}t block this day" : "Block this day",
                          systemImage: busy ? "calendar" : "calendar.badge.clock")
                }
                Button { AllDayHiding.hide(meeting) } label: {
                    Label("Hide in Banana", systemImage: "eye.slash")
                }
            }
        }
        .accessibilityLabel("\(occ.title), \(occ.topRowSpokenTime)")
        .accessibilityValue(CalendarEventAccessibility.state(of: occ))
        .accessibilityIdentifier("allDay.chip")
    }

    private static let reminderLineLimit = 4
    private static let attentionLineLimit = 3

    @ViewBuilder private func mobileRemindersBand(_ day: DayData?) -> some View {
        let untimed = (day?.items ?? [])
            .filter { $0.behavior == .task && !$0.hasScheduledTime }
            .sorted { ($0.overdue ? 0 : 1, $0.title) < ($1.overdue ? 0 : 1, $1.title) }
        let reminders = OutstandingReminders.line(untimed: untimed, overdue: overdueTasks,
                                                  isToday: day?.isToday ?? false, id: \.id, due: Self.due)
        let moments = (day?.items ?? []).filter {
            untimedMomentIsDue($0, routines: routines.routines, signals: signals)
        }
        let attends = (day?.isToday ?? false) && attention.count > 0
        if !reminders.isEmpty || !moments.isEmpty || attends {
            let shown = showsEveryReminder ? reminders : Array(reminders.prefix(Self.reminderLineLimit))
            WrappingLayout(spacing: DS.Space.s, lineSpacing: DS.Space.xs + 2, fitsWidth: true) {
                ForEach(moments) { untimedCueChip($0) }
                ForEach(shown) { reminderChip($0) }
                if attends { PlanAttentionChips(limit: Self.attentionLineLimit, onOpenRoutine: { inspectingCue = $0 }) }
                if reminders.count > Self.reminderLineLimit {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { showsEveryReminder.toggle() }
                    } label: {
                        Text(showsEveryReminder ? "Fewer" : "+\(reminders.count - Self.reminderLineLimit) more")
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.inline)
                    .accessibilityIdentifier("mobile.reminders.more")
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, DS.Space.xs + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemBackground))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mobile.plan.todo")
            Divider()
        }
    }

    @ViewBuilder private func mobileUntimedRow(_ day: DayData?) -> some View {
        let events = dayMode ? AllDayEvents.busyFirst((day?.items ?? []).filter(\.sitsInTopRow),
                                                      blocks: \.fillsTopRow) : []
        let untimed = (day?.items ?? [])
            .filter { $0.behavior == .task && !$0.hasScheduledTime }
            .sorted { ($0.overdue ? 0 : 1, $0.title) < ($1.overdue ? 0 : 1, $1.title) }
        let reminders = OutstandingReminders.line(untimed: untimed, overdue: overdueTasks,
                                                  isToday: day?.isToday ?? false, id: \.id, due: Self.due)
        let moments = (day?.items ?? []).filter {
            untimedMomentIsDue($0, routines: routines.routines, signals: signals)
        }
        let attends = (day?.isToday ?? false) && attention.count > 0
        if !events.isEmpty || !reminders.isEmpty || !moments.isEmpty || attends {
            ScrollView(.horizontal) {
                HStack(spacing: DS.Space.s) {
                    ForEach(events) { allDayEventChip($0) }
                    ForEach(moments) { untimedCueChip($0) }
                    ForEach(reminders) { reminderChip($0) }
                    if attends { PlanAttentionChips(onOpenRoutine: { inspectingCue = $0 }) }
                }
                .padding(.horizontal, DS.Space.m)
                .padding(.vertical, DS.Space.xs + 2)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SideBarEdgeClip())
            .background(Color(uiColor: .systemBackground))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mobile.plan.todo")
            Divider()
        }
    }

    private var remindersLineIsTodays: Bool {
        dayMode ? (calendarDays.first(where: { $0.id == 1 })?.isToday ?? false)
                : Calendar.current.isDateInToday(mobileSelectedDay)
    }

    private func drawnAmongTheHours(_ occurrence: Occurrence, on day: DayData) -> Bool {
        occurrence.sitsAmongTheHours
            && !OutstandingReminders.leavesTheGrid(overdueReminder: occurrence.isOverdueReminder,
                                                   onToday: day.isToday,
                                                   lineIsTodays: remindersLineIsTodays)
    }

    private static func due(_ reminder: Occurrence) -> Date {
        reminder.schedule.constraints?.deadline ?? reminder.start
    }

    private func reminderChip(_ reminder: Occurrence) -> some View {
        let overdue = reminder.overdue && !reminder.completed
        #if BANANA_MODULE_FOOD
        let dueDose = overdue && ReminderToTaken.readsAsTaken(reminder.title)
        #else
        let dueDose = false
        #endif
        return HStack(spacing: 0) {
            Button {
                TaskTick.toggle(reminder)
            } label: {
                Image(systemName: reminder.completed ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(DS.Palette.task)
                    .padding(.leading, 10).padding(.trailing, 5).padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(reminder.completed ? "Mark \(reminder.title) not done" : "Mark \(reminder.title) done")
            .accessibilityValue(overdue ? "Overdue" : "")
            .accessibilityIdentifier("mobile.reminder.\(reminder.reminderID ?? reminder.id)")
            Button {
                editingTask = reminder
            } label: {
                HStack(spacing: 5) {
                    Text(reminder.title)
                        .font(.footnote)
                        .lineLimit(1)
                        .strikethrough(reminder.completed, color: .secondary)
                    if overdue {
                        Text(OutstandingReminders.since(Self.due(reminder)))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(dueDose ? DS.Palette.warning : DS.Palette.danger)
                    } else if let waiting = reminder.waitingFor, !reminder.completed {
                        Text(waiting).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    } else if let missed = reminder.missed, !reminder.completed {
                        Text(missed.text).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.trailing, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(reminder.title)")
            .accessibilityIdentifier("mobile.reminder.open.\(reminder.reminderID ?? reminder.id)")
        }
        .background(Color(uiColor: .systemBackground), in: Capsule())
        .overlay { Capsule().strokeBorder(Color(uiColor: .separator), lineWidth: 0.5) }
        .contextMenu { taskMenu(reminder) }
    }

    private func mobileWeekCalendarGrid(now: Date) -> some View {
        GeometryReader { geometry in
            let timeWidth = mobileGutterWidth
            let visibleDays = PlanPaging.visibleDays(in: Double(geometry.size.width), dayMode: dayMode)
            let measured = geometry.size.width > 100 ? geometry.size.width : (ShellChrome.keyWindow?.bounds.width ?? geometry.size.width)
            let dayWidth = dayMode
                ? max(64, measured - timeWidth)
                : max(64, (geometry.size.width - timeWidth) / CGFloat(visibleDays))
            let startHour = 0
            let endHour = 24
            let hourHeight: CGFloat = mobileLiveHourHeight
                ?? min(Self.mobileHourHeights.upperBound, max(Self.mobileHourHeights.lowerBound, mobileStoredHourHeight))
            let gridHeight = CGFloat(endHour - startHour) * hourHeight
            let capacity = CalendarLanePlan.visibleMobileLanes(width: dayWidth,
                minimumTileWidth: DS.Typeface.Size.scaled(CalendarLanePlan.mobileTileWidth, typeSize))
            let columns = mobileGridColumns(capacity: capacity, hourHeight: hourHeight, visibleDays: visibleDays)
            let listItems = mobileDayList.flatMap { request in
                columns.first { $0.day.date == request.id }.map {
                    MobileDayListPresentation.Items(all: $0.day.items, overflow: $0.overflowItems)
                }
            }

            VStack(spacing: 0) {
                if !dayMode {
                HStack(spacing: 0) {
                    Color(uiColor: .systemBackground).frame(width: timeWidth, height: 44)
                        .overlay(alignment: .bottomTrailing) {
                            if let zone = mobileSecondaryZone {
                                TripZoneNames(secondary: zone, date: calendarDays.first?.date ?? Date())
                                    .padding(.trailing, 5).padding(.bottom, 3)
                            }
                        }
                        MobileDayHeaderStrip(
                            columns: columns,
                            dayWidth: dayWidth,
                            selectedDay: mobileSelectedDay,
                            onSelect: { day in
                                mobileSelectedDay = day.date
                                mobileVisibleDayID = min(max(0, day.id), max(0, calendarDays.count - visibleDays))
                            },
                            onShowItems: openMobileDayList,
                            offset: headerOffset
                        )
                        .modifier(SideBarEdgeClip())
                }
                Divider()
                if calendarDays.contains(where: { $0.items.contains(where: \.sitsInTopRow) }) {
                    HStack(spacing: 0) {
                        Color(uiColor: .systemBackground).frame(width: timeWidth)
                        MobileAllDayStrip(
                            days: calendarDays,
                            dayWidth: dayWidth,
                            offset: headerOffset,
                            tint: { $0.isUntimedCue ? $0.tint.color : sourceCalendarColor($0, colors: smart.calendarColorHex) ?? DS.Palette.info },
                            onOpen: { occurrence in
                                if occurrence.isUntimedCue { inspectingCue = occurrence }
                                else if let meeting = occurrence.meeting { openEvent(meeting) }
                            },
                            onBlock: { occurrence, busy in
                                if let meeting = occurrence.meeting { AllDayBlocking.set(meeting, busy: busy) }
                            })
                            .modifier(SideBarEdgeClip())
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Divider()
                }
                }
                let bandDay = dayMode
                    ? calendarDays.first(where: { $0.id == 1 })
                    : calendarDays.first(where: { Calendar.current.isDate($0.date, inSameDayAs: mobileSelectedDay) })
                if bottomBarShell {
                    mobileUntimedRow(bandDay)
                } else {
                    if dayMode { mobileAllDayBand(bandDay) }
                    mobileRemindersBand(bandDay)
                }
                if dayMode, let currentDay = calendarDays.first(where: { $0.id == 1 }) {
                    mobileNativeCalendarViewport(now: now, columns: columns, timeWidth: timeWidth, dayWidth: dayWidth,
                        hourHeight: hourHeight, gridHeight: gridHeight, visibleDays: 1,
                        viewportWidth: geometry.size.width)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let zone = mobileSecondaryZone {
                            TripZoneNames(secondary: zone, date: currentDay.date)
                                .frame(width: timeWidth - 5, alignment: .trailing)
                                .padding(.vertical, 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(uiColor: .systemBackground))
                        }
                    }
                } else {
                    mobileNativeCalendarViewport(now: now, columns: columns, timeWidth: timeWidth, dayWidth: dayWidth,
                        hourHeight: hourHeight, gridHeight: gridHeight, visibleDays: visibleDays,
                        viewportWidth: measured)
                }
            }
            .onChange(of: dayMode ? columns.first { $0.day.id == 1 }?.overflowItems.count ?? 0 : 0, initial: true) { _, count in
                if mobileDayOverflowCount != count { mobileDayOverflowCount = count }
            }
            .preference(key: PlanGutterWidth.self, value: timeWidth)
            .onChange(of: visibleDays, initial: true) { _, count in
                if !dayMode { mobileVisibleDayID = visibleColumn(days: count, reveal: true) }
                mobileVisibleCount = count
            }
            .onChange(of: capacity, initial: true) { _, value in
                if mobileGridLaneCapacity != value { mobileGridLaneCapacity = value }
            }
            .onChange(of: listItems) { _, value in
                guard let request = mobileDayList else { return }
                let current = value ?? MobileDayListPresentation.Items(all: [], overflow: [])
                if request.items != current { request.items = current }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mobile.week.timeGrid")
    }

    @State private var headerOffset = HeaderScrollOffset()

    @Environment(\.dynamicTypeSize) private var typeSize
    private var mobileGutterWidth: CGFloat {
        DS.Typeface.Size.scaled(mobileSecondaryZone == nil ? 52 : 64, typeSize)
    }

    private func mobileTimeGutter(
        width: CGFloat, hourHeight: CGFloat, day: Date, now: Date, nowY: CGFloat?
    ) -> some View {
        let gridHeight = 24 * hourHeight
        let line = DS.Typeface.Size.scaled(15, typeSize)
        let height = line + 3
        let labelTop = nowY.map { max(0, min(gridHeight - height, $0 - height / 2)) }
        return ZStack(alignment: .topTrailing) {
            ForEach(0..<24, id: \.self) { hour in
                let y = max(0, CGFloat(hour) * hourHeight - line / 2)
                let bottom = y + (mobileSecondaryZone == nil ? line : min(2 * line, hourHeight))
                if labelTop.map({ $0 >= bottom || $0 + height <= y }) ?? true {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(mobileHourLabel(hour, on: day))
                        if let other = mobileSecondaryZone {
                            Text(TripTimeZone.label(forHour: hour, on: day, primary: .current, zone: other))
                                .foregroundStyle(DS.Palette.quietText)
                                .accessibilityIdentifier("plan.tripZoneHour")
                        }
                    }
                    .font(DS.Typeface.small(design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(mobileSecondaryZone == nil ? DS.Palette.quietText : Color.primary)
                    .offset(y: y)
                }
            }
            if let labelTop {
                Text(TimeRangeText.clockOnly(now))
                    .font(DS.Typeface.gutter.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .padding(.horizontal, DS.Space.xs)
                    .frame(height: height)
                    .background(DS.Palette.danger, in: Capsule())
                    .offset(y: labelTop)
                    .accessibilityLabel("Now, \(TimeRangeText.time(now))")
                    .accessibilityIdentifier("plan.currentTime")
            }
        }
        .padding(.trailing, DS.Space.xs)
        .frame(width: width, height: gridHeight, alignment: .topTrailing)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color(uiColor: .separator).opacity(0.35)).frame(width: 0.5)
        }
    }

    private func activateMobileDayListSelection() {
        guard let occurrence = mobileDayListSelection else { return }
        mobileDayListSelection = nil
        activateMobileItem(occurrence)
    }

    private func activateMobileItem(_ occurrence: Occurrence) {
        if occurrence.syncState == .failed, let ticket = occurrence.pendingWriteID {
            failedWriteToResolve = ticket
            return
        }
        switch occurrence.behavior {
        case .event, .allDay:
            if let meeting = occurrence.meeting { openEvent(meeting) }
        case .cue:
            inspectingCue = occurrence
        case .task:
            if occurrence.reminderID != nil { editingTask = occurrence }
        case .alarm, .block:
            break
        }
    }

    private var mobileDayOverflowSlot: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(width: 44, height: 44)
            .overlay { mobileDayOverflowButton }
    }

    @ViewBuilder private var mobileDayOverflowButton: some View {
        if dayMode, mobileDayOverflowCount > 0, let day = calendarDays.first(where: { $0.id == 1 }) {
            MobileCalendarOverflowButton(date: day.date, count: mobileDayOverflowCount) {
                let column = mobileGridColumn(for: day, capacity: mobileGridLaneCapacity, hourHeight: mobileStoredHourHeight)
                openMobileDayList(column, overflow: true)
            }
        }
    }

    private func openMobileDayList(_ column: MobileCalendarColumn, overflow: Bool) {
        mobileDayListSelection = nil
        mobileDayList = MobileDayListPresentation(day: column.day, overflow: column.overflowItems, showsOverflow: overflow)
    }

    private var mobileDayCount: Int {
        if mobileVisibleCount > 0 { return mobileVisibleCount }
        return PlanPaging.visibleDays(in: Double(ShellChrome.keyWindow?.bounds.width ?? 0), dayMode: dayMode)
    }

    private func visibleColumn(days: Int, reveal: Bool) -> Int {
        let calendar = Calendar.app
        let selected = calendar.dateComponents([.day], from: mobileVisibleWeekStart,
                                               to: calendar.startOfDay(for: mobileSelectedDay)).day ?? 0
        return PlanPaging.visibleStart(first: mobileVisibleDayID, selected: selected,
                                       days: days, revealingSelection: reveal)
    }

    private func mobileGridColumns(capacity: Int, hourHeight: CGFloat, visibleDays: Int) -> [MobileCalendarColumn] {
        let days = calendarDays
        mobileLaneHistory.retain(days: days.map(\.date))
        let first = dayMode ? 1 : visibleColumn(days: visibleDays, reveal: visibleDays != mobileVisibleCount)
        let proposal = CalendarGridProposal(slot: activeSlot, days: days, date: \.date, items: \.items,
                                            visible: first..<(first + visibleDays))
        return days.map { day in
            guard let adjusted = proposal?.items(day.items, on: day.date) else {
                return mobileGridColumn(for: day, capacity: capacity, hourHeight: hourHeight)
            }
            let proposed = DayData(id: day.id, date: day.date, weekday: day.weekday, dayNum: day.dayNum,
                                   letter: day.letter, isToday: day.isToday, items: adjusted,
                                   committed: day.committed, calendarGrid: true)
            return mobileGridColumn(for: proposed, capacity: capacity, hourHeight: hourHeight, previewing: true)
        }
    }

    private func mobileGridColumn(for day: DayData, capacity: Int, hourHeight: CGFloat,
                                  previewing: Bool = false) -> MobileCalendarColumn {
        let clock = CalendarDayClockGeometry(day: day.date, calendar: .current, startHour: 0, hourHeight: hourHeight)
        let all = mobileDayPlacements(day, clock: clock, endHour: 24)
        let conflicts = calendarConflicts(all)
        let inputs = all.map(\.laneInput)
        let selected = selectedEventID.flatMap { id in
            all.firstIndex { $0.occurrence.meeting?.id == id }
        }
        let base = previewing ? CalendarLanePlan.slots(inputs, capacity: capacity)
            : mobileLaneHistory.slots(for: inputs, on: day.date, capacity: capacity)
        let slots = CalendarLanePlan.revealing(selected, in: inputs, slots: base, capacity: capacity)
        var visible: [GridPlacement] = [], overflow: [Occurrence] = []
        for (item, slot) in zip(all, slots) {
            if let slot {
                visible.append(GridPlacement(occurrence: item.occurrence, lane: slot.lane, laneCount: slot.count, laneSpan: slot.span,
                                             conflict: conflicts.contains(item.id)))
            } else { overflow.append(item.occurrence) }
        }
        return MobileCalendarColumn(day: day, clock: clock, placements: visible, overflowItems: overflow)
    }

    private func mobileNativeCalendarViewport(
        now: Date, columns: [MobileCalendarColumn], timeWidth: CGFloat, dayWidth: CGFloat, hourHeight: CGFloat,
        gridHeight: CGFloat, visibleDays: Int, viewportWidth: CGFloat
    ) -> some View {
        #if DEBUG && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
        if StationaryCalendarProbe.tracksUpdates {
            StationaryCalendarProbe.overflowItem = { day, id in
                guard let column = columns.first(where: { Occurrence.dayKey($0.day.date) == day }),
                      let item = column.overflowItems.first(where: { $0.id == id }) else { return nil }
                return (item.start, column.overflowItems.count)
            }
        }
        #endif
        let days = calendarDays
        let calendar = Calendar.current
        let first = dayMode ? 1 : visibleColumn(days: visibleDays, reveal: visibleDays != mobileVisibleCount)
        let visible = columns.dropFirst(first).prefix(visibleDays)
        let today = visible.first { calendar.isDate($0.day.date, inSameDayAs: now) }
        let gutterDay = today?.day.date ?? visible.first?.day.date ?? mobileVisibleWeekStart
        var contentHeight = gridHeight
        var titleToReveal: CalendarTitleFrame?
        let proposed = activeSlot.flatMap { slot in
            visible.contains { calendar.isDate($0.day.date, inSameDayAs: slot.start) } ? editPreview?.focus : nil
        }
        let focus = proposed ?? mobileGridFocus
        let items = columns.enumerated().flatMap { index, column in
            let day = column.day
            let dayKey = Occurrence.dayKey(day.date)
            return mobileNativeDayItems(day, now: now, placements: column.placements, clock: column.clock,
                                 width: dayWidth, gutter: timeWidth + CGFloat(index) * dayWidth, endHour: 24)
                .compactMap { item -> CalendarViewportItem? in
                    let extent = CalendarTitleFrame.extent(grid: gridHeight, frame: item.frame,
                        protectsTitle: item.focusID != nil && !item.retainsActiveGesture)
                    contentHeight = max(contentHeight, extent)
                    guard let clipped = item.clipped(to: CGRect(x: timeWidth + CGFloat(index) * dayWidth,
                                                                 y: 0, width: dayWidth, height: extent)) else { return nil }
                    if let focus, let id = focus.itemID, item.focusID == id,
                       calendar.isDate(focus.time, inSameDayAs: day.date), !dayMode || day.id == 1 {
                        titleToReveal = CalendarTitleFrame(request: focus.id, top: clipped.frame.minY, height: clipped.frame.height)
                    }
                    return clipped.namespaced(dayKey)
                }
        }
        if titleToReveal == nil, let focus,
           let column = columns.first(where: { (!dayMode || $0.day.id == 1) && calendar.isDate($0.day.date, inSameDayAs: focus.time) }) {
            titleToReveal = CalendarTitleFrame(request: focus.id, top: column.clock.y(focus.time), height: 24)
        }
        func dayAt(_ point: CGPoint) -> DayData? {
            guard point.y < gridHeight else { return nil }
            let index = Int(floor((point.x - timeWidth) / dayWidth))
            return days.indices.contains(index) ? days[index] : nil
        }
        let savedOffset: CGFloat? = dayMode
            ? (mobileDayScrollOffset >= 0 ? CGFloat(mobileDayScrollOffset) : nil)
            : (mobileWeekScrollY.y > 0 ? mobileWeekScrollY.y : nil)
        let openingOffset = max(0, (CGFloat(GridOpeningHour.current) - (dayMode ? 1.5 : 1)) * hourHeight)
        return DirectionalDayScrollView(
            resetToken: Occurrence.dayKey(mobileVisibleWeekStart), contentHeight: contentHeight,
            initialOffset: savedOffset ?? openingOffset,
            onHorizontalSwipe: { moveMobileWeek($0 ? 1 : -1, landingAtEdge: true) }, canBeginSwipe: { draggingEventID == nil },
            onVerticalOffset: { offset in
                if dayMode {
                    if mobileDayScrollOffset != Double(offset) { mobileDayScrollOffset = Double(offset) }
                } else { mobileWeekScrollY.y = offset }
            },
            canBeginCreate: { point in
                guard let day = dayAt(point) else { return false }
                let date = mobileGridDate(on: day.date, y: point.y, startHour: 0, hourHeight: hourHeight)
                return !day.items.contains { item in
                    let timed = dayMode ? drawnAmongTheHours(item, on: day) : item.sitsAmongTheHours
                    return timed && item.start <= date && item.resolvedEnd > date
                }
            },
            onCreateChanged: { start, current in
                guard let day = dayAt(start) else { return }
                updateMobileSelection(on: day.date, startY: start.y, currentY: current.y,
                                      startHour: 0, hourHeight: hourHeight)
            },
            onCreateEnded: { start, current in
                guard let day = dayAt(start) else { return }
                updateMobileSelection(on: day.date, startY: start.y, currentY: current.y,
                                      startHour: 0, hourHeight: hourHeight)
                finishMobileSelection(on: day.date)
            },
            onCreateCancelled: { mobileDraftSelection = nil },
            hourHeight: hourHeight, hourHeightRange: Self.mobileHourHeights,
            onZoomChanged: { mobileLiveHourHeight = $0 },
            onZoomEnded: { mobileStoredHourHeight = Double($0); mobileLiveHourHeight = nil },
            nativeItems: items,
            titleToReveal: titleToReveal,
            editCover: activeSlot?.coverHeight ?? 0,
            week: CalendarColumnScrollConfiguration(
                pagesBetweenDays: dayMode, contentWidth: timeWidth + CGFloat(days.count) * dayWidth,
                columnWidth: dayWidth,
                selectedColumn: first,
                gutterWidth: timeWidth,
                gutter: AnyView(mobileTimeGutter(width: timeWidth, hourHeight: hourHeight, day: gutterDay,
                                                 now: now, nowY: today?.clock.y(now))),
                centerDay: mobileVisibleWeekStart, selectDay: { showMobileDay($0) },
                onHorizontalOffset: { x in
                    guard !dayMode else { return }
                    let maximum = max(0, timeWidth + CGFloat(days.count) * dayWidth - viewportWidth)
                    headerOffset.set(x: min(maximum, max(0, x)), stretch: min(maximum, max(0, x)) - x)
                },
                onColumnSettled: { [center = mobileVisibleWeekStart] index in
                    if dayMode {
                        if index != 1, let date = calendar.date(byAdding: .day, value: index - 1, to: center) { showMobileDay(date) }
                    } else if mobileVisibleDayID != index { mobileVisibleDayID = index }
                }),
            preservesActiveGesture: draggingEventID != nil,
            content: HStack(alignment: .top, spacing: 0) {
                Color.clear.frame(width: timeWidth)
                ForEach(columns, id: \.day.date) { column in
                    mobileDayColumn(column.day, now: now, width: dayWidth, startHour: 0, endHour: 24,
                                    hourHeight: hourHeight, nativePlacements: column.placements)
                }
            }.frame(width: timeWidth + CGFloat(days.count) * dayWidth, height: gridHeight, alignment: .topLeading)
        )
        .frame(maxWidth: .infinity, minHeight: 1, maxHeight: .infinity, alignment: .leading)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private struct MobileEventLayout {
        struct Band {
            let frame: CGRect
            let minutes: Int
            let detail: TravelLegDetail?
            let isReturn: Bool

            @MainActor var view: TravelBand {
                TravelBand(minutes: minutes, height: frame.height, detail: detail, isReturn: isReturn)
            }
        }

        let event: CGRect
        let outbound: Band?
        let returning: Band?
        let homeArrival: CalendarHomeArrival?
        let isDragging: Bool
    }

    private func mobileEventLayout(
        _ placement: GridPlacement, among placements: [GridPlacement],
        neighbors: [String: CalendarMobileNeighbors.Result]?, width: CGFloat,
        clock: CalendarDayClockGeometry, visibleStart: Date, visibleEnd: Date, endHour: Int, now: Date
    ) -> MobileEventLayout {
        let occurrence = placement.occurrence
        let geometry = neighbors?[occurrence.id] ?? CalendarMobileNeighbors.Result(
            visualEnd: mobileVisualEnd(for: placement, among: placements),
            nextTop: mobileTopOfNextBlock(below: placement, among: placements, width: width,
                                          visibleStart: visibleStart, clock: clock))
        let outbound = outboundBand(for: occurrence)
        let travelTop = outbound.map {
            mobileTravelBandTop(placement, among: placements, clock: clock,
                                preferred: clock.y(max($0.leaveBy, visibleStart)), neighbors: neighbors)
        }
        let returning = returnLeg(forGrid: occurrence).flatMap { ($0.end ?? $0.start) > now ? $0 : nil }
        let isDragging = draggingEventID == occurrence.id
        let frames = CalendarMobileFrames(
            span: mobileLaneSpan(placement, width: width), start: moveState.displayStart(occurrence),
            visualEnd: geometry.visualEnd, nextTop: geometry.nextTop, outboundTop: travelTop,
            returnLeg: returning.map { (start: $0.start, end: $0.end ?? $0.start) },
            clock: clock, visibleStart: visibleStart, visibleEnd: visibleEnd,
            height: CGFloat(endHour - clock.startHour) * clock.hourHeight,
            drag: isDragging ? CGSize(width: CGFloat(dragDayShift) * width, height: dragOffsetY) : .zero)
        let departure = outbound.flatMap { leg in
            frames.outbound.map { MobileEventLayout.Band(frame: $0, minutes: leg.minutes, detail: leg.detail, isReturn: false) }
        }
        let arrival = returning.flatMap { leg in
            frames.returning.map {
                MobileEventLayout.Band(frame: $0, minutes: Int((leg.end ?? leg.start).timeIntervalSince(leg.start) / 60),
                                       detail: leg.travel, isReturn: true)
            }
        }
        let homeArrival = returning.flatMap { leg in
            CalendarHomeArrival(eventStart: moveState.displayStart(occurrence), departure: leg.start, arrival: leg.end, now: now)
        }
        return MobileEventLayout(event: frames.event, outbound: departure, returning: arrival, homeArrival: homeArrival, isDragging: isDragging)
    }

    private func mobileDayColumn(
        _ day: DayData, now: Date,
        width: CGFloat,
        startHour: Int,
        endHour: Int,
        hourHeight: CGFloat,
        nativePlacements: [GridPlacement]? = nil
    ) -> some View {
        let includesEvents = nativePlacements == nil
        let calendar = Calendar.current
        let clock = CalendarDayClockGeometry(day: day.date, calendar: calendar,
                                             startHour: startHour, hourHeight: hourHeight)
        let visibleStart = clock.boundary(startHour)
        let visibleEnd = clock.boundary(endHour)
        let placements = nativePlacements ?? mobileDayPlacements(day, clock: clock, endHour: endHour)
        let neighbors = includesEvents && Self.prepareMobileNeighbors
            ? mobileNeighborPlan(placements, width: width, visibleStart: visibleStart, clock: clock) : nil
        let blockedBy = day.items.first(where: \.blocksWholeDay)
        return ZStack(alignment: .topLeading) {
            (day.isToday && !dayMode ? DS.Palette.todayWash : Color(uiColor: .systemBackground))
                .overlay {
                    if let blockedBy {
                        BlockedDayFill(color: sourceCalendarColor(blockedBy, colors: smart.calendarColorHex) ?? DS.Palette.info)
                    }
                }
                .contentShape(Rectangle())
            ForEach(startHour...endHour, id: \.self) { hour in
                Rectangle()
                    .fill(Color(uiColor: .separator).opacity(0.85))
                    .frame(height: 0.5)
                    .offset(y: CGFloat(hour - startHour) * hourHeight)
                    .allowsHitTesting(false)
            }
            ForEach(startHour..<endHour, id: \.self) { hour in
                Rectangle()
                    .fill(Color(uiColor: .separator).opacity(0.35))
                    .frame(height: 0.5)
                    .offset(y: (CGFloat(hour - startHour) + 0.5) * hourHeight)
                    .allowsHitTesting(false)
            }
            if let selection = mobileDraftSelection,
               calendar.isDate(selection.day, inSameDayAs: day.date) {
                let start = clock.y(selection.start)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(DS.Palette.accent.opacity(0.24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(DS.Palette.accent, lineWidth: 1.5)
                    }
                    .overlay(alignment: .topLeading) {
                        Text(selection.rangeLabel)
                            .font(DS.Typeface.small(.semibold, design: .rounded))
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 4).padding(.top, 2)
                    }
                    .frame(
                        width: max(24, width - 6),
                        height: max(18, CGFloat(selection.durationMinutes) / 60 * hourHeight)
                    )
                    .offset(x: 3, y: max(0, start))
                    .allowsHitTesting(false)
            }
            ForEach(includesEvents ? placements : []) { placement in
                let occurrence = placement.occurrence
                let layout = mobileEventLayout(placement, among: placements, neighbors: neighbors, width: width,
                                               clock: clock, visibleStart: visibleStart, visibleEnd: visibleEnd, endHour: endHour, now: now)
                let laneWidth = layout.event.width
                let blockHeight = layout.event.height
                let isDragging = layout.isDragging
                if let band = layout.outbound {
                    band.view.frame(width: band.frame.width, height: band.frame.height)
                        .offset(x: band.frame.minX, y: band.frame.minY)
                }
                if let band = layout.returning {
                    band.view.frame(width: band.frame.width, height: band.frame.height)
                        .offset(x: band.frame.minX, y: band.frame.minY)
                }
                gridBlock(occurrence, layout: layout, conflict: placement.conflict)
                    .overlay(alignment: .topTrailing) {
                        if let sync = occurrence.syncState {
                            EventSyncBadge(state: sync)
                        } else if moveState.isSaving(occurrence.id) {
                            ProgressView().controlSize(.small).padding(3)
                        }
                    }
                    .frame(width: laneWidth, height: blockHeight)
                    .opacity(isDragging ? 0.75 : 1)
                    .shadow(color: .black.opacity(isDragging ? 0.25 : 0), radius: isDragging ? 6 : 0, y: 3)
                    .zIndex(isDragging ? 1 : 0)
                    .offset(x: layout.event.minX, y: layout.event.minY)
                    .onTapGesture {
                        guard GridZoom.gate.allowsTap(), occurrence.syncState == .failed,
                              let ticket = occurrence.pendingWriteID else { return }
                        failedWriteToResolve = ticket
                    }
                    .animation(.snappy(duration: 0.18), value: moveState.optimisticStart[occurrence.id])
                    .accessibilitySortPriority(-occurrence.start.timeIntervalSince(day.date))
                    .gesture(mobileMoveGesture(for: occurrence, on: day.date,
                                               columnWidth: width, hourHeight: hourHeight))
            }

            if day.isToday && includesEvents {
                let y = clock.y(now)
                CalendarTimeRule(segments: [0..<width], isToday: true)
                    .frame(height: 6)
                    .offset(y: y - 3)
                    .zIndex(10)
            }
        }
        .environment(\.blockedDayBase, blockedBy == nil ? nil : Color(uiColor: .systemBackground))
        .frame(width: width, height: CGFloat(endHour - startHour) * hourHeight, alignment: .topLeading)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color(uiColor: .separator).opacity(0.75)).frame(width: 0.5)
        }
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mobile.day.surface.\(day.id)")
        .accessibilityValue(
            "\(Occurrence.dayKey(day.date))|\(placements.map(\.occurrence.id).joined(separator: ","))"
        )
    }

    private func mobileDayPlacements(_ day: DayData, clock: CalendarDayClockGeometry, endHour: Int) -> [GridPlacement] {
        let visibleStart = clock.boundary(clock.startHour)
        let visibleEnd = clock.boundary(endHour)
        let timed = day.items.filter {
            drawnAmongTheHours($0, on: day) && $0.start < visibleEnd && $0.resolvedEnd > visibleStart
        }
        if Self.reuseGridLayouts, clock.startHour == 0, endHour == 24, day.preparedPlacements.count == timed.count {
            return day.preparedPlacements
        }
        return gridPlacements(timed)
    }

    private func mobileNativeDayItems(
        _ day: DayData, now: Date, placements: [GridPlacement], clock: CalendarDayClockGeometry,
        width: CGFloat, gutter: CGFloat, endHour: Int
    ) -> [CalendarViewportItem] {
        let startHour = clock.startHour
        let hourHeight = clock.hourHeight
        let visibleStart = clock.boundary(startHour)
        let visibleEnd = clock.boundary(endHour)
        let blockedBy = day.items.first(where: \.blocksWholeDay)
        let neighbors = Self.prepareMobileNeighbors
            ? mobileNeighborPlan(placements, width: width, visibleStart: visibleStart, clock: clock) : nil
        var items: [CalendarViewportItem] = []
        items.reserveCapacity(placements.count)
        for placement in placements {
                let occurrence = placement.occurrence
                let layout = mobileEventLayout(placement, among: placements, neighbors: neighbors, width: width,
                                               clock: clock, visibleStart: visibleStart, visibleEnd: visibleEnd, endHour: endHour, now: now)
                let laneWidth = layout.event.width
                let blockHeight = layout.event.height
                let isDragging = layout.isDragging
                if let band = layout.outbound {
                    items.append(CalendarViewportItem(id: occurrence.id + ":outbound",
                        frame: band.frame.offsetBy(dx: gutter, dy: 0)) { AnyView(band.view) })
                }
                if let band = layout.returning {
                    items.append(CalendarViewportItem(id: occurrence.id + ":return",
                        frame: band.frame.offsetBy(dx: gutter, dy: 0)) { AnyView(band.view) })
                }
                let confirmedMeeting = CalendarDayCollectionView.nativeMovementEnabled && !isDragging
                    && occurrence.behavior == .event && occurrence.syncState == nil && occurrence.pendingWriteID == nil
                    ? occurrence.meeting : nil
                items.append(CalendarViewportItem(id: occurrence.id,
                    frame: layout.event.offsetBy(dx: gutter, dy: 0),
                    focusID: occurrence.meeting?.id ?? occurrence.id,
                    zIndex: isDragging ? 1 : 0, retainsActiveGesture: isDragging,
                    move: occurrence.behavior == .event && occurrence.meeting != nil && occurrence.pendingWriteID == nil
                        ? CalendarViewportMove(id: occurrence.id, columnWidth: width,
                            changed: { mobileMoveChanged(occurrence, translation: $0, columnWidth: width) },
                            ended: { translation in
                                if CalendarDayCollectionView.localMovementFeedbackEnabled {
                                    return mobileCommitMove(occurrence, on: day.date, translation: translation,
                                                            columnWidth: width, hourHeight: hourHeight)
                                }
                                return mobileMoveEnded(occurrence, on: day.date, translation: translation,
                                                       columnWidth: width, hourHeight: hourHeight)
                            },
                            cancelled: {
                                if !CalendarDayCollectionView.localMovementFeedbackEnabled { cancelMobileMove() }
                            }) : nil,
                    meeting: confirmedMeeting.map { _ in {
                        CalendarMeetingCell(paint: gridPaint(occurrence, layout: layout, conflict: placement.conflict),
                            label: gridLabel(occurrence, homeArrival: layout.homeArrival, conflict: placement.conflict),
                            size: CGSize(width: laneWidth, height: blockHeight),
                            blocked: blockedBy != nil, saving: moveState.isSaving(occurrence.id),
                            optimisticStart: moveState.optimisticStart[occurrence.id],
                            sortPriority: -occurrence.start.timeIntervalSince(day.date))
                    } },
                    openMeeting: confirmedMeeting.map { meeting in {
                        if GridZoom.gate.allowsTap() { openEvent(meeting) }
                    } }) {
                    AnyView(gridBlock(occurrence, layout: layout, conflict: placement.conflict)
                    .overlay(alignment: .topTrailing) {
                        if let sync = occurrence.syncState {
                            EventSyncBadge(state: sync)
                        } else if moveState.isSaving(occurrence.id) {
                            ProgressView().controlSize(.small).padding(3)
                        }
                    }
                    .frame(width: laneWidth, height: blockHeight)

                    .onTapGesture {
                        guard GridZoom.gate.allowsTap(), occurrence.syncState == .failed,
                              let ticket = occurrence.pendingWriteID else { return }
                        failedWriteToResolve = ticket
                    }
                    .animation(.snappy(duration: 0.18), value: moveState.optimisticStart[occurrence.id])
                    .accessibilitySortPriority(-occurrence.start.timeIntervalSince(day.date))
                    .gesture(mobileMoveGesture(for: occurrence, on: day.date,
                                               columnWidth: width, hourHeight: hourHeight),
                             including: CalendarDayCollectionView.nativeMovementEnabled ? .subviews : .all)
                    .environment(\.blockedDayBase, blockedBy == nil ? nil : Color(uiColor: .systemBackground)))
                })
            }
        if Calendar.current.isDate(day.date, inSameDayAs: now) {
            let y = clock.y(now)
            if y >= 0, y <= CGFloat(endHour - startHour) * hourHeight {
                items.append(CalendarViewportItem(id: "calendar.currentTime", frame:
                    CGRect(x: gutter, y: y - 3, width: width, height: 6), zIndex: 10,
                    allowsHitTesting: false) {
                    AnyView(CalendarTimeRule(segments: [0..<width], isToday: true))
                })
            }
        }
        return items
    }

    private func mobileGridDate(
        on day: Date, y: CGFloat, startHour: Int, hourHeight: CGFloat
    ) -> Date {
        CalendarDayClockGeometry(day: day, calendar: .current, startHour: startHour, hourHeight: hourHeight)
            .date(atY: y, stepMinutes: 1, maxMinutes: 23 * 60 + 45)
    }

    private func updateMobileSelection(
        on day: Date,
        startY: CGFloat,
        currentY: CGFloat,
        startHour: Int,
        hourHeight: CGFloat
    ) {
        let top = min(startY, currentY)
        let bottom = max(startY, currentY)
        let start = BookingGrid.snappedStart(
            on: day,
            atY: top + CGFloat(startHour * 60) / 60 * hourHeight,
            hourHeight: hourHeight,
            rounding: .down)
        let end = BookingGrid.snappedEnd(
            on: day,
            atY: bottom + CGFloat(startHour) * hourHeight,
            hourHeight: hourHeight)
        let minutes = max(15, Int(end.timeIntervalSince(start) / 60))
        mobileDraftSelection = MobileGridSelection(day: day, start: start, durationMinutes: minutes)
    }

    private func finishMobileSelection(on day: Date) {
        guard let selection = mobileDraftSelection else { return }
        mobileDraftSelection = nil
        mobileSelectedDay = day
        mobileGridFocus = CalendarGridFocus(time: selection.start)
        newEventRequest = MobileNewEventRequest(
            start: selection.start,
            durationMinutes: selection.durationMinutes)
    }

    private func mobileMoveGesture(
        for occ: Occurrence, on day: Date, columnWidth: CGFloat, hourHeight: CGFloat
    ) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .onChanged { value in
                guard case .second(true, let drag?) = value else { return }
                mobileMoveChanged(occ, translation: drag.translation, columnWidth: columnWidth)
            }
            .onEnded { value in
                var translation = CGSize.zero
                if case .second(true, let drag?) = value { translation = drag.translation }
                mobileMoveEnded(occ, on: day, translation: translation,
                                columnWidth: columnWidth, hourHeight: hourHeight)
            }
    }

    private func mobileMoveChanged(_ occ: Occurrence, translation: CGSize, columnWidth: CGFloat) {
        guard occ.behavior == .event, occ.meeting != nil else { return }
        if draggingEventID != occ.id {
            draggingEventID = occ.id
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        dragOffsetY = translation.height
        dragDayShift = Int((translation.width / max(columnWidth, 1)).rounded())
    }

    private func cancelMobileMove() {
        draggingEventID = nil; dragOffsetY = 0; dragDayShift = 0
    }

    @discardableResult
    private func mobileMoveEnded(_ occ: Occurrence, on day: Date, translation: CGSize,
                                 columnWidth: CGFloat, hourHeight: CGFloat) -> Bool {
        defer { cancelMobileMove() }
        guard draggingEventID == occ.id else { return false }
        return mobileCommitMove(occ, on: day, translation: translation,
                                columnWidth: columnWidth, hourHeight: hourHeight)
    }

    private func mobileCommitMove(_ occ: Occurrence, on _: Date, translation: CGSize,
                                  columnWidth: CGFloat, hourHeight: CGFloat) -> Bool {
        guard let meeting = occ.meeting else { return false }
        let shift = Int((translation.width / max(columnWidth, 1)).rounded())
        guard let newStart = CalendarMoveGeometry.start(
            original: occ.start, dayShift: shift,
            minutes: Double(translation.height / hourHeight) * 60, calendar: .current)
        else { return false }
        guard abs(newStart.timeIntervalSince(occ.start)) >= 60 else { return false }
        if smart.meetingRecurs(meeting) {
            pendingRecurringMove = PendingEventMove(meeting: meeting, occurrenceID: occ.id, newStart: newStart)
        } else {
            CalendarMoveCoordinator.commitMove(
                meeting, occurrenceID: occ.id, to: newStart, span: .thisEvent,
                moveState: $moveState, moveError: $moveError,
                smart: smart, occurrences: occurrences
            )
        }
        return true
    }

    private func mobileLaneSpan(_ placement: GridPlacement, width: CGFloat) -> Range<CGFloat> {
        CalendarLanePlan.horizontalSpan(width: width, inset: CalendarLanePlan.mobileInset, lane: placement.lane,
                                        lanes: placement.laneCount, span: placement.laneSpan)
    }

    private func mobileNeighborPlan(
        _ placements: [GridPlacement], width: CGFloat,
        visibleStart: Date, clock: CalendarDayClockGeometry
    ) -> [String: CalendarMobileNeighbors.Result]? {
        let inputs = placements.map { placement in
            let occurrence = placement.occurrence
            let start = moveState.displayStart(occurrence)
            return CalendarMobileNeighbors.Input(id: occurrence.id, start: start,
                end: CalendarMoveGeometry.end(originalStart: occurrence.start,
                    originalEnd: occurrence.resolvedEnd, displayedStart: start),
                lane: placement.lane, span: mobileLaneSpan(placement, width: width),
                top: clock.y(max(start, visibleStart)))
        }
        return CalendarMobileNeighbors.indexed(inputs)
    }

    private func mobileTopOfNextBlock(
        below placement: GridPlacement, among placements: [GridPlacement], width: CGFloat,
        visibleStart: Date, clock: CalendarDayClockGeometry
    ) -> CGFloat? {
        let mine = mobileLaneSpan(placement, width: width)
        let myStart = moveState.displayStart(placement.occurrence)
        return placements
            .filter { $0.occurrence.id != placement.occurrence.id && moveState.displayStart($0.occurrence) > myStart }
            .filter { mobileLaneSpan($0, width: width).overlaps(mine) }
            .map { clock.y(max(moveState.displayStart($0.occurrence), visibleStart)) }
            .min()
    }

    private func mobileVisualEnd(for placement: GridPlacement, among placements: [GridPlacement]) -> Date {
        let occurrence = placement.occurrence
        let end = CalendarMoveGeometry.end(originalStart: occurrence.start,
                                           originalEnd: occurrence.resolvedEnd,
                                           displayedStart: moveState.displayStart(occurrence))
        guard let next = placements
            .filter({ $0.occurrence.id != occurrence.id && $0.lane == placement.lane
                && moveState.displayStart($0.occurrence) >= end })
            .min(by: { moveState.displayStart($0.occurrence) < moveState.displayStart($1.occurrence) }),
              moveState.displayStart(next.occurrence).timeIntervalSince(end) <= 5 * 60
        else { return end }
        return moveState.displayStart(next.occurrence)
    }

    private func updateMobileSecondaryZone() {
        let zone = TripZoneForGrid.zone(first: calendarDays.first?.date, last: calendarDays.last?.date,
                                        legs: smart.flightLegs)
        if zone?.identifier != mobileSecondaryZone?.identifier { mobileSecondaryZone = zone }
    }

    private func mobileHourLabel(_ hour: Int, on day: Date) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        return date.formatted(.dateTime.hour())
    }

    private var mobileVisibleWeekStart: Date {
        let calendar = Calendar.app
        if dayMode {
            let today = calendar.startOfDay(for: Date())
            return calendar.date(byAdding: .day, value: mobileWeekOffset, to: today) ?? today
        }
        let current = calendar.dateInterval(of: .weekOfYear, for: Date())?.start
            ?? calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .weekOfYear, value: mobileWeekOffset, to: current) ?? current
    }

    private var mobileWeekRangeTitle: String {
        let count = mobileDayCount
        let start = mobileVisibleWeekStart
        if dayMode { return PlanPaging.dates(start: start, days: 1, calendar: .app) }
        return PlanPaging.dates(week: start, first: visibleColumn(days: count, reveal: false),
                                days: count, calendar: .app)
    }

    private func calendarInput(_ all: [Occurrence]) -> CalendarInput {
        let visible = PendingRemovals.visible(all, id: { $0.meeting?.eventID }, start: \.start,
                                               hiding: ToastCenter.shared.hiddenIDs)
        let calendar = Calendar.current
        let scoped = ShellCalendarScope.visible(visible, in: calendarScope.calendarIDs)
        return CalendarInput(occurrences: scoped, start: mobileVisibleWeekStart,
                             today: calendar.startOfDay(for: Date()), calendar: calendar)
    }

    private func makeMobileDays(_ input: CalendarInput) -> [DayData] {
        let calendar = input.calendar
        let offsets = dayMode ? Array(-1...1) : Array(0..<7)
        return offsets.compactMap { offset -> DayData? in
            guard let day = calendar.date(
                byAdding: .day,
                value: offset,
                to: input.start) else { return nil }
            let items = DayColumn.occurrences(input.occurrences, on: day, calendar: calendar)
            let committed = items
                .filter { ($0.behavior == .event && !$0.lastsADayOrLonger) || ($0.behavior == .task && $0.hasScheduledTime) }
                .reduce(0.0) { $0 + $1.resolvedEnd.timeIntervalSince($1.start) } / 3_600
            return DayData(
                id: dayMode ? offset + 1 : offset,
                date: day,
                weekday: Self.weekdayFmt.string(from: day).uppercased(),
                dayNum: Self.dayFmt.string(from: day),
                letter: Self.letterFmt.string(from: day),
                isToday: calendar.isDate(day, inSameDayAs: input.today),
                items: items,
                committed: committed,
                calendarGrid: true)
        }
    }

    private func smartChangedWhileMobile() {
        if sectionInFront { mobileVisibleSmartRevision &+= 1 } else if !mobileRebuildOwed { mobileRebuildOwed = true }
    }

    private func rebuildMobileCalendar(_ source: @autoclosure () -> [Occurrence]) {
        guard sectionInFront else {
            if !mobileRebuildOwed { mobileRebuildOwed = true }
            return
        }
        let all = source()
        let overdue = occurrences.overdueTasks
        if overdue != mountedOverdueTasks { mountedOverdueTasks = overdue }
        let input = calendarInput(all)
        #if DEBUG
        let reusePreparedInput = !ProcessInfo.processInfo.arguments.contains("--calendar-reprepare-on-appear")
        #else
        let reusePreparedInput = true
        #endif
        if !reusePreparedInput || preparedCalendarInput != input {
            preparedCalendarInput = input
            let _ = RenderStats.note("Calendar.prepareDays")
            let rebuilt: [DayData]
            if mountedDays == nil, reusePreparedInput, openingDays.0 == input {
                rebuilt = openingDays.1
            } else {
                rebuilt = makeMobileDays(input)
            }
            if rebuilt != mountedDays {
                mountedDays = rebuilt
                mountSnapshot.clear()
                ProblemReportCenter.shared.noteCalendar(
                    start: rebuilt.first?.date,
                    end: rebuilt.last.flatMap { input.calendar.date(byAdding: .day, value: 1, to: $0.date) },
                    occurrencesByDay: rebuilt.lazy.map(\.items))
            }
        }
        updateMobileSecondaryZone()
    }

    private func moveMobileWeek(_ delta: Int, landingAtEdge: Bool = false) {
        mobileGridFocus = nil
        let edge = delta > 0 ? 0 : 6
        let visibleDay = landingAtEdge ? edge : mobileVisibleDayID
        let calendar = Calendar.current
        let selectedOffset = dayMode ? 0 : landingAtEdge ? edge : min(6, max(0,
            calendar.dateComponents([.day], from: mobileVisibleWeekStart,
                                    to: calendar.startOfDay(for: mobileSelectedDay)).day ?? 0))
        mobileWeekOffset += delta
        mobileSelectedDay = calendar.date(byAdding: .day, value: selectedOffset,
                                          to: mobileVisibleWeekStart) ?? mobileVisibleWeekStart
        mobileVisibleDayID = dayMode ? 1 : (visibleDay ?? selectedOffset)
        rebuildMobileCalendar(mobileWindowOccurrences())
        Task { await refreshMobileWeek() }
    }

    private func showMobileDay(_ date: Date) {
        let calendar = Calendar.app
        let target: Int
        if dayMode {
            target = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        } else {
            let now = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? calendar.startOfDay(for: Date())
            let then = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? calendar.startOfDay(for: date)
            target = calendar.dateComponents([.weekOfYear], from: now, to: then).weekOfYear ?? 0
        }
        if target != mobileWeekOffset { moveMobileWeek(target - mobileWeekOffset) }
        mobileSelectedDay = date
        if !dayMode { mobileVisibleDayID = visibleColumn(days: mobileDayCount, reveal: true) }
    }

    private func openFromPush(_ target: BananaService.BookingPushTarget) async {
        if let start = target.start {
            showMobileDay(start)
            mobileGridFocus = CalendarGridFocus(time: start)
        }
        guard !target.cancelled else { return }
        if let taskID = target.taskID {
            var task = occurrences.occurrences.first(where: {
                $0.behavior == .task && ($0.id == taskID || $0.reminderID == taskID)
            })
            if task == nil {
                await occurrences.recompute()
                task = occurrences.occurrences.first(where: {
                    $0.behavior == .task && ($0.id == taskID || $0.reminderID == taskID)
                })
            }
            guard let task else { return }
            if target.start == nil { showMobileDay(task.start) }
            if task.reminderID != nil { editingTask = task }
            return
        }
        guard target.eventID != nil else { return }
        var meeting = BookingPushes.meeting(for: target)
        if meeting == nil {
            await smart.refreshCalendar()
            await occurrences.recompute()
            meeting = BookingPushes.meeting(for: target)
        }
        guard let meeting else { return }
        if target.start == nil { showMobileDay(meeting.start) }
        openEvent(meeting)
    }

    private func moveMobileWeekToCurrent() {
        mobileWeekOffset = 0
        mobileSelectedDay = Date()
        mobileGridFocus = CalendarGridFocus(time: mobileSelectedDay)
        mobileVisibleDayID = nil
        rebuildMobileCalendar(mobileWindowOccurrences())
        Task { await refreshMobileWeek() }
    }

    private var mobileWindowRange: DateInterval? {
        let calendar = Calendar.current
        let start = dayMode
            ? (calendar.date(byAdding: .day, value: -1, to: mobileVisibleWeekStart) ?? mobileVisibleWeekStart)
            : mobileVisibleWeekStart
        guard let end = calendar.date(byAdding: .day, value: dayMode ? 3 : 7, to: mobileVisibleWeekStart) else { return nil }
        return DateInterval(start: start, end: end)
    }

    private func mobileWindowOccurrences() -> [Occurrence] {
        guard let range = mobileWindowRange else { return occurrences.occurrences }
        let start = range.start, end = range.end
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if VisualAuditRoute.matches(arguments)
            && !arguments.contains("--day-cache-backfill-regression")
            && !occurrences.usesInjectedPlanningWindows {
            return occurrences.occurrences
        }
        #endif
        return occurrences.planningWindow(from: start, to: end)
    }

    @MainActor
    private func refreshMobileWeek() async {
        guard !mobileWeekLoading.active else { return }
        let requestedStart = mobileVisibleWeekStart
        let calendar = Calendar.current
        let requestStart = dayMode
            ? (calendar.date(byAdding: .day, value: -1, to: requestedStart) ?? requestedStart)
            : requestedStart
        guard let end = calendar.date(byAdding: .day, value: dayMode ? 3 : 7, to: requestedStart)
        else { return }
        mobileWeekLoading.set(true)
        await occurrences.refreshPlanningWindow(from: requestStart, to: end)
        if requestedStart == mobileVisibleWeekStart {
            rebuildMobileCalendar(mobileWindowOccurrences())
            mobileWeekLoading.set(false)
        } else {
            mobileWeekLoading.set(false)
            await refreshMobileWeek()
        }
    }

    private func mobileDefaultNewEventStart() -> Date {
        let calendar = Calendar.current
        if calendar.isDateInToday(mobileSelectedDay) {
            let interval: TimeInterval = 30 * 60
            return Date(timeIntervalSinceReferenceDate:
                ceil(Date().timeIntervalSinceReferenceDate / interval) * interval)
        }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: mobileSelectedDay)
            ?? mobileSelectedDay
    }

    private func durMin(_ occ: Occurrence) -> Int { max(0, Int(occ.resolvedEnd.timeIntervalSince(occ.start) / 60)) }
    private func spanItem(_ occ: Occurrence) -> Bool { occ.behavior == .event || (occ.behavior == .task && occ.hasScheduledTime) }
    private func blockHeight(_ occ: Occurrence) -> CGFloat {
        guard spanItem(occ) else { return 46 }
        return min(150, 46 + CGFloat(max(0, durMin(occ) - 30)) * 0.8)
    }
    private func gridPlacements(_ occurrences: [Occurrence]) -> [GridPlacement] {
        CalendarLaneAllocator.placements(occurrences)
    }

    @ViewBuilder private func gridBlock(_ occ: Occurrence, layout: MobileEventLayout, conflict: Bool) -> some View {
        let width = layout.event.width
        let height = layout.event.height
        let content = CalendarMeetingCell.artwork(gridPaint(occ, layout: layout, conflict: conflict),
            height: height, label: gridLabel(occ, homeArrival: layout.homeArrival, conflict: conflict))
        switch occ.behavior {
        case .allDay:
            EmptyView()
        case .event:
            if occ.pendingWriteID != nil {
                content
            } else if let meeting = occ.meeting {
                Button {
                    guard GridZoom.gate.allowsTap() else { return }
                    openEvent(meeting)
                } label: { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
        case .cue:
            if let routine = routines.routines.first(where: { $0.id == occ.routineID }) {
                Button {
                    guard GridZoom.gate.allowsTap() else { return }
                    inspectingCue = occ
                } label: { content }
                    .buttonStyle(.plain)
                    .contextMenu { cueMenu(routine, occ) }
            } else {
                content
            }
        case .task:
            Button {
                guard GridZoom.gate.allowsTap(), occ.reminderID != nil else { return }
                editingTask = occ
            } label: {
                content
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topLeading) {
                if TaskTicks.blockHasTickTarget(width: width) {
                    Button {
                        guard GridZoom.gate.allowsTap(), occ.reminderID != nil else { return }
                        TaskTick.toggle(occ)
                    } label: {
                        Color.clear.frame(width: TaskTicks.tickTargetWidth, height: min(max(height, 22), 34))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(occ.completed ? "Mark \(occ.title) not done" : "Mark \(occ.title) done")
                }
            }
            .contextMenu { taskMenu(occ) }
        case .alarm:
            content
                .contextMenu {
                    Button(role: .destructive) {
                        if let id = UUID(uuidString: String(occ.id.dropFirst("alarm:".count))), let alarms {
                            DeleteUndo.alarm(id, in: alarms)
                        }
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
        case .block:
            EmptyView()
        }
    }



    private func gridPaint(_ occ: Occurrence, layout: MobileEventLayout, conflict: Bool) -> CalendarEventPaint {
        let height = layout.event.height
        let color = occ.behavior == .event
            ? (sourceCalendarColor(occ, colors: smart.calendarColorHex) ?? Color(uiColor: .systemGray))
            : occ.tint.color
        let ribbons = EventStateStyle.ribbonColors(occ, tint: color, colors: smart.calendarColorHex)
        let returnCaption = height >= DS.Event.minimumArrivalHeight(typeSize) ? layout.homeArrival?.time : nil
        var paint = CalendarEventPaint(occurrence: occ, tint: color, ribbons: ribbons,
            startText: height < DS.Event.mobileTimeMinHeight && occ.hasScheduledTime ? TimeRangeText.time(occ.start) : "",
            timeRange: height >= DS.Event.mobileTimeMinHeight && returnCaption == nil ? gridTime(occ) : "", returnCaption: returnCaption,
            conflict: conflict, selected: selectedEventID.map { $0 == occ.meeting?.id } ?? false,
            saving: moveState.isSaving(occ.id))
        if returnCaption == nil, height >= DS.Event.twoLineMinHeight {
            paint.inlineArrival = layout.homeArrival?.spoken
        }
        return paint
    }

    private func gridTime(_ occ: Occurrence) -> String {
        guard occ.hasScheduledTime else { return "" }
        return occ.end.map { TimeRangeText.compact(occ.start, $0) } ?? TimeRangeText.time(occ.start)
    }

    private func gridLabel(_ occ: Occurrence, homeArrival: CalendarHomeArrival?, conflict: Bool) -> String {
        let state = CalendarEventAccessibility.state(of: occ, conflict: conflict)
        var parts = [occ.title, gridTime(occ), state]
        if let homeArrival { parts.append(homeArrival.spoken) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    @ViewBuilder private func cueMenu(_ r: Routine, _ occ: Occurrence) -> some View {
        if occ.occurrenceKey != nil, !occ.skipped {
            Button { CueCompletion.toggle(occ) } label: {
                Label(occ.completed ? "Mark not completed" : "Mark completed", systemImage: occ.completed ? "circle" : "checkmark.circle")
            }
        }
        if occ.id.hasPrefix("extra:") {
            Button(role: .destructive) {
                DeleteUndo.extra(String(occ.id.dropFirst("extra:".count)), named: occ.title) { await OccurrenceStore.shared.recompute() }
            } label: { Label("Delete this extra", systemImage: "trash") }
        } else if occ.occurrenceKey != nil {
            if occ.skipped {
                Button { CueSkip.restore(occ) } label: { Label("Restore", systemImage: "arrow.uturn.backward") }
            } else if !occ.completed {
                Button { CueSkip.skip(occ) } label: { Label("Skip", systemImage: "xmark.circle") }
                Button { movingOcc = occ } label: { Label("Move…", systemImage: "clock.arrow.circlepath") }
            }
        }
        Button { addingExtraFor = r } label: { Label("Add another…", systemImage: "plus.circle") }
        Button { editing = r } label: { Label("Edit cue", systemImage: "pencil") }
    }

    @ViewBuilder private func taskMenu(_ occ: Occurrence) -> some View {
        Button { editingTask = occ } label: {
            Label("Edit reminder…", systemImage: "pencil")
        }
        Button {
            TaskTick.toggle(occ)
        } label: { Label(occ.completed ? "Mark not done" : "Mark done", systemImage: occ.completed ? "circle" : "checkmark.circle") }
        if occ.canBeMarkedMissed {
            Button { Task { await occurrences.markMissed(occ) } } label: { Label("Missed it", systemImage: "xmark.circle") }
        }
        Button { reschedulingTask = occ } label: { Label("Reschedule…", systemImage: "clock.arrow.circlepath") }
        #if BANANA_MODULE_FOOD
        if occ.isRepeatingTask {
            Button { AnchorSuggestionStore.shared.move(reminder: occ) } label: {
                Label("Move to Taken…", systemImage: "pills")
            }
        }
        #endif
        if let id = occ.reminderID {
            let current = TaskDurationStore.shared.minutes(for: id)
            Menu {
                ForEach(TaskDurationStore.options, id: \.self) { m in
                    Button { TaskDurationStore.shared.set(id, minutes: m); Task { await occurrences.recompute() } } label: {
                        Label("\(m) min", systemImage: m == current ? "checkmark" : "")
                    }
                }
            } label: { Label("Reserve \(current) min", systemImage: "timer") }
        }
    }

    private func leaveBy(for meeting: MeetingInfo) -> NotificationService.CommuteLeg? {
        smart.commuteLegs.first { abs($0.start.timeIntervalSince(meeting.start)) < 60 }
    }
    private func returnLeg(for meeting: MeetingInfo) -> Occurrence? {
        let departure = meeting.end ?? meeting.start
        return occurrences.returnTravel(startingAt: departure)
    }

    private func travelLeg(for occurrence: Occurrence) -> NotificationService.CommuteLeg? {
        guard occurrence.behavior == .event, occurrence.start > Date(),
              let meeting = occurrence.meeting else { return nil }
        return leaveBy(for: meeting)
    }

    private func outboundBand(for occurrence: Occurrence) -> (leaveBy: Date, minutes: Int, detail: TravelLegDetail?)? {
        guard occurrence.behavior == .event, occurrence.start > Date() else { return nil }
        if let block = occurrences.outboundTravel(endingAt: occurrence.start) {
            return (block.start, max(1, Int(block.resolvedEnd.timeIntervalSince(block.start) / 60)), block.travel)
        }
        return travelLeg(for: occurrence).map { ($0.leaveBy, $0.travelMinutes, $0.detail) }
    }

    private func mobileTravelBandTop(_ placement: GridPlacement,
                                     among placements: [GridPlacement],
                                     clock: CalendarDayClockGeometry,
                                     preferred: CGFloat,
                                     neighbors: [String: CalendarMobileNeighbors.Result]?) -> CGFloat {
        let start = moveState.displayStart(placement.occurrence)
        var top = preferred
        for other in placements where other.lane == placement.lane
            && other.occurrence.id != placement.occurrence.id {
            let otherStart = moveState.displayStart(other.occurrence)
            guard otherStart < start else { continue }
            let otherTop = clock.y(otherStart)
            let end = neighbors?[other.occurrence.id]?.visualEnd ?? mobileVisualEnd(for: other, among: placements)
            let otherBottom = clock.y(end)
            top = max(top, max(otherTop + 24, otherBottom))
        }
        return top
    }

    private func returnLeg(forGrid occurrence: Occurrence) -> Occurrence? {
        guard occurrence.behavior == .event, let meeting = occurrence.meeting else { return nil }
        return returnLeg(for: meeting)
    }
    private func eventDetail(_ sheet: CalendarEventSheet) -> some View {
        CalendarEventSheetView(sheet: sheet, onComplete: {
            Task {
                await smart.refreshAgenda()
                await occurrences.recompute()
            }
        }, editsInPlace: true)
    }

    private func openEvent(_ meeting: MeetingInfo) {
        guard meeting.eventID != nil else { return }
        if GoogleCalendarService.isGoogleEventInfoID(meeting.eventID) {
            if !meeting.isAllDay {
                mobileGridFocus = CalendarGridFocus(time: meeting.start, itemID: meeting.id)
                if calendarDays.contains(where: { Calendar.app.isDate($0.date, inSameDayAs: meeting.start) }) {
                    mobileSelectedDay = meeting.start
                }
            }
            presentEvent(CalendarEventSheet(googleMeeting: meeting))
        }
    }

    private func presentEvent(_ event: CalendarEventSheet) {
        if DeviceRole.current == .phone { eventSheet = event }
        else { PageChrome.shared.inspectPlanEvent(event) }
    }

    private static let weekdayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE"; return f }()
    private static let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "d"; return f }()
    private static let letterFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEEEE"; return f }()
}
#endif

#if os(macOS)
private struct OfferedSlotsOverlay: View {
    @ObservedObject private var nav = MacNavigator.shared
    let day: Date
    let width: CGFloat
    let hourHeight: CGFloat

    var body: some View {
        let clock = CalendarDayClockGeometry(day: day, calendar: .current, startHour: 0, hourHeight: hourHeight)
        let slots = (nav.showsAvailability ? nav.offeredSlots : []).filter { Calendar.current.isDate($0.start, inSameDayAs: day) }
        ZStack(alignment: .topLeading) {
            ForEach(slots, id: \.start) { slot in
                let y = clock.y(slot.start)
                let height = max(14, clock.y(slot.end) - y - 2)
                RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous)
                    .fill(DS.Palette.accent.opacity(DS.Tint.subtle))
                    .overlay {
                        RoundedRectangle(cornerRadius: DS.Radius.block, style: .continuous)
                            .strokeBorder(DS.Palette.accent.opacity(0.8),
                                          style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                    .overlay(alignment: .topLeading) {
                        Text(TimeRangeText.compact(slot.start, slot.end))
                            .font(DS.Typeface.eventMeta.weight(.semibold))
                            .foregroundStyle(DS.Palette.accent)
                            .lineLimit(1)
                            .padding(.horizontal, DS.Space.s - 2)
                            .padding(.top, DS.Space.xs)
                    }
                    .frame(width: max(8, width - DS.Space.s), height: height)
                    .offset(x: DS.Space.xs, y: y + 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
