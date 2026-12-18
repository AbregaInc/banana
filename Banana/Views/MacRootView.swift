#if os(macOS)
import AppKit
import SwiftUI

typealias MacSection = AppSection

@MainActor
final class MacNavigator: ObservableObject {
    static let shared = MacNavigator()
    @Published var section: AppSection = .plan {
        didSet {
            if section == .workouts, bodyPage != .workouts { bodyPage = .workouts }
            if section == .nutrition, bodyPage != .food { bodyPage = .food }
            if oldValue == .plan, section != .plan {
                setPanel(WorkspacePanel.afterLeavingPlan(current: workspacePanel))
            }
        }
    }
    @Published private(set) var bodyPage: BodyPage = .workouts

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
        }
    }
}

struct MacGatedRootView: View {
    @EnvironmentObject private var onboarding: OnboardingStore
    @Environment(\.scenePhase) private var scenePhase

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
        .task { await onboarding.refresh() }
        .onChange(of: scenePhase) { _, phase in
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
    @ObservedObject private var badges = ActionBadges.shared
    @ObservedObject private var modules = ModuleStore.shared

    private func badgeCount(_ section: AppSection) -> Int {
        switch section {
        case .plan: badges.counts.plan
        case .nutrition: badges.counts.nutrition
        default: 0
        }
    }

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
        case .body:
            let choices = BodyPage.choices(wide: false, with: modules.effectiveChoice)
            if let page = choices.contains(nav.bodyPage) ? nav.bodyPage : choices.first {
                nav.openBody(page)
            }
        case .notes: nav.section = .notes
        case .library: nav.section = .library
        case .review: nav.section = .review
        case .settings: openSettings()
        }
    }

    @AppStorage(ShellRailVisibility.key) private var railPreference: Bool?

    private var railShown: Bool {
        ShellRailVisibility.macShown(preference: railPreference, pages: railPages,
                                     hasCalendars: !ShellCalendarScope.shared.accounts.isEmpty)
    }

    private func setRailShown(_ shown: Bool) {
        if shown != railShown { railPreference = shown }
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
            .frame(width: 350)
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
                         bodyPages: BodyPage.choices(wide: false, with: modules.effectiveChoice),
                         bodyCurrent: railCurrent == .body ? nav.bodyPage : nil,
                         openBody: nav.openBody)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("app.sidebar")
                .navigationSplitViewColumnWidth(min: ShellSidebar.width, ideal: ShellSidebar.width, max: ShellSidebar.width)
                .background(MacRailColumnPin(width: ShellSidebar.width))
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
                        try? await Task.sleep(for: .seconds(2))
                        guard MailApplication.shared.session == nil else { return }
                        if let unread = await MailBadgeLaunchRead.read(), MailApplication.shared.session == nil {
                            ActionBadges.shared.setMailInbox(unread)
                        }
                        MailApplication.shared.startIfOutgoingWorkWaits()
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
                    rightPanel
                        .transition(.move(edge: .trailing))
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
                    MacCommandMenu()
                        .padding(.top, 90)
                }
            }
        }
        .sheet(isPresented: $commands.showsShortcuts) { MacShortcutsSheet() }
        .onAppear { MacKeyMonitor.shared.install() }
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
        review.check(summaries: fitness.summaries, healthWorkouts: health.workouts)
    }
    #endif
}

struct MacCommands: Commands {
    @ObservedObject private var nav = MacNavigator.shared
    @ObservedObject private var booking = BookingCenter.shared
    @ObservedObject private var modules = ModuleStore.shared

    private var newItemTitle: String {
        if nav.section != .mail { return "New Event" }
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        return modules.whatsAppEligible ? "New Email" : "New Message"
        #else
        return "New Message"
        #endif
    }

    var body: some Commands {
        SidebarCommands()
        #if BANANA_DIRECT
        CommandGroup(after: .appInfo) {
            DirectMacUpdateButton()
        }
        #endif
        CommandGroup(replacing: .newItem) {
            Button(newItemTitle) {
                #if BANANA_UNRELEASED
                if nav.section == .mail {
                    if MessagesInboxController.shared.accountScope == .whatsApp {
                        MessagesInboxController.shared.accountScope = .all
                    }
                    MailSession.existing?.compose()
                    return
                }
                #endif
                nav.section = .plan
                NotificationCenter.default.post(name: .macNewEventRequested, object: nil)
            }
            .keyboardShortcut("n", modifiers: .command)
            Button("New Task") {
                nav.section = .plan
                NotificationCenter.default.post(name: .macNewTaskRequested, object: nil)
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            ForEach(Array(AppSection.macShortcuts.filter { $0.isShown(with: modules.effectiveChoice) }.prefix(9).enumerated()), id: \.element) { index, section in
                Button(section.title) { nav.section = section }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
            Divider()
            Button("Refresh Calendar") {
                nav.section = .plan
                DiagnosticJournal.shared.record(
                    operation: "calendar.manualRefresh",
                    name: "manual refresh",
                    attributes: ["source": "cmd-r"])
                NotificationCenter.default.post(name: .macForceRefreshRequested, object: nil)
            }
            .keyboardShortcut("r", modifiers: .command)
            Button("Morning Briefing") {
                nav.showMorningBriefing = true
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button("Command Menu…") {
                #if BANANA_UNRELEASED
                if MailSession.existing?.composer?.format.requestLink() == true { return }
                #endif
                MacCommandCenter.shared.showsCommandMenu.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)
            Button("Keyboard Shortcuts") {
                MacCommandCenter.shared.showsShortcuts = true
            }
            .keyboardShortcut("/", modifiers: .command)
            Button("Join Next Meeting") {
                MacCommandCenter.shared.perform(.joinNextMeeting)
            }
        }
        CommandGroup(after: .help) {
            Button("Report a Problem\u{2026}") { ProblemReportCenter.shared.open() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
        }
        CommandGroup(before: .toolbar) {
            ForEach(MacMenuCommands.views, id: \.title) { item in
                Button(item.title) { MacCommandCenter.shared.perform(item.action) }
                    .keyboardShortcut(item.key, modifiers: [.command, .option])
            }
            Divider()
        }
        CommandMenu("Go") {
            #if BANANA_UNRELEASED
            MailBackCommand(inMail: nav.section == .mail)
            Divider()
            #endif
            ForEach(MacMenuCommands.go, id: \.title) { item in
                Button(item.title) { MacCommandCenter.shared.perform(item.action) }
                    .keyboardShortcut(item.key, modifiers: item.modifiers)
            }
        }
        CommandGroup(before: .textEditing) {
            Button(ShellAssistant.isAvailable ? "Search or Ask" : "Search") { ShellSearch.shared.focusRequests.send(true) }
                .keyboardShortcut("f", modifiers: .command)
            #if BANANA_AI
            Button(nav.showsAssistant ? "Hide Chat" : "Show Chat") {
                nav.togglePanel(.chat)
            }
            .keyboardShortcut("j", modifiers: .command)
            #endif
            Divider()
        }
        CommandMenu("Calendar") {
            Button("Copy Booking Link") { booking.copyLink() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!booking.canShare)
            Button("Share Availability\u{2026}") { MacCommandCenter.shared.perform(.shareAvailability) }
        }
    }
}

#if BANANA_UNRELEASED
private struct MailBackCommand: View {
    let inMail: Bool
    @ObservedObject private var application = MailApplication.shared

    var body: some View {
        if let session = application.session {
            Item(session: session, navigation: session.navigation, inMail: inMail)
        } else {
            Button("Back") {}.keyboardShortcut("[", modifiers: .command).disabled(true)
        }
    }

    private struct Item: View {
        let session: MailSession
        @ObservedObject var navigation: MailNavigation
        let inMail: Bool

        var body: some View {
            Button("Back") { session.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!inMail || !session.canGoBack)
        }
    }
}
#endif

enum MacMenuCommands {
    struct Item {
        let title: String
        let key: KeyEquivalent
        var modifiers: EventModifiers = [.command, .option]
        let action: MacCalendarAction
    }

    static let views: [Item] = [
        Item(title: "Day", key: "1", action: .dayView),
        Item(title: "3 Days", key: "3", action: .span(3)),
        Item(title: "5 Days", key: "5", action: .span(5)),
        Item(title: "Week", key: "7", action: .weekView),
    ]

    static let go: [Item] = [
        Item(title: "Previous", key: .leftArrow, action: .previousPeriod),
        Item(title: "Next", key: .rightArrow, action: .nextPeriod),
        Item(title: "Today", key: "t", modifiers: .command, action: .today),
    ]
}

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
