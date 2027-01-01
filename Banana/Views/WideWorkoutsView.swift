#if BANANA_MODULE_WORKOUTS
import SwiftUI
import Charts
import MapKit
import CoreLocation

struct WideWorkoutsView: View {
    @EnvironmentObject var fitness: FitnessStore
    @EnvironmentObject var health: HealthKitStore
    @EnvironmentObject var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @State private var period = RhythmPeriod.current
    @State private var showAll = false
    @State private var filter = LiveFilter(scope: "workouts")
    @State private var autoOpen: FitnessSessionSummary?
    @State private var selectedEntryID: String?
    @State private var prepared: (key: FitnessStore.WorkoutProjectionKey, entries: [WorkoutEntry])?
    @ObservedObject private var toasts = ToastCenter.shared
    @ObservedObject private var shell = ShellNavigation.shared

    private func stack<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack(path: Binding(get: { shell.state.workouts }, set: { shell.state.workouts = $0 })) {
            content()
                .navigationDestination(for: ShellState.WorkoutsRoute.self) { WorkoutsRouteScreen(route: $0, wide: true) }
        }
    }

    private func openSampleRoute(_ data: PeriodData) {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--mac-workout-period"), i + 1 < args.count,
           let g = RhythmGranularity(rawValue: args[i + 1]) {
            period = RhythmPeriod(granularity: g, offset: 0)
        }
        if let i = args.firstIndex(of: "--mac-workout-id"), i + 1 < args.count {
            let needle = args[i + 1]
            autoOpen = data.entries.compactMap(\.summary)
                .first { $0.id.uuidString.localizedCaseInsensitiveContains(needle) }
        } else if args.contains("--mac-workout-detail") {
            autoOpen = data.entries.compactMap(\.summary).first
        }
        #if DEBUG
        if let i = args.firstIndex(of: "--workouts-route"), i + 1 < args.count, shell.state.workouts.isEmpty {
            switch args[i + 1] {
            case "guided-plans" where Features.guidedPlans: shell.state.workouts = [.guidedPlans]
            case "sleep": shell.state.workouts = [.sleep]
            case "plan" where Features.guidedPlans:
                if let plan = WellnessStore.shared.workoutPlans.first {
                    shell.state.workouts = [.guidedPlans, .plan(plan.id)]
                }
            case "coach" where Features.guidedPlans:
                if let plan = WellnessStore.shared.workoutPlans.first {
                    shell.state.workouts = [.guidedPlans, .plan(plan.id), .coach(plan.id)]
                }
            case "health-only":
                if let entry = data.entries.first(where: { $0.summary == nil }) {
                    shell.state.workouts = [.workout(entry.id)]
                }
            default: break
            }
        }
        #endif
    }

    private struct PeriodData {
        var entries: [WorkoutEntry]
        var workoutCount: Int { entries.count }
    }

    private var projectionDates: DateInterval? {
        guard !showAll, filter.isEmpty else { return nil }
        let range = period.range()
        return DateInterval(start: range.start, end: range.end)
    }

    private func makePeriodData(_ entries: [WorkoutEntry]) -> PeriodData {
        let match = filter.predicate()
        return PeriodData(entries: WorkoutRemoval.visible(entries, hiding: toasts.hiddenIDs)
            .filter { match($0.start, $0.activity, $0.activity, $0.duration) })
    }

    private var periodTitle: String {
        !filter.isEmpty ? "Filtered workouts" : showAll ? "All workouts" : "This week"
    }

    private var periodDates: String {
        !filter.isEmpty || showAll ? "" : period.rangeLabel()
    }

    private func stepPeriod(_ delta: Int) {
        showAll = false
        period = period.stepped(by: delta)
    }

    private func currentPeriod() {
        showAll = false
        period = .current
    }

    private var showAllButton: some View {
        Button {
            withAnimation { showAll.toggle() }
        } label: {
            ZStack {
                Text("Show all").opacity(showAll ? 0 : 1)
                Text("Show week").opacity(showAll ? 1 : 0)
            }
            #if os(macOS)
            .padding(.horizontal, DS.Space.xs)
            .frame(minWidth: 88, minHeight: 28)
            #else
            .frame(minHeight: DS.Row.minHeight)
            #endif
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .buttonStyle(.bordered)
        #else
        .buttonStyle(.inline)
        #endif
        .disabled(!filter.isEmpty)
        .accessibilityLabel(showAll ? "Show week" : "Show all")
        .accessibilityIdentifier("workouts.showAll")
    }

    var body: some View {
        let _ = RenderStats.note("WideWorkoutsView")
        let key = fitness.workoutProjectionKey(health: health, dates: projectionDates)
        let cached = fitness.cachedWorkouts(key)
        let rows = cached ?? (prepared?.key.dates == key.dates ? prepared?.entries : nil)
        let data = makePeriodData(rows ?? [])
        stack {
            Group {
                #if os(macOS)
                macSplitLayout(rows: rows, data: data)
                #else
                GeometryReader { geo in
                let navInset = max(DS.Space.xl, (geo.size.width - WorkoutMetrics.listContentMaxWidth) / 2)

                VStack(spacing: 0) {
                    DateLine(current: periodTitle, dates: periodDates,
                             isCurrent: showAll || period.offset == 0,
                             canGoForward: !showAll && period.canGoForward, unit: "week",
                             titleIdentifier: "workouts.period",
                             step: stepPeriod, toCurrent: currentPeriod) {
                        showAllButton
                    }
                    .disabled(!filter.isEmpty)
                    .padding(.horizontal, navInset - DS.Space.s)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: WorkoutMetrics.listRowSpacing) {
                            PageFilterSearch(scope: "workouts", filter: $filter,
                                             insets: EdgeInsets(top: DS.Space.s, leading: navInset, bottom: 0, trailing: navInset)) {
                                shell.state.workouts = []
                            }
                            if rows != nil && showAll && data.workoutCount > 0 {
                                summaryStrip(data)
                                    .padding(.vertical, DS.Space.m)
                                    .frame(maxWidth: WorkoutMetrics.listContentMaxWidth)
                                    .dsCard()
                                    .padding(.horizontal, navInset)
                            }

                            if Features.guidedPlans {
                            NavigationLink(value: ShellState.WorkoutsRoute.guidedPlans) {
                                HStack {
                                    Label("Guided plans", systemImage: "figure.strengthtraining.traditional")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(DS.Space.m)
                                .dsCard()
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, navInset)
                            .accessibilityIdentifier("workouts.guidedPlans")
                            }

                            Group {
                                if rows == nil {
                                    ProgressView().frame(maxWidth: .infinity)
                                } else if data.workoutCount == 0 {
                                    ContentUnavailableView {
                                        Label(!filter.isEmpty ? "No matching workouts" : showAll ? "No workouts yet" : "No workouts this week", systemImage: "figure.run")
                                    } description: {
                                        Text("Watch workouts sync here through your iPhone.")
                                    }
                                    .frame(maxWidth: .infinity)
                                } else if showAll {
                                    ForEach(WorkoutGrouping.grouped(data.entries, granularity: .year)) { group in
                                        groupSection(group)
                                    }
                                } else {
                                    groupCard(data.entries, summary: data)
                                }
                            }
                            .frame(maxWidth: WorkoutMetrics.listContentMaxWidth, alignment: .leading)
                            .padding(.horizontal, navInset)
                        }
                        .padding(.vertical, 20)
                    }
                }
                .background(Color(uiColor: .systemGroupedBackground))
                }
                #endif
            }
            .navigationDestination(item: $autoOpen) { WideWorkoutDetailView(workout: $0) }
            .onAppear { openSampleRoute(data) }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ReviewToolbarItem(section: .workouts)
                ToolbarItem(placement: .automatic) { MoreMenu() }
            }
            .bodySwitch(title: "Workouts")
            .addListButton(identifier: "workouts.add")
            #else
            .macToolbarLeading {
                let calendar = Calendar.app
                let range = period.range(calendar)
                let showsCustom = !filter.isEmpty || showAll
                let anchor = showsCustom
                    ? PlanPaging.AnchorTitle(primary: periodTitle, secondary: nil)
                    : PlanPaging.anchorTitle(start: range.start, days: 7, calendar: calendar)
                MacPeriodPagingControls(
                    days: 7,
                    anchorPrimary: anchor.primary,
                    anchorSecondary: anchor.secondary,
                    fullRangeHelp: periodDates.isEmpty ? periodTitle : periodDates,
                    offset: showsCustom ? 0 : period.offset,
                    canGoForward: !showAll && period.canGoForward,
                    dateIdentifier: "workouts.period",
                    selectedDate: showsCustom ? nil : range.start,
                    latestDate: showsCustom ? nil : Date(),
                    onPickDate: showsCustom ? nil : { picked in
                        let todayStart = calendar.dateInterval(of: .weekOfYear, for: Date())?.start
                            ?? calendar.startOfDay(for: Date())
                        let pickedStart = calendar.dateInterval(of: .weekOfYear, for: picked)?.start
                            ?? calendar.startOfDay(for: picked)
                        let delta = calendar.dateComponents([.weekOfYear], from: todayStart, to: pickedStart).weekOfYear ?? 0
                        showAll = false
                        period = RhythmPeriod(granularity: .week, offset: min(0, delta))
                    },
                    step: stepPeriod,
                    toCurrent: currentPeriod
                )
                .disabled(!filter.isEmpty)
            }
            .macToolbarActions {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Space.xs) {
                        showAllButton
                        MoreMenu()
                    }
                    .fixedSize()
                    MoreMenu { showAllButton }
                }
            }
            #endif
        }
        .task(id: key) {
            guard let entries = await fitness.prepareWorkouts(key, health: health) else { return }
            prepared = (key, entries)
            openSampleRoute(makePeriodData(entries))
        }
        .pageNavigationTitle("Workouts")
    }

    #if os(macOS)
    private func macSplitLayout(rows: [WorkoutEntry]?, data: PeriodData) -> some View {
        let activeID = data.entries.first(where: { $0.id == selectedEntryID })?.id ?? data.entries.first?.id
        return WorkspaceColumns {
            VStack(spacing: 0) {
                PageFilterSearch(scope: "workouts", filter: $filter,
                                 insets: EdgeInsets(top: 10, leading: 12, bottom: 8, trailing: 12)) {
                    shell.state.workouts = []
                }
                if rows != nil && data.workoutCount > 0 {
                    macSummaryHeader(data)
                    Divider()
                }
                if rows == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if data.workoutCount == 0 {
                    ContentUnavailableView {
                        Label(!filter.isEmpty ? "No matching workouts" : showAll ? "No workouts yet" : "No workouts this week", systemImage: "figure.run")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(data.entries.enumerated()), id: \.element.id) { index, entry in
                                let isSelected = activeID == entry.id
                                let nextSelected = data.entries.indices.contains(index + 1) && activeID == data.entries[index + 1].id
                                Button {
                                    selectedEntryID = entry.id
                                } label: {
                                    macWorkoutSidebarRow(entry)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(
                                            isSelected ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    if entry.summary != nil || (entry.health.map { health.canDeleteFromHealth($0) } == true) {
                                        Button(role: .destructive) {
                                            WorkoutRemoval.remove(entry, fitness: fitness, health: health)
                                        } label: {
                                            Label("Delete workout", systemImage: "trash")
                                        }
                                    } else if let workout = entry.health {
                                        Button {
                                            health.hide(workout.id)
                                        } label: {
                                            Label("Hide", systemImage: "eye.slash")
                                        }
                                    }
                                }
                                if index + 1 < data.entries.count && !isSelected && !nextSelected {
                                    Divider().padding(.leading, 56).padding(.trailing, 10)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                }
            }
            .background(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.03))
        } detail: {
            Group {
                if let activeID {
                    WorkoutsRouteScreen(route: .workout(activeID), wide: true)
                        .id(activeID)
                } else {
                    ContentUnavailableView("Select a workout", systemImage: "figure.run")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func macSummaryHeader(_ data: PeriodData) -> some View {
        let count = data.workoutCount
        let meters = data.entries.compactMap(\.distanceMeters).reduce(0, +)
        let seconds = data.entries.reduce(0.0) { $0 + $1.duration }
        let heartRates = data.entries.compactMap { $0.summary?.avgHeartRate ?? $0.health?.avgHeartRate }.filter { $0 > 0 }
        let avgBPM = heartRates.isEmpty ? nil : Int((heartRates.reduce(0, +) / Double(heartRates.count)).rounded())
        return HStack(spacing: 8) {
            macCompactStat("\(count)", count == 1 ? "Workout" : "Workouts")
            if meters > 0 {
                macCompactStat(settings.distanceUnit.format(meters: meters), "Distance")
            }
            macCompactStat(Self.activeText(seconds), "Active")
            if let avgBPM {
                macCompactStat("\(avgBPM)", "Avg BPM")
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .accessibilityIdentifier("workouts.summaryStrip")
    }

    private func macCompactStat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .lineLimit(1)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func macWorkoutSidebarRow(_ entry: WorkoutEntry) -> some View {
        let duration = WorkoutComparisons.durationText(entry.duration)
        let distance = entry.distanceMeters.flatMap { $0 > 0 ? settings.distanceUnit.format(meters: $0) : nil }
        let bpm = (entry.summary?.avgHeartRate ?? entry.health?.avgHeartRate).flatMap { $0 > 0 ? "\(Int($0.rounded())) bpm" : nil }
        let meta = [duration, distance, bpm].compactMap { $0 }.joined(separator: " \u{00B7} ")
        return HStack(spacing: 10) {
            WorkoutThumbnail(activity: entry.activity, route: entry.summary?.route ?? [], size: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.activity)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(entry.start, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Text(meta)
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
    #endif

    private func summaryStrip(_ data: PeriodData) -> some View {
        let count = data.workoutCount
        let meters = data.entries.compactMap(\.distanceMeters).reduce(0, +)
        let seconds = data.entries.reduce(0.0) { $0 + $1.duration }
        let heartRates = data.entries.compactMap { $0.summary?.avgHeartRate ?? $0.health?.avgHeartRate }.filter { $0 > 0 }
        let avgBPM = heartRates.isEmpty ? nil : heartRates.reduce(0, +) / Double(heartRates.count)
        return HStack(spacing: 0) {
            WorkoutMetricTile(value: "\(count)", label: count == 1 ? "Workout" : "Workouts", alignment: .center)
                .frame(maxWidth: .infinity)
            if meters > 0 {
                WorkoutMetricTile(value: settings.distanceUnit.format(meters: meters), label: "Distance", alignment: .center)
                    .frame(maxWidth: .infinity)
            }
            WorkoutMetricTile(value: Self.activeText(seconds), label: "Active", alignment: .center)
                .frame(maxWidth: .infinity)
            if let avgBPM {
                WorkoutMetricTile(value: "\(Int(avgBPM.rounded()))", label: "Avg BPM", alignment: .center)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("workouts.summaryStrip")
    }

    private static func activeText(_ seconds: TimeInterval) -> String {
        DS.duration(minutes: seconds / 60)
    }

    @ViewBuilder
    private func groupSection(_ group: WorkoutGroup) -> some View {
        Section {
            groupCard(group.entries)
        } header: {
            groupHeader(group)
        }
    }

    private func groupCard(_ entries: [WorkoutEntry], summary: PeriodData? = nil) -> some View {
        VStack(spacing: 0) {
            if let summary {
                summaryStrip(summary)
                    .padding(.horizontal, WorkoutMetrics.rowPadding)
                    .padding(.vertical, DS.Space.m)
                Divider()
                    .padding(.horizontal, WorkoutMetrics.rowPadding)
            }
            ForEach(entries) { entry in
                if entry.id != entries.first?.id {
                    Divider()
                        .padding(.leading, WorkoutMetrics.rowPadding + WorkoutMetrics.rowGlyphSize + 14)
                        .padding(.trailing, WorkoutMetrics.rowPadding)
                }
                entryRow(entry)
            }
        }
        .dsCard()
    }

    private func groupHeader(_ group: WorkoutGroup) -> some View {
        let meters = group.entries.compactMap(\.distanceMeters).reduce(0, +)
        let count = group.entries.count
        let workoutWord = count == 1 ? "workout" : "workouts"
        return HStack(alignment: .firstTextBaseline) {
            Text(group.title).font(WorkoutType.groupHeader)
            Spacer()
            Text(meters > 0 ? "\(count) \(workoutWord) · \(settings.distanceUnit.format(meters: meters))"
                            : "\(count) \(workoutWord)")
                .font(WorkoutType.groupHeaderDetail)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 10)
    }

    @ViewBuilder
    private func entryRow(_ entry: WorkoutEntry) -> some View {
        if let workout = entry.summary {
            NavigationLink(value: ShellState.WorkoutsRoute.workout(entry.id)) {
                WorkoutRow(workout: workout)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(role: .destructive) {
                    WorkoutRemoval.remove(entry, fitness: fitness, health: health)
                } label: {
                    Label("Delete workout", systemImage: "trash")
                }
            }
        } else if let workout = entry.health {
            NavigationLink(value: ShellState.WorkoutsRoute.workout(entry.id)) {
                HealthWorkoutRow(workout: workout)
            }
            .buttonStyle(.plain)
                .contextMenu {
                    if health.canDeleteFromHealth(workout) {
                        Button(role: .destructive) {
                            WorkoutRemoval.remove(entry, fitness: fitness, health: health)
                        } label: {
                            Label("Delete workout", systemImage: "trash")
                        }
                    } else {
                        Button {
                            health.hide(workout.id)
                        } label: {
                            Label("Hide", systemImage: "eye.slash")
                        }
                    }
                }
        }
    }
}

private struct WorkoutRow: View {
    let workout: FitnessSessionSummary
    @EnvironmentObject private var settings: AppSettings

    private var kind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }

    var body: some View {
        HStack(spacing: 14) {
            WorkoutThumbnail(activity: workout.activity, route: workout.route, size: WorkoutMetrics.rowGlyphSize)
            titleBlock
            Spacer(minLength: DS.Space.s)
            metricsRow
            RowChevron()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(WorkoutMetrics.rowPadding)
        .contentShape(Rectangle())
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(workout.activity).font(WorkoutType.rowTitle).lineLimit(1)
            Text(workout.start, format: .dateTime.weekday().month().day().hour().minute())
                .font(WorkoutType.rowSubtitle).foregroundStyle(.secondary)
        }
        .frame(width: WorkoutMetrics.rowTitleWidth, alignment: .leading)
    }

    private var metricsRow: some View {
        HStack(spacing: WorkoutMetrics.rowMetricSpacing) {
            metric(WorkoutComparisons.durationText(workout.activeDuration), "Time",
                   width: WorkoutMetrics.rowMetricColumnWidths[0])
            metric(distanceOrLapsValue, distanceOrLapsLabel,
                   width: WorkoutMetrics.rowMetricColumnWidths[1])
            metric(paceOrAvgLapValue, paceOrAvgLapLabel,
                   width: WorkoutMetrics.rowMetricColumnWidths[2])
            metric(bpmValue, "Avg BPM", width: WorkoutMetrics.rowMetricColumnWidths[3])
        }
    }

    private func metric(_ value: String?, _ label: String, width: CGFloat) -> some View {
        WorkoutMetricTile(value: value, label: label, alignment: .trailing, size: .row)
            .frame(width: width)
    }

    private var lapCount: Int? {
        if !workout.laps.isEmpty { return workout.laps.count }
        guard let distance = workout.totalDistance else { return nil }
        let length = workout.poolLengthMeters ?? settings.poolLength.meters
        guard length > 0 else { return nil }
        return Int((distance / length).rounded(.down))
    }

    private var averageLapTime: TimeInterval {
        if !workout.laps.isEmpty {
            return workout.laps.map(\.duration).reduce(0, +) / Double(workout.laps.count)
        }
        guard let laps = lapCount, laps > 0 else { return 0 }
        return workout.activeDuration / Double(laps)
    }

    private var distanceOrLapsLabel: String { kind.usesLaps ? "Laps" : "Dist" }
    private var distanceOrLapsValue: String? {
        if kind.usesLaps {
            guard let laps = lapCount, laps > 0 else { return nil }
            return "\(laps)"
        }
        guard let d = workout.totalDistance, d > 0 else { return nil }
        return settings.distanceUnit.format(meters: d)
    }

    private var paceOrAvgLapLabel: String { kind.usesLaps ? "Avg lap" : (kind.usesPace ? "Pace" : "Speed") }
    private var paceOrAvgLapValue: String? {
        if kind.usesLaps {
            guard let laps = lapCount, laps > 0 else { return nil }
            return WorkoutComparisons.durationText(averageLapTime)
        }
        guard kind.usesPace || kind == .cycling,
              let d = workout.totalDistance, d > 0, workout.activeDuration > 0 else { return nil }
        return kind.usesPace
            ? WorkoutComparisons.paceText(distance: d, seconds: workout.activeDuration, unit: settings.distanceUnit)
            : WorkoutComparisons.speedText(distance: d, seconds: workout.activeDuration, unit: settings.distanceUnit)
    }

    private var bpmValue: String? {
        guard let hr = workout.avgHeartRate, hr > 0 else { return nil }
        return "\(Int(hr.rounded()))"
    }
}

private struct HealthWorkoutRow: View {
    let workout: HealthWorkout
    @EnvironmentObject private var settings: AppSettings

    private var kind: WorkoutActivityKind { WorkoutActivityKind(activity: workout.activity) }

    var body: some View {
        HStack(spacing: 14) {
            WorkoutThumbnail(activity: workout.activity, route: [], size: WorkoutMetrics.rowGlyphSize)
            titleBlock
            Spacer(minLength: DS.Space.s)
            metricsRow
            RowChevron()
        }
        .padding(WorkoutMetrics.rowPadding)
        .contentShape(Rectangle())
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(workout.activity).font(WorkoutType.rowTitle).lineLimit(1)
            Text(workout.start, format: .dateTime.weekday().month().day().hour().minute())
                .font(WorkoutType.rowSubtitle).foregroundStyle(.secondary)
        }
        .frame(width: WorkoutMetrics.rowTitleWidth, alignment: .leading)
    }

    private var metricsRow: some View {
        HStack(spacing: WorkoutMetrics.rowMetricSpacing) {
            metric(WorkoutComparisons.durationText(workout.duration), "Time",
                   width: WorkoutMetrics.rowMetricColumnWidths[0])
            metric(distanceValue, "Dist", width: WorkoutMetrics.rowMetricColumnWidths[1])
            metric(paceValue, kind.usesPace ? "Pace" : "Speed", width: WorkoutMetrics.rowMetricColumnWidths[2])
            metric(bpmValue, "Avg BPM", width: WorkoutMetrics.rowMetricColumnWidths[3])
        }
    }

    private func metric(_ value: String?, _ label: String, width: CGFloat) -> some View {
        WorkoutMetricTile(value: value, label: label, alignment: .trailing, size: .row)
            .frame(width: width)
    }

    private var distanceValue: String? {
        guard let d = workout.distanceMeters, d > 0 else { return nil }
        return settings.distanceUnit.format(meters: d)
    }

    private var paceValue: String? {
        guard kind.usesPace || kind == .cycling,
              let d = workout.distanceMeters, d > 0, workout.duration > 0 else { return nil }
        return kind.usesPace
            ? WorkoutComparisons.paceText(distance: d, seconds: workout.duration, unit: settings.distanceUnit)
            : WorkoutComparisons.speedText(distance: d, seconds: workout.duration, unit: settings.distanceUnit)
    }

    private var bpmValue: String? {
        guard let hr = workout.avgHeartRate, hr > 0 else { return nil }
        return "\(Int(hr.rounded()))"
    }
}

#endif
