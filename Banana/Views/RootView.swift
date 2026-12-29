#if os(iOS)
import Combine
import SwiftUI
import UIKit

struct RootView: View {
    @Environment(\.alarmStore) private var alarmsRef
    private var store: AlarmStore? { alarmsRef.store }
    @State private var alarmRinging = false
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var music: MusicController
    #endif
    private var smart: SmartScheduleStore { .shared }
    @EnvironmentObject var onboarding: OnboardingStore
    @ObservedObject private var badges = ActionBadges.shared
    #if BANANA_MODULE_PODCASTS
    private var downloads: DownloadManager { WakeCoordinator.shared.downloads }
    #endif
    @Environment(\.scenePhase) private var scenePhase

    private func adoptGoogleAccountsAddedElsewhere() {
        Task { @MainActor in
            guard GoogleCalendarService.shared.adoptAccountsFromStore() else { return }
            await GoogleCalendarService.shared.refresh()
            OccurrenceStore.shared.requestRecompute(reason: "Google account added on another device")
        }
    }
    #if PI_DEVELOPMENT
    #endif
    @State private var showNowPlaying = false
    @State private var showMorningBriefing = false
    @State private var foregroundCascade = ForegroundCascadeRules()

    @State private var rendersContent = AppVisibility.shared.rendersContent
    @ObservedObject private var shell = ShellNavigation.shared
    @ObservedObject private var modules = ModuleStore.shared
    private let chrome = PageChrome.shared

    #if DEBUG
    private static var trendRequested: Bool {
        #if BANANA_MODULE_WORKOUTS
        MetricKind.launchArgument != nil
        #else
        false
        #endif
    }
    #endif

    var body: some View {

        let _ = RenderStats.note("RootView")
        let _ = LaunchClock.mark("root.body")
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--src-sleep") {
                #if BANANA_MODULE_PODCASTS
                NavigationStack { WakeSourceView(slot: .sleep) }
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--morning") {
                MorningBriefingView()
            } else if ProcessInfo.processInfo.arguments.contains("--assistant-card-alignment") {
                #if BANANA_AI
                AssistantCardAlignmentPreview()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--ui-preview") {
                if rendersContent {
                    mainTabs
                        .modifier(PreviewNewItemSheet(showing: PreviewNewItemSheet.requested))
                        .task {
                            #if DEBUG
                            LaunchTiming.firstFrame()
                            #endif
                            #if BANANA_UNRELEASED
                            await Self.readMailBadge()
                            #endif
                        }
                        .task {
                            if ProcessInfo.processInfo.arguments.contains("--toast-preview") {
                                ToastCenter.shared.showPreview("Deleted \u{201C}Lunch with Sam\u{201D}")
                            }
                            let args = ProcessInfo.processInfo.arguments
                            #if BANANA_MODULE_PODCASTS
                            if args.contains("--sample-episode") {
                                let library = WakeCoordinator.shared.library
                                library.injectSampleForPreview()
                                if let podcast = library.podcasts.first, let episode = podcast.ordered().first {
                                    player.loadForPreview(episode, in: podcast, playing: args.contains("--sample-playing"))
                                    player.duration = max(player.duration, 2_400)
                                    player.currentTime = player.duration * 0.42
                                }
                                ShellChrome.shared.playerExpanded = args.contains("--player-expanded")
                                if args.contains("--skip-notice-preview") { player.showSkipNoticeForPreview() }
                            }
                            #endif
                            if args.contains("--shell-switcher-open") { ShellChrome.shared.switcherOpen = true }
                            if let i = args.firstIndex(of: "--shell-query"), i + 1 < args.count {
                                let words = args[i + 1]
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.5))
                                    ShellSearch.shared.text = words
                                    ShellSearch.shared.focusRequests.send(true)
                                }
                            }
                            #if BANANA_MODULE_PODCASTS
                            if args.contains("--shell-tick") {
                                Task { @MainActor in
                                    while !Task.isCancelled {
                                        try? await Task.sleep(for: .seconds(1))
                                        player.currentTime += 1
                                    }
                                }
                            }
                            #endif
                        }
                } else {
                    Color.black.ignoresSafeArea()
                }
            } else if ProcessInfo.processInfo.arguments.contains("--listenmap") {
                #if BANANA_MODULE_PODCASTS
                NavigationStack { ListenMapView() }
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--widgets") {
                WidgetGalleryView()
            } else if ProcessInfo.processInfo.arguments.contains("--availability") {
                AvailabilitySheet()
            } else if ProcessInfo.processInfo.arguments.contains("--now-playing") {
                #if BANANA_MODULE_PODCASTS
                NowPlayingPreviewHost()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--weather-detail") {
                WeatherDetailView(focus: Calendar.current.date(bySettingHour: 14, minute: 0, second: 0, of: Date()) ?? Date())
            } else if ProcessInfo.processInfo.arguments.contains("--event-detail") {
                EventDetailView(meeting: .detailPreview)
            } else if ProcessInfo.processInfo.arguments.contains("--event-editor") {
                let invitation = ProcessInfo.processInfo.arguments.contains("--event-editor-invite")
                EventEditorPreviewHost(event: GoogleCalendarEvent.preview(
                    invitation: invitation,
                    withGuests: ProcessInfo.processInfo.arguments.contains("--event-editor-guests"),
                    recurring: !ProcessInfo.processInfo.arguments.contains("--event-editor-single")))
            } else if ProcessInfo.processInfo.arguments.contains("--booking-preview") {
                NavigationStack { BookingSettingsView() }.toastHost()
            } else if ProcessInfo.processInfo.arguments.contains("--calendar-settings-preview") {
                NavigationStack {
                    IndividualCalendarsView(previewCalendars: [
                        GoogleCalendar(accountEmail: "me@example.com", id: "me@example.com", summary: "Personal", summaryOverride: nil, backgroundColor: nil, accessRole: "owner", primary: true, hidden: false, deleted: false),
                        GoogleCalendar(accountEmail: "me@example.com", id: "wife@example.com", summary: "Family", summaryOverride: nil, backgroundColor: nil, accessRole: "reader", primary: false, hidden: false, deleted: false),
                        GoogleCalendar(accountEmail: "work@example.com", id: "work@example.com", summary: "Work", summaryOverride: nil, backgroundColor: nil, accessRole: "owner", primary: true, hidden: false, deleted: false)
                    ])
                }
            } else if ProcessInfo.processInfo.arguments.contains("--settings") {
                SettingsView()
                    .onAppear {
                        if ProcessInfo.processInfo.arguments.contains("--account-disconnected-preview") { BananaAccount.shared.showRefusalForPreview() }
                    }
            } else if ProcessInfo.processInfo.arguments.contains("--place-picker") {
                PlacePickerView(locationText: "Chelsea", context: "Lap Swim at 7:45 PM", eventTitle: "Lap Swim")
            } else if ["--wellness", "--scan-correct-preview", "--my-foods", "--energy-balance", "--food-search"].contains(where: { ProcessInfo.processInfo.arguments.contains($0) }) {
                #if BANANA_MODULE_FOOD
                Group {
                    if ProcessInfo.processInfo.arguments.contains("--wide-nutrition") {
                        NavigationStack { WideNutritionView() }
                    } else {
                        NavigationStack { WellnessView() }
                    }
                }
                    .toastHost()
                    .modifier(PageChromeHost(sidebar: false))
                    .onAppear {
                        ShellNavigation.shared.state.tab = .nutrition
                        WellnessStore.shared.injectPreviewData()
                        let args = ProcessInfo.processInfo.arguments
                        if args.contains("--nutrition-week") { WellnessStore.shared.injectWeekPreview() }
                        #if DEBUG
                        if args.contains("--meal-backlog") { MealInboxStore.shared.injectPreview() }
                        if let preview = EnergyBalance.Preview.requested(args) {
                            WellnessStore.shared.injectPreviewMeals(preview.sample().meals)
                        }
                        #endif
                        if args.contains("--nutrition-yesterday") {
                            ShellNavigation.shared.state.nutritionDay = Calendar.current.date(byAdding: .day, value: -1, to: Date())
                        }
                    }
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--routines") {
                RoutinesView().toastHost()
            } else if ProcessInfo.processInfo.arguments.contains("--mail") {
                if rendersContent {
                    #if !BANANA_PUBLIC
                    mobileMailSection
                        .measuresLayoutClass()
                        .toastHost()
                    #endif
                } else {
                    Color.black.ignoresSafeArea()
                }
            } else if ProcessInfo.processInfo.arguments.contains("--library-detail") {
                #if BANANA_MODULE_PODCASTS
                FirstPodcastDetailHost().toastHost()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--library") {
                #if BANANA_MODULE_PODCASTS
                PodcastsView().toastHost()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--notes") {
                #if BANANA_MODULE_NOTES
                NotesView()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--trim") {
                #if BANANA_MODULE_WORKOUTS
                TrimPreviewHost()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--transcript-demo") || ProcessInfo.processInfo.arguments.contains("--voicenote-demo") {
                #if BANANA_MODULE_PODCASTS
                TranscriptDemoView()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--verify-flight-boarding") {
                FlightBoardingVerificationView()
            } else if ProcessInfo.processInfo.arguments.contains("--new-calendar-event")
                        || ProcessInfo.processInfo.arguments.contains("--new-task") {
                NewItemSheetHost(task: ProcessInfo.processInfo.arguments.contains("--new-task"))
            } else if ProcessInfo.processInfo.arguments.contains("--plan") {
                if ProcessInfo.processInfo.arguments.contains("--stress-empty-scene") {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Empty fixture scene")
                        .accessibilityIdentifier("stress.emptyScene")
                        .onAppear { PlaybackDiagnostics.shared.log("fixture", "empty scene appeared") }
                } else {
                    PlannerTab().toastHost()
                }
            } else if ProcessInfo.processInfo.arguments.contains("--week") {
                WeekView().toastHost()
            } else if ProcessInfo.processInfo.arguments.contains("--day") {
                WeekView(dayMode: true).toastHost()
            } else if ProcessInfo.processInfo.arguments.contains("--smart") {
                NavigationStack { SmartScheduleView() }
                    .onAppear { smart.settings.enabled = true
                                smart.settings.accountForTravel = true
                                smart.settings.commuteAlerts = true }
            } else if ProcessInfo.processInfo.arguments.contains("--runmap") {
                #if BANANA_MODULE_WORKOUTS
                FitnessDebugDetail()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--workout-review") {
                #if BANANA_MODULE_WORKOUTS
                PostWorkoutReviewDebugHost()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--workout-detail") {
                #if BANANA_MODULE_WORKOUTS
                WorkoutDetailDebugHost()
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--sleep") {
                #if BANANA_MODULE_WORKOUTS
                NavigationStack { SleepView() }
                #endif
            } else if Self.trendRequested {
                #if BANANA_MODULE_WORKOUTS
                if let kind = MetricKind.launchArgument {
                    NavigationStack { TrendDetailView(kind: kind, window: .month) }
                }
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--review") {
                #if BANANA_MODULE_WORKOUTS
                ReviewView(from: .workouts, showsDoneButton: true)
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--trends") {
                #if BANANA_MODULE_WORKOUTS
                NavigationStack { TrendsView() }
                #endif
            } else if ProcessInfo.processInfo.arguments.contains("--dummy-health")
                        || ProcessInfo.processInfo.arguments.contains("--workout")
                        || ProcessInfo.processInfo.arguments.contains("--rhythm") {
                #if BANANA_MODULE_WORKOUTS && BANANA_MODULE_FOOD
                Group {
                    if ProcessInfo.processInfo.arguments.contains("--wide-workouts") {
                        WideWorkoutsView()
                    } else {
                        NavigationStack { FitnessView() }
                    }
                }
                    .onAppear { WellnessStore.shared.injectPreviewData() }
                #endif
            } else {
                gatedContent
            }
            #else
            gatedContent
            #endif
        }
        .background { AppSwitcherPreview(rendersContent: rendersContent) }
        .onReceive(AppVisibility.shared.$rendersContent.removeDuplicates()) { rendersContent = $0 }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.arguments.contains("--library-publish-regression")
                || ProcessInfo.processInfo.arguments.contains("--storm-selftest")
                || ProcessInfo.processInfo.arguments.contains("--smart-publish-regression")
                || ProcessInfo.processInfo.arguments.contains("--offscreen-recompute-regression")
                || ProcessInfo.processInfo.arguments.contains("--hidden-plan-recompute-regression")
                || ProcessInfo.processInfo.arguments.contains("--calendar-move-render-probe")
                || ProcessInfo.processInfo.arguments.contains("--calendar-artwork-test-probe")
                || ProcessInfo.processInfo.arguments.contains("--tab-reentry-probe")
                || ProcessInfo.processInfo.arguments.contains("--perf-trace") {
                DayPerformanceRenderProbe()
            }
        }
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--hidden-plan-recompute-regression") else { return }
            for await state in ShellNavigation.shared.$state.values where state.tab == .mail {
                try? await Task.sleep(for: .seconds(6))
                for round in 0..<20 where !Task.isCancelled {
                    OccurrenceStore.shared.republishWithOffscreenChange(round: round)
                    RenderStats.note("Calendar.offscreenChange")
                    try? await Task.sleep(for: .milliseconds(150))
                }
                break
            }
        }
        #endif
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .task(id: "\(scenePhase == .active)-\(modules.whatsAppEligible)") {
            guard scenePhase == .active, modules.whatsAppEligible else { return }
            await MobileWhatsApp.shared.recoverDirectSessionIfPresent()
            if MobileWhatsApp.shared.hasSavedSession {
                try? await MobileWhatsApp.shared.resume()
            } else {
                MobileWhatsApp.shared.startHubSync()
            }
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            while !Task.isCancelled {
                let more = await MobileWhatsApp.shared.backfill()
                do { try await Task.sleep(for: .seconds(MobileWhatsApp.shared.backfillPause(more: more))) } catch { return }
            }
            #endif
        }
        #endif
        .onChange(of: onboarding.completed) { _, done in
            if done { Task { await smart.syncCalendarAuthorization() } }
        }
        .onAppear {
            LaunchClock.mark("root.appear")
            #if BANANA_MODULE_PODCASTS
            #if !PI_DEVELOPMENT
            if scenePhase == .active {
                downloads.setPeerServingAllowed(true)
            }
            #endif
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: .assistantOpenSection), perform: openAssistantSection)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            ImageCache.shared.clearMemory()
        }
        .fullScreenCover(isPresented: $showMorningBriefing) {
            MorningBriefingView()
        }
        #if BANANA_MODULE_WORKOUTS
        .background {
            WorkoutReviewPresenter(suppressed: showMorningBriefing || alarmRinging)
        }
        #endif
        .onReceive(store?.$isAlerting.eraseToAnyPublisher() ?? Just(false).eraseToAnyPublisher()) {
            if alarmRinging != $0 { alarmRinging = $0 }
        }
        .onChange(of: alarmRinging) { _, alerting in
            Log.wake.notice("isAlerting → \(alerting); re-checking wake trigger")
            if !alerting { handleWakeIfNeeded() }
        }
        .onChange(of: scenePhase) { previous, phase in
            #if PI_DEVELOPMENT
            AppVisibility.shared.set(active: phase != .background)
            #else
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-preview")
                || ProcessInfo.processInfo.arguments.contains("--mail") {
                AppVisibility.shared.set(active: phase != .background)
                #if !BANANA_PUBLIC
                if phase == .background { MailSession.noteBackgrounding() }
                #endif
            }
            guard !VisualAuditRoute.matches() else { return }
            #endif
            var cascade = foregroundCascade
            let plan = cascade.phaseChanged(from: previous, to: phase)
            if cascade != foregroundCascade { foregroundCascade = cascade }
            switch phase {
            case .active:
                Log.wake.notice("scenePhase → active; checking wake trigger")
                AppVisibility.shared.set(active: true)
                #if BANANA_FEATURE_TRIP_LEARNING
                TripLearningService.shared.appBecameActive()
                #endif
                if plan.runsNetworkAndSync {
                HubStatusStore.shared.handleRequests()
                WhereaboutsStore.shared.schedule()
                #if BANANA_MODULE_WORKOUTS
                Task { await HealthRemovalInbox.shared.settle() }
                #endif
                Telemetry.shared.calendarConnected = { !GoogleCalendarService.shared.accounts.isEmpty }
                Telemetry.shared.setup = { await TelemetryState.signals() }
                Telemetry.shared.session = { BananaAccount.shared.authorization }
                BananaAccount.shared.start()
                #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                DesktopAssistantLink.shared.start()
                #endif
                Telemetry.shared.cameForward()
                ServiceUploads.cameForward()
                ProblemReporter.shared.cameForward()
                #if BANANA_MODULE_WORKOUTS
                Task {
                    await WorkoutRevertInbox.shared.settle()
                    await WorkoutHealthFollow.shared.settle()
                }
                #endif
                }
                #if BANANA_MODULE_PODCASTS
                HubStatusStore.shared.update { $0.watchEpisodesPending = downloads.watchPendingCount }
                downloads.setPeerServingAllowed(true)
                player.setInterfaceActive(true)
                PlaybackDiagnostics.shared.log("app → foreground", "playing=\(player.isPlaying)")
                #endif
                if plan.runsNetworkAndSync { adoptGoogleAccountsAddedElsewhere() }
                #if BANANA_MODULE_PODCASTS
                music.reconcileWakeState()
                #endif
                handleWakeIfNeeded()
                if plan.rereadsPermissions {
                    Task { await smart.syncCalendarAuthorization() }
                    Task { await OccurrenceStore.shared.syncRemindersAuthorization() }
                    #if BANANA_MODULE_PODCASTS
                    Task { await music.syncAuthorization() }
                    #endif
                    CalendarWriteBack.shared.refreshCalendars()
                    Task { await onboarding.refresh() }
                }
                if plan.runsNetworkAndSync {
                    Task { await smart.recomputeIfStale() }
                    #if BANANA_MODULE_PODCASTS
                    Task { await downloads.refreshFeedsAndReconcile() }
                    #endif
                }
            case .inactive:
                AppVisibility.shared.set(active: true)
            case .background:
                Telemetry.shared.send()
                AppVisibility.shared.set(active: false)
                #if BANANA_UNRELEASED
                MailSession.noteBackgrounding()
                #endif
                ShellNavigation.shared.save()
                #if BANANA_MODULE_PODCASTS
                downloads.setPeerServingAllowed(false)
                player.setInterfaceActive(false)
                PlaybackDiagnostics.shared.log("app → background", "playing=\(player.isPlaying)")
                player.commitProgress()
                #endif
                SpaceSyncLaunch.flush(reason: "background")
                DiagnosticJournal.shared.flush()
                CalendarWriteBackRefresh.schedule()
            @unknown default:
                break
            }
            #endif
        }
    }

    @ViewBuilder private var gatedContent: some View {
        if !rendersContent {
            Color.black.ignoresSafeArea()
        } else if Self.isOnboardingPreview && !onboarding.completed {
            OnboardingView()
        } else if Self.isLocalPiBuild || onboarding.completed {
            mainTabs
        } else {
            OnboardingView()
        }
    }

    private static var isLocalPiBuild: Bool {
        #if PI_DEVELOPMENT
        true
        #else
        false
        #endif
    }

    private static var isOnboardingPreview: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--onboarding-step")
            || arguments.contains("--writeback-setup-preview")
        #else
        return false
        #endif
    }

    private func openAssistantSection(_ notice: Notification) {
        guard let raw = notice.object as? String, let section = AppSection(rawValue: raw) else { return }
        if section == .assistant {
            ShellAssistant.open()
        } else if showsSidebarSections {
            shell.state.tab = section
        } else {
            switch section {
            case .settings: PageChrome.shared.showSettings = true
            case .routines: PageChrome.shared.showRoutines = true
            case .review: PageChrome.shared.review = shell.state.tab
            default: shell.state.tab = section
            }
        }
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var showsSidebarSections: Bool {
        horizontalSizeClass == .regular && DeviceRole.current != .phone
    }

    @State private var rootShell: ShellLayout?

    #if BANANA_UNRELEASED
    static func readMailBadge() async {
        guard ModuleStore.shared.includes(.email),
              !ProcessInfo.processInfo.arguments.contains("--no-mail-badge-read") else { return }
        if MailSession.shared != nil { return }
        if let mirrored = MailBadgeLaunchRead.mirrored() { ActionBadges.shared.setMailInbox(mirrored) }
        try? await Task.sleep(for: .seconds(2))
        guard MailApplication.shared.session == nil else { return }
        #if DEBUG
        let began = Date()
        #endif
        if let unread = await MailBadgeLaunchRead.read(), MailApplication.shared.session == nil {
            ActionBadges.shared.setMailInbox(unread)
        }
        #if DEBUG
        LaunchTiming.note("mail_badge_read_ms", Date().timeIntervalSince(began) * 1000)
        #endif
        MailApplication.shared.startIfOutgoingWorkWaits()
    }
    #endif

    private var bottomBarShell: Bool {
        (rootShell ?? ShellLayout.of(width: Double(ShellChrome.keyWindow?.bounds.width ?? 0))) == .bottomBar
    }

    private var classicShell: Bool { false }

    private var shellPages: [ShellPage] {
        var on = ShellPage.Modules()
        #if BANANA_UNRELEASED
        on.mail = modules.includes(.email)
        #endif
        on.workouts = modules.includes(.workouts)
        on.food = modules.includes(.food)
        on.notes = modules.includes(.notes)
        on.library = modules.includes(.podcasts)
        on.review = AppSection.review.isShown(with: modules.effectiveChoice)
        return ShellPage.listed(on)
    }

    private var currentShellPage: ShellPage? {
        let tab = shell.state.tab
        return ShellPage.showing(tab == .settings || showsSidebarSections ? tab : tab.tabBarHome)
    }

    private func openShellPage(_ page: ShellPage) {
        switch page {
        case .plan: shell.state.tab = .plan
        case .mail: shell.state.tab = .mail
        case .body: shell.state.tab = bodyShowing
        case .notes: shell.state.tab = .notes
        case .library: shell.state.tab = .library
        case .review: PageChrome.shared.review = shell.state.tab.tabBarHome
        case .settings: PageChrome.shared.showSettings = true
        }
    }

    private var sidebarBodyPages: [BodyPage] {
        BodyPage.choices(wide: true, with: modules.effectiveChoice)
    }

    private var sidebarBodyCurrent: BodyPage? {
        currentShellPage == .body ? BodyPage(section: shell.state.tab, nutritionSection: nil, wide: true) : nil
    }

    private func openSidebarBody(_ page: BodyPage) {
        shell.state.tab = page.section
    }

    private var tabSelection: Binding<ShellTab> {
        Binding(
            get: {
                let tab = shell.state.tab.shown(with: modules.effectiveChoice)
                let home = showsSidebarSections ? tab.sidebarHome : tab.tabBarHome
                return addOpensList && BodyPage.holds(home) ? .body : .section(home)
            },
            set: {
                switch $0 {
                case .section(.settings) where !showsSidebarSections: openShellPage(.settings)
                case .section(let section): shell.state.tab = section
                case .body: shell.state.tab = bodyShowing
                }
            })
    }

    private var addOpensList: Bool { !showsSidebarSections }

    private var bodyShowing: AppSection {
        if !modules.includes(.workouts) { return .nutrition }
        if !modules.includes(.food) { return .workouts }
        let open = shell.state.tab.tabBarHome
        return BodyPage.holds(open) ? open : lastBody
    }

    private var bodyLabel: (title: String, symbol: String) {
        switch (modules.includes(.workouts), modules.includes(.food)) {
        case (true, false): (AppSection.workouts.title, AppSection.workouts.symbol)
        case (false, true): (AppSection.nutrition.title, AppSection.nutrition.symbol)
        default: (BodyPage.title, BodyPage.symbol)
        }
    }
    @State private var lastBody = AppSection.workouts
    @AppStorage(ShellRailVisibility.key) private var railShown = true
    @State private var panelFit = PlanPanelLayout.inline
    @State private var planInspectorWidth = ShellLayout.inspectorColumn
    @State private var inspectingPlan = false
    @State private var peekingRail = false

    private var planRailPeek: PlanRailPeek? {
        guard !bottomBarShell, railShown, inspectingPlan, panelFit == .tucked else { return nil }
        return PlanRailPeek(presented: $peekingRail) {
            AnyView(ShellSidebar(pages: shellPages, current: currentShellPage, open: openShellPage,
                                 dismiss: { peekingRail = false }, allowsPlanPin: true))
        }
    }

    @ViewBuilder private var mainTabs: some View {
        HStack(spacing: 0) {
            if !bottomBarShell, railShown, planRailPeek == nil {
                ShellSidebar(pages: shellPages, current: currentShellPage, open: openShellPage,
                             bodyPages: sidebarBodyPages, bodyCurrent: sidebarBodyCurrent, openBody: openSidebarBody,
                             allowsPlanPin: true)
                    .background(.regularMaterial)
                    .overlay(alignment: .trailing) { Divider() }
                    .transition(.move(edge: .leading))
            }
            browseTabs
                .environment(\.bodySidebarVisible, !bottomBarShell && railShown && currentShellPage == .body && sidebarBodyPages.count > 1)
                .modifier(VerticalBarShellReader())
        }
        .environment(\.planRailPeek, planRailPeek)
        .modifier(PageChromeHost(sidebar: showsSidebarSections, inspector: !bottomBarShell,
                                 detailsSheet: panelFit == .sheet, inspectorWidth: $planInspectorWidth))
        .modifier(PlanPanelSizer(railShown: railShown, inspector: planInspectorWidth, layout: $panelFit))
        .onReceive(chrome.$workspacePanel.removeDuplicates()) { panel in
            inspectingPlan = panel == .details
        }
        .onChange(of: planRailPeek == nil) { _, closed in
            if closed { peekingRail = false }
        }
        .onGeometryChange(for: ShellLayout.self) { ShellLayout.of(width: Double($0.size.width)) } action: { layout in
            if rootShell != layout {
                rootShell = layout
                if layout == .rail, ShellChrome.shared.switcherOpen { ShellChrome.shared.switcherOpen = false }
            }
        }
    }

    #if !BANANA_PUBLIC
    @ViewBuilder private var mobileMailSection: some View {
        NavigationStack { MailSection() }
    }
    #endif

    private var tabs: some View {
        TabView(selection: tabSelection) {
            Tab(AppSection.plan.title, systemImage: AppSection.plan.symbol, value: ShellTab.section(.plan)) {
                PlannerTab().equatable()
                    .environment(\.sectionInFront, tabSelection.wrappedValue == .section(.plan))
                    .measuresLayoutClass()
                    .toastHost()
                    .shellPage(bottomBar: bottomBarShell).erasedTab()
            }
            .badge(badges.counts.plan)
            #if BANANA_UNRELEASED
            if modules.includes(.email) {
                Tab(AppSection.mail.title, systemImage: AppSection.mail.symbol, value: ShellTab.section(.mail)) {
                    mobileMailSection.environment(\.sectionInFront, tabSelection.wrappedValue == .section(.mail)).measuresLayoutClass().toastHost()
                        .shellPage(bottomBar: bottomBarShell).erasedTab()
                }
                .badge(badges.mailInbox)
            }
            #endif
            #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_FOOD
            if addOpensList, BodyPage.isShown(with: modules.effectiveChoice) {
                Tab(bodyLabel.title, systemImage: bodyLabel.symbol, value: ShellTab.body) {
                    Group {
                        #if BANANA_MODULE_WORKOUTS && BANANA_MODULE_FOOD
                        if bodyShowing == .nutrition {
                            NutritionSection()
                                .measuresLayoutClass()
                                .toastHost()
                        } else {
                            WorkoutsSection(path: $shell.state.workouts)
                                .measuresLayoutClass()
                                .toastHost()
                        }
                        #elseif BANANA_MODULE_FOOD
                        NutritionSection().measuresLayoutClass().toastHost()
                        #else
                        WorkoutsSection(path: $shell.state.workouts).measuresLayoutClass().toastHost()
                        #endif
                    }
                    .shellPage(bottomBar: bottomBarShell).erasedTab()
                }
                .badge(badges.counts.nutrition)
                .accessibilityIdentifier("tab.body")
            } else if !addOpensList {
                #if BANANA_MODULE_WORKOUTS
                if modules.includes(.workouts) {
                    Tab(AppSection.workouts.title, systemImage: AppSection.workouts.symbol, value: ShellTab.section(.workouts)) {
                        WorkoutsSection(path: $shell.state.workouts)
                            .measuresLayoutClass()
                            .toastHost()
                            .shellPage(bottomBar: bottomBarShell).erasedTab()
                    }
                }
                #endif
                #if BANANA_MODULE_FOOD
                if modules.includes(.food) {
                    Tab(AppSection.nutrition.title, systemImage: AppSection.nutrition.symbol, value: ShellTab.section(.nutrition)) {
                        NutritionSection()
                            .measuresLayoutClass()
                            .toastHost()
                            .shellPage(bottomBar: bottomBarShell).erasedTab()
                    }
                    .badge(badges.counts.nutrition)
                }
                #endif
            }
            #endif
            #if BANANA_MODULE_NOTES
            if modules.includes(.notes) {
                Tab(AppSection.notes.title, systemImage: AppSection.notes.symbol, value: ShellTab.section(.notes)) {
                    NotesView()
                        .measuresLayoutClass()
                        .toastHost()
                        .shellPage(bottomBar: bottomBarShell).erasedTab()
                }
            }
            #endif
            if showsSidebarSections {
                Tab(AppSection.routines.title, systemImage: AppSection.routines.symbol, value: ShellTab.section(.routines)) {
                    RoutinesView()
                        .measuresLayoutClass()
                        .toastHost()
                        .shellPage(bottomBar: bottomBarShell).erasedTab()
                }
            }
            #if BANANA_MODULE_PODCASTS
            if modules.includes(.podcasts) {
                Tab(AppSection.library.title, systemImage: AppSection.library.symbol, value: ShellTab.section(.library)) {
                    PodcastsView()
                        .measuresLayoutClass()
                        .toastHost()
                        .shellPage(bottomBar: bottomBarShell).erasedTab()
                }
            }
            #endif
            #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_FOOD || BANANA_MODULE_PODCASTS
            if showsSidebarSections, AppSection.review.isShown(with: modules.effectiveChoice) {
                Tab(AppSection.review.title, systemImage: AppSection.review.symbol, value: ShellTab.section(.review)) {
                    ReviewView(from: chrome.reviewFrom)
                        .measuresLayoutClass()
                        .toastHost()
                        .shellPage(bottomBar: bottomBarShell).erasedTab()
                }
                .tabPlacement(.sidebarOnly)
            }
            #endif
            Tab(AppSection.settings.title, systemImage: AppSection.settings.symbol, value: ShellTab.section(.settings)) {
                SettingsView()
                    .measuresLayoutClass()
                    .toastHost()
                    .shellPage(bottomBar: bottomBarShell).erasedTab()
            }
            .tabPlacement(showsSidebarSections ? .sidebarOnly : .automatic)
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        #if BANANA_MODULE_PODCASTS
        .tabViewBottomAccessory(isEnabled: classicShell && (player.currentEpisode != nil || music.wakePlaying != nil)) {
            if player.currentEpisode != nil {
                NowPlayingBar(onExpand: { showNowPlaying = true })
            } else {
                MusicWakeBar()
            }
        }
        #endif
    }

    private var browseTabs: some View {
        tabs
        .environment(\.addOpensList, addOpensList)
        .environment(\.shellPages, shellPages)
        .onChange(of: shell.state.tab) { _, tab in
            if BodyPage.holds(tab.tabBarHome), tab.tabBarHome.isShown(with: modules.effectiveChoice) { lastBody = tab.tabBarHome }
        }
        #if DEBUG
        .task {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "--tab"), i + 1 < args.count, let section = AppSection(rawValue: args[i + 1]) {
                shell.state.tab = section
            }
            #if BANANA_MODULE_FOOD
            if args.contains("--meal-backlog") { MealInboxStore.shared.injectPreview() }
            #endif
            if let i = args.firstIndex(of: "--telemetry-probe"), i + 1 < args.count {
                try? await Task.sleep(for: .seconds(3))
                let lines = await TelemetryState.signals().map { "\($0.name)=\($0.detail)" }
                try? lines.joined(separator: "\n").write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            }
            if let i = args.firstIndex(of: "--tick-self-check"), i + 1 < args.count {
                let lines = await OccurrenceStore.shared.tickSelfCheck()
                try? lines.joined(separator: "\n").write(toFile: args[i + 1], atomically: true, encoding: .utf8)
            }
        }
        #endif
        .tint(DS.Palette.accent)
        .modifier(ShellPageInteraction())
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if bottomBarShell {
                ShellBarHost(section: shell.state.tab.tabBarHome, pages: shellPages,
                             open: openShellPage, expandPlayer: { showNowPlaying = true })
            }
        }
        .overlayPreferenceValue(ShellPageHeaderBounds.self) { headers in
            if bottomBarShell {
                GeometryReader { proxy in
                    let headerBottom = headers[shell.state.tab.tabBarHome].map { proxy[$0].maxY }
                    ShellResultsOverlay(section: shell.state.tab.tabBarHome, headerBottom: headerBottom)
                        .onChange(of: headerBottom.map { ($0 + proxy.frame(in: .global).minY).rounded() }, initial: true) { _, bottom in
                            ShellChrome.shared.setTitleRowBottom(bottom)
                        }
                }
            }
        }
        #if BANANA_MODULE_PODCASTS
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !bottomBarShell, player.currentEpisode != nil || music.wakePlaying != nil {
                Group {
                    if player.currentEpisode != nil {
                        NowPlayingBar(onExpand: { showNowPlaying = true })
                    } else {
                        MusicWakeBar()
                    }
                }
                .padding(.vertical, DS.Space.xs)
                .frame(maxWidth: 560)
                .background(.background, in: .capsule)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, DS.Space.s)
                .modifier(ShellSkipNoticeHost())
                .accessibilityIdentifier("shell.playbackFooter")
            }
        }
        #endif
        .overlayPreferenceValue(ShellPlaybackChromeAnchor.self) { anchor in
            ShellPlaybackNoticeOverlay(anchor: anchor)
        }
        .onPreferenceChange(ShellPlaybackChromeHeight.self) { ShellChrome.shared.setFooterHeight($0) }
        .onPreferenceChange(ShellSkipNoticeHeight.self) { ShellChrome.shared.setSkipNoticeHeight($0) }
        .overlay(alignment: .top) {
            if !bottomBarShell {
                ShellWideResults(section: shell.state.tab.tabBarHome)
                    .padding(.top, 52)
            }
        }
        #if BANANA_MODULE_PODCASTS
        .sheet(isPresented: $showNowPlaying) { NowPlayingView() }
        .onReceive(ShellChrome.shared.fullPlayerRequests) { showNowPlaying = true }
        #endif
        #if BANANA_MODULE_NOTES
        .modifier(VoiceCaptureHost(playerOpen: showNowPlaying))
        #endif
        .overlay {
            if bottomBarShell {
                if UIDevice.current.userInterfaceIdiom == .pad {
                    ShellSidebarDrawer(pages: shellPages, current: currentShellPage, open: openShellPage,
                                       bodyPages: sidebarBodyPages, bodyCurrent: sidebarBodyCurrent, openBody: openSidebarBody)
                } else {
                    ShellSwitcherOverlay(pages: shellPages, current: currentShellPage, open: openShellPage)
                }
            }
        }
    }

    private func handleWakeIfNeeded() {
        guard let store else { return }
        guard !store.isAlerting else {
            Log.wake.notice("wake trigger deferred while alarm is still ringing")
            return
        }
        guard store.consumeRecentAlarm() else { return }
        #if BANANA_MODULE_PODCASTS
        Task { await WakeCoordinator.shared.startWake(reason: "on-open") }
        #endif
        showMorningBriefing = true
    }

}

#if BANANA_MODULE_WORKOUTS
private struct WorkoutReviewPresenter: View {
    let suppressed: Bool
    @EnvironmentObject private var fitness: FitnessStore
    @EnvironmentObject private var health: HealthKitStore
    @ObservedObject private var visibility = AppVisibility.shared
    @ObservedObject private var review = WorkoutReviewCoordinator.shared

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .fullScreenCover(item: $review.pending) { subject in
                PostWorkoutReviewView(subject: subject)
            }
            .onAppear { check() }
            .onChange(of: visibility.isActive) { _, active in if active { check() } }
            .onChange(of: suppressed) { _, now in if !now { check() } }
            .onReceive(ModuleStore.shared.$fitnessEligible.removeDuplicates()) { allowed in
                if !allowed { review.pending = nil }
            }
            .onChange(of: fitness.summaries.count) { _, _ in check() }
            .onChange(of: health.workouts.count) { _, _ in check() }
    }

    private func check() {
        #if DEBUG
        guard !WorkoutReviewCoordinator.isSuppressedByLaunchArguments else { return }
        #endif
        guard DeviceRole.current.isHub, visibility.isActive, !suppressed else { return }
        guard FeatureAccessStore.fitnessAllowed else { return }
        review.check(summaries: fitness.summaries, healthWorkouts: health.workouts)
    }
}
#endif

#if DEBUG
private struct DayPerformanceRenderProbe: View {
    @State private var counts: [String: Int] = [:]
    private let probes = [
        ("day.performance.renderCount", "WeekView"),
        ("calendar.performance.preparations", "Calendar.prepareDays"),
        ("calendar.performance.offscreenChanges", "Calendar.offscreenChange"),
        ("calendar.performance.appearances", "Calendar.appear"),
        ("notes.performance.renderCount", "NotesView"),
        ("notes.performance.loads", "Notes.loadPage"),
        ("notes.performance.appearances", "Notes.appear"),
        ("shell.performance.bar", "ShellBottomBar"),
        ("shell.performance.capsule", "ShellPlayerCapsule"),
        ("shell.performance.line", "ShellPlaybackLine"),
        ("shell.performance.root", "RootView")
    ]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(probes, id: \.0) { identifier, metric in
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier(identifier)
                    .accessibilityValue("\(counts[metric, default: 0])")
            }
            if ProcessInfo.processInfo.arguments.contains("--calendar-artwork-test-probe") {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("calendar.artwork.mounted")
                    .accessibilityValue(artworkMounts)
            }
        }
        .task {
            while !Task.isCancelled {
                counts = RenderStats.lifetimeSnapshot()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private var artworkMounts: String {
        let mounted = counts.filter { $0.key.hasPrefix("Calendar.artwork.") }
        return (try? JSONSerialization.data(withJSONObject: mounted, options: .sortedKeys))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
#endif

#if DEBUG
private struct FlightBoardingVerificationView: View {
    private let failures = FlightParser.boardingVerificationFailures()

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: failures.isEmpty ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.largeTitle)
                .foregroundStyle(failures.isEmpty ? .green : .red)
            Text(failures.isEmpty ? "BOARDING PARSER PASS" : "BOARDING PARSER FAIL")
                .font(.headline)
            ForEach(failures, id: \.self) { Text($0).font(.caption) }
        }
        .padding()
    }
}
#endif

#endif

#if DEBUG && os(iOS)
#if BANANA_MODULE_WORKOUTS
struct TrimPreviewHost: View {
    @EnvironmentObject private var fitness: FitnessStore
    @State private var ready = false
    var body: some View {
        Group {
            if ready, let summary = fitness.summaries.first { TrimWorkoutView(summary: summary) } else { ProgressView() }
        }
        .task {
            await fitness.whenLoaded()
            fitness.injectSampleForPreview()
            ready = true
        }
    }
}

#endif

#if BANANA_MODULE_PODCASTS
struct FirstPodcastDetailHost: View {
    @EnvironmentObject var library: PodcastLibrary
    #if DEBUG
    @EnvironmentObject private var player: PlayerController
    #endif

    var body: some View {
        if let first = library.podcasts.first {
            NavigationStack { PodcastDetailView(podcastID: first.id) }
                #if DEBUG
                .task {
                    if ProcessInfo.processInfo.arguments.contains("--sample-playing"), let episode = first.ordered().first {
                        player.loadForPreview(episode, in: first, playing: true)
                    }
                }
                #endif
        } else {
            ProgressView()
        }
    }
}
#if DEBUG
private struct NowPlayingPreviewHost: View {
    @EnvironmentObject private var library: PodcastLibrary
    @EnvironmentObject private var player: PlayerController

    var body: some View {
        NowPlayingView()
            .task {
                library.injectSampleForPreview()
                if let podcast = library.podcasts.first, let episode = podcast.ordered().first {
                    player.loadForPreview(episode, in: podcast)
                    if ProcessInfo.processInfo.arguments.contains("--skip-notice-preview") {
                        player.showSkipNoticeForPreview()
                    }
                }
            }
    }
}
#endif
#endif
#endif

#if os(iOS) && BANANA_MODULE_NOTES
private struct VoiceCaptureHost: ViewModifier {
    @ObservedObject private var notes = VoiceNoteStore.shared
    let playerOpen: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { notes.isCapturePresented && !playerOpen },
            set: { presented in
                if !presented { notes.dismissCaptureFailure() }
            }
        )) {
            VoiceCaptureView()
        }
    }
}
#endif

#if os(iOS)
private enum ShellTab: Hashable {
    case section(AppSection)
    case body
}

private struct PageChromeHost: ViewModifier {
    let sidebar: Bool
    var inspector = false
    var detailsSheet = false
    var inspectorWidth: Binding<Double> = .constant(ShellLayout.inspectorColumn)
    private var usesInspector: Bool { inspector && !(chrome.workspacePanel == .details && detailsSheet) }
    @Environment(\.weekSmartStore) private var smart
    @ObservedObject private var chrome = PageChrome.shared
    @ObservedObject private var shell = ShellNavigation.shared
    @ObservedObject private var modules = ModuleStore.shared

    private static var reviewIsASheet: Bool {
        #if BANANA_AI
        true
        #else
        false
        #endif
    }

    func body(content: Content) -> some View {
        content
            .environment(\.showsWorkspaceChat, inspector && chrome.showAssistant)
            .environment(\.planPanelOccupied, chrome.workspacePanel != nil)
            .environment(\.inspectedPlanID, chrome.workspacePanel == .details ? chrome.inspectedPlanEvent?.googleMeeting.id : nil)
            .inspector(isPresented: inspectorPresentation) {
                HStack(spacing: 0) {
                    Divider().accessibilityHidden(true)
                    if usesInspector { workspacePanel }
                }
                .inspectorColumnWidth(min: ShellLayout.inspectorBounds.lowerBound, ideal: ShellLayout.inspectorColumn,
                                      max: ShellLayout.inspectorBounds.upperBound)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if ShellLayout.inspectorBounds.contains(Double(width)) { inspectorWidth.wrappedValue = Double(width) }
                }
            }
            .sheet(isPresented: planPanelSheet) {
                if !chrome.showAssistant { workspacePanel }
            }
            #if BANANA_AI
            .sheet(isPresented: Binding(get: { !inspector && chrome.showAssistant }, set: { if !inspector { chrome.showAssistant = $0 } }),
                   onDismiss: assistantDidClose) {
                AssistantView(searchOrigin: chrome.assistantSearch, showsDoneButton: true)
            }
            #endif
            .sheet(item: Binding(get: { (sidebar && !Self.reviewIsASheet) || !AppSection.review.isShown(with: modules.effectiveChoice) ? nil : chrome.review }, set: { chrome.review = $0 })) { from in
                ReviewView(from: from, showsDoneButton: true).toastHost()
            }
            .sheet(isPresented: Binding(get: { !sidebar && chrome.showSettings }, set: { chrome.showSettings = $0 })) {
                SettingsView(showsDoneButton: true).toastHost()
            }
            .sheet(isPresented: Binding(get: { !sidebar && chrome.showRoutines }, set: { chrome.showRoutines = $0 })) {
                RoutinesView(showsDoneButton: true).toastHost()
            }
            .sheet(isPresented: $chrome.showAdd, onDismiss: startPicked) {
                AddList(current: shell.state.tab.tabBarHome) { kind in
                    chrome.pickedAdd = kind
                    chrome.showAdd = false
                }
            }
            .onChange(of: chrome.review) { _, from in
                guard sidebar, !Self.reviewIsASheet, let from else { return }
                chrome.reviewFrom = from
                chrome.review = nil
                shell.state.tab = .review
            }
            .onChange(of: chrome.showSettings) { _, show in
                guard sidebar, show else { return }
                chrome.showSettings = false
                shell.state.tab = .settings
            }
            .onChange(of: chrome.showRoutines) { _, show in
                guard sidebar, show else { return }
                chrome.showRoutines = false
                shell.state.tab = .routines
            }
            #if BANANA_AI
            .onChange(of: chrome.showAssistant) { _, show in
                if !show && inspector { assistantDidClose() }
            }
            #endif
            .onChange(of: shell.state.tab) { previous, current in
                if previous == .plan, current != .plan {
                    setWorkspacePanel(WorkspacePanel.afterLeavingPlan(current: chrome.workspacePanel))
                }
            }
    }

    private var inspectorPresentation: Binding<Bool> {
        Binding(get: { usesInspector && chrome.workspacePanel != nil }, set: { visible in
            if usesInspector && !visible { setWorkspacePanel(nil) }
        })
    }

    private var planPanelSheet: Binding<Bool> {
        Binding(get: { !usesInspector && chrome.workspacePanel != nil && !chrome.showAssistant }, set: { visible in
            if !usesInspector && !visible && !chrome.showAssistant { setWorkspacePanel(nil) }
        })
    }

    private func setWorkspacePanel(_ panel: WorkspacePanel?) {
        if chrome.workspacePanel != panel { chrome.workspacePanel = panel }
    }

    @ViewBuilder private var workspacePanel: some View {
        switch chrome.workspacePanel {
        case .details:
            if let event = chrome.inspectedPlanEvent {
                CalendarEventSheetView(sheet: event, onComplete: {
                    Task {
                        await smart.store?.refreshAgenda()
                        await OccurrenceStore.shared.recompute()
                    }
                }, close: { setWorkspacePanel(nil) }, editsInPlace: !usesInspector)
                .id(event.id)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("shell.details.panel")
            } else {
                NavigationStack {
                    Text("Select an event to see its details.")
                        .foregroundStyle(.secondary)
                        .navigationTitle("Details")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { SheetClose { setWorkspacePanel(nil) } }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("shell.details.panel")
            }
        case .availability:
            AvailabilitySheet(close: { setWorkspacePanel(nil) })
        case .chat:
            #if BANANA_AI
            AssistantView(searchOrigin: chrome.assistantSearch, panelClose: { setWorkspacePanel(nil) })
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("assistant.panel")
            #else
            EmptyView()
            #endif
        case nil:
            EmptyView()
        }
    }

    #if BANANA_AI
    private func assistantDidClose() {
        if let destination = chrome.assistantDestination {
            chrome.assistantDestination = nil
            AssistantWorkspace.open(destination)
        }
        startPicked()
    }
    #endif

    private func startPicked() {
        guard let kind = chrome.pickedAdd else { return }
        chrome.pickedAdd = nil
        if let half = kind.nutritionSection { shell.state.nutritionSection = half }
        shell.state.tab = kind.section
        chrome.pendingAdd = kind
        Task {
            try? await Task.sleep(for: .seconds(2))
            if chrome.pendingAdd == kind { chrome.pendingAdd = nil }
        }
    }
}

#if BANANA_MODULE_WORKOUTS
private struct WorkoutsSection: View {
    @Binding var path: [ShellState.WorkoutsRoute]
    @Environment(\.layoutClass) private var layout

    var body: some View {
        Group {
            switch layout {
            case .compact: NavigationStack(path: $path) { FitnessView() }
            case .regular: WideWorkoutsView()
            }
        }
        .onAppear { SpaceSyncQuestions.shared.healthUsed() }
    }
}

#endif

#if BANANA_MODULE_FOOD
private struct NutritionSection: View {
    @Environment(\.layoutClass) private var layout

    var body: some View {
        Group {
            switch layout {
            case .compact: NavigationStack { WellnessView() }
            case .regular: NavigationStack { WideNutritionView() }
            }
        }
        .onAppear { SpaceSyncQuestions.shared.healthUsed() }
    }
}
#endif
#endif

#if DEBUG && os(iOS)
private struct EventEditorPreviewHost: View {
    let event: GoogleCalendarEvent
    @State private var showing = true

    var body: some View {
        Color(uiColor: .systemBackground)
            .ignoresSafeArea()
            .overlay { Text("Day").accessibilityIdentifier("eventEditorPreview.behind") }
            .toastHost()
            .sheet(isPresented: $showing) {
                GoogleCalendarEventView(
                    meeting: MeetingInfo(start: event.start, end: event.end, coordinate: nil, address: nil,
                                         isVirtual: false, title: event.title, eventID: event.id),
                    preloaded: event,
                    preloadedCalendars: ProcessInfo.processInfo.arguments.contains("--event-editor-unavailable") ? [] : nil)
            }
    }
}
#endif

#if DEBUG && os(iOS)
private struct NewItemSheetHost: View {
    let task: Bool

    var body: some View {
        NavigationStack { PlannerTab() }
            .toastHost()
            .modifier(PreviewNewItemSheet(showing: true))
    }
}

struct PreviewNewItemSheet: ViewModifier {
    @State var showing: Bool
    static var requested: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--new-calendar-event") || arguments.contains("--new-task")
    }

    func body(content: Content) -> some View {
        content.sheet(isPresented: $showing) {
            if ProcessInfo.processInfo.arguments.contains("--new-task") {
                NewTaskSheet()
            } else {
                NewCalendarEventSheet(initialTitle: CommandLine.arguments.firstIndex(of: "--new-calendar-event-text")
                    .flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil } ?? "")
            }
        }
    }
}
#endif


#if DEBUG && os(iOS)
enum LaunchTiming {
    static var file: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "--launch-timing"), args.indices.contains(index + 1) else { return nil }
        return args[index + 1]
    }

    static func processStart() -> Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }

    static func firstFrame() {
        guard file != nil, let start = processStart() else { return }
        DispatchQueue.main.async { note("first_frame_ms", Date().timeIntervalSince(start) * 1000) }
    }

    static func note(_ name: String, _ value: Double) {
        guard let file else { return }
        let line = "\(name) \(Int(value.rounded()))\n"
        if let handle = FileHandle(forWritingAtPath: file) {
            defer { try? handle.close() }
            guard (try? handle.seekToEnd()) != nil else { return }
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? line.write(toFile: file, atomically: true, encoding: .utf8)
        }
    }
}
#endif

#if os(iOS)
private extension View {
    func erasedTab() -> AnyView { AnyView(self) }
}
#endif
