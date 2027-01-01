import SwiftUI
#if os(macOS)
import AppKit
import Darwin
#endif

#if DEBUG && os(iOS)
enum VisualAuditRoute {
    static let flags: Set<String> = [
        "--src-sleep", "--morning", "--ui-preview", "--listenmap", "--rhythm",
        "--routines", "--trim", "--transcript-demo", "--voicenote-demo", "--day",
        "--week", "--plan", "--smart", "--runmap", "--dummy-health", "--workout",
        "--library", "--library-detail", "--notes", "--new-calendar-event", "--verify-flight-boarding",
        "--workout-review", "--workout-detail", "--wellness", "--widgets", "--availability", "--place-picker", "--settings", "--weather-detail", "--event-detail", "--event-editor", "--now-playing", "--sleep",
        "--trends", "--trend", "--scan-correct-preview", "--my-foods", "--energy-balance",
        "--food-search", "--booking-preview", "--calendar-settings-preview", "--speech-lab", "--mail", "--assistant-test", "--assistant-real-test", "--assistant-card-alignment"
    ]
    static func matches(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains { flags.contains($0) }
    }
}
#endif

@main
struct BananaApp: App {
    #if DEBUG
    private let calendarRig: Void = CalendarRig.prepareIfRequested()
    #endif
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    #endif

    @StateObject private var store = AlarmStore()
    #if BANANA_MODULE_WORKOUTS
    @StateObject private var health = HealthKitStore()
    #endif
    private let smart = SmartScheduleStore.shared
    #if BANANA_MODULE_WORKOUTS
    private let fitness = FitnessStore.shared
    #endif
    #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
    private let connectivity = PhoneConnectivity.shared
    #endif
    @StateObject private var settings = AppSettings()
    #if BANANA_MODULE_PODCASTS
    @StateObject private var history = ListenHistoryStore()
    #endif
    @StateObject private var onboarding = OnboardingStore()
    #if BANANA_MODULE_FOOD
    @StateObject private var wellness = WellnessStore.shared
    #endif
    private let routines = RoutineStore.shared

    #if BANANA_MODULE_PODCASTS
    private let library = WakeCoordinator.shared.library
    private let player = WakeCoordinator.shared.player
    #endif
    private let wake = WakeStore.shared
    #if BANANA_MODULE_PODCASTS
    private let music = WakeCoordinator.shared.music
    private let downloads = WakeCoordinator.shared.downloads
    private let skipPlans = WakeCoordinator.shared.skipPlans
    #endif

    init() {
        #if os(macOS)
        MainActor.assumeIsolated {
            MacWindowRestorationController.shared.registerSystemDefaults()
        }
        #endif
        #if STRESS_DEVICE_AUDIT
        PhysicalStressReview.requireValidLaunch()
        #endif
        #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
        ScaleStress.recordMemoryStage("appInit")
        if ScaleStress.days != nil,
           let initialMode = ProcessInfo.processInfo.environment["STRESS_INITIAL_PLAN_MODE"],
           PlanMode(rawValue: initialMode) != nil {
            UserDefaults.standard.set(initialMode, forKey: "planMode")
        }
        #endif
        #if DEBUG && os(macOS)
        if MailKeyDriver.requested || ProcessInfo.processInfo.arguments.contains("--snapshot-quietly") { MainActor.assumeIsolated { MailKeyDriver.prepareProcess() } }
        #endif
        #if os(iOS)
        #if BANANA_FEATURE_VOICE
        KeyboardDictation.shared.observe()
        #endif
        UISegmentedControl.appearance(whenContainedInInstancesOf: [UINavigationBar.self])
            .apportionsSegmentWidthsByContent = true
        #endif
        #if BANANA_AI
        AppleFoundationModel.report = { outcome, duration, streamed, first in
            PerformanceTelemetry.shared.record(["operation": "inference", "name": "apple-foundation",
                                                "engine": "apple-foundation", "outcome": outcome,
                                                "duration": PerformanceSummary.milliseconds(duration),
                                                "ttft": PerformanceSummary.firstToken(first, streaming: streamed)])
        }
        #endif
        #if BANANA_FEATURE_VOICE
        VoiceSession.diagnostics = { event, detail in PlaybackDiagnostics.shared.log(event, detail) }
        VoiceSession.prepareAudio = {
            #if os(iOS) && BANANA_MODULE_NOTES
            guard !VoiceNoteStore.shared.isRecording else { throw VoiceFailure.busy }
            #endif
            #if BANANA_MODULE_PODCASTS
            let player = WakeCoordinator.shared.player
            if player.isPlaying { player.setPlaying(false, reason: "dictation") }
            #endif
        }
        #endif
        #if os(macOS) && !PI_DEVELOPMENT
        let macDefaultsMigrationKey = "didMigrateMacBundleDefaults"
        if !UserDefaults.standard.bool(forKey: macDefaultsMigrationKey),
           let legacyDomain = AppVariant.legacyMacBundleID(Bundle.main.bundleIdentifier) {
            for (key, value) in UserDefaults.standard.persistentDomain(forName: legacyDomain) ?? [:]
            where UserDefaults.standard.object(forKey: key) == nil {
                UserDefaults.standard.set(value, forKey: key)
            }
            UserDefaults.standard.set(true, forKey: macDefaultsMigrationKey)
        }
        MenuBarAgendaSetting.migrateLegacyKey()
        #endif
        DiagnosticJournal.shared.startProcessSession(attributes: [
            "app": "Banana",
            "version": Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "build": Bundle.main.object(
                forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
        ])
        LaunchClock.mark("app.init.body")
        #if !STRESS_DEVICE_AUDIT
        MainActor.assumeIsolated {
            if CloudModelGuard.checkAtLaunch() {
                PlaybackDiagnostics.shared.log("🧠 cloud model", "took the app down last time; on-device only on iOS \(CloudModelGuard.osBuild)")
            }
            ControlChangeReporter.connectToSpace()
            #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
            PhoneConnectivity.shared.fitnessStore = FitnessStore.shared
            PhoneConnectivity.shared.activate()
            #endif
            #if BANANA_MODULE_PODCASTS
            TranscriptCoordinator.shared.registerBackgroundTasks()
            OvernightRefresh.register()
            #endif
            CalendarWriteBackRefresh.register()
            MailBackgroundRefresh.register()
            AppNotificationDelegate.register()
            #if BANANA_MODULE_FOOD
            MealPhotoScanner.register()
            #if os(iOS)
            MealPhotoNotifications.register()
            MealEstimateCatchUp.register()
            MealPhotoNotifications.onAnswered = {
                Task { @MainActor in
                    await WellnessStore.shared.whenLoaded()
                    MealBacklogProcessor.shared.startIfNeeded(wellness: .shared)
                }
            }
            #endif
            #endif
        }
        #endif
        PlaybackDiagnostics.shared.noteLaunch()
        MainActor.assumeIsolated { ActionBadges.shared.start() }
        MainActor.assumeIsolated {
            ModuleStore.shared.settleForExistingInstall(
                onboardingCompleted: UserDefaults.standard.bool(forKey: "onboardingCompleted"))
        }
        MainActor.assumeIsolated { PerfWatchdog.start() }
        #if os(iOS)
        Metrics.start()
        #endif
        MainActor.assumeIsolated { ProblemReporter.start() }
        MainActor.assumeIsolated { DiagnosticReports.start() }
        MainActor.assumeIsolated { ServiceUploads.start() }
        #if DEBUG && os(iOS)
        if FrameProbe.isRequested {
            MainActor.assumeIsolated { FrameProbe.start(label: "session") }
        }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--storm-selftest") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                for _ in 0..<800 {
                    OccurrenceStore.shared.objectWillChange.send()
                    try? await Task.sleep(for: .milliseconds(8))
                }
            }
        }
        #if BANANA_MODULE_PODCASTS
        if ProcessInfo.processInfo.arguments.contains("--library-publish-regression") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                for _ in 0..<120 {
                    WakeCoordinator.shared.library.objectWillChange.send()
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("--reset-day-scroll-offset") {
            UserDefaults.standard.set(0.0, forKey: "mobileDayScrollOffset")
        }
        #if os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--day-cache-backfill-regression") {
            MainActor.assumeIsolated {
                OccurrenceStore.shared.injectDayCacheBackfillRegression()
            }
        }
        #endif
        #endif
        #if DEBUG && os(macOS)
        if ProcessInfo.processInfo.arguments.contains("--ui-audit") {
            MainActor.assumeIsolated {
                if SmartScheduleStore.isStoreCapture && MailKeyDriver.requested {
                    smart.calendarAuthorized = true
                    injectInstalledMacVisualAuditSamples()
                } else {
                    injectMacVisualAuditSamples()
                    OccurrenceStore.shared.injectSampleForPreview(
                        meetings: smart.todayMeetings,
                        lateCueHour: 20)
                }
            }
        }
        #endif

        #if DEBUG && os(iOS)
        TimelineVerification.runIfRequested()
        CPUVerification.runIfRequested()
        #if BANANA_MODULE_PODCASTS
        PlaybackVerification.runIfRequested()
        #endif
        #if BANANA_MODULE_WORKOUTS
        FitnessBatchVerification.runIfRequested()
        #endif
        #endif
        #if DEBUG
        #if BANANA_MODULE_PODCASTS
        DownloadVerification.runIfRequested()
        #endif
        #endif
        #if os(macOS)
        GoogleRoundTripProbe.runIfRequested()
        #endif
        #if os(macOS)
        if !CalendarWriteBack.isDiagnosticLaunch && !isCalendarRig {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                JoinMeetingHotKey.shared.register()
                MenuBarAgendaItem.shared.start(smart: SmartScheduleStore.shared)
                #if BANANA_FEATURE_VOICE
                DictationPreparation.shared.observe()
                SystemDictationController.shared.startIfEnabled()
                #if BANANA_MODULE_NOTES
                MacMeetingMonitor.shared.start(smart: SmartScheduleStore.shared)
                #endif
                #endif
            }
        }
        #endif
        #if DEBUG && os(macOS) && BANANA_AI
        MainActor.assumeIsolated { AssistantVerification.scheduleHeadlessIfRequested() }
        #endif
        #if DEBUG && os(iOS)
        MainActor.assumeIsolated { CalendarRigDriver.startIfRequested() }
        #endif
        LaunchClock.mark("app.init.done")
    }

    var body: some Scene {
        mainScene
        #if os(macOS)
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        Window("WhatsApp account", id: WhatsAppSetupWindow.id) {
            WhatsAppSetupWindow()
        }
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .commandsRemoved()
        #endif
        Settings {
            configured(SettingsView().toastHost())
        }
        .windowToolbarStyle(.unified)
        #endif
    }

    private var isCalendarRig: Bool {
        #if DEBUG
        CalendarRig.isRequested
        #else
        false
        #endif
    }

    #if DEBUG && os(macOS)
    private func hostCalendarRig() {
        guard CalendarRig.isRequested else { return }
        CalendarRigDriver.host { NSHostingView(rootView: AnyView(configuredRoot)) }
    }
    #endif

    @ViewBuilder
    private var mainSceneContent: some View {
        #if PI_DEVELOPMENT
        if AppSupport.isPiHeadlessVerification {
            Color.clear
        } else if ProcessInfo.processInfo.arguments.contains("--assistant-test") || ProcessInfo.processInfo.arguments.contains("--assistant-real-test") {
            #if BANANA_AI
            configured(AssistantView())
            #else
            configuredPlatformRoot
            #endif
        } else {
            #if DEBUG && os(iOS)
            if ProcessInfo.processInfo.arguments.contains("--device-design-review") && isVisualAuditLaunch {
                configuredPlatformRoot
                    .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--design-dark") ? .dark : .light)
                    .task {
                        await wellness.whenLoaded()
                        injectVisualAuditSamples()
                    }
            } else {
                configuredPlatformRoot.task { await wireUpPiApp() }
            }
            #else
            configuredPlatformRoot.task { await wireUpPiApp() }
            #endif
        }
        #elseif PERFORMANCE_TESTING && os(iOS)
        if PerformanceScenarioRunner.isRequested {
            configured(PerformanceScenarioView())
                .task {
                    if PerformanceScenarioRunner.requestedScenarioID == "playback.local" {
                        await wireUp()
                    }
                    await PerformanceScenarioRunner.runRequested(
                        library: library,
                        player: player,
                        downloads: downloads,
                        smart: smart,
                        routines: routines,
                        health: health,
                        occurrences: OccurrenceStore.shared)
                }
        } else {
            configuredRoot
        }
        #elseif DEBUG && os(iOS)
        if ProcessInfo.processInfo.arguments.contains("--assistant-test") || ProcessInfo.processInfo.arguments.contains("--assistant-real-test") {
            #if BANANA_AI
            configured(AssistantView())
            #else
            configuredPlatformRoot
            #endif
        } else if ProcessInfo.processInfo.arguments.contains("--verify-timeline") {
            VerificationView()
        } else if ProcessInfo.processInfo.arguments.contains("--occurrences") {
            OccurrenceDebugView()
        } else if ProcessInfo.processInfo.arguments.contains("--day-real-calendar") {
            configured(WeekView(dayMode: true))
        } else if isVisualAuditLaunch {
            configuredPlatformRoot
                .task {
                    injectVisualAuditSamples()
                    #if (targetEnvironment(simulator) || STRESS_DEVICE_AUDIT) && BANANA_MODULE_NOTES && BANANA_MODULE_PODCASTS
                    await ScaleStress.shared.prepare(library: library, clock: player.clock, smart: smart)
                    #endif
                }
                #if targetEnvironment(simulator) || STRESS_DEVICE_AUDIT
                .overlay(alignment: .bottomTrailing) { ScaleStressBadge() }
                #endif
        } else {
            configuredRoot
        }
        #elseif DEBUG && os(macOS)
        if ProcessInfo.processInfo.arguments.contains("--assistant-test") || ProcessInfo.processInfo.arguments.contains("--assistant-real-test") {
            #if BANANA_AI
            configured(AssistantView())
            #else
            configuredPlatformRoot
            #endif
        } else if MailKeyDriver.requested || CalendarRig.isRequested {
            Color.clear
        } else if let outputURL = routineEditorSnapshotURL {
            configured(MacRoutineEditorSnapshotHarness(outputURL: outputURL))
        } else if let outputURL = appStoreSnapshotURL {
            if ProcessInfo.processInfo.arguments.contains("--snapshot-view") {
                Color.clear
            } else {
                configured(MacAppStoreSnapshotHarness(outputURL: outputURL))
            }
        } else if let outputURL = debugOutputURL(after: "--snapshot-workout-review") {
            #if BANANA_MODULE_WORKOUTS
            configured(MacWorkoutReviewSnapshotHarness(outputURL: outputURL))
            #else
            let _ = outputURL
            #endif
        } else if ProcessInfo.processInfo.arguments.contains("--ui-audit") {
            configuredPlatformRoot
                .task {
                    injectInstalledMacVisualAuditSamples()
                    #if BANANA_MODULE_NOTES && BANANA_MODULE_PODCASTS
                    await ScaleStress.shared.prepare(library: library, clock: player.clock, smart: smart)
                    #endif
                }
                .overlay(alignment: .bottomTrailing) { ScaleStressBadge() }
        } else {
            configuredRoot
        }
        #else
        configuredRoot
        #endif
    }

    private var mainScene: some Scene {
        #if DEBUG && os(macOS)
        let _ = scheduleHeadlessAppStoreSnapshotIfNeeded()
        let _ = MailKeyDriver.startIfNeeded(root: AnyView(configuredPlatformRoot))
        let _ = hostCalendarRig()
        #endif
        #if os(macOS)
        let _ = wireUpEvenWithoutAWindow()
        let scene = Window("Banana", id: MacMainWindow.id) {
            mainSceneContent
        }
        .restorationBehavior(.automatic)
        .defaultSize(width: 1120, height: 780)
        .windowResizability(.contentMinSize)
        .windowIdealSize(.maximum)
        .commands { MacCommands() }
        #if DEBUG
        return scene
            .defaultLaunchBehavior(MailKeyDriver.requested || CalendarRig.isRequested ? .suppressed : .automatic)
        #else
        return scene
        #endif
        #else
        return WindowGroup {
            mainSceneContent
        }
        #endif
    }

    #if DEBUG
    @MainActor
    private func applyStoreCaptureExtras(_ arguments: [String]) {
        guard SmartScheduleStore.isStoreCapture else { return }
        #if BANANA_AI && os(iOS) && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if arguments.contains("--assistant-canned")
            || arguments.contains("--settings-desktop-link")
            || arguments.contains(where: { $0.hasPrefix("--desktop-link-preview=") }) {
            DesktopAssistantLink.shared.injectStoreCapturePairing()
        }
        #endif
        if let index = arguments.firstIndex(of: "--search-text"), index + 1 < arguments.count {
            let words = arguments[index + 1]
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                ShellSearch.shared.text = words
            }
        }
        #if BANANA_AI
        if arguments.contains("--assistant-canned") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                ShellAssistant.open()
            }
        }
        #endif
    }
    #endif

    #if DEBUG && os(macOS)
    private static var appStoreSnapshotScheduled = false

    private var routineEditorSnapshotURL: URL? {
        debugOutputURL(after: "--snapshot-routine-editor")
    }

    private var appStoreSnapshotURL: URL? {
        debugOutputURL(after: "--snapshot-app-store")
    }

    @MainActor
    private func scheduleHeadlessAppStoreSnapshotIfNeeded() {
        guard let outputURL = appStoreSnapshotURL,
              !Self.appStoreSnapshotScheduled else { return }
        Self.appStoreSnapshotScheduled = true
        if let flag = ProcessInfo.processInfo.arguments.firstIndex(of: "--appearance"),
           ProcessInfo.processInfo.arguments.indices.contains(flag + 1) {
            NSApp.appearance = NSAppearance(named: ProcessInfo.processInfo.arguments[flag + 1] == "light" ? .aqua : .darkAqua)
        }
        injectMacVisualAuditSamples()
        OccurrenceStore.shared.injectSampleForPreview(meetings: smart.todayMeetings)

        Task { @MainActor in
            let arguments = ProcessInfo.processInfo.arguments
            let compactWindow = arguments.contains("--compact-window")
            var captureWidth: CGFloat = compactWindow ? 942 : 1120
            var captureHeight: CGFloat = compactWindow ? 655 : 780
            if let flag = arguments.firstIndex(of: "--capture-width"),
               arguments.indices.contains(flag + 1), let override = Double(arguments[flag + 1]) {
                captureWidth = CGFloat(min(max(override, 240), 4000))
            }
            if let flag = arguments.firstIndex(of: "--capture-height"),
               arguments.indices.contains(flag + 1), let override = Double(arguments[flag + 1]) {
                captureHeight = CGFloat(min(max(override, 200), 6000))
            }
            let content: AnyView
            if let flag = arguments.firstIndex(of: "--snapshot-view"), arguments.indices.contains(flag + 1),
               let view = MacDebugSnapshotViews.view(named: arguments[flag + 1], smart: smart) {
                content = AnyView(
                    ZStack {
                        Color(nsColor: .windowBackgroundColor)
                        configured(view)
                    }
                    .frame(width: captureWidth, height: captureHeight)
                )
            } else if arguments.contains("--mac-new-event") {
                content = AnyView(
                    ZStack {
                        Color(nsColor: .windowBackgroundColor)
                        configured(NewCalendarEventSheet())
                    }
                    .frame(width: captureWidth, height: captureHeight)
                )
            } else {
                content = AnyView(configuredPlatformRoot.frame(width: captureWidth, height: captureHeight))
            }
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: captureWidth, height: captureHeight),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Banana"
            window.contentView = hosting
            if arguments.contains("--snapshot-quietly") {
                window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
                window.alphaValue = 0
                window.orderBack(nil)
            } else {
                window.center()
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
                NSApp.activate()
            }
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let captureDelay: Int
            if arguments.contains("--storm-selftest") {
                captureDelay = 11_000
            } else if let flag = arguments.firstIndex(of: "--snapshot-delay"),
                      arguments.indices.contains(flag + 1), let override = Int(arguments[flag + 1]) {
                captureDelay = min(max(override, 0), 60_000)
            } else {
                captureDelay = 1_000
            }
            try? await Task.sleep(for: .milliseconds(captureDelay))
            window.displayIfNeeded()

            guard let contentView = window.contentView,
                  let view = contentView.superview ?? window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                fputs("App Store snapshot failed: no offscreen backing store\n", stderr)
                exit(EXIT_FAILURE)
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                fputs("App Store snapshot failed: PNG encoding\n", stderr)
                exit(EXIT_FAILURE)
            }
            do {
                try FileManager.default.createDirectory(
                    at: outputURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try png.write(to: outputURL, options: .atomic)
                fputs("App Store snapshot: \(outputURL.path(percentEncoded: false))\n", stderr)
                exit(EXIT_SUCCESS)
            } catch {
                fputs("App Store snapshot failed: \(error)\n", stderr)
                exit(EXIT_FAILURE)
            }
        }
    }

    private func debugOutputURL(after flagName: String) -> URL? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: flagName),
              arguments.indices.contains(flag + 1) else { return nil }
        return URL(filePath: arguments[flag + 1])
    }

    @MainActor
    private func injectMacVisualAuditSamples() {
        routines.injectSampleForPreview()
        #if BANANA_MODULE_WORKOUTS
        fitness.injectSampleForPreview()
        Task { [fitness] in
            await fitness.whenLoaded()
            fitness.injectSampleForPreview()
        }
        #endif
        #if BANANA_MODULE_PODCASTS
        history.injectSampleForPreview()
        library.injectSampleForPreview()
        #endif
        WeatherStore.shared.injectSampleForPreview()
        smart.injectSampleAgenda(anchoredToBusinessHours: true)
        if ProcessInfo.processInfo.arguments.contains("--event-states-sample") {
            smart.injectEventStateSamples()
        }
        if ProcessInfo.processInfo.arguments.contains("--trip-sample") {
            smart.injectTripSample()
        }
        #if BANANA_MODULE_NOTES
        VoiceNoteStore.shared.injectSampleForPreview()
        #endif
        #if BANANA_MODULE_FOOD
        wellness.injectPreviewData()
        if let preview = EnergyBalance.Preview.requested() {
            wellness.injectPreviewMeals(preview.sample().meals)
        } else {
            wellness.injectWeekPreview()
        }
        #endif
    }

    @MainActor
    private func injectInstalledMacVisualAuditSamples() {
        injectMacVisualAuditSamples()
        applyStoreCaptureExtras(ProcessInfo.processInfo.arguments)
        OccurrenceStore.shared.injectSampleForPreview(
            meetings: smart.todayMeetings + smart.tomorrowMeetings + smart.storeCaptureOtherDays(),
            lateCueHour: 20,
            anchoredToBusinessHours: true)
    }
    #endif

    #if DEBUG && os(iOS)
    private var isVisualAuditLaunch: Bool { VisualAuditRoute.matches() }

    @MainActor
    private func injectVisualAuditSamples() {
        let arguments = ProcessInfo.processInfo.arguments
        smart.calendarAuthorized = true
        OccurrenceStore.shared.markRemindersAuthorizedForAudit()
        store.markAuthorizedForAudit()
        if SmartScheduleStore.isStoreCapture { GoogleCalendarService.shared.injectStoreCaptureCalendars() }
        applyStoreCaptureExtras(arguments)
        if arguments.contains("--wake-following-sample") { routines.injectSampleForPreview() }
        if arguments.contains("--custom-routine-completion-preview") {
            var therapy = CueType.custom.makeRoutine()
            therapy.id = UUID(uuidString: "6A2DB1AA-6A1B-47CF-AEE1-2159EFDA51BA")!
            therapy.name = "Physical therapy"
            therapy.triggerKind = .time
            therapy.hour = 0; therapy.minute = 0
            routines.upsert(therapy)
            if arguments.contains("--reset-routine-completion") {
                ExceptionStore.shared.clearOverride("\(therapy.id.uuidString)|main|\(Occurrence.dayKey(Date()))")
            }
        }
        #if BANANA_MODULE_PODCASTS
        if arguments.contains("--routine-start-sample") {
            Task { @MainActor [library, routines] in
                await library.whenLoaded()
                if library.podcasts.isEmpty { library.injectSampleForPreview() }
                if let first = library.podcasts.first { routines.injectStartableSample(podcastID: first.id) }
            }
        }
        #endif
        #if BANANA_MODULE_WORKOUTS
        if arguments.contains("--dummy-health") || arguments.contains("--workout") || arguments.contains("--trim") {
            fitness.injectSampleForPreview()
            Task { [fitness] in
                await fitness.whenLoaded()
                fitness.injectSampleForPreview()
            }
        }
        #endif
        #if BANANA_MODULE_PODCASTS
        if arguments.contains("--listenmap") {
            history.injectSampleForPreview()
        }
        #endif
        let week = arguments.contains("--week") || arguments.contains("--plan")
        if week || arguments.contains("--day") {
            smart.injectSampleAgenda(anchoredToBusinessHours: arguments.contains("--calendar-business-hours-sample"))
            if ProcessInfo.processInfo.arguments.contains("--trip-sample") { smart.injectTripSample() }
            if arguments.contains("--event-states-sample") { smart.injectEventStateSamples() }
        }
        if week || arguments.contains("--day") {
            var meetings = week
                ? smart.todayMeetings + smart.tomorrowMeetings
                : smart.todayMeetings
            if arguments.contains("--back-to-back-sample") {
                let cal = Calendar.current
                let at = { (h: Int, m: Int) in cal.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date() }
                meetings += [
                    MeetingInfo(start: at(15, 30), end: at(15, 45), coordinate: nil, address: nil,
                                isVirtual: false, title: "Blocker"),
                    MeetingInfo(start: at(15, 45), end: at(17, 15), coordinate: nil, address: nil,
                                isVirtual: false, title: "Swim"),
                ]
            }
            if arguments.contains("--shared-busy-preview") {
                let calendar = Calendar.current
                let start = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
                let end = start.addingTimeInterval(3600)
                let format = ISO8601DateFormatter()
                let payload: [String: Any] = ["id": "shared-private-busy", "summary": "Busy",
                    "start": ["dateTime": format.string(from: start)], "end": ["dateTime": format.string(from: end)],
                    "location": "Private work address", "hangoutLink": "https://meet.google.com/private",
                    "extendedProperties": ["private": ["bananaVariant": "banana", "bananaItemID": "other-person-work"]]]
                if let bytes = try? JSONSerialization.data(withJSONObject: payload),
                   let event = try? JSONDecoder().decode(GoogleEvent.self, from: bytes) {
                    meetings += GoogleEventWindowBuilder.window(from: [GoogleFetchedEvent(calendarID: "person-one.shared", event: event)],
                        ownedCalendarIDs: ["person-two.personal"]).meetings
                    meetings.append(MeetingInfo(start: start, end: end, coordinate: nil, address: nil, isVirtual: false,
                        title: "My dentist", eventID: "preview-dentist", calendarID: "person-two.personal"))
                }
            }
            if arguments.contains("--shared-mirror-preview") {
                let start = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
                let end = start.addingTimeInterval(3600)
                let format = ISO8601DateFormatter()
                let mirror = GoogleBusyBlocks.mirrorID(title: "Dinner", start: start, end: end)
                let fetched = ["viewer", "personal", "fitness", "work"].compactMap { calendarID -> GoogleFetchedEvent? in
                    let detailed = calendarID == "viewer" || calendarID == "personal"
                    var payload: [String: Any] = ["id": "preview-" + calendarID, "summary": detailed ? "Dinner" : "Busy",
                        "start": ["dateTime": format.string(from: start)], "end": ["dateTime": format.string(from: end)]]
                    if detailed { payload["iCalUID"] = "shared-dinner-instance" }
                    else { payload["extendedProperties"] = ["private": ["bananaVariant": "banana", "bananaItemID": mirror]] }
                    guard let bytes = try? JSONSerialization.data(withJSONObject: payload),
                          let event = try? JSONDecoder().decode(GoogleEvent.self, from: bytes) else { return nil }
                    return GoogleFetchedEvent(calendarID: calendarID, event: event)
                }
                meetings = GoogleEventWindowBuilder.window(from: fetched, ownedCalendarIDs: ["viewer"],
                    calendarOwners: ["viewer": "viewer@example.com", "personal": "owner@example.com",
                                     "fitness": "owner@example.com", "work": "owner@example.com"]).meetings
            }
            if arguments.contains("--lane-expansion-preview") {
                let calendar = Calendar.current
                let day = calendar.startOfDay(for: Date())
                func event(_ title: String, _ hour: Double, _ duration: Double) -> MeetingInfo {
                    let start = day.addingTimeInterval(hour * 3600)
                    return MeetingInfo(start: start, end: start.addingTimeInterval(duration * 3600),
                        coordinate: nil, address: nil, isVirtual: false, title: title,
                        eventID: "lane-preview-\(title)", calendarID: "lane-preview")
                }
                meetings = [event("Long event", 0, 24), event("First overlap", 9, 1),
                            event("Second overlap", 9, 1), event("Expanded event", 11, 1)]
            }
            if week { meetings += smart.storeCaptureOtherDays() }
            var previewNow = Date()
            if arguments.contains("--reminder-grid-preview") {
                routines.injectSampleForPreview()
                let calendar = Calendar.current
                previewNow = calendar.date(bySettingHour: 10, minute: 10, second: 0, of: previewNow) ?? previewNow
                let overlap = calendar.date(bySettingHour: 13, minute: 45, second: 0, of: previewNow) ?? previewNow
                meetings = [MeetingInfo(start: overlap, end: overlap.addingTimeInterval(45 * 60),
                    isVirtual: false, title: "Reminder overlap fixture", eventID: "reminder-grid-overlap")]
            }
            OccurrenceStore.shared.injectSampleForPreview(
                meetings: meetings,
                denseDayEventCount: arguments.contains("--dense-day-regression") ? 60 : 0,
                now: previewNow)
            #if targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT
            if arguments.contains("--lane-expansion-preview") || arguments.contains("--shared-mirror-preview") {
                OccurrenceStore.shared.injectStress(meetings)
            }
            #endif
        }
        if week || arguments.contains("--day") || arguments.contains("--weather-detail") {
            WeatherStore.shared.injectSampleForPreview()
        }
        #if BANANA_MODULE_PODCASTS
        if arguments.contains("--library") || arguments.contains("--library-detail") {
            library.injectSampleForPreview()
            downloads.markDownloadedForPreview(library.podcasts.prefix(2).flatMap { $0.episodes.prefix(3).map(\.id) })
        }
        #endif
        #if BANANA_MODULE_NOTES
        if arguments.contains("--notes") {
            VoiceNoteStore.shared.injectSampleForPreview()
        }
        #endif
        #if PI_DEVELOPMENT
        #if BANANA_MODULE_FOOD
        if arguments.contains("--assistant-test-navigation"), arguments.contains("--ui-preview") {
            wellness.injectPreviewData()
        }
        #endif
        #endif
        #if BANANA_MODULE_FOOD
        if arguments.contains("--wellness"), arguments.contains("--ui-preview") {
            wellness.injectPreviewData()
            wellness.injectWeekPreview()
        }
        #endif
    }
    #endif

    @ViewBuilder private var platformRoot: some View {
        #if os(iOS)
        RootView()
        #elseif PI_DEVELOPMENT
        MacRootView()
        #else
        MacGatedRootView()
        #endif
    }

    private var configuredRoot: some View {
        configuredPlatformRoot
            .task { await wireUp() }
            #if !BANANA_PUBLIC
            .task {
                #if os(macOS) && BANANA_AI
                MailVoiceAdapterManager.shared.sweepExpiredPurges()
                #else
                _ = try? MailVoiceDataRetention.shared.purgeExpired()
                #endif
            }
            #endif
            #if os(macOS) && BANANA_AI && !BANANA_PUBLIC
            .task {
                MacLocalInference.shared.resolveVoiceAdapter = { modelID, revision in
                    MailVoiceAdapterManager.shared.activeSelection(forModelID: modelID, revision: revision)
                }
                MacLocalInference.shared.onVoiceAdapterLoadFailure = { digest, reason in
                    MailVoiceAdapterManager.shared.recordLoadFailure(digest: digest, reason: reason)
                }
                MailOvernightDraftScheduler.shared.start()
                MorningBriefingStore.shared.startScheduler()
            }
            #endif
            #if os(macOS) && !BANANA_PUBLIC
            .task {
                try? await Task.sleep(for: .seconds(10))
                if MailPushWake.mailWasOpened { _ = await MailPushWake.catchUp() }
            }
            #endif
            #if os(iOS) && !BANANA_PUBLIC
            .task {
                try? await Task.sleep(for: .milliseconds(250))
                MailPushWake.warmUpOnForeground()
            }
            #endif
            #if os(macOS) && BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            .task {
                DesktopAssistantLink.shared.start()
            }
            #endif
            .spaceSyncQuestions()
    }

    private var configuredPlatformRoot: some View {
        configured(platformRoot)
    }

    private func configured<Content: View>(_ content: Content) -> some View {
        content
            .problemReporting()
            #if DEBUG
            .task {
                guard let missing = GoogleConsentRetryPreview.requested else { return }
                try? await Task.sleep(for: .seconds(2))
                _ = await GoogleConsentRetry.ask(missing)
            }
            #endif
            .environmentObject(store)
            #if BANANA_MODULE_PODCASTS
            .environmentObject(library)
            .environmentObject(player)
            .environmentObject(player.clock)
            #endif
            .environmentObject(wake)
            #if BANANA_MODULE_PODCASTS
            .environmentObject(music)
            #endif
            #if BANANA_MODULE_WORKOUTS
            .environmentObject(fitness)
            .environmentObject(health)
            #endif
            #if BANANA_MODULE_PODCASTS
            .environmentObject(downloads)
            .environmentObject(skipPlans)
            #endif
            .environmentObject(smart)
            .environmentObject(settings)
            #if BANANA_MODULE_PODCASTS
            .environmentObject(history)
            #endif
            .environmentObject(routines)
            #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
            .environmentObject(connectivity)
            #endif
            .environmentObject(OccurrenceStore.shared)
            .environmentObject(WeatherStore.shared)
            .environmentObject(onboarding)
            #if BANANA_MODULE_FOOD
            .environmentObject(wellness)
            #endif
            .environment(\.weekSmartStore, WeekSmartStoreReference(smart))
            .environment(\.alarmStore, AlarmStoreReference(store))
            .modifier(SyncedCalendarWeekStart(store: smart))
            .onOpenURL { url in
                #if !BANANA_PUBLIC
                if let mailto = MailtoLink.parse(url) {
                    guard ModuleStore.shared.includes(.email) else {
                        ToastCenter.shared.notify("Enable Mail in Settings > Modules to compose email.")
                        return
                    }
                    #if os(macOS)
                    MacNavigator.shared.section = .mail
                    NSApp.activate()
                    #else
                    ShellNavigation.shared.state.tab = .mail
                    #endif
                    Task {
                        if let session = await MailApplication.shared.readySession() {
                            session.compose(mailto: mailto)
                        }
                    }
                    return
                }
                #endif
                let beta = AppVariant.current == .beta
                #if BANANA_MODULE_NOTES
                guard url.scheme == NoteReminderLink.scheme(beta: beta) else {
                    GoogleCalendarService.handleOpenURL(url)
                    return
                }
                guard AppSection.notes.isShown(with: ModuleStore.shared.choice) else {
                    ToastCenter.shared.notify("Enable Notes in Settings > Modules to open this note.")
                    return
                }
                guard let id = NoteReminderLink.noteID(url, beta: beta), VoiceNoteStore.shared.note(id) != nil else {
                    ToastCenter.shared.notify("This note is not available on this device.")
                    return
                }
                ShellNavigation.shared.state.tab = .notes
                ShellNavigation.shared.state.notes = [id]
                #else
                _ = beta
                GoogleCalendarService.handleOpenURL(url)
                #endif
            }
            .bananaToggleStyle()
    }

    #if PI_DEVELOPMENT
    @MainActor private func wireUpPiApp() async {
        let occ = OccurrenceStore.shared
        occ.settings = settings; occ.routines = routines; occ.smart = smart
        occ.alarms = store; occ.health = health
        smart.alarms = store; smart.health = health
        player.history = history
        VoiceNoteStore.shared.player = player
        RoutineStore.shared.onChange = { occ.requestRecompute(reason: "routines") }
        store.onOneOffChange = { occ.requestRecompute(reason: "one-off alarms") }
        await wellness.whenLoaded()
        #if DEBUG
        if AppSupport.isPiSampleWorkspace {
            await fitness.whenLoaded()
            routines.injectSampleForPreview()
            fitness.injectSampleForPreview()
            history.injectSampleForPreview()
            library.injectSampleForPreview()
            WeatherStore.shared.injectSampleForPreview()
            smart.injectSampleAgenda()
            VoiceNoteStore.shared.injectSampleForPreview()
            wellness.injectPreviewData()
            wellness.injectPreviewMeals(PiSampleMeals.make())
            let flights = PiSampleData.flights()
            smart.injectFlightLegsForPreview(zip(flights, ["LHR", "JFK"]).map { flight, airport in
                SmartScheduleStore.FlightLeg(flightStart: flight.start, destCode: airport,
                    arriveAt: flight.end!, boardingAt: nil, leaveBy: nil, toAirportMin: nil,
                    bufferMin: 0, international: true, toStayMin: nil, stayName: nil)
            })
            occ.injectSampleForPreview(meetings: smart.todayMeetings + smart.tomorrowMeetings + flights)
            if ProcessInfo.processInfo.arguments.contains("--pi-sample-check") {
                let counts = ["calendar": occ.occurrences.count, "workouts": fitness.summaries.count,
                    "healthWorkouts": health.workouts.count, "sleep": health.trends.sleepHours.count,
                    "meals": wellness.meals.count, "supplements": wellness.supplements.count,
                    "workoutPlans": wellness.workoutPlans.count, "notes": VoiceNoteStore.shared.notes.count,
                    "routines": routines.routines.count, "podcasts": library.podcasts.count,
                    "listeningHistory": history.events.count, "trends": health.trends.steps.count]
                let calendarWindows = await occ.verifySampleCalendarWindows()
                let agendaTimes: Bool
                do { try AssistantWorkspaceVerification.verifyAgendaTimes(); agendaTimes = true }
                catch { print(error.localizedDescription); agendaTimes = false }
                let passed = counts.values.allSatisfy { $0 > 0 } && calendarWindows && agendaTimes
                let report: [String: Any] = ["passed": passed, "counts": counts,
                    "calendarGridSurvivesEmptyCacheAndRefresh": calendarWindows,
                    "agendaTimezoneAndFlightChecks": agendaTimes, "directory": AppSupport.directory.path(percentEncoded: false)]
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                    print(String(decoding: data, as: UTF8.self))
                }
                exit(passed ? 0 : 1)
            }
            return
        }
        #endif
        Task { await occ.recomputeIfStale(reason: "Pi app launch") }
    }
    #endif

    private static var wiring: Task<Void, Never>?

    private func wireUp() async {
        if let wiring = Self.wiring { return await wiring.value }
        let task = Task { @MainActor in await connectObjectGraph() }
        Self.wiring = task
        await task.value
    }

    #if os(macOS)
    private static var windowlessWiringArmed = false

    private var showsProductionRoot: Bool {
        #if PI_DEVELOPMENT
        return false
        #else
        #if DEBUG
        if routineEditorSnapshotURL != nil || appStoreSnapshotURL != nil
            || debugOutputURL(after: "--snapshot-workout-review") != nil
            || ProcessInfo.processInfo.arguments.contains("--ui-audit")
            || ProcessInfo.processInfo.arguments.contains("--assistant-test")
            || ProcessInfo.processInfo.arguments.contains("--assistant-real-test") { return false }
        #endif
        return true
        #endif
    }

    private func wireUpEvenWithoutAWindow() {
        guard !Self.windowlessWiringArmed, showsProductionRoot else { return }
        Self.windowlessWiringArmed = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if Self.wiring == nil { PlaybackDiagnostics.shared.log("launch", "no window: starting the app's duties without one") }
            await wireUp()
        }
    }
    #endif

    private func connectObjectGraph() async {
        LaunchClock.mark("wireUp.start")
        defer { LaunchClock.mark("wireUp.done") }
        PerfWatchdog.registerLateSinks(alarms: store, smart: smart, onboarding: onboarding, settings: settings)
        #if BANANA_MODULE_WORKOUTS
        CalendarSignals.shared.watch(health: health, fitness: fitness)
        #endif
        #if BANANA_MODULE_PODCASTS
        CalendarSignals.shared.watch(player: player)
        #endif
        Task.detached(priority: .utility) { FlightParser.warmUp() }
        #if BANANA_MODULE_PODCASTS
        player.history = history
        #endif
        #if os(iOS)
        WidgetAgendaPublisher.shared.start(smart: smart)
        #if BANANA_MODULE_NOTES
        VoiceNoteStore.shared.player = player
        VoiceNoteStore.shared.connectivity = connectivity
        #endif
        #endif
        #if BANANA_MODULE_PODCASTS
        player.settings = settings
        history.settings = settings
        #endif
        WeatherStore.shared.smart = smart
        #if BANANA_MODULE_PODCASTS
        downloads.connectivity = connectivity
        downloads.settings = settings
        connectivity.downloads = downloads
        connectivity.wake = wake
        connectivity.library = library
        downloads.observeCompletions()
        connectivity.player = player
        player.onStateChange = { [weak connectivity] in connectivity?.sendNowPlaying() }
        library.onCurrentEpisodeChanged = { [weak connectivity] in connectivity?.syncCurrentEpisode() }
        connectivity.sendNowPlaying()
        player.onProgressCommit = { [weak connectivity] id, pos, dur, done in
            connectivity?.sendListenProgress(episodeID: id, position: pos, duration: dur, completed: done)
        }
        player.onTakeOver = { [weak connectivity] in connectivity?.stopWatchPlayback() }
        #endif
        #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
        connectivity.settings = settings
        connectivity.syncSettings()
        #endif
        #if BANANA_MODULE_PODCASTS
        connectivity.skipPlans = skipPlans
        player.setAutomaticSkipEnabled(settings.automaticAdSkip)
        #endif
        #if BANANA_MODULE_PODCASTS
        let adSkipSettings = settings
        settings.onChange = { [weak connectivity, weak player, weak adSkipSettings] in
            connectivity?.syncSettings()
            if let adSkipSettings { player?.setAutomaticSkipEnabled(adSkipSettings.automaticAdSkip) }
        }
        #elseif BANANA_MODULE_WORKOUTS || BANANA_MODULE_NOTES
        settings.onChange = { [weak connectivity] in connectivity?.syncSettings() }
        #endif
        #if BANANA_MODULE_FOOD
        #if os(iOS)
        await wellness.whenLoaded()
        connectivity.syncWorkoutPlan()
        wellness.onWorkoutPlansChanged = { [weak connectivity] in connectivity?.syncWorkoutPlan() }
        #endif
        #endif
        #if BANANA_MODULE_PODCASTS
        NetworkMonitor.shared.onWiFiAvailable = { [weak downloads] in downloads?.startWaitingForWiFi() }
        #endif

        #if BANANA_MODULE_PODCASTS
        smart.onSettingsBroadcast = { [weak downloads] in downloads?.broadcastPeerSettings($0) }
        downloads.onPeerSettings = { [weak smart] in smart?.adoptSettingsSnapshot($0) }
        #endif
        smart.primePeerSettings()
        CalendarWriteBack.shared.bindToSyncedSettings(smart)
        WhereaboutsStore.shared.start(flightLegs: smart.$flightLegs)
        HubStatusStore.shared.onRequest = { kind in
            switch kind {
            case .watchResync:
                #if BANANA_MODULE_PODCASTS
                downloads.resyncWatch()
                #endif
                #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
                connectivity.refreshTransferCount()
                #endif
            }
        }

        #if BANANA_MODULE_WORKOUTS
        HealthRemovalInbox.shared.attach(fitness: fitness, health: health)
        WorkoutHealthFollow.shared.attach(fitness: fitness, health: health)
        WorkoutRevertInbox.shared.attach(fitness: fitness)
        #endif

        #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
        let conn = connectivity
        conn.syncWorkoutSource()
        RoutineStore.shared.onChange = { conn.syncWorkoutSource() }
        #endif

        smart.alarms = store
        #if BANANA_MODULE_WORKOUTS
        smart.health = health
        #endif

        OccurrenceStore.shared.settings = settings
        OccurrenceStore.shared.routines = routines
        OccurrenceStore.shared.smart = smart
        OccurrenceStore.shared.alarms = store
        #if BANANA_MODULE_WORKOUTS
        OccurrenceStore.shared.health = health
        #endif
        let occ = OccurrenceStore.shared
        #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
        #if os(iOS)
        connectivity.bindCalendarComplication(to: occ)
        #endif
        #endif
        #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
        RoutineStore.shared.onChange = { conn.syncWorkoutSource(); occ.requestRecompute(reason: "routines") }
        #else
        RoutineStore.shared.onChange = { occ.requestRecompute(reason: "routines") }
        #endif
        store.onOneOffChange = { occ.requestRecompute(reason: "one-off alarms") }

        #if BANANA_MODULE_PODCASTS
        TranscriptCoordinator.shared.library = library
        TranscriptCoordinator.shared.downloads = downloads
        TranscriptCoordinator.shared.scheduleOvernight()
        OvernightRefresh.schedule()
        #endif
        CalendarWriteBackRefresh.schedule()
        MailBackgroundRefresh.schedule()

        #if BANANA_MODULE_WORKOUTS
        AnchoredTimingHub.shared.start(health: health)
        AnchorSuggestionStore.shared.start(health: health)
        #else
        AnchoredTimingHub.shared.start()
        AnchorSuggestionStore.shared.start()
        #endif
        #if BANANA_MODULE_WORKOUTS
        fitness.onIngest = { [health] session in
            Task {
                await health.writeWorkout(session)
                AnchoredTimingHub.shared.workoutEnded()
            }
        }
        #endif
        MoveOver.onReturningPerson = { [onboarding] in onboarding.completeForReturningUser() }
        var syncStores = SyncStores(
            routines: routines, alarms: store, wake: wake, exceptions: ExceptionStore.shared,
            taskDurations: TaskDurationStore.shared, reminderAnchors: ReminderAnchors.shared,
            missedRepeats: MissedRepeats.shared, anchorSuggestions: AnchorSuggestionStore.shared,
            bookingTypes: BookingTypeStore.shared,
            smart: smart, settings: settings, modules: ModuleStore.shared, hubStatus: HubStatusStore.shared)
        #if BANANA_MODULE_PODCASTS
        syncStores.library = library; syncStores.listenHistory = history
        syncStores.skipPlans = skipPlans.store; syncStores.narratorVoices = NarratorVoiceStore.shared
        #endif
        #if BANANA_MODULE_NOTES
        syncStores.voiceNotes = VoiceNoteStore.shared
        #endif
        #if BANANA_MODULE_WORKOUTS
        syncStores.fitness = fitness; syncStores.health = health
        syncStores.removalInbox = HealthRemovalInbox.shared; syncStores.revertInbox = WorkoutRevertInbox.shared
        #endif
        #if BANANA_MODULE_FOOD
        syncStores.wellness = wellness; syncStores.myFoods = MyFoodsStore.shared
        syncStores.mealInbox = MealInboxStore.shared; syncStores.mealPhotos = MealPhotoStore.shared
        syncStores.mealPhotoLedger = MealPhotoLedger.shared
        syncStores.mealPhotoScanReports = MealPhotoScanReports.shared; syncStores.mealEstimators = MealEstimators.shared
        #endif
        let readyStores = syncStores
        Task { @MainActor in
            #if BANANA_MODULE_PODCASTS
            await library.whenLoaded()
            await history.whenLoaded()
            #endif
            #if BANANA_MODULE_FOOD
            await wellness.whenLoaded()
            #endif
            #if BANANA_MODULE_WORKOUTS
            await fitness.whenLoaded()
            #endif
            SpaceSyncLaunch.storesReady(readyStores)
        }
        if onboarding.completed {
            await smart.apply()
        }
        Task { await occ.recomputeIfStale(reason: "launch") }

        #if BANANA_MODULE_PODCASTS
        await library.whenLoaded()

        if let interrupted = PlaybackDiagnostics.shared.takeInterruptedPlayback() {
            _ = player.restorePaused(interrupted)
        }

        downloads.backfillWatch()
        downloads.removePlayedDownloads()

        Task { [downloads] in
            await downloads.refreshFeedsAndReconcile()
        }
        #endif

        ExceptionStore.shared.onCloudChange = { OccurrenceStore.shared.requestRecompute(reason: "timeline change from another device") }
        #if BANANA_MODULE_FOOD
        MyFoodsStore.shared.follow(wellness.$meals)
        ScannedNumbersRepair.run(foods: MyFoodsStore.shared, wellness: wellness, inbox: MealInboxStore.shared)
        #endif
        #if BANANA_MODULE_PODCASTS
        library.onCloudSettingsApplied = { [weak downloads] old, new in
            if old.downloadRule != new.downloadRule { downloads?.reconcile(new) }
            if new.syncToWatch, !old.syncToWatch { downloads?.backfillWatch() }
        }
        library.onShowsArrivedFromCloud = { [weak library, weak downloads] ids in
            Task { @MainActor in
                guard let library else { return }
                for id in ids { _ = await library.refresh(id) }
                for id in ids { if let podcast = library.podcast(id) { downloads?.reconcile(podcast) } }
            }
        }
        library.onShowRemovedFromCloud = { [weak downloads, weak wake] podcast in
            downloads?.removeAllDownloads(for: podcast)
            wake?.clearIfPodcast(podcast.id)
        }
        #endif
        #if BANANA_MODULE_FOOD
        MealBacklogProcessor.shared.start(wellness: wellness)
        GroundedEstimateProbe.runIfRequested()
        MealPhotoRepeatProbe.runIfRequested(wellness: wellness)
        EstimatorBench.runIfRequested(wellness: wellness)
        MealDepthProbe.runIfRequested()
        let mealPhotos = Set(MealInboxStore.shared.items.flatMap { $0.photos.map(\.id) }).union(wellness.meals.flatMap(\.photoIDs))
        MealPhotoStore.shared.pruneOrphans(keeping: mealPhotos)
        Task { await MealPhotoPrints.shared.prune(keeping: mealPhotos) }
        #endif
        #if DEBUG
        #if BANANA_MODULE_WORKOUTS
        if ProcessInfo.processInfo.arguments.contains("--dummy-health")
            || ProcessInfo.processInfo.arguments.contains("--workout")
            || ProcessInfo.processInfo.arguments.contains("--trim") { fitness.injectSampleForPreview() }
        #endif
        #if BANANA_MODULE_PODCASTS
        if ProcessInfo.processInfo.arguments.contains("--listenmap") { history.injectSampleForPreview() }
        #endif
        #if BANANA_MODULE_PODCASTS && BANANA_MODULE_WORKOUTS
        MemoryLog.extraInfo = { [weak player, weak library, weak fitness] in
            let p = player?.debugSummary ?? "player:-"
            let feeds = library?.podcasts.count ?? 0
            let eps = library?.podcasts.reduce(0) { $0 + $1.episodeCount } ?? 0
            let sess = fitness?.summaries.count ?? 0
            let smp = fitness?.summaries.reduce(0) { $0 + $1.sampleCount } ?? 0
            return "\(p)  lib:\(feeds)f/\(eps)ep  fit:\(sess)s/\(smp)smp"
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("--memory-trace") {
            MemoryLog.startPeriodicLogging()
        }
        #endif
    }
}

private extension View {
    @ViewBuilder
    func bananaToggleStyle() -> some View {
        #if os(macOS)
        toggleStyle(.automatic)
        #else
        self
        #endif
    }
}
