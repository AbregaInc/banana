import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct MorningBriefingView: View {
    #if BANANA_MODULE_WORKOUTS
    @EnvironmentObject var health: HealthKitStore
    #endif
    @EnvironmentObject var smart: SmartScheduleStore
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var music: MusicController
    #endif
    #if BANANA_MODULE_WORKOUTS
    @EnvironmentObject private var fitness: FitnessStore
    #endif
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var modules = ModuleStore.shared

    #if BANANA_MODULE_WORKOUTS
    var previewSleep: [MetricPoint]? = nil
    var previewWorkout: WorkoutEntry? = nil
    var previewVitals: (rhr: Double?, hrv: Double?)? = nil
    #endif
    var previewNextMeeting: Occurrence? = nil
    var previewGreeting: String? = nil
    var previewNow: Date? = nil
    var previewBriefing: MorningBriefingSnapshot? = nil

    #if BANANA_AI
    @ObservedObject private var briefingStore = MorningBriefingStore.shared
    @State private var copiedTrace = false
    #endif
    #if BANANA_MODULE_WORKOUTS
    @State private var sleepWeek: [MetricPoint] = []
    #endif

    private var activeBriefing: MorningBriefingSnapshot? {
        if let previewBriefing { return previewBriefing }
        #if BANANA_AI
        return briefingStore.briefing(for: previewNow ?? Date())
        #else
        return nil
        #endif
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            MacSheetHeader("Morning Briefing")
            ScrollView {
                briefingBody
            }
            .scrollBounceBehavior(.basedOnSize)
            MacSheetFooter {
                #if BANANA_AI
                Button("Ask Assistant") {
                    openAssistant(prompt: nil)
                }
                .accessibilityIdentifier("briefing.askAssistant")
                #endif
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("sheet.close")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 440, idealWidth: 480, maxWidth: .infinity,
               minHeight: 280, idealHeight: hasRichBriefingContent ? 720 : 300, maxHeight: .infinity)
        .task {
            #if BANANA_AI
            if previewBriefing == nil {
                Task { await briefingStore.refreshIfNeeded(force: false) }
            }
            #endif
            #if BANANA_MODULE_WORKOUTS
            async let night: Void = health.refreshIfStale()
            await loadSleepWeek()
            await night
            #endif
        }
        #else
        NavigationStack {
            ScrollView {
                briefingBody
            }
            .groupedPage()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if BANANA_AI
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        openAssistant(prompt: nil)
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .accessibilityLabel("Ask Assistant")
                    .accessibilityIdentifier("briefing.askAssistant")
                }
                #endif
                SheetClose { dismiss() }
            }
        }
        .task {
            #if BANANA_AI
            if previewBriefing == nil {
                Task { await briefingStore.refreshIfNeeded(force: false) }
            }
            #endif
            #if BANANA_MODULE_WORKOUTS
            async let night: Void = health.refreshIfStale()
            await loadSleepWeek()
            await night
            #endif
        }
        #endif
    }

    private var briefingBody: some View {
        #if os(macOS)
        let sectionSpacing: CGFloat = 14
        #else
        let sectionSpacing: CGFloat = 20
        #endif
        return VStack(alignment: .leading, spacing: sectionSpacing) {
            header
            if let briefing = activeBriefing {
                aiBriefingSections(briefing)
            }
            if let meeting = previewNextMeeting ?? nextMeetingToday {
                meetingCard(meeting)
            } else {
                HStack(spacing: DS.Space.m) {
                    IconTile(systemImage: "calendar", tint: DS.Palette.Feature.calendar, style: .soft, size: DS.Row.glyphTile)
                    Text("Nothing else on your schedule today.")
                        .font(.subheadline)
                        .foregroundStyle(DS.Palette.quietText)
                    Spacer(minLength: 0)
                }
                .padding(DS.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dsCard()
                .accessibilityIdentifier("briefing.noUpcomingEvents")
            }
            #if BANANA_MODULE_WORKOUTS
            if modules.includes(.workouts) || previewSleep != nil || previewWorkout != nil || previewVitals != nil {
                if !cards.isEmpty {
                    VStack(spacing: 12) { ForEach(cards.indices, id: \.self) { cards[$0] } }
                }
                LastNightCard()
                let displayedSleep = previewSleep ?? sleepWeek
                if !displayedSleep.isEmpty { SleepWeekCard(sleep: displayedSleep) }
                if let workout = previewWorkout ?? yesterdaysWorkout { yesterdaysWorkoutLink(workout) }
            }
            #endif
            #if BANANA_MODULE_PODCASTS
            if modules.includes(.podcasts), player.currentEpisode != nil {
                nowPlayingCard
            } else if music.wakePlaying != nil {
                musicWakeCard
            }
            #endif
        }
        #if os(macOS)
        .padding(.horizontal, DS.Space.xl)
        .padding(.vertical, DS.Space.l)
        #else
        .padding(DS.Space.xl)
        #endif
        .frame(maxWidth: 640, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    #if BANANA_MODULE_WORKOUTS
    private func loadSleepWeek() async {
        if health.isAvailable {
            let now = Date()
            let start = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
            let week = await health.rhythmHealth(from: start, to: now, bucket: .day)
            sleepWeek = week.sleep
        } else {
            sleepWeek = Array(health.trends.sleepHours.suffix(7))
        }
    }
    #endif

    private var header: some View {
        HStack(alignment: .top, spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text(previewGreeting ?? TodayText.greeting()).font(.largeTitle.bold())
                Text(previewNow ?? Date(), format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.title3).foregroundStyle(DS.Palette.quietText)
            }
            Spacer(minLength: 0)
            #if BANANA_AI
            if previewBriefing == nil {
                HStack(spacing: DS.Space.xs) {
                    if briefingStore.lastTrace != nil {
                        Button {
                            copyDebugTrace()
                        } label: {
                            Image(systemName: copiedTrace ? "checkmark" : "doc.on.doc")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(copiedTrace ? Color.accentColor : .secondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .help("Copy briefing debug trace")
                        .accessibilityLabel("Copy briefing debug trace")
                        .accessibilityIdentifier("briefing.copyTrace")
                    }
                    Button {
                        Task { await briefingStore.refreshIfNeeded(force: true) }
                    } label: {
                        if briefingStore.isRefreshing {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 28, height: 28)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(briefingStore.isRefreshing)
                    .accessibilityLabel("Refresh briefing")
                    .accessibilityIdentifier("briefing.refresh")
                }
            }
            #endif
        }
    }

    #if BANANA_AI
    private func copyDebugTrace() {
        guard let json = briefingStore.debugTraceJSON() else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(json, forType: .string)
        #else
        UIPasteboard.general.string = json
        #endif
        copiedTrace = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copiedTrace = false
        }
    }
    #endif

    @ViewBuilder
    private func aiBriefingSections(_ briefing: MorningBriefingSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(briefing.summary)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(briefing.generatedAt, format: .dateTime.hour().minute())
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .accessibilityIdentifier("briefing.aiSummary")

        if !briefing.needsYou.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Needs You")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(briefing.needsYou.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider().padding(.leading, DS.Space.m + DS.Row.glyphTile + DS.Space.m)
                        }
                        briefingActionRow(item)
                    }
                }
                .dsCard()
            }
            .accessibilityIdentifier("briefing.needsYou")
        }

        if !briefing.watchOuts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Watch-outs")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(Array(briefing.watchOuts.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Divider().padding(.leading, DS.Space.m + DS.Row.glyphTile + DS.Space.m)
                        }
                        briefingWatchOutRow(item)
                    }
                }
                .dsCard()
            }
            .accessibilityIdentifier("briefing.watchOuts")
        }
    }

    private func briefingActionRow(_ item: MorningBriefingActionItem) -> some View {
        let icon: String = {
            switch item.kind {
            case .email: return "envelope.fill"
            case .whatsapp: return "message.fill"
            case .calendar: return "calendar"
            case .task: return "checklist"
            case .draft: return "doc.text.fill"
            }
        }()
        let tint: Color = {
            switch item.kind {
            case .email, .draft: return DS.Palette.accent
            case .whatsapp: return DS.Palette.success
            case .calendar: return DS.Palette.Feature.calendar
            case .task: return DS.Palette.warning
            }
        }()
        return Button {
            openBriefingAction(item)
        } label: {
            HStack(spacing: DS.Space.m) {
                IconTile(systemImage: icon, tint: tint, style: .soft, size: DS.Row.glyphTile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if !item.detail.isEmpty {
                        Text(item.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
            .padding(DS.Space.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("briefing.action.\(item.id)")
    }

    private func briefingWatchOutRow(_ item: MorningBriefingWatchOut) -> some View {
        let icon: String = {
            switch item.kind {
            case .conflict: return "exclamationmark.triangle.fill"
            case .travel: return "car.fill"
            case .prep: return "doc.text.magnifyingglass"
            case .weather: return "cloud.rain.fill"
            case .recovery: return "bed.double.fill"
            }
        }()
        let tint: Color = {
            switch item.kind {
            case .conflict: return DS.Palette.danger
            case .travel, .weather: return DS.Palette.warning
            case .prep: return DS.Palette.Feature.calendar
            case .recovery: return DS.Palette.success
            }
        }()
        return HStack(spacing: DS.Space.m) {
            IconTile(systemImage: icon, tint: tint, style: .soft, size: DS.Row.glyphTile)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(DS.Space.m)
        .accessibilityIdentifier("briefing.watchOut.\(item.id)")
    }

    private func openBriefingAction(_ item: MorningBriefingActionItem) {
        switch item.kind {
        case .email, .draft:
            #if !BANANA_PUBLIC
            #if os(macOS)
            MacNavigator.shared.section = .mail
            #else
            ShellNavigation.shared.state.tab = .mail
            #endif
            if let account = item.targetAccount, let thread = item.targetThreadID {
                let id = MailConversationID(account: account.lowercased(), thread: thread)
                MailApplication.shared.pendingPushOpen = .init(conversation: id, messageID: nil)
                Task {
                    if let session = await MailApplication.shared.readySession() {
                        MailApplication.shared.pendingPushOpen = nil
                        session.openFromPush(id, hintMessageID: nil)
                    }
                }
            }
            dismiss()
            #endif
        case .whatsapp:
            #if os(macOS)
            MacNavigator.shared.section = .mail
            #else
            ShellNavigation.shared.state.tab = .mail
            #endif
            dismiss()
        case .calendar, .task:
            #if os(macOS)
            MacNavigator.shared.section = .plan
            #else
            ShellNavigation.shared.state.tab = .plan
            #endif
            dismiss()
        }
    }

    #if BANANA_AI
    private func openAssistant(prompt: String?) {
        dismiss()
        PageChrome.shared.showAssistant = true
        if let prompt, !prompt.isEmpty {
            Task { @MainActor in
                _ = await AssistantStore.shared.send(prompt)
            }
        }
    }
    #endif

    #if BANANA_MODULE_WORKOUTS
    private var cards: [AnyView] {
        var rows: [(title: String, value: String, icon: String, tint: Color)] = []
        if let rhr = previewVitals?.rhr ?? health.trends.restingHR.last?.value {
            rows.append(("Resting HR", "\(Int(rhr)) bpm", "heart.fill", DS.Palette.danger))
        }
        if let hrv = previewVitals?.hrv ?? health.trends.hrv.last?.value {
            rows.append(("HRV", "\(Int(hrv)) ms", "waveform.path.ecg", DS.Palette.success))
        }
        guard !rows.isEmpty else { return [] }
        return [AnyView(
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { index in
                    if index > 0 { Divider().padding(.leading, DS.Space.m + DS.Row.glyphTile + DS.Space.m) }
                    statRow(rows[index].title, rows[index].value, rows[index].icon, rows[index].tint)
                }
            }
            .dsCard()
        )]
    }
    #endif

    #if BANANA_MODULE_WORKOUTS
    private func statRow(_ title: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: DS.Space.m) {
            IconTile(systemImage: icon, tint: color, style: .soft, size: DS.Row.glyphTile)
            Text(title).font(.headline)
            Spacer()
            Text(value).font(.headline.monospacedDigit())
        }
        .padding(DS.Space.m)
    }
    #endif

    private func meetingCard(_ meeting: Occurrence) -> some View {
        HStack(spacing: DS.Space.m) {
            IconTile(systemImage: "calendar", tint: DS.Palette.Feature.calendar, style: .soft, size: DS.Row.glyphTile)
            VStack(alignment: .leading, spacing: 2) {
                Text(meeting.title).font(.headline).lineLimit(2)
                Text("\(TimeRangeText.time(meeting.start)) \u{00B7} \(TodayText.countdown(to: meeting.start, now: previewNow ?? Date()))")
                    .font(.subheadline).foregroundStyle(DS.Palette.quietText)
            }
            Spacer()
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }

    #if BANANA_MODULE_PODCASTS
    private var nowPlayingCard: some View {
        HStack(spacing: DS.Space.m) {
            IconTile(systemImage: player.isPlaying ? "waveform" : "pause.fill", tint: DS.Palette.Feature.wake,
                     style: .soft, size: DS.Row.glyphTile)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentEpisode?.title ?? "").font(.headline).lineLimit(2)
                Text("Wake source").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.largeTitle)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, DS.Palette.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }
    #endif

    #if BANANA_MODULE_WORKOUTS
    private func yesterdaysWorkoutLink(_ entry: WorkoutEntry) -> some View {
        #if os(macOS)
        Button {
            MacNavigator.shared.section = .workouts
            dismiss()
        } label: {
            HStack(spacing: DS.Space.m) {
                IconTile(systemImage: WorkoutActivityKind(activity: entry.activity).systemImage,
                         tint: DS.Palette.Feature.workouts, style: .soft, size: DS.Row.glyphTile)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Yesterday\u{2019}s workout").font(.headline).foregroundStyle(.primary)
                    Text(workoutLine(entry)).font(.subheadline).foregroundStyle(DS.Palette.quietText)
                }
                Spacer()
            }
            .padding(DS.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #else
        NavigationLink {
            PostWorkoutReviewView(subject: WorkoutReviewSubject(summary: entry.summary, health: entry.health))
        } label: {
            HStack(spacing: DS.Space.m) {
                IconTile(systemImage: WorkoutActivityKind(activity: entry.activity).systemImage,
                         tint: DS.Palette.Feature.workouts, style: .soft, size: DS.Row.glyphTile)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Yesterday\u{2019}s workout").font(.headline)
                    Text(workoutLine(entry)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(DS.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dsCard()
        }
        .buttonStyle(.plain)
        #endif
    }
    #endif

    #if BANANA_MODULE_WORKOUTS
    private func workoutLine(_ entry: WorkoutEntry) -> String {
        let minutes = entry.duration / 60
        return [entry.activity, minutes >= 1 ? DS.duration(minutes: minutes.rounded(.down)) : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
    #endif

    #if BANANA_MODULE_PODCASTS
    private var musicWakeCard: some View {
        HStack(spacing: DS.Space.m) {
            IconTile(systemImage: "music.note", tint: DS.Palette.Feature.wake, style: .soft, size: DS.Row.glyphTile)
            VStack(alignment: .leading, spacing: 2) {
                Text(music.wakePlaying?.title ?? "").font(.headline).lineLimit(2)
                Text("Wake music").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { music.stopWake() } label: {
                Image(systemName: "stop.circle.fill")
                    .font(.largeTitle)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, DS.Palette.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
    }
    #endif

    private var hasRichBriefingContent: Bool {
        if activeBriefing != nil { return true }
        #if BANANA_MODULE_WORKOUTS
        if modules.includes(.workouts), !cards.isEmpty || !(previewSleep ?? sleepWeek).isEmpty || (previewWorkout ?? yesterdaysWorkout) != nil {
            return true
        }
        #endif
        #if BANANA_MODULE_PODCASTS
        if modules.includes(.podcasts), player.currentEpisode != nil || music.wakePlaying != nil {
            return true
        }
        #endif
        return (previewNextMeeting ?? nextMeetingToday) != nil
    }

    private var nextMeetingToday: Occurrence? {
        Self.nextMeeting(on: Date())
    }

    @MainActor static func nextMeeting(on now: Date) -> Occurrence? {
        return OccurrenceStore.shared.occurrences(on: now)
            .filter { $0.behavior == .event && $0.hasScheduledTime && !$0.skipped && $0.start > now }
            .min { $0.start < $1.start }
    }

    #if BANANA_MODULE_WORKOUTS
    private var yesterdaysWorkout: WorkoutEntry? {
        guard let entry = WorkoutEntry.merge(summaries: fitness.summaries, health: health.workouts).first,
              entry.start > Date().addingTimeInterval(-20 * 60 * 60) else { return nil }
        return entry
    }
    #endif

}
