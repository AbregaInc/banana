#if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
import Foundation
import SwiftUI
import Darwin

/// Debug-only workload in isolated memory/disk stores. Never enables provider sync, audio or write-back.
@MainActor
final class ScaleStress: ObservableObject {
    static let shared = ScaleStress()
    @Published private(set) var ready = false
    @Published private(set) var calendarFixtureSummary = ""
    static var days: Int? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--stress-days"), args.indices.contains(i + 1),
              let days = Int(args[i + 1]), (1...365).contains(days),
              args.contains("--disable-icloud") else { return nil }
        #if os(macOS)
        guard args.contains("--ui-audit") else { return nil }
        #else
        guard VisualAuditRoute.matches(args) else { return nil }
        #endif
        return days
    }
    // Independent history sizes for native email/calendar acceptance. Absent flags preserve
    // the original component workload and its reviewed baseline exactly.
    static func count(_ flag: String, default fallback: Int, range: ClosedRange<Int>) -> Int {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag) else { return fallback }
        guard args.indices.contains(i + 1), let value = Int(args[i + 1]), range.contains(value) else {
            preconditionFailure("Invalid stress count: \(flag)")
        }
        return value
    }
    static var mailDays: Int { count("--stress-mail-days", default: days ?? 1, range: 1...365) }
    static var eventDays: Int { count("--stress-event-days", default: days ?? 1, range: 1...3650) }
    /// Opt-in action coverage; the persistent component fixture keeps its original identities.
    static var calendarActionsEnabled: Bool {
        days != nil && ProcessInfo.processInfo.arguments.contains("--stress-actionable-calendar")
    }

    static var variedCalendar: Bool {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--stress-calendar-fixture") else { return false }
        precondition(args.indices.contains(i + 1) && args[i + 1] == "varied-v1",
                     "Unknown supplementary calendar fixture")
        return true
    }

    nonisolated static func id(_ number: Int) -> UUID {
        UUID(uuidString: String(format: "51515151-0000-0000-0000-%012lld", Int64(number)))!
    }
    private var prepared = false

    private static var reportDirectory: URL {
        #if os(macOS)
        AppSupport.directory
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
    }

    private static var platform: String {
        #if os(macOS)
        "macOS; disk-paged notes and podcasts; model operations; mail fixture source"
        #elseif targetEnvironment(simulator)
        "iOS Simulator; disk-paged notes and podcasts; model operations; mail fixture source"
        #else
        "iOS physical device; disk-paged notes and podcasts; model operations; mail fixture source"
        #endif
    }

    struct Metric: Codable {
        let name: String
        let medianMS: Double
        let p95MS: Double
        let budgetMS: Double
        let checksum: Int
        // Preserve collection order: the first call and later stalls must remain distinguishable.
        var samplesMS: [Double] = []
        var diagnostics: [SampleDiagnostic]? = nil
        var passed: Bool { p95MS <= budgetMS }
    }
    struct SampleDiagnostic: Codable {
        let startUptime: Double
        let processCPUMS: Double
        let pageFaults: Int64
        let voluntaryContextSwitches: Int64
        let involuntaryContextSwitches: Int64
        let thermalState: Int
    }
    struct MemoryStage: Codable {
        let name: String
        let peakRSSMiB: Double
        let physicalFootprintMiB: Double
    }

    private static let measuresMemoryStages = ProcessInfo.processInfo.arguments.contains("--stress-memory-stages")
    private static var memoryStages: [MemoryStage] = []

    static func recordMemoryStage(_ name: String) {
        guard measuresMemoryStages else { return }
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        memoryStages.append(MemoryStage(name: name, peakRSSMiB: Double(usage.ru_maxrss) / 1_048_576,
                                        physicalFootprintMiB: MemoryLog.footprintMB()))
    }

    struct Report: Codable {
        let schemaVersion: Int
        let runID: UUID?
        let days: Int
        let emails: Int
        let events: Int
        let notes: Int
        let podcasts: Int
        let episodes: Int
        let residentMB: Double
        let physicalFootprintMB: Double
        var memoryStages: [MemoryStage]? = nil
        let metrics: [Metric]
        let passed: Bool
        let platform: String
    }

    // The workload is notes and podcasts beside the calendar: a build without them has none.
    #if BANANA_MODULE_NOTES && BANANA_MODULE_PODCASTS
    func prepare(library: PodcastLibrary, clock: PlaybackClock, smart: SmartScheduleStore) async {
        guard !prepared, let days = Self.days else { return }
        prepared = true
        Self.recordMemoryStage("beforeWorkload")
        #if targetEnvironment(simulator) && !BANANA_PUBLIC
        if MailRemovalReviewFixture.enabled {
            // This supplementary screen test supplies its own disk-backed mail.
            // Never emit stress measurements for a different workload.
            precondition(!ProcessInfo.processInfo.arguments.contains("--stress-measure") &&
                         !ProcessInfo.processInfo.arguments.contains("--stress-idle-seconds"),
                         "Removal review is a correctness fixture, not the stress workload")
            ready = true
            return
        }
        #endif
        let now = Calendar.current.startOfDay(for: Date())
        let runID = ProcessInfo.processInfo.environment["SCALE_STRESS_RUN"].flatMap(UUID.init(uuidString:))
        var metrics: [Metric] = []
        func measure(_ name: String, budget: Double, verify: () -> Void = {}, _ action: () -> Int) {
            var times: [Double] = []
            let diagnose = ProcessInfo.processInfo.arguments.contains("--stress-diagnostics")
            var diagnostics: [SampleDiagnostic] = []
            var checksum = 0
            for _ in 0..<7 {
                var before = rusage()
                if diagnose { getrusage(RUSAGE_SELF, &before) }
                let start = ProcessInfo.processInfo.systemUptime
                checksum &+= action()
                times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                if diagnose {
                    var after = rusage()
                    getrusage(RUSAGE_SELF, &after)
                    func cpuMS(_ usage: rusage) -> Double {
                        Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000
                            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
                    }
                    diagnostics.append(SampleDiagnostic(startUptime: start,
                        processCPUMS: cpuMS(after) - cpuMS(before),
                        pageFaults: Int64(after.ru_majflt - before.ru_majflt),
                        voluntaryContextSwitches: Int64(after.ru_nvcsw - before.ru_nvcsw),
                        involuntaryContextSwitches: Int64(after.ru_nivcsw - before.ru_nivcsw),
                        thermalState: ProcessInfo.processInfo.thermalState.rawValue))
                }
                verify()
            }
            let ordered = times
            times.sort()
            metrics.append(Metric(name: name, medianMS: times[3], p95MS: times[6],
                                  budgetMS: budget, checksum: checksum, samplesMS: ordered,
                                  diagnostics: diagnose ? diagnostics : nil))
        }
        let noteCount = Self.count("--stress-notes", default: days * 1_000, range: 0...365_000)
        let showCount = Self.count("--stress-podcasts", default: days * 10, range: 0...3_650)
        let episodesPerShow = Self.count("--stress-episodes-per-show", default: 1_000, range: 1...10_000)
        let notes = (0..<noteCount).map { i in
            VoiceNote(id: Self.id(i), createdAt: now.addingTimeInterval(-Double(i) * 60),
                      archivedAt: i.isMultiple(of: 5) ? now : nil, audioFilename: "",
                      transcript: "Stress note \(i): \(i.isMultiple(of: 17) ? "needle" : "ordinary") project planning and follow-up.",
                      status: .transcribed)
        }
        VoiceNoteStore.shared.injectStress(notes)
        Self.recordMemoryStage("notesInstalled")
        await library.whenLoaded()
        let catalogURL = AppSupport.directory.appendingPathComponent("podcast-catalog.sqlite")
        let shows: [Podcast]
        do {
            shows = try await Task.detached(priority: .userInitiated) {
                let catalog = try PodcastCatalog.open(at: catalogURL)
                var result: [Podcast] = []
                for show in 0..<showCount {
                    let podcast = Podcast(
                        id: Self.id(show), feedURL: URL(string: "https://stress.invalid/feed/\(show)")!,
                        title: "Stress podcast \(show)", episodes: (0..<episodesPerShow).map { episode in
                            Episode(id: "stress-\(show)-\(episode)", title: "Episode \(episode)",
                                    audioURL: URL(string: "https://stress.invalid/audio/\(show)/\(episode)")!,
                                    pubDate: now.addingTimeInterval(-Double((episode * 7919) % 1000) * 3600),
                                    duration: 1800, summary: "A deterministic episode about project planning.")
                        })
                    result.append(try catalog.stage(podcast))
                }
                return try catalog.save(result)
            }.value
        } catch { fatalError("Stress disk catalog: \(error)") }
        library.injectStress(shows)
        Self.recordMemoryStage("podcastsInstalled")
        precondition(VoiceNoteStore.shared.noteCount == noteCount)
        precondition(shows.reduce(0) { $0 + $1.episodeCount } == showCount * episodesPerShow)
        let meetings: [MeetingInfo]
        if Self.variedCalendar {
            let density = Self.count("--stress-events-per-day", default: 100, range: 1...1000)
            let fixture = FixtureStore(CalendarFixtureConfiguration(args: ["--fixture", "varied-v1", "--days", String(Self.eventDays),
                "--density", String(density), "--seed", "20261009"]), anchor: now, leadingDays: 0)
            let palette = ["#1A66D9", "#BF3340", "#26994D", "#8C40BF", "#D9731A", "#1A99A6",
                           "#B3408C", "#738026", "#4D59BF", "#A66633", "#338C73", "#8C5973"]
            let rawIDs = (0..<12).map { "stress-\($0).invalid" }
            let infoIDs = rawIDs.map(GoogleCalendarIDs.calendarInfoID)
            smart.injectPreviewCalendarColors(Dictionary(uniqueKeysWithValues: zip(infoIDs, palette)))
            meetings = fixture.byDay.keys.sorted().flatMap { fixture.byDay[$0]! }.map { event in
                MeetingInfo(start: event.start, end: event.end, coordinate: nil, address: nil,
                    isVirtual: true, title: String(event.title!.dropFirst(FixtureCalendar.names[event.calendarIndex].count + 2)),
                    eventID: Self.calendarActionsEnabled
                        ? GoogleCalendarIDs.eventInfoID(calendarID: rawIDs[event.calendarIndex], eventID: "varied-\(event.id)")
                        : "varied-\(event.id)", calendarID: infoIDs[event.calendarIndex])
            }
            var summary = fixture.fixtureSummary
            summary["anchor"] = now.timeIntervalSince1970
            summary["installedCalendarColors"] = Dictionary(uniqueKeysWithValues: zip(infoIDs, palette))
            summary["installedCalendarCounts"] = Dictionary(grouping: meetings, by: { $0.calendarID! }).mapValues(\.count)
            var installedDigest = FixtureDigest()
            for meeting in meetings {
                installedDigest.add("\(meeting.title)/\(meeting.start.timeIntervalSince1970)/\(meeting.end!.timeIntervalSince1970)/\(meeting.calendarID!)")
            }
            summary["installedContentChecksum"] = String(installedDigest.value, radix: 16)
            summary["scope"] = "Supplementary full-app timed events; legacy component fixture unchanged; no provider sync/recurrence expansion"
            let data = try! JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
            calendarFixtureSummary = String(decoding: data, as: UTF8.self)
            try! data.write(to: Self.reportDirectory.appendingPathComponent("scale-calendar-fixture.json"), options: .atomic)
        } else {
            precondition(!ProcessInfo.processInfo.arguments.contains("--stress-events-per-day"),
                         "Density overrides require the supplementary varied-v1 fixture")
            meetings = (0..<(Self.eventDays * 100)).map { i in
                let start = now.addingTimeInterval(Double(i / 100) * 86400 + Double(i % 100) * 600)
                return MeetingInfo(start: start, end: start.addingTimeInterval(i.isMultiple(of: 10) ? 86400 : 1800),
                                   coordinate: nil, address: nil, isVirtual: true,
                                   title: "Stress event \(i)", eventID: Self.calendarActionsEnabled
                                    ? GoogleCalendarIDs.eventInfoID(calendarID: "stress.invalid", eventID: "stress-event-\(i)")
                                    : "stress-event-\(i)")
            }
        }
        var allDay: [MeetingInfo] = []
        if ProcessInfo.processInfo.arguments.contains("--stress-calendar-day-bands") {
            // Supplement the existing timed workload with different all-day bands on the
            // two adjacent pages. The original stress suite keeps precisely its timed set.
            let calendar = Calendar.current
            for offset in [1, 2] {
                let start = calendar.date(byAdding: .day, value: offset, to: now)!
                let end = calendar.date(byAdding: .day, value: 1, to: start)!
                for item in 1...(offset == 1 ? 1 : 5) {
                    allDay.append(MeetingInfo(start: start, end: end, coordinate: nil, address: nil,
                        isVirtual: false, title: "Calendar workshop \(offset)-\(item)",
                        eventID: "stress-workshop-\(offset)-\(item)", isAllDay: true))
                }
            }
        }
        OccurrenceStore.shared.injectStress(meetings, allDay: allDay)
        Self.recordMemoryStage("calendarInstalled")
        #if STRESS_DEVICE_AUDIT && os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--stress-calendar-snapshot-work") {
            try! await Self.measureCalendarSnapshotWork(OccurrenceStore.shared.occurrences, from: now,
                to: Self.reportDirectory.appendingPathComponent("calendar-snapshot-work.json"))
        }
        #endif
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--stress-plan-attention") {
            try! PlanAttentionBenchmark.run(events: OccurrenceStore.shared.occurrences,
                                            to: Self.reportDirectory.appendingPathComponent("plan-attention.json"))
        }
        #endif
        #if !BANANA_PUBLIC
        guard let mail = MailSession.shared?.source as? MailFixtureSource else {
            fatalError("Stress route requires the fixture mail source")
        }
        #if STRESS_DEVICE_AUDIT && os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--stress-mail-disk-reader") {
            try! await MailDiskReaderFixture.install(in: mail, root: AppSupport.directory.appendingPathComponent("reader-store"))
        }
        #endif
        #endif
        // Every section is loaded together, even when only one tab is visible.
        if ProcessInfo.processInfo.arguments.contains("--stress-measure") {
            Self.recordMemoryStage("beforeOperations")
            #if !BANANA_PUBLIC
            precondition(mail.threads.count == Self.mailDays * 2_000, "The requested mailbox must be installed")
            measure("mail.firstPage", budget: 50) {
                mail.cachedFirstPage(MailScope(place: .mailbox(.inbox)))!.rows.count
            }
            let standardTarget = MailConversationID(account: MailFixtureConversations.account, thread: "stress-0")
            let scope = MailScope(place: .mailbox(.inbox))
            let target = mail.threads[standardTarget] == nil
                ? mail.cachedFirstPage(scope)!.rows[0].id : standardTarget
            var read = !mail.threads[target]!.row.isUnread
            measure("mail.readMutation", budget: 100, verify: {
                precondition(mail.threads[target]?.row.isUnread == !read, "The measured Mail action must change the row")
            }) {
                read.toggle()
                _ = mail.apply(.read(read), to: .conversations([target]))
                return mail.cachedFirstPage(scope)!.rows.count
            }
            #endif
            measure("calendar.visibleWeek", budget: 16) {
                OccurrenceStore.shared.planningWindow(from: now, to: now.addingTimeInterval(7 * 86400)).count
            }
            measure("calendar.day", budget: 8) {
                OccurrenceStore.shared.occurrences(on: now).count
            }
            measure("notes.search", budget: 100) {
                VoiceNoteStore.shared.matchingNotes(search: "needle", archived: false).count
            }
            measure("notes.browse", budget: 16) {
                VoiceNoteStore.shared.matchingNotes(search: "", archived: false).count
            }
            measure("podcasts.nextAcrossCatalog", budget: 100) {
                library.podcasts.reduce(0) { $0 + ($1.nextEpisode() == nil ? 0 : 1) }
            }
            measure("podcasts.downloadCandidates", budget: 100) {
                library.podcasts.reduce(0) { $0 + $1.nextUnplayed(3).count }
            }
            Self.recordMemoryStage("afterOperations")
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            let report = Report(schemaVersion: 1, runID: runID, days: days, emails: Self.mailDays * 2_000,
                                events: meetings.count, notes: notes.count, podcasts: shows.count,
                                episodes: shows.count * episodesPerShow, residentMB: Double(usage.ru_maxrss) / 1_048_576,
                                physicalFootprintMB: MemoryLog.footprintMB(),
                                memoryStages: Self.measuresMemoryStages ? Self.memoryStages : nil,
                                metrics: metrics, passed: metrics.allSatisfy(\.passed),
                                platform: Self.platform)
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let url = Self.reportDirectory.appendingPathComponent("scale-stress.json")
                try encoder.encode(report).write(to: url, options: .atomic)
                print("SCALE_STRESS_RESULT \(url.path)")
            } catch { assertionFailure("Stress report: \(error)") }
        }
        print("SCALE_STRESS_READY \(AppSupport.directory.path)")
        ready = true
        let arguments = ProcessInfo.processInfo.arguments
        #if STRESS_DEVICE_AUDIT && os(iOS) && !BANANA_PUBLIC
        if arguments.contains("--stress-mail-command-open"), arguments.contains("--stress-mail-disk-reader"),
           let session = MailSession.shared {
            Task { await MailDiskReaderFixture.measureOpen(in: session, directory: Self.reportDirectory) }
        }
        #endif
        #if os(iOS) && (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT)
        if arguments.contains("--stress-calendar-updates") {
            Task { await StationaryCalendarProbe.run(reportDirectory: Self.reportDirectory) }
        }
        if let index = arguments.firstIndex(of: "--stress-calendar-foreground-rename"), arguments.indices.contains(index + 2) {
            Task { await StationaryCalendarProbe.publishOnForeground(title: arguments[index + 1], edit: .rename(arguments[index + 2]),
                                                                     reportDirectory: Self.reportDirectory) }
        }
        if let index = arguments.firstIndex(of: "--stress-calendar-foreground-move"), arguments.indices.contains(index + 2),
           let minute = Int(arguments[index + 2]) {
            Task { await StationaryCalendarProbe.publishOnForeground(title: arguments[index + 1], edit: .move(minuteOfDay: minute),
                                                                     reportDirectory: Self.reportDirectory) }
        }
        if let index = arguments.firstIndex(of: "--stress-calendar-foreground-join"), arguments.indices.contains(index + 1) {
            Task { await StationaryCalendarProbe.publishOnForeground(title: arguments[index + 1], edit: .addJoinLink,
                                                                     reportDirectory: Self.reportDirectory) }
        }
        #endif
        if let flag = arguments.firstIndex(of: "--stress-idle-seconds"), arguments.indices.contains(flag + 1),
           let seconds = Int(arguments[flag + 1]), (1...60).contains(seconds) {
            // Exclude initial layout/paging, then inject a 10 Hz playhead without playing audio.
            // The large list roots should not observe this high-frequency publisher at all.
            try? await Task.sleep(for: .seconds(5))
            let before = RenderStats.lifetimeSnapshot()
            let publishLibrary = arguments.contains("--stress-library-publications")
            let started = ProcessInfo.processInfo.systemUptime
            for _ in 0..<(seconds * 10) {
                if publishLibrary { library.objectWillChange.send() }
                clock.time += 0.1
                try? await Task.sleep(for: .milliseconds(100))
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let counts = RenderStats.lifetimeSnapshot().mapValues { $0 }
            let rates = counts.mapValues { Double($0) }
                .map { key, value in (key, (value - Double(before[key, default: 0])) / elapsed) }
            let watched = Set(["RootView", "PlannerTab", "WeekView", "TodayView", "NotesView", "PodcastsView", "PodcastDetailView", "MailSection"])
            let expectedRoot = arguments.contains("--library") ? "PodcastsView"
                : arguments.contains("--plan") ? "PlannerTab"
                : arguments.contains("--mail") ? "MailSection" : "NotesView"
            let observedRoot = counts[expectedRoot, default: 0] > 0
            let storms = rates.filter { watched.contains($0.0) && $0.1 > 2 }
            var report: [String: Any] = ["seconds": elapsed, "clockTicks": seconds * 10,
                "rendersPerSecond": Dictionary(uniqueKeysWithValues: rates),
                "budgetRendersPerSecond": 2, "observedRoot": observedRoot, "passed": storms.isEmpty && observedRoot]
            if publishLibrary {
                let observed = counts["library↻", default: 0] - before["library↻", default: 0]
                report["observedLibraryPublications"] = observed
                report["passed"] = storms.isEmpty && observedRoot && observed >= seconds * 10
            }
            if let runID { report["runID"] = runID.uuidString }
            if arguments.contains("--calendar-artwork-profile") {
                let preparation = CalendarArtworkPreparation.shared
                var artwork = preparation.cache.preparationReport()
                artwork["consumerPixelBytes"] = preparation.consumers.retainedBytes
                artwork["consumerPixelLimit"] = preparation.consumers.limit
                artwork["pendingJobs"] = preparation.pendingCount
                artwork["queueRejections"] = preparation.queueRejections
                artwork["queueAdmissionDeferrals"] = preparation.queueAdmissionDeferrals
                artwork["queueRejectedTitles"] = preparation.queueRejectedTitles
                artwork["preparedPolicyEnabled"] = CalendarPreparedArtwork.enabled
                report["calendarArtwork"] = artwork
            }
            let url = Self.reportDirectory.appendingPathComponent("scale-idle.json")
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic) }
            catch { assertionFailure("Stress idle report: \(error)") }
        }
    }
    #endif
}

struct ScaleStressBadge: View {
    @ObservedObject private var stress = ScaleStress.shared
    var body: some View {
        if ScaleStress.days != nil {
            Text(stress.ready ? "Stress ready" : "Loading stress data")
                .font(.caption2).padding(3).background(.regularMaterial)
                .accessibilityIdentifier(stress.ready ? "stress.ready" : "stress.loading")
                .accessibilityValue(stress.calendarFixtureSummary)
                .allowsHitTesting(false)
        }
    }
}
#endif

#if DEBUG && STRESS_DEVICE_AUDIT && os(iOS)
extension ScaleStress {
    /// The extra work a Day or Week snapshot used to do after obtaining its ordered events.
    /// Run on explicitly requested synthetic fixtures only.
    static func measureCalendarSnapshotWork(_ events: [Occurrence], from start: Date, to file: URL) async throws {
        let calendar = Calendar.current
        let dates = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        let week = dates.map { DayColumn.occurrences(events, on: $0, calendar: calendar) }
        let reverse = ProcessInfo.processInfo.arguments.contains("--stress-reverse-comparison")
        var samples: [[String: Any]] = []
        var checksum = 0
        for width in [1, 3, 7] {
            let days = week.prefix(width)
            let expected = Array(days.flatMap { $0.map(\.id) }.prefix(200))
            for trial in 0..<12 {
                for step in 0..<6 {
                    let offset = (trial + step) % 6
                    let mode = reverse ? 5 - offset : offset
                    let begins = ProcessInfo.processInfo.systemUptime
                    if mode < 3 {
                        for items in days { checksum &+= items.hashValue }
                    }
                    let ids: [String]
                    if mode % 3 == 0 {
                        ids = Array(days.flatMap { $0.map(\.id) }.prefix(200))
                    } else if mode % 3 == 1 {
                        ids = days.joined().prefix(200).map(\.id)
                    } else {
                        ids = ProblemReportCenter.reportedCalendarIDs(days)
                    }
                    let elapsed = (ProcessInfo.processInfo.systemUptime - begins) * 1000
                    precondition(ids == expected)
                    samples.append(["width": width, "items": days.reduce(0) { $0 + $1.count },
                                    "reported": ids.count, "hashesItems": mode < 3,
                                    "boundsIDs": mode % 3 != 0, "idMode": ["all", "flattened", "bounded slices"][mode % 3], "trial": trial, "ms": elapsed])
                    await Task.yield()
                }
            }
        }
        let args = ProcessInfo.processInfo.arguments
        let run = args.firstIndex(of: "--stress-calendar-snapshot-run").flatMap { args.dropFirst($0 + 1).first }
        let output: [String: Any] = ["run": run ?? "local", "samples": samples, "hashSink": checksum, "thermal": ProcessInfo.processInfo.thermalState.rawValue]
        try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]).write(to: file, options: .atomic)
    }
}
#endif
