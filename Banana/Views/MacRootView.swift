#if os(macOS)
import AppKit
import Combine
import SwiftUI

@MainActor
final class MacNavigator: ObservableObject {
    static let shared = MacNavigator()
    private let persistsNavigation: Bool

    @Published var section: AppSection = .plan {
        didSet {
            if section == .workouts, bodyPage != .workouts { bodyPage = .workouts }
            if section == .nutrition, bodyPage != .food { bodyPage = .food }
            if oldValue == .plan, section != .plan {
                setPanel(WorkspacePanel.afterLeavingPlan(current: workspacePanel))
            }
            if persistsNavigation, MacSessionRestore.restorableSection(from: section.rawValue) != nil {
                UserDefaults.standard.set(section.rawValue, forKey: MacSessionRestore.sectionKey)
            }
        }
    }
    @Published private(set) var bodyPage: BodyPage = .workouts {
        didSet {
            if persistsNavigation {
                UserDefaults.standard.set(bodyPage.rawValue, forKey: MacSessionRestore.bodyPageKey)
            }
        }
    }

    func openBody(_ page: BodyPage) {
        if section != page.section { section = page.section }
        if bodyPage != page { bodyPage = page }
    }
    @Published var showFullPlayer = false
    @Published private(set) var workspacePanel: WorkspacePanel?
    @Published private(set) var inspectedMeeting: MeetingInfo?
    @Published var showMorningBriefing = false
    @Published var offeredSlots: [DateInterval] = []

    var showsAssistant: Bool { workspacePanel == .chat }
    var showsAvailability: Bool { workspacePanel == .availability }
    var showsDetails: Bool { workspacePanel == .details }

    func setPanel(_ panel: WorkspacePanel?) {
        guard workspacePanel != panel else { return }
        if showsAvailability { offeredSlots = [] }
        if showsAssistant {
            PageChrome.shared.assistantSearch = nil
            PageChrome.shared.agentPrefill = nil
        }
        workspacePanel = panel
    }

    func togglePanel(_ panel: WorkspacePanel) {
        setPanel(workspacePanel == panel ? nil : panel)
    }

    func toggleAvailability() {
        togglePanel(.availability)
    }

    func inspect(_ meeting: MeetingInfo, explicitly: Bool = false) {
        inspectedMeeting = meeting
        setPanel(WorkspacePanel.afterSelectingEvent(current: workspacePanel, explicitlyInspecting: explicitly))
    }

    func closeDetails(clearSelection: Bool = false) {
        if clearSelection { inspectedMeeting = nil }
        if showsDetails { setPanel(nil) }
    }

    private init() {
        let args = ProcessInfo.processInfo.arguments
        #if PI_DEVELOPMENT
        let deterministicLaunch = true
        #elseif DEBUG
        let deterministicLaunch = MailKeyDriver.requested
            || args.contains("--ui-audit")
            || args.contains("--snapshot-app-store")
            || args.contains("--ui-preview")
            || args.contains("--mac-section")
        #else
        let deterministicLaunch = args.contains("--mac-section")
        #endif
        persistsNavigation = !deterministicLaunch
        #if DEBUG
        if args.contains("--open-availability") { setPanel(.availability) }
        if args.contains("--open-event") { inspect(.detailPreview, explicitly: true) }
        if args.contains("--open-chat") { setPanel(.chat) }
        #endif
        if let i = args.firstIndex(of: "--mac-section"), i + 1 < args.count {
            let raw = args[i + 1]
            if raw == "taken" || (raw == "nutrition" && args.contains("--timing-suggestions")) {
                openBody(.taken)
            } else if let sec = AppSection(rawValue: raw) ?? AppSection(legacyRawValue: raw) {
                section = sec
                if sec == .nutrition { bodyPage = .food }
            }
        } else if persistsNavigation {
            if let rawBody = UserDefaults.standard.string(forKey: MacSessionRestore.bodyPageKey),
               let savedBody = BodyPage(rawValue: rawBody) {
                bodyPage = savedBody
            }
            if let savedSection = MacSessionRestore.restorableSection(
                from: UserDefaults.standard.string(forKey: MacSessionRestore.sectionKey)
            ) {
                section = savedSection
            }
        }
    }
}

struct MacGatedRootView: View {
    @EnvironmentObject private var onboarding: OnboardingStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow

    private var showsFirstRun: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--calendar-onboarding") { return true }
        if arguments.contains("--ui-audit") || arguments.contains("--snapshot-app-store") { return false }
        #endif
        return OnboardingFlow.showsFirstRun(completed: onboarding.completed)
    }

    var body: some View {
        Group {
            if showsFirstRun {
                OnboardingView()
                    .frame(minWidth: 760, minHeight: 620)
            } else {
                MacRootView()
            }
        }
        .background { MacWindowRestorationAnchor() }
        .onAppear {
            MacWindowRestorationController.shared.reopenMainWindow = {
                openWindow(id: MacMainWindow.id)
            }
        }
        .task { await onboarding.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                DiagnosticJournal.shared.flush()
                return
            }
            guard phase == .active else { return }
            Task { await onboarding.refresh() }
            #if BANANA_MODULE_WORKOUTS
            Task { await WorkoutRevertInbox.shared.settle() }
            #endif
        }
    }
}

struct MacRootView: View {
    @ViewBuilder private var macReview: some View {
        #if DEBUG && BANANA_MODULE_WORKOUTS
        if let kind = MetricKind.launchArgument {
            NavigationStack { TrendDetailView(kind: kind, window: .month) }
        } else {
            ReviewView()
        }
        #else
        ReviewView()
        #endif
    }

    private static var isolatedPreview: Bool {
        #if PI_DEVELOPMENT
        true
        #elseif DEBUG
        MailKeyDriver.requested || ProcessInfo.processInfo.arguments.contains("--ui-audit")
            || ProcessInfo.processInfo.arguments.contains("--snapshot-app-store")
        #else
        false
        #endif
    }

    #if BANANA_AI
    @ObservedObject private var chrome = PageChrome.shared
    #endif
    @ObservedObject private var nav = MacNavigator.shared
    @ObservedObject private var commands = MacCommandCenter.shared
    @ObservedObject private var modules = ModuleStore.shared

    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject private var player: PlayerController
    #endif
    @Environment(\.openSettings) private var openSettings

    private var railPages: [ShellPage] {
        var on = ShellPage.Modules()
        #if BANANA_UNRELEASED
        on.mail = modules.includes(.email)
        #endif
        on.workouts = modules.includes(.workouts)
        on.food = modules.includes(.food)
        on.notes = modules.includes(.notes)
        on.library = modules.includes(.podcasts)
        on.review = AppSection.review.isShown(with: modules.effectiveChoice)
        return ShellPage.rail(on, mac: true)
    }

    private var railCurrent: ShellPage? { ShellPage.showing(nav.section) }

    private func openRailPage(_ page: ShellPage) {
        switch page {
        case .plan: nav.section = .plan
        case .mail: nav.section = .mail
        case .workouts: nav.openBody(.workouts)
        case .food:
            let foodChoices: [BodyPage] = [.food, .taken]
            nav.openBody(foodChoices.contains(nav.bodyPage) ? nav.bodyPage : .food)
        case .notes: nav.section = .notes
        case .library: nav.section = .library
        case .review: nav.section = .review
        case .settings: openSettings()
        }
    }

    @AppStorage(ShellRailVisibility.key) private var railPreference: Bool?
    @State private var panelFit = PlanPanelLayout.inline
    @State private var panelFitWithRail = PlanPanelLayout.inline

    private var tucked: Bool { nav.showsDetails && panelFit == .tucked && wantsRail }
    private var detailsInSheet: Bool { nav.showsDetails && panelFit == .sheet }
    private var railShown: Bool { wantsRail && !tucked }

    private var wantsRail: Bool {
        ShellRailVisibility.macShown(preference: railPreference, pages: railPages,
                                     hasCalendars: !ShellCalendarScope.shared.accounts.isEmpty)
    }

    private func setRailShown(_ shown: Bool) {
        let outcome = ShellRailVisibility.macToggle(
            to: shown,
            showsDetails: nav.showsDetails,
            fitWithRail: panelFitWithRail
        )
        if outcome.closeDetails {
            nav.closeDetails()
        }
        railPreference = outcome.preference
    }

    private var railVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { railShown ? .all : .detailOnly },
                set: { setRailShown($0 != .detailOnly) })
    }

    @ViewBuilder private var rightPanel: some View {
        switch nav.workspacePanel {
        case .chat:
            #if BANANA_AI
            Divider()
            AssistantView(searchOrigin: chrome.assistantSearch, panelClose: { nav.setPanel(nil) })
                .frame(width: 376)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("assistant.panel")
            #endif
        case .details:
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text("Details").font(.headline)
                    Spacer()
                    Button { nav.closeDetails() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Close details")
                        .accessibilityIdentifier("shell.details.close")
                }
                .padding(.horizontal, DS.Space.l)
                .padding(.vertical, DS.Space.m)
                Divider()
                if let meeting = nav.inspectedMeeting {
                    MacEventInspectorView(meeting: meeting)
                        .id(meeting.id)
                } else {
                    Text("Select an event to see its details.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: ShellLayout.macDetailsColumn)
            .background(.background)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shell.details.panel")
        case .availability:
            Divider()
            MacAvailabilityPanel()
                .frame(width: 340)
        case nil:
            EmptyView()
        }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: railVisibility) {
            ShellSidebar(pages: railPages, current: railCurrent, open: openRailPage,
                         bodyPages: modules.includes(.food) ? [.food, .taken] : [],
                         bodyCurrent: railCurrent == .food ? nav.bodyPage : nil,
                         openBody: nav.openBody, allowsPlanPin: true)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("app.sidebar")
                .navigationSplitViewColumnWidth(min: ShellSidebar.width, ideal: ShellSidebar.width, max: ShellSidebar.width)
                .background { MacRailColumnPin(width: ShellSidebar.width) }
                .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                if AppSupport.isPiSampleWorkspace {
                    Label("Sample workspace · Fictional data · Fixtures reset when reopened", systemImage: "flask")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(8)
                        .background(.quaternary)
                }
                HStack(spacing: 0) {
                    Group {
                        switch nav.section.shown(with: modules.effectiveChoice) {
                        case .plan:      PlannerTab()
                        case .mail:
                            #if BANANA_UNRELEASED
                            MailSection()
                            #else
                            ContentUnavailableView("Email is coming soon", systemImage: "envelope")
                            #endif
                        #if BANANA_MODULE_WORKOUTS
                        case .workouts:  WideWorkoutsView().onAppear { SpaceSyncQuestions.shared.healthUsed() }
                        #endif
                        case .sleep, .trends, .review: macReview
                        #if BANANA_MODULE_FOOD
                        case .nutrition: WideNutritionView(bodyPage: nav.bodyPage).onAppear { SpaceSyncQuestions.shared.healthUsed() }
                        #endif
                        #if BANANA_MODULE_NOTES
                        case .notes:     NotesView()
                        #endif
                        case .assistant:
                            #if PI_DEVELOPMENT
                            macReview
                            #else
                            #if BANANA_AI
                            AssistantView()
                            #else
                            EmptyView()
                            #endif
                            #endif
                        case .routines:  RoutinesView()
                        #if BANANA_MODULE_PODCASTS
                        case .library:   PodcastsView().measuresLayoutClass()
                        #endif
                        case .settings:  PlannerTab()
                        #if !(BANANA_MODULE_WORKOUTS && BANANA_MODULE_FOOD && BANANA_MODULE_NOTES && BANANA_MODULE_PODCASTS)
                        default:         PlannerTab()
                        #endif
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onReceive(NotificationCenter.default.publisher(for: .assistantOpenSection)) { notice in
                        guard let raw = notice.object as? String, let section = AppSection(rawValue: raw) else { return }
                        if section == .settings { openSettings() } else { nav.section = section }
                    }
                    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                    .environment(\.whatsAppDirectory, modules.whatsAppEligible ? MacWhatsAppAccount.shared : nil)
                    .environment(\.whatsAppPhotoSession, modules.whatsAppEligible ? MacWhatsAppAccount.shared.portraitSessionID : nil)
                    #endif
                    .environment(\.wideShell, true)
                    .environment(\.showsWorkspaceChat, nav.showsAssistant)
                    .environment(\.planPanelOccupied, nav.workspacePanel != nil)
                    .environment(\.inspectedPlanID, nav.showsDetails ? nav.inspectedMeeting?.id : nil)
                    .overlay(alignment: .top) { ShellWideResults(section: nav.section, railShown: railShown) }
                    .onReceive(NotificationCenter.default.publisher(for: .shellOpenAssistant)) { _ in
                        nav.setPanel(.chat)
                    }
                    .onChange(of: modules.effectiveChoice, initial: true) { _, choice in
                        if !nav.section.isShown(with: choice) { nav.section = .plan }
                    }
                    .toastHost()
                    #if BANANA_MODULE_PODCASTS
                    .overlay(alignment: .bottom) {
                        SkipNoticeBar()
                            .frame(maxWidth: 440)
                            .padding(.bottom, DS.Space.l)
                    }
                    #endif
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        guard !Self.isolatedPreview else { return }
                        Telemetry.shared.calendarConnected = { !GoogleCalendarService.shared.accounts.isEmpty }
                        Telemetry.shared.setup = { await TelemetryState.signals() }
                        Telemetry.shared.session = { BananaAccount.shared.authorization }
                        BananaAccount.shared.start()
                        Telemetry.shared.cameForward()
                        ServiceUploads.cameForward()
                        ProblemReporter.shared.cameForward()
                    }
                    .task {
                        #if BANANA_UNRELEASED
                        guard !Self.isolatedPreview, ModuleStore.shared.includes(.email) else { return }
                        if let mirrored = MailBadgeLaunchRead.mirrored() { ActionBadges.shared.setMailInbox(mirrored) }
                        try? await Task.sleep(for: .milliseconds(450))
                        guard !Task.isCancelled else { return }
                        if MailApplication.shared.session == nil {
                            if MailPushWake.mailWasOpened || MailOutgoingMirror.isSet() {
                                MailApplication.shared.start()
                            } else if let unread = await MailBadgeLaunchRead.read(), MailApplication.shared.session == nil {
                                ActionBadges.shared.setMailInbox(unread)
                            }
                        }
                        #endif
                    }
                    #if DEBUG
                    .task {
                        if ProcessInfo.processInfo.arguments.contains("--open-settings") { openSettings() }
                    }
                    .task {
                        if ProcessInfo.processInfo.arguments.contains("--toast-preview") {
                            ToastCenter.shared.showPreview("Deleted \u{201C}Client review\u{201D}")
                        }
                    }
                    #endif
                    if !detailsInSheet {
                        rightPanel.transition(.move(edge: .trailing))
                    }
                }
                .animation(.snappy(duration: 0.2), value: nav.workspacePanel)

                #if BANANA_MODULE_PODCASTS
                if player.currentEpisode != nil {
                    Divider()
                    NowPlayingBar(onExpand: { nav.showFullPlayer = true })
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.bar)
                }
                #endif
            }
            .modifier(MacSharedToolbar(section: nav.section,
                                       railShown: Binding(get: { railShown }, set: setRailShown),
                                       panel: nav.workspacePanel, togglePanel: nav.togglePanel))
            #if BANANA_MODULE_PODCASTS
            .sheet(isPresented: $nav.showFullPlayer) { NowPlayingView() }
            #endif
        }
        .sheet(isPresented: Binding(get: { detailsInSheet }, set: { visible in
            if !visible && detailsInSheet { nav.closeDetails() }
        })) {
            if nav.showsDetails {
                HStack(spacing: 0) { rightPanel }
                    .frame(minHeight: 430, idealHeight: 590, maxHeight: 760)
            }
        }
        .modifier(PlanPanelSizer(railShown: wantsRail, inspector: ShellLayout.macDetailsColumn + 1,
                                 layout: $panelFit, layoutWithRail: $panelFitWithRail))
        #if BANANA_AI
        .onChange(of: chrome.showAdd) { _, requested in
            guard requested else { return }
            chrome.showAdd = false
            nav.setPanel(.chat)
        }
        .onChange(of: chrome.review) { _, section in
            guard section != nil else { return }
            chrome.review = nil
            nav.section = .review
        }
        #endif
        .background { MacPayoffPresenter() }
        .overlay {
            if commands.showsCommandMenu {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.15)
                        .ignoresSafeArea()
                        .onTapGesture { commands.showsCommandMenu = false }
                    MacCommandMenu(
                        openSettings: { openSettings() },
                        toggleSidebar: { setRailShown(!railShown) }
                    )
                        .padding(.top, 90)
                }
            }
        }
        .sheet(isPresented: $commands.showsShortcuts) { MacShortcutsSheet() }
        .onAppear {
            LaunchClock.mark("mac.root.appear")
            MacKeyMonitor.shared.install()
            MacTitleBarDoubleClick.shared.install()
        }
    }

}

private struct MacPayoffPresenter: View {
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var music: MusicController
    #endif
    #if BANANA_MODULE_WORKOUTS
    @EnvironmentObject private var fitness: FitnessStore
    @EnvironmentObject private var health: HealthKitStore
    #endif
    @EnvironmentObject private var smart: SmartScheduleStore
    @EnvironmentObject private var settings: AppSettings
    #if BANANA_MODULE_WORKOUTS
    @ObservedObject private var review = WorkoutReviewCoordinator.shared
    #endif
    @ObservedObject private var nav = MacNavigator.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .sheet(isPresented: $nav.showMorningBriefing) {
                MorningBriefingView()
                    .frame(minWidth: 480, idealWidth: 520, minHeight: 520, idealHeight: 640)
            }
            #if BANANA_MODULE_WORKOUTS
            .sheet(item: $review.pending) { subject in
                PostWorkoutReviewView(subject: subject)
            }
            #endif
            .task { checkPayoffScreens() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    checkPayoffScreens()
                    adoptGoogleAccountsAddedElsewhere()
                }
            }
            #if BANANA_MODULE_WORKOUTS
            .onReceive(ModuleStore.shared.$fitnessEligible.removeDuplicates()) { allowed in
                if !allowed { review.pending = nil }
            }
            .onChange(of: fitness.summaries.count) { _, _ in checkWorkoutReview() }
            .onChange(of: health.workouts.count) { _, _ in checkWorkoutReview() }
            #endif
    }

    private func adoptGoogleAccountsAddedElsewhere() {
        Task { @MainActor in
            guard GoogleCalendarService.shared.adoptAccountsFromStore() else { return }
            await GoogleCalendarService.shared.refresh()
            OccurrenceStore.shared.requestRecompute(reason: "Google account added on another device")
        }
    }

    private func checkPayoffScreens() {
        #if DEBUG
        #if BANANA_MODULE_WORKOUTS
        if ProcessInfo.processInfo.arguments.contains("--workout-review") {
            Task {
                await fitness.whenLoaded()
                fitness.injectSampleForPreview()
                if let summary = fitness.summaries.first, review.pending == nil {
                    review.pending = WorkoutReviewSubject(summary: summary, health: nil)
                }
            }
            return
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("--morning-briefing") { nav.showMorningBriefing = true; return }
        if SmartScheduleStore.isStoreCapture { return }
        #if BANANA_MODULE_WORKOUTS
        guard !WorkoutReviewCoordinator.isSuppressedByLaunchArguments else { return }
        #endif
        #endif
        checkMorningBriefing()
        #if BANANA_MODULE_WORKOUTS
        checkWorkoutReview()
        #endif
    }

    private func checkMorningBriefing() {
        guard settings.macMorningBriefing else { return }
        #if BANANA_MODULE_WORKOUTS
        guard review.pending == nil else { return }
        #endif
        guard scenePhase == .active, !nav.showMorningBriefing else { return }
        let now = Date()
        let plannedWake = smart.planDay(for: now)?.wake
        guard MorningBriefingSchedule.shouldShow(now: now, plannedWake: plannedWake,
                                                lastShownDay: MorningBriefingSchedule.lastShownDay(),
                                                hasContent: hasBriefingContent(on: now)) else { return }
        MorningBriefingSchedule.markShown(now)
        nav.showMorningBriefing = true
    }

    private func hasBriefingContent(on now: Date) -> Bool {
        if MorningBriefingView.nextMeeting(on: now) != nil { return true }
        #if BANANA_MODULE_WORKOUTS
        if ModuleStore.shared.includes(.workouts) {
            if health.trends.restingHR.last?.value != nil || health.trends.hrv.last?.value != nil
                || !health.trends.sleepHours.isEmpty
                || LastNightLine.latest(health.trends.nights, labels: smart.nightWakeLabelKinds,
                                        babyDuty: smart.settings.babyDutyAtNight) != nil { return true }
            if let entry = WorkoutEntry.merge(summaries: fitness.summaries, health: health.workouts).first,
               entry.start > now.addingTimeInterval(-20 * 60 * 60) { return true }
        }
        #endif
        #if BANANA_MODULE_PODCASTS
        if (ModuleStore.shared.includes(.podcasts) && player.currentEpisode != nil)
            || music.wakePlaying != nil { return true }
        #endif
        return false
    }

    #if BANANA_MODULE_WORKOUTS
    private func checkWorkoutReview() {
        #if DEBUG
        guard !WorkoutReviewCoordinator.isSuppressedByLaunchArguments else { return }
        #endif
        guard scenePhase == .active, !nav.showMorningBriefing else { return }
        guard FeatureAccessStore.fitnessAllowed else { return }
        review.check(summaries: fitness.summaries, healthWorkouts: health.workouts)
    }
    #endif
}

struct MacCommands: Commands {
    @ObservedObject private var nav = MacNavigator.shared
    @ObservedObject private var booking = BookingCenter.shared
    @ObservedObject private var modules = ModuleStore.shared

    private var context: MacCommandContext {
        MacCommandContext.live(nav: nav, modules: modules, booking: booking)
    }

    var body: some Commands {
        let current = context
        SidebarCommands()
        #if BANANA_DIRECT
        CommandGroup(after: .appInfo) {
            DirectMacUpdateButton()
        }
        #endif
        CommandGroup(replacing: .newItem) {
            if let item = MacCommandRegistry.command(id: "new-item", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            if let item = MacCommandRegistry.command(id: "new-task", in: current) {
                Button(item.menuBarTitle) {
                    nav.section = .plan
                    NotificationCenter.default.post(name: .macNewTaskRequested, object: nil)
                }
                .macShortcut(item.menuShortcut)
            }
            Divider()
            ForEach(MacCommandRegistry.sectionCommands(for: current)) { item in
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            Divider()
            if let item = MacCommandRegistry.command(id: "refresh", in: current) {
                Button(item.menuBarTitle) {
                    nav.section = .plan
                    DiagnosticJournal.shared.record(
                        operation: "calendar.manualRefresh",
                        name: "manual refresh",
                        attributes: ["source": "cmd-r"])
                    NotificationCenter.default.post(name: .macForceRefreshRequested, object: nil)
                }
                .macShortcut(item.menuShortcut)
            }
            if let item = MacCommandRegistry.command(id: "briefing", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            Divider()
            if let item = MacCommandRegistry.command(id: "command-menu", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            if let item = MacCommandRegistry.command(id: "shortcuts", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            if let item = MacCommandRegistry.command(id: "join", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
            }
        }
        CommandGroup(after: .help) {
            if let item = MacCommandRegistry.command(id: "report-problem", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
        }
        CommandGroup(before: .toolbar) {
            ForEach(MacCommandRegistry.viewMenuCommands) { item in
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            Divider()
        }
        CommandMenu("Go") {
            #if BANANA_UNRELEASED
            if let back = MacCommandRegistry.command(id: "mail-back", in: current) {
                MailBackCommand(inMail: nav.section == .mail, title: back.menuBarTitle, shortcut: back.menuShortcut)
                Divider()
            }
            #endif
            ForEach(MacCommandRegistry.goMenuCommands) { item in
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
        }
        CommandGroup(before: .textEditing) {
            if let item = MacCommandRegistry.command(id: "search", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            #if BANANA_AI
            if let item = MacCommandRegistry.command(id: "toggle-chat", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
            }
            #endif
            Divider()
        }
        CommandMenu("Calendar") {
            if let item = MacCommandRegistry.command(id: "booking-link", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
                .macShortcut(item.menuShortcut)
                .disabled(!item.isEnabledInMenuBar)
            }
            if let item = MacCommandRegistry.command(id: "share", in: current) {
                Button(item.menuBarTitle) {
                    MacCommandCenter.shared.perform(item.action)
                }
            }
        }
    }
}

#if BANANA_UNRELEASED
private struct MailBackCommand: View {
    let inMail: Bool
    let title: String
    let shortcut: MacShortcut?
    @ObservedObject private var application = MailApplication.shared

    var body: some View {
        if let session = application.session {
            Item(session: session, navigation: session.navigation, inMail: inMail, title: title, shortcut: shortcut)
        } else {
            Button(title) {}.macShortcut(shortcut).disabled(true)
        }
    }

    private struct Item: View {
        let session: MailSession
        @ObservedObject var navigation: MailNavigation
        let inMail: Bool
        let title: String
        let shortcut: MacShortcut?

        var body: some View {
            Button(title) { session.goBack() }
                .macShortcut(shortcut)
                .disabled(!inMail || !session.canGoBack)
        }
    }
}
#endif

extension Notification.Name {
    static let macForceRefreshRequested = Notification.Name("macForceRefreshRequested")
    static let macNewEventRequested = Notification.Name("macNewEventRequested")
    static let macNewTaskRequested = Notification.Name("macNewTaskRequested")
}
private struct MacRailColumnPin: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context: Context) -> Probe { Probe(width: width) }
    func updateNSView(_ view: Probe, context: Context) {
        view.width = width
        view.schedulePin()
    }

    final class Probe: NSView {
        var width: CGFloat
        private weak var observedSplit: NSSplitView?
        private weak var railColumn: NSView?
        private var pinScheduled = false

        init(width: CGFloat) { self.width = width; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observe(nil, column: nil)
            schedulePin()
        }

        func schedulePin() {
            guard !pinScheduled, window != nil else { return }
            pinScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pin()
                self.pinScheduled = false
            }
        }

        private func observe(_ split: NSSplitView?, column: NSView?) {
            railColumn = column
            guard observedSplit !== split else { return }
            if let observedSplit {
                NotificationCenter.default.removeObserver(self, name: NSSplitView.didResizeSubviewsNotification, object: observedSplit)
            }
            observedSplit = split
            if let split {
                NotificationCenter.default.addObserver(self, selector: #selector(splitDidResize(_:)),
                                                       name: NSSplitView.didResizeSubviewsNotification, object: split)
            }
        }

        @objc private func splitDidResize(_ notification: Notification) {
            guard let split = observedSplit, let column = railColumn,
                  abs(column.frame.width - width) > 0.5, !split.isSubviewCollapsed(column) else { return }
            schedulePin()
        }

        #if DEBUG
        private var appliedFixtureSize = false
        #endif

        private func pin() {
            guard window != nil else { return }
            #if DEBUG
            if !appliedFixtureSize, let window {
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "--mac-window-size"), args.indices.contains(i + 1) {
                    let parts = args[i + 1].split(separator: "x").compactMap { Double($0) }
                    if parts.count == 2, parts.allSatisfy({ $0.isFinite && $0 > 0 }) {
                        appliedFixtureSize = true
                        window.setContentSize(NSSize(width: parts[0], height: parts[1]))
                        window.center()
                    }
                }
            }
            #endif
            var column: NSView = self
            while let parent = column.superview, !(parent is NSSplitView) { column = parent }
            guard let split = column.superview as? NSSplitView, split.isVertical,
                  split.arrangedSubviews.count > 1, split.arrangedSubviews.first === column else { return }
            observe(split, column: column)

            if split.autosaveName != nil { split.autosaveName = nil }
            let controller = split.delegate as? NSSplitViewController ?? split.nextResponder as? NSSplitViewController
            let sidebar = controller?.splitViewItems.first
            if let sidebar {
                if sidebar.minimumThickness != width { sidebar.minimumThickness = width }
                if sidebar.maximumThickness != width { sidebar.maximumThickness = width }
                if !sidebar.canCollapse { sidebar.canCollapse = true }
            }
            guard sidebar?.isCollapsed != true, !split.isSubviewCollapsed(column),
                  split.bounds.width > width, abs(column.frame.width - width) > 0.5 else { return }
            split.setPosition(width, ofDividerAt: 0)
        }
    }
}

#endif
