import SwiftUI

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

    #if BANANA_MODULE_WORKOUTS
    @State private var sleepWeek: [MetricPoint] = []
    #endif

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            MacSheetHeader("Morning Briefing")
            ScrollView {
                briefingBody
            }
            .scrollBounceBehavior(.basedOnSize)
            MacSheetFooter {
                Button("Done") { dismiss() }
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("sheet.close")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 440, idealWidth: 480, maxWidth: .infinity,
               minHeight: 280, idealHeight: hasRichBriefingContent ? 720 : 300, maxHeight: .infinity)
        #if BANANA_MODULE_WORKOUTS
        .task {
            async let night: Void = health.refreshIfStale()
            await loadSleepWeek()
            await night
        }
        #endif
        #else
        NavigationStack {
            ScrollView {
                briefingBody
            }
            .groupedPage()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                SheetClose { dismiss() }
            }
        }
        #if BANANA_MODULE_WORKOUTS
        .task {
            async let night: Void = health.refreshIfStale()
            await loadSleepWeek()
            await night
        }
        #endif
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
        VStack(alignment: .leading, spacing: 4) {
            Text(previewGreeting ?? TodayText.greeting()).font(.largeTitle.bold())
            Text(previewNow ?? Date(), format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.title3).foregroundStyle(DS.Palette.quietText)
        }
    }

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
