#if BANANA_MODULE_WORKOUTS
import SwiftUI

struct SleepView: View {
    @EnvironmentObject private var health: HealthKitStore
    @EnvironmentObject private var smart: SmartScheduleStore
    @Environment(\.layoutClass) private var layoutClass
    @State private var expandedNight: Date?

    private var nights: [NightSummary] {
        SleepNights.classified(health.trends.nights, labels: smart.nightWakeLabelKinds,
                               babyDuty: smart.settings.babyDutyAtNight)
            .sorted { $0.night > $1.night }
    }

    var body: some View {
        let _ = RenderStats.note("SleepView")
        List {
            let nights = nights
            if let last = nights.first {
                lastNight(last)
            } else {
                Section {
                    ContentUnavailableView {
                        Label("No nights yet", systemImage: "bed.double")
                    } description: {
                        Text("Wear your Apple Watch to bed, and your nights and wake-ups appear here.")
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            let week = Array(health.trends.sleepHours.suffix(7))
            if !week.isEmpty {
                Section {
                    SleepWeekCard(sleep: week, showsTitle: false)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            if nights.count > 1 { averages(nights) }
            if nights.count > 1 { earlier(Array(nights.dropFirst())) }
            babyDuty(nights)
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .shellBottomBarClearance()
        .readableColumn()
        .pageNavigationTitle("Sleep", presented: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            if await health.requestNewReadAccessIfNeeded() {
                await health.refresh()
            } else {
                await health.refreshIfStale()
            }
        }
        .refreshable { await health.refresh() }
    }

    @ViewBuilder private func lastNight(_ night: NightSummary) -> some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Space.m) {
                StatValue(label: Calendar.current.isDateInToday(night.night) ? "Last night" : night.night.formatted(.dateTime.weekday(.wide).month().day()),
                          value: SleepNights.duration(night.asleepMinutes), size: .hero)
                Text("\(night.bedtime.formatted(date: .omitted, time: .shortened)) \u{2013} \(night.wake.formatted(date: .omitted, time: .shortened)) \u{00B7} \(SleepNights.upLine(night))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                HStack(spacing: DS.Space.s) {
                    tile("Awake", SleepNights.duration(SleepNights.awakeMinutes(night)))
                    tile("Longest sleep", SleepNights.duration(SleepNights.longestSleepMinutes(night)))
                    tile("First trip", SleepNights.firstTripMinutes(night).map { SleepNights.duration($0) } ?? "None")
                }
            }
            .padding(.vertical, DS.Space.xs)
        }
        if !night.wakes.isEmpty {
            Section("Wake-ups") {
                WakeList(wakes: night.wakes) { wake, kind in smart.labelNightWake(wake, as: kind) }
                let unconfirmed = SleepNights.unconfirmed(night)
                if !unconfirmed.isEmpty {
                    Button {
                        for wake in unconfirmed { smart.labelNightWake(wake, as: wake.kind) }
                    } label: {
                        Label(unconfirmed.count == 1 ? "That\u{2019}s right" : "These are right", systemImage: "checkmark")
                    }
                    .buttonStyle(.secondary)
                    .accessibilityIdentifier("sleep.confirmGuesses")
                }
            }
        }
    }

    private func averages(_ nights: [NightSummary]) -> some View {
        let recent = Array(nights.prefix(14))
        let hasBaby = smart.settings.babyDutyAtNight || recent.contains(where: { $0.count(.baby) > 0 })
        let count = layoutClass == .regular ? (hasBaby ? 6 : 5) : 3
        let columns = Array(repeating: GridItem(.flexible(), spacing: DS.Space.s), count: count)
        return Section("Last \(recent.count) nights") {
            LazyVGrid(columns: columns, spacing: DS.Space.m) {
                tile("Asleep", SleepNights.averageAsleepMinutes(recent).map { SleepNights.duration($0) })
                tile("Awake", SleepNights.averageMinutes(recent, SleepNights.awakeMinutes).map { SleepNights.duration($0) })
                tile("Up a night", SleepNights.average(recent, \.timesUp).map { String(format: "%.1f", $0) })
                tile("Bathroom", SleepNights.average(recent) { $0.count(.bathroom) }.map { String(format: "%.1f", $0) })
                tile("2+ trips", "\(SleepNights.nightsWithTwoOrMoreTrips(recent)) of \(recent.count)")
                if smart.settings.babyDutyAtNight || recent.contains(where: { $0.count(.baby) > 0 }) {
                    tile("Baby", SleepNights.average(recent) { $0.count(.baby) }.map { String(format: "%.1f", $0) })
                }
            }
            .padding(.vertical, DS.Space.xs)
        }
    }

    private func tile(_ label: String, _ value: String?) -> some View {
        StatValue(label: label, value: value ?? DS.placeholder, size: .tile)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func earlier(_ nights: [NightSummary]) -> some View {
        Section("Earlier") {
            ForEach(nights) { night in
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        expandedNight = expandedNight == night.night ? nil : night.night
                    }
                } label: {
                    HStack {
                        Text(night.night.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        Spacer()
                        Text(SleepNights.upLine(night)).foregroundStyle(.secondary).lineLimit(1)
                        Text(SleepNights.duration(night.asleepMinutes)).monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expandedNight == night.night ? 90 : 0))
                    }
                    .font(.subheadline)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expandedNight == night.night, !night.wakes.isEmpty {
                    WakeList(wakes: night.wakes) { wake, kind in smart.labelNightWake(wake, as: kind) }
                }
            }
        }
    }

    private func babyDuty(_ nights: [NightSummary]) -> some View {
        Section {
            Toggle(isOn: Binding(get: { smart.settings.babyDutyAtNight },
                                 set: { smart.settings.babyDutyAtNight = $0 })) {
                Label("Baby duty at night", systemImage: NightWakeKind.baby.symbol)
            }
            .formControls()
        } footer: {
            Text("Longer trips are guessed as the baby.")
        }
    }
}

struct WakeList: View {
    let wakes: [NightWake]
    let relabel: (NightWake, NightWakeKind?) -> Void
    @State private var showsBrief = false

    var body: some View {
        let (listed, brief) = SleepNights.split(wakes)
        Group {
            ForEach(listed) { wake in
                WakeRow(wake: wake) { relabel(wake, $0) }
            }
            if !brief.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { showsBrief.toggle() }
                } label: {
                    HStack(spacing: DS.Space.m) {
                        Image(systemName: NightWakeKind.awakeInBed.symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        Text(SleepNights.briefLine(brief))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(showsBrief ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("sleep.briefWakes")
                if showsBrief {
                    ForEach(brief) { wake in
                        WakeRow(wake: wake) { relabel(wake, $0) }
                    }
                }
            }
        }
    }
}

struct WakeRow: View {
    let wake: NightWake
    let relabel: (NightWakeKind?) -> Void

    var body: some View {
        Menu {
            ForEach(NightWakeKind.allCases, id: \.self) { kind in
                Button { relabel(kind) } label: {
                    Label(kind.label, systemImage: kind == wake.kind && wake.labelled ? "checkmark" : kind.symbol)
                }
            }
            if wake.labelled {
                Divider()
                Button("Let Banana guess") { relabel(nil) }
            }
        } label: {
            HStack(spacing: DS.Space.m) {
                Image(systemName: wake.kind.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: DS.Space.hair) {
                    HStack(spacing: DS.Space.xs) {
                        Text(wake.kind.label).foregroundStyle(.primary)
                        if !wake.labelled {
                            Text("guess").font(.caption2).foregroundStyle(DS.Palette.quietText)
                        }
                    }
                    Text("\(SleepNights.duration(wake.minutes)) \u{00B7} \(wake.steps) steps")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(wake.start.formatted(date: .omitted, time: .shortened))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Say what this was")
    }
}

struct LastNightLine: View {
    @EnvironmentObject private var health: HealthKitStore
    @EnvironmentObject private var smart: SmartScheduleStore

    static func latest(_ nights: [NightSummary], labels: [String: NightWakeKind], babyDuty: Bool,
                       now: Date = Date()) -> NightSummary? {
        SleepNights.classified(nights, labels: labels, babyDuty: babyDuty)
            .max { $0.wake < $1.wake }
            .flatMap { now.timeIntervalSince($0.wake) < 20 * 3_600 ? $0 : nil }
    }

    var body: some View {
        if let night = Self.latest(health.trends.nights, labels: smart.nightWakeLabelKinds,
                                   babyDuty: smart.settings.babyDutyAtNight) {
            Text("\(SleepNights.duration(night.asleepMinutes)) \u{00B7} \(SleepNights.upLine(night))")
        }
    }
}

struct LastNightCard: View {
    @EnvironmentObject private var health: HealthKitStore
    @EnvironmentObject private var smart: SmartScheduleStore

    var body: some View {
        if let night = LastNightLine.latest(health.trends.nights, labels: smart.nightWakeLabelKinds,
                                            babyDuty: smart.settings.babyDutyAtNight) {
            NavigationLink { SleepView() } label: {
                HStack(spacing: DS.Space.m) {
                    IconTile(systemImage: "bed.double.fill", tint: DS.Palette.Feature.wake, style: .soft, size: DS.Row.glyphTile)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text("Last night").font(.caption).foregroundStyle(.secondary)
                        Text(SleepNights.duration(night.asleepMinutes)).font(.headline.monospacedDigit())
                        Text(SleepNights.upLine(night)).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(DS.Space.m)
                .dsCard()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sleep.lastNight")
        }
    }
}

extension SmartScheduleStore {
    var nightWakeLabelKinds: [String: NightWakeKind] {
        settings.nightWakeLabels.compactMapValues(NightWakeKind.init(rawValue:))
    }

    func labelNightWake(_ wake: NightWake, as kind: NightWakeKind?) {
        var labels = settings.nightWakeLabels
        let minute = Int(wake.start.timeIntervalSince1970 / 60)
        for offset in -3...3 { labels[String(minute + offset)] = nil }
        if let kind { labels[SleepNights.labelKey(wake.start)] = kind.rawValue }
        let cutoff = minute - 60 * 24 * 60
        labels = labels.filter { (Int($0.key) ?? 0) >= cutoff }
        settings.nightWakeLabels = labels
    }
}
#endif
