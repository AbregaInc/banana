#if BANANA_MODULE_WORKOUTS
#if os(iOS)
import SwiftUI
import Charts
import UIKit
import MapKit

struct FitnessView: View {
    @EnvironmentObject var fitness: FitnessStore
    @EnvironmentObject var health: HealthKitStore
    @EnvironmentObject var settings: AppSettings

    private let period: RhythmPeriod
    @State private var showAllWorkouts = false
    @State private var filter = LiveFilter(scope: "workouts")
    @State private var prepared: [WorkoutEntry]?
    @ObservedObject private var toasts = ToastCenter.shared

    init(period: RhythmPeriod = .current) {
        self.period = period
    }

    var body: some View {
        let _ = RenderStats.note("FitnessView")
        let key = fitness.workoutProjectionKey(health: health)
        let entries = fitness.cachedWorkouts(key) ?? prepared
        VStack(spacing: 0) {
            List {
                if !health.hasData {
                    connectSection
                }
                if let entries { workoutsSection(WorkoutRemoval.visible(entries, hiding: toasts.hiddenIDs)) }
                else { ProgressView() }
                if Features.guidedPlans { plansSection }
                if health.hasData { healthAccessSection }
            }
            .shellBottomBarClearance()
        }
        .safeAreaInset(edge: .top) {
            PageFilterSearch(scope: "workouts", filter: $filter,
                             insets: EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)) {
                ShellNavigation.shared.state.workouts = []
            }
            .background(.background)
        }
        .pageNavigationTitle("Workouts")
        .navigationDestination(for: ShellState.WorkoutsRoute.self) { destination($0) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ReviewToolbarItem(section: .workouts)
            ToolbarItem(placement: .automatic) { MoreMenu() }
        }
        .bodySwitch()
        .addListButton(identifier: "workouts.add")
        .refreshable { await health.refresh() }
        .task(id: key) {
            if let entries = await fitness.prepareWorkouts(key, health: health) { prepared = entries }
        }
        .task {
            if health.hasData { await health.refreshIfStale() }
        }
        .alert("Apple Health", isPresented: Binding(
            get: { health.errorMessage != nil },
            set: { if !$0 { health.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(health.errorMessage ?? "") }
    }

    @ViewBuilder private var connectSection: some View {
        let emptyAfterTry = health.didAttemptImport && !health.hasData

        Section {
            Button {
                Task { await health.connect() }
            } label: {
                Label {
                    Text(emptyAfterTry ? "Try again" : "Connect Apple Health").foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "heart.text.square.fill")
                }
            }
            .disabled(!health.isAvailable || health.isImporting)

            if emptyAfterTry {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label { Text("Open iOS Settings").foregroundStyle(.primary) } icon: { Image(systemName: "gear") }
                }
            }
        } footer: {
            if emptyAfterTry {
                Text("No workouts came back. iOS never tells an app whether Health access was granted. If you have workouts, turn them on in **Settings › Privacy & Security › Health › Banana**, then tap Try again.")
            }
        }
    }

    private var healthAccessSection: some View {
        Section {
            Button {
                Task { await health.connect() }
            } label: {
                Label { Text("Update Apple Health access").foregroundStyle(.primary) } icon: {
                    IconTile(systemImage: "arrow.clockwise.heart", tint: DS.Palette.accent, style: .soft)
                }
            }
            .disabled(!health.isAvailable || health.isImporting)

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label { Text("Manage Apple Health access").foregroundStyle(.primary) } icon: {
                    IconTile(systemImage: "heart.text.square", tint: DS.Palette.accent, style: .soft)
                }
            }
        }
    }

    private func destination(_ route: ShellState.WorkoutsRoute) -> some View {
        WorkoutsRouteScreen(route: route)
    }

    private func periodEntries(from all: [WorkoutEntry]) -> [WorkoutEntry] {
        if !filter.isEmpty { let match = filter.predicate(); return all.filter { match($0.start, $0.activity, $0.activity, $0.duration) } }
        guard !showAllWorkouts else { return all }
        let (start, end) = period.range()
        return all.filter { $0.start >= start && $0.start < end }
    }

    private func summaryStrip(_ list: [WorkoutEntry]) -> some View {
        VStack(spacing: DS.Space.xs) {
            HStack(spacing: 0) {
                stripStat("Workouts", "\(list.count)")
                Divider().frame(height: 30)
                stripStat("Active", activeText(list))
                Divider().frame(height: 30)
                stripStat("Distance", distanceText(list) ?? "—")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("workouts.summaryStrip")
    }

    private func activeText(_ list: [WorkoutEntry]) -> String {
        let minutes = Int(list.reduce(0) { $0 + $1.duration } / 60)
        return minutes >= 120 ? String(format: "%.1f h", Double(minutes) / 60) : "\(minutes) min"
    }

    private func distanceText(_ list: [WorkoutEntry]) -> String? {
        let meters = list.compactMap(\.distanceMeters).reduce(0, +)
        return meters > 0 ? settings.distanceUnit.format(meters: meters) : nil
    }

    private func stripStat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func workoutsSection(_ all: [WorkoutEntry]) -> some View {
        let list = periodEntries(from: all)
        return Section {
            if list.isEmpty {
                Text(!filter.isEmpty ? "No matching workouts." : showAllWorkouts ? "No workouts yet." : "No workouts \(period.label().lowercased())")
                    .foregroundStyle(.secondary)
            } else {
                summaryStrip(list)
                ForEach(list) { entry in
                    WorkoutRow(entry: entry)
                        .listRowInsets(EdgeInsets())
                        .background {
                            NavigationLink(value: ShellState.WorkoutsRoute.workout(entry.id)) { EmptyView() }.opacity(0)
                        }
                        .swipeActions {
                            if entry.summary != nil {
                                Button(role: .destructive) {
                                    WorkoutRemoval.remove(entry, fitness: fitness, health: health)
                                } label: { Label("Delete", systemImage: "trash") }
                            } else if let hw = entry.health {
                                if health.canDeleteFromHealth(hw) {
                                    Button(role: .destructive) {
                                        WorkoutRemoval.remove(entry, fitness: fitness, health: health)
                                    } label: { Label("Delete", systemImage: "trash") }
                                } else {
                                    Button {
                                        health.hide(hw.id)
                                    } label: { Label("Hide", systemImage: "eye.slash") }
                                }
                            }
                        }
                }
            }
        } header: {
            HStack {
                Text(!filter.isEmpty ? "Matching workouts" : showAllWorkouts ? "All workouts" : "Workouts · \(period.label())")
                Spacer()
                if filter.isEmpty { Button(showAllWorkouts ? "Show \(period.granularity.rawValue)" : "Show all") {
                    withAnimation { showAllWorkouts.toggle() }
                }.buttonStyle(.inline).textCase(nil) }
            }
        }
    }

    private var plansSection: some View {
        Section {
            NavigationLink(value: ShellState.WorkoutsRoute.guidedPlans) {
                Label("Guided plans", systemImage: "figure.strengthtraining.traditional")
            }
            .accessibilityIdentifier("workouts.guidedPlans")
        }
    }
}

private struct WorkoutRow: View {
    @EnvironmentObject var settings: AppSettings
    let entry: WorkoutEntry

    var body: some View {
        let h = entry.health, s = entry.summary
        let hr = h?.avgHeartRate ?? s?.avgHeartRate
        let energy = h?.energyKcal ?? s?.totalEnergy
        let distance = h?.distanceMeters ?? s?.totalDistance
        let activity = h?.activity ?? s?.activity ?? "Workout"
        return HStack(alignment: .top, spacing: DS.Space.m) {
            WorkoutThumbnail(activity: activity, route: s?.route ?? [])
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text(activity).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(entry.start, format: .dateTime.weekday().month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
                FlowLayout(spacing: 10) {
                    stat(clock(h?.duration ?? s?.duration ?? 0), "timer")
                    if let hr { stat("\(Int(hr)) bpm", "heart.fill") }
                    if let energy { stat("\(Int(energy.rounded()).formatted()) kcal", "flame.fill") }
                    if let distance, distance > 0 { stat(settings.distanceUnit.format(meters: distance), "location.fill") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: DS.Space.s)
            RowChevron()
                .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.m)
    }

    private func stat(_ text: String, _ icon: String) -> some View {
        HStack(spacing: DS.Space.xs) {
            Image(systemName: icon)
            Text(text)
        }
        .lineLimit(1).fixedSize()
    }
}

#if DEBUG
struct FitnessDebugDetail: View {
    @EnvironmentObject var fitness: FitnessStore
    @EnvironmentObject var history: ListenHistoryStore
    var body: some View {
        NavigationStack {
            if let summary = fitness.summaries.first { WorkoutDetailScreen(entry: WorkoutEntry(health: nil, summary: summary)) }
            else { Text("no workout") }
        }
        .task {
            await fitness.whenLoaded()
            fitness.injectSampleForPreview()
            if let summary = fitness.summaries.first { history.injectRunListens(around: summary.start) }
        }
    }
}

struct WorkoutDetailDebugHost: View {
    @EnvironmentObject var fitness: FitnessStore
    @State private var target: WorkoutEntry?

    var body: some View {
        NavigationStack {
            FitnessView()
                .navigationDestination(item: $target) { WorkoutDetailScreen(entry: $0) }
        }
        .task {
            await fitness.whenLoaded()
            for _ in 0..<20 {
                if let found = Self.resolve(ProcessInfo.processInfo.arguments, in: fitness.summaries) {
                    target = found
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    static func resolve(_ arguments: [String], in summaries: [FitnessSessionSummary]) -> WorkoutEntry? {
        guard let i = arguments.firstIndex(of: "--workout-detail"), i + 1 < arguments.count else { return nil }
        let needle = arguments[i + 1]
        let match: FitnessSessionSummary?
        if needle == "latest-swim" {
            match = summaries
                .filter { $0.activity.localizedCaseInsensitiveContains("pool swim") }
                .max { $0.start < $1.start }
        } else {
            match = summaries.first { $0.id.uuidString.localizedCaseInsensitiveContains(needle) }
        }
        return match.map { WorkoutEntry(health: nil, summary: $0) }
    }
}
#endif

private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let maxWidth = proposal.width?.rounded(.down) ?? .greatestFiniteMagnitude
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxWidth, widest.rounded(.up)), height: (y + rowHeight).rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x + size.width > bounds.width && x > 0 {
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            sub.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                      anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private func clock(_ seconds: TimeInterval) -> String {
    let total = Int(seconds)
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}
#endif
#endif
