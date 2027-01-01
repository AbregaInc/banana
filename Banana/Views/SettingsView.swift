import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import ServiceManagement
#endif

struct CloudHistoryNotice: View {
    @ObservedObject private var sync = SpaceSyncQuestions.shared

    var body: some View {
        if sync.historyBlocked {
            Label("Some changes are waiting for cloud space. Banana will retry.", systemImage: "icloud.slash")
                .foregroundStyle(DS.Palette.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.cloudHistory.full")
        }
    }
}

private struct MigrationProgressLine: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var progress = MoveOver.progress

    var body: some View {
        if let line = progress.line {
            let watching = progress.shouldWatch(active: phase == .active)
            Text(line)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.bananaAccount.moving")
                .task(id: watching) {
                    if watching { await progress.watch() }
                }
        }
    }
}

struct SettingsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var showsDoneButton = false
    #if DEBUG && os(macOS)
    var debugSubpage: (() -> AnyView)? = nil
    var debugForcePage: SettingsPage? = nil
    #endif

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.bottomBarShell) private var bottomBarShell
    @EnvironmentObject var settings: AppSettings

    private static func eventReminderFooter(leads: [Int]) -> String? {
        leads.isEmpty ? nil : "Apple Calendar and Google Calendar may send their own alerts."
    }

    private static func eventLeadLabel(_ lead: Int) -> String {
        lead == 0 ? "At the start" : "\(lead) minutes before"
    }

    private func eventLeadBinding(_ lead: Int) -> Binding<Bool> {
        Binding(
            get: { settings.eventAlertLeads.contains(lead) },
            set: { on in
                var leads = Set(settings.eventAlertLeads)
                let wasEmpty = leads.isEmpty
                if on { leads.insert(lead) } else { leads.remove(lead) }
                settings.eventAlertLeads = leads.sorted(by: >)
                if wasEmpty, !leads.isEmpty {
                    Task { _ = await NotificationService.requestAuthorization() }
                }
            }
        )
    }
    @EnvironmentObject private var smart: SmartScheduleStore
    #if BANANA_MODULE_PODCASTS
    private var downloads: DownloadManager { WakeCoordinator.shared.downloads }
    #endif
    private var occurrences: OccurrenceStore { .shared }
    #if BANANA_MODULE_WORKOUTS
    @EnvironmentObject var health: HealthKitStore
    #endif
    #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
    @EnvironmentObject var connectivity: PhoneConnectivity
    #endif
    @EnvironmentObject private var onboarding: OnboardingStore
    #if BANANA_MODULE_PODCASTS
    @EnvironmentObject private var music: MusicController
    #endif
    #if os(iOS)
    @EnvironmentObject private var alarms: AlarmStore
    #endif
    @ObservedObject private var calendarWriteBack = CalendarWriteBack.shared
    @ObservedObject private var hubStatus = HubStatusStore.shared
    @StateObject private var googleCalendar = GoogleCalendarService.shared
    @ObservedObject private var bananaAccount = BananaAccount.shared
    @ObservedObject private var spaceQuestions = SpaceSyncQuestions.shared
    @ObservedObject private var modules = ModuleStore.shared
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var booking = BookingCenter.shared
    @ObservedObject private var problemReporter = ProblemReporter.shared
    @State private var confirmingAccountDelete = false
    @State private var confirmingSignOut = false
    #if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
    @AppStorage(LocalTranscriptionEngine.defaultsKey)
    private var transcriptionEngine: LocalTranscriptionEngine = .apple
    @State private var labelsSpeakers = SpeakerLabelling.enabled
    #endif
    @State private var searchPresented = false
    @State private var searchAnchor: String?
    @State private var searchSelection = 0
    @State private var settingsSearch = ""

    @State private var choosingBusyCalendars = false
    @State private var confirmPurge = false
    @State private var confirmDisableWriteBack = false
    @State private var confirmDisconnectAll = false
    @State private var accountPendingDisconnect: String?
    @State private var askedWithoutAnswer: Set<SetupItem> = []
    private var setup = SetupAccess()
    @Environment(\.openURL) private var openURL
    @AppStorage(Telemetry.shareUsageKey) private var sharesUsage = Telemetry.sharesUsageByDefault
    #if os(macOS)
    @AppStorage(MenuBarAgendaSetting.key) private var showsMenuBarAgenda = true
    @AppStorage(TripTimeZone.enabledKey) private var showsTripTimeZone = true
    @AppStorage(TripTimeZone.homeKey) private var homeTimeZoneID = ""
    @AppStorage("meetingDetectionEnabled") private var meetingDetectionEnabled = true
    @AppStorage("meetingSystemAudioEnabled") private var meetingSystemAudioEnabled = true
    @State private var macMicrophoneStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var macAccessibilityGranted = AXIsProcessTrusted()
    @State private var macSystemAudioGranted = CGPreflightScreenCaptureAccess()
    @State private var watchTransferRequested = false
    #endif

    @Environment(\.layoutClass) private var layoutClass

    private var usesTwoPanes: Bool {
        #if os(macOS)
        true
        #else
        layoutClass == .regular && !showsDoneButton
        #endif
    }

    var body: some View {
        let _ = RenderStats.note("SettingsView")
        Group {
            #if os(macOS)
            macBody
            #else
            if usesTwoPanes { padBody } else { phoneBody }
            #endif
        }
        .task { refreshWriteBack() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshWriteBack() }
        }
        .onChange(of: visiblePages) { leaveHiddenPage() }
        .onChange(of: selectedPage) { _, destination in
            if destination == nil { searchAnchor = nil }
        }
    }

    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("macSettingsPage") private var storedMacPage: SettingsPage = .accounts

    private var selectedPage: SettingsPage? {
        get {
            #if DEBUG && os(macOS)
            if let debugForcePage { return debugForcePage }
            #endif
            return isShown(storedMacPage) ? storedMacPage : .accounts
        }
        nonmutating set { if let newValue { storedMacPage = newValue } }
    }
    #else
    #if DEBUG
    @State private var phonePath = Self.previewPage.map { [$0] } ?? []
    #else
    @State private var phonePath: [SettingsPage] = []
    #endif

    private var selectedPage: SettingsPage? {
        get { phonePath.first ?? (usesTwoPanes ? .accounts : nil) }
        nonmutating set { phonePath = newValue.map { [$0] } ?? [] }
    }
    #endif

    private var visiblePages: Set<SettingsPage> {
        Set(SettingsPage.allCases.filter(isShown))
    }

    private var searching: Bool { !settingsSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var sidebarSelection: Binding<SettingsPage?> {
        Binding(
            get: { searching ? nil : selectedPage },
            set: { destination in
                guard let destination, !searching else { return }
                searchAnchor = nil
                selectedPage = destination
            }
        )
    }

    @ViewBuilder private var pageRows: some View {
        if searching {
            searchResults
        } else {
            let visible = visiblePages
            ForEach(SettingsGroup.allCases) { group in
                let pages = group.topLevelPages(in: visible)
                if !pages.isEmpty {
                    Section {
                        ForEach(pages, id: \.self) { destination in
                            if usesTwoPanes {
                                sidebarRow(destination)
                            } else {
                                NavigationLink(value: destination) {
                                    settingsRow(destination)
                                }
                                .accessibilityIdentifier(destination == .accounts ? "settings.accounts" : "settings.page." + destination.rawValue)
                            }
                        }
                    } header: {
                        if let heading = group.heading { Text(heading) }
                    }
                }
            }
        }
    }

    private var pagePane: some View {
        NavigationStack {
            #if DEBUG && os(macOS)
            if let debugSubpage {
                debugSubpage()
            } else if let selectedPage {
                linkedPage(selectedPage)
            }
            #else
            if let selectedPage {
                linkedPage(selectedPage)
            }
            #endif
        }
        .id("\(selectedPage?.rawValue ?? "")-\(searchSelection)")
    }

    private func linkedPage(_ destination: SettingsPage) -> some View {
        ScrollViewReader { proxy in
            page(destination)
                .task(id: searchAnchor) {
                    guard let anchor = searchAnchor else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(anchor, anchor: .center)
                }
        }
    }

    #if os(iOS)
    private var padBody: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) { pageRows }
                .listStyle(.sidebar)
                .accessibilityIdentifier("settings.sidebar")
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $settingsSearch, isPresented: $searchPresented,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: "Search settings")
                .onSubmit(of: .search) { openFirstResult() }
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 350)
        } detail: {
            pagePane
        }
        .navigationSplitViewStyle(.balanced)
    }
    #endif

    #if os(macOS)
    private var macBody: some View {
        HStack(spacing: 0) {
            macSidebar
                .frame(width: 228)
                .frame(maxHeight: .infinity)
                .background(colorScheme == .dark ? Color(nsColor: .controlBackgroundColor).opacity(0.45) : Color(nsColor: .underPageBackgroundColor))
            Divider()
            pagePane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .background(MacSettingsWindowChrome())
        .frame(minWidth: 760, idealWidth: 880, maxWidth: .infinity, minHeight: 520, idealHeight: 680, maxHeight: .infinity)
    }

    private var macSidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Search", text: $settingsSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit { openFirstResult() }
                if !settingsSearch.isEmpty {
                    Button { settingsSearch = "" } label: {
                        PaletteDismissIcon(size: 12)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.07) : Color.primary.opacity(0.055),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09), lineWidth: 0.5)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if searching {
                        let results = destinations
                        if results.isEmpty {
                            Text("No matches")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                        } else {
                            ForEach(results) { result in
                                Button { openSearchResult(result) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(result.page.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.primary)
                                        if !result.preview.isEmpty {
                                            Text(result.preview)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("settings.result." + result.page.rawValue)
                            }
                        }
                    } else {
                        let visible = visiblePages
                        let shownGroups = SettingsGroup.allCases.filter { !$0.topLevelPages(in: visible).isEmpty }
                        ForEach(Array(shownGroups.enumerated()), id: \.element.id) { index, group in
                            let pages = group.topLevelPages(in: visible)
                            if let heading = group.heading {
                                Text(heading)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.top, index == 0 ? 4 : 12)
                                    .padding(.bottom, 3)
                            } else if index > 0 {
                                Divider()
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                            }
                            ForEach(pages, id: \.self) { destination in
                                macSidebarButton(destination)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .accessibilityIdentifier("settings.sidebar")
        }
    }

    private func macSidebarButton(_ destination: SettingsPage) -> some View {
        let isSelected = !searching && selectedPage == destination
        return Button {
            searchAnchor = nil
            selectedPage = destination
        } label: {
            HStack(spacing: 8) {
                Image(systemName: destination.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? DS.Palette.accent : Color.secondary)
                    .frame(width: 18)
                Text(destination.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                isSelected ? DS.Palette.accent.opacity(colorScheme == .dark ? 0.24 : 0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(destination == .accounts ? "settings.accounts" : "settings.page." + destination.rawValue)
    }
    #endif

    private func isShown(_ page: SettingsPage) -> Bool {
        if page == .appIcon { return PlatformAppIcon.isSupported }
        #if !(os(macOS) && BANANA_AI)
        if page == .ai { return false }
        #endif
        #if !BANANA_FEATURE_VOICE
        if page == .dictation { return false }
        #endif
        if page == .modules, !modules.selectable.contains(where: \.isAvailable) { return false }
        #if BANANA_PUBLIC
        if page == .mail { return false }
        #endif
        #if !(BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT)
        if page == .desktopLink { return false }
        #endif
        #if os(macOS)
        if page == .watch, !modules.includes(.podcasts) { return false }
        #endif
        guard page.isCarried(by: AppModule.carried) else { return false }
        return page.module.map(modules.includes) ?? true
    }

    private func leaveHiddenPage() {
        if let selectedPage, !isShown(selectedPage) {
            searchAnchor = nil
            self.selectedPage = usesTwoPanes ? .accounts : nil
        }
    }

    private func sidebarRow(_ page: SettingsPage) -> some View {
        Label(page.title, systemImage: page.symbol)
            .fixedSize(horizontal: false, vertical: true)
            .tag(page)
            .accessibilityIdentifier(page == .accounts ? "settings.accounts" : "settings.page." + page.rawValue)
    }

    #if os(iOS)
    private var phoneBody: some View {
        NavigationStack(path: $phonePath) {
            Form { pageRows }
                .searchable(text: $settingsSearch, isPresented: $searchPresented,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: "Search settings")
                .onSubmit(of: .search) { openFirstResult() }
                .settingsFormStyle()
                .shellBottomBarClearance()
                .pageNavigationTitle("Settings", presented: true)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if showsDoneButton {
                        SheetClose { dismiss() }
                    }
                }
                .navigationDestination(for: SettingsPage.self) { linkedPage($0) }
        }
        .environment(\.bottomBarShell, showsDoneButton ? false : bottomBarShell)
    }
    #if DEBUG
    private static var previewPage: SettingsPage? {
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "--settings-page"), arguments.indices.contains(flag + 1) {
            return SettingsPage(rawValue: arguments[flag + 1])
        }
        if arguments.contains("--settings-accounts") { return .accounts }
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if arguments.contains("--settings-desktop-link") { return .desktopLink }
        #endif
        return nil
    }
    #endif
    #endif

    private func page(_ page: SettingsPage) -> AnyView {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if page == .desktopLink { return AnyView(DesktopLinkSettings()) }
        #endif
        if page == .wake {
            return AnyView(SmartScheduleView().navigationTitle(page.title))
        }
        if page == .travel { return AnyView(TravelSettingsView()) }
        if page == .booking {
            return AnyView(BookingSettingsView())
        }
        return AnyView(pageForm(page))
    }

    private func pageForm(_ page: SettingsPage) -> some View {
        #if os(macOS)
        Group {
            if page == .about {
                VStack(spacing: 0) {
                    macAboutHeader
                        .padding(.top, 20)
                        .padding(.bottom, 4)
                    Form { pageSections(page) }
                        .settingsFormStyle()
                }
            } else {
                Form { pageSections(page) }
                    .settingsFormStyle()
            }
        }
        .navigationTitle(page.title)
        .sheet(isPresented: $choosingBusyCalendars) {
            NavigationStack {
                Form { WriteBackCalendarPicker() }
                    .settingsFormStyle()
                    .navigationTitle("Calendars")
                    .toolbar {
                        SheetClose { choosingBusyCalendars = false }
                    }
            }
            .frame(width: 420, height: 420)
        }
        #else
        Form { pageSections(page) }
            .settingsFormStyle()
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $choosingBusyCalendars) {
                NavigationStack {
                    Form { WriteBackCalendarPicker() }
                        .settingsFormStyle()
                        .navigationTitle("Calendars")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { SheetClose { choosingBusyCalendars = false } }
                }
            }
        #endif
    }

    private func pageSections(_ page: SettingsPage) -> AnyView {
        switch page {
        case .accounts:
            AnyView(Group {
                googleCalendarSection
                #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                WhatsAppSettingsSection(showsHistoryNotice: false)
                    .id("accounts.whatsapp")
                #elseif os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                MobileWhatsAppSettings(showsHistoryNotice: false)
                    .id("accounts.whatsapp")
                #endif
                bananaAccountSection.id("accounts.banana")
            })
        case .calendar:
            AnyView(Group {
                if let notice = busyCopyNotice {
                    Section { BusyCopyNoticeRow(notice: notice, perform: resolve) }
                }
                plannerSection
                calendarCoverageSection
                calendarSchedulingSection
                #if os(macOS) && BANANA_MODULE_NOTES
                macMeetingsSection.id("voice.meetings")
                #endif
            })
        case .ai:
            #if os(macOS) && BANANA_AI
            AnyView(LocalModelSettingsSection().id("ai.model"))
            #else
            AnyView(EmptyView())
            #endif
        case .appIcon:
            AnyView(AppIconChoices())
        case .modules:
            AnyView(modulesSection)
        #if BANANA_MODULE_PODCASTS
        case .podcasts:
            AnyView(Group {
                podcastsSection
                transcriptsSection.id("podcasts.transcripts")
                autoSleepSection.id("podcasts.sleep")
            })
        case .watch:
            AnyView(watchSection)
        #else
        case .podcasts, .watch:
            AnyView(EmptyView())
        #endif
        #if BANANA_MODULE_WORKOUTS
        case .workouts:
            AnyView(Group {
                fitnessUnitsSection
                appleHealthSection.id("workouts.health")
            })
        #else
        case .workouts:
            AnyView(EmptyView())
        #endif
        #if BANANA_MODULE_FOOD
        case .food:
            AnyView(Group {
                MealPhotoScanSettingsSection()
                Section {} footer: {
                    Text("Taken recommends no supplement or dose.")
                }
            })
        #else
        case .food:
            AnyView(EmptyView())
        #endif
        #if !BANANA_PUBLIC
        case .mail:
            AnyView(mailSection)
        #else
        case .mail:
            AnyView(EmptyView())
        #endif
        case .permissions:
            AnyView(permissionsSection)
        case .dictation:
            #if BANANA_FEATURE_VOICE
            AnyView(DictationSettings())
            #else
            AnyView(EmptyView())
            #endif
        case .about:
            AnyView(Group {
                #if DEBUG
                if DemoEntryButton.isEnabled { Section { DemoEntryButton() } }
                #endif
                versionsSection
                #if os(macOS) && BANANA_DIRECT
                DirectMacUpdateSettings().id("about.updates")
                #endif
                diagnosticsSection.id("about.diagnostics")
                privacySection.id("about.privacy")
            })
        case .wake, .booking, .desktopLink, .travel:
            AnyView(EmptyView())
        }
    }

    private var searchContext: SettingsSearchCatalog.Context {
        let isSignedIn = BananaService.isAvailable && bananaAccount.isSignedIn
        let canSyncHealth = isSignedIn && SpaceSyncFlag.isOn && spaceQuestions.engineRunning && SpaceSyncQuestions.appliesToBuild()
        let canSyncDevice = isSignedIn && SpaceSyncFlag.isOn && !canSyncHealth && spaceQuestions.declinedChange != nil
        let speakerLabellingAvailable: Bool = {
            #if BANANA_MODULE_PODCASTS
            SpeakerLabelling.available
            #else
            false
            #endif
        }()
        return SettingsSearchCatalog.Context(
            shownPages: visiblePages,
            whatsAppAvailable: featureAccess.whatsAppAvailable,
            canShareUsage: Telemetry.shared.canSend,
            isBananaAccountSignedIn: isSignedIn,
            canSyncHealth: canSyncHealth,
            canSyncDevice: canSyncDevice,
            speakerLabellingAvailable: speakerLabellingAvailable,
            isPhone: DeviceRole.current.isHub,
            enabledWake: smart.settings.enabled,
            recoveryAvailable: AppModule.workouts.isAvailable && modules.fitnessEligible,
            hasBothLocations: smart.settings.hasHome && smart.settings.hasWork,
            moduleNames: modules.selectable.map(\.title),
            permissionNames: SetupItem.list(isHub: DeviceRole.current.isHub, modules: modules.effectiveChoice).map { permissionTitle(for: $0) },
            hasUnsentReports: !problemReporter.pendingUserReports.isEmpty,
            supportsMeetingCapture: SettingsSearchCatalog.BuildFlags.current.isMac && AppModule.carried.contains(.notes),
            supportsSystemDictation: {
                #if os(macOS) && BANANA_FEATURE_VOICE
                MacVoiceCapabilities.supportsSystemWideDictation
                #else
                false
                #endif
            }()
        )
    }

    private var destinations: [SettingsSearchResult] {
        SettingsSearchCatalog.destinations(for: settingsSearch, in: searchContext)
    }

    private func openFirstResult() {
        if let first = destinations.first { openSearchResult(first) }
    }

    private func openSearchResult(_ result: SettingsSearchResult) {
        guard isShown(result.page) else { return }
        settingsSearch = ""
        searchPresented = false
        searchAnchor = result.anchor
        searchSelection += 1
        selectedPage = result.page
    }

    private var searchResults: some View {
        let results = destinations
        return Section {
            if results.isEmpty {
                ContentUnavailableView.search(text: settingsSearch)
            }
            ForEach(results) { result in
                Button {
                    openSearchResult(result)
                } label: {
                    SettingsResultLabel(result: result)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings.result." + result.page.rawValue)
            }
        }
    }

    private var needsBananaSignIn: Bool {
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return false }
        #endif
        return BananaService.isAvailable && !bananaAccount.isSignedIn && googleCalendar.isConnected
    }

    private var accountStatus: String {
        if !bananaAccount.isSignedIn, bananaAccount.lastError != nil { return "Couldn\u{2019}t sign in" }
        if !googleCalendar.isConnected { return "Calendar not connected" }
        if needsBananaSignIn { return "Signed out" }
        if !googleCalendar.accountsToSignInAgain.isEmpty { return "Reconnect needed" }
        if googleCalendar.isWorking { return "Syncing" }
        let calendars = googleCalendar.calendars.count
        return "Live \u{00B7} \(calendars) calendar\(calendars == 1 ? "" : "s")"
    }

    private var busyCopyNotice: BusyCopyNotice? {
        #if DEBUG
        if let sample = BusyCopyNotice.sample { return sample }
        #endif
        guard calendarWriteBack.calendarAuthorized else { return nil }
        return BusyCopyNotice.resolve(.init(
            enabled: calendarWriteBack.enabled,
            signInAgain: Array(googleCalendar.accountsToSignInAgain),
            hasDegradedSources: googleCalendar.hasDegradedSources,
            destinationCount: calendarWriteBack.resolvedDestinationIDs(
                excluding: smart.settings.writeBackExcludedCalendarIDs,
                includingShared: smart.settings.writeBackSharedCalendarIDs).count,
            heldRemovalCount: calendarWriteBack.heldRemovalCount,
            removingCount: calendarWriteBack.removingCount,
            lastError: calendarWriteBack.lastError,
            unsettledError: calendarWriteBack.unsettledError,
            sinceSettled: Date().timeIntervalSince(calendarWriteBack.settledAt),
            rebuilding: calendarWriteBack.rebuilding,
            cleanupRunning: calendarWriteBack.cleanupRunning,
            cleanupPending: calendarWriteBack.cleanupPending))
    }

    private var calendarSummary: String? {
        if let summary = busyCopyNotice?.summary { return summary }
        if case .awaitingConfirmation = calendarWriteBack.adoption { return "Older busy blocks" }
        return nil
    }

    private func resolve(_ action: BusyCopyNotice.Action) {
        switch action {
        case .signIn(let email): reconnect(email)
        case .chooseCalendars: choosingBusyCalendars = true
        case .confirmRemoval:
            calendarWriteBack.approveHeldRemovals()
            occurrences.requestRecompute(reason: "held removals approved")
        case .tryAgain:
            if calendarWriteBack.enabled { occurrences.requestRecompute(reason: "busy blocks retried") }
            else { Task { await calendarWriteBack.retryCleanup() } }
        case .removeLeftovers: Task { await calendarWriteBack.retryCleanup() }
        }
    }

    private func summary(for page: SettingsPage) -> String? {
        switch page {
        case .accounts: accountStatus
        case .calendar: calendarSummary
        case .booking: bookingSummary
        case .travel: smart.settings.transitMode.label
        case .wake: smart.settings.enabled ? "On" : "Off"
        case .permissions: missingPermissions > 0 ? "\(missingPermissions) to review" : nil
        case .about: Self.bundleVersion
        default: nil
        }
    }

    private func settingsRow(_ page: SettingsPage) -> some View {
        SettingsNavigationLabel(page: page, summary: summary(for: page))
    }

    #if !BANANA_PUBLIC
    @ViewBuilder private var mailSection: some View {
        MailAccountsSettingsSection()
        Section {
            Toggle("New mail notifications", isOn: $settings.mailNotificationsEnabled)
                .id("mail.notifications")
                .accessibilityIdentifier("settings.mailNotifications")
                .onChange(of: settings.mailNotificationsEnabled) { _, on in
                    if on { Task { await MailPushes.requestPermissionIfUndecided() } }
                }
                .task { MailApplication.shared.start() }
            Picker("Default reply", selection: $settings.mailDefaultReplyAll) {
                Text("Reply to all").tag(true)
                Text("Reply").tag(false)
            }
            .id("mail.defaultReply")
            .accessibilityIdentifier("settings.mailDefaultReply")
        }
        #if os(macOS) && BANANA_AI
        MailOvernightDraftSettingsSection(accounts: googleCalendar.accounts).id("mail.overnight")
        #endif
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable {
            Section {
                NavigationLink("WhatsApp") {
                    Form {
                        #if os(macOS)
                        WhatsAppSettingsSection()
                        #else
                        MobileWhatsAppSettings()
                        #endif
                    }
                    .settingsFormStyle()
                    .navigationTitle("WhatsApp")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                }
            }
        }
        #endif
    }
    #endif

    @ViewBuilder private var modulesSection: some View {
        let available = modules.selectable.filter(\.isAvailable)
        if !available.isEmpty {
            Section("Show in Banana") {
                ForEach(available) { module in
                    Toggle(isOn: Binding(get: { modules.includes(module) },
                                         set: { modules.set(module, on: $0) })) {
                        HStack(spacing: DS.Space.s) {
                            Image(systemName: module == .notes ? "note.text" : module.symbol)
                                .foregroundStyle(.secondary)
                                .frame(width: 20, alignment: .center)
                                .accessibilityHidden(true)
                            Text(module.title)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .id("module." + module.title)
                    .accessibilityIdentifier("settings.module.\(module.rawValue)")
                }
            }
        }
    }

    private var missingPermissions: Int {
        setup.checklist.missing
    }

    private var bookingSummary: String? {
        booking.handle != nil ? "On" : "Off"
    }

    private var eventRemindersSummary: String {
        let leads = settings.eventAlertLeads.sorted()
        if leads.isEmpty { return "Off" }
        if leads.count == 1, let only = leads.first {
            return only == 0 ? "At start" : "\(only) min before"
        }
        return "\(leads.count) alerts"
    }

    private var busyBlocksSummary: String {
        if let summary = busyCopyNotice?.summary { return summary }
        return calendarWriteBack.enabled ? "On" : "Off"
    }

    #if BANANA_MODULE_PODCASTS
    @ViewBuilder private var podcastsSection: some View {
            Section {
                Toggle(isOn: $settings.recordListenLocation) {
                    Text("Record where I listen")
                }
                Toggle(isOn: $settings.automaticAdSkip) {
                    Text("Skip ads automatically")
                }
                .accessibilityIdentifier("settings.automaticAdSkip")
            } header: {
                Text("Listening")
            } footer: {
                Text("Misses some ads. Rewind into a skip to hear it.")
            }
    }
    #endif
    @ViewBuilder private var eventRemindersSection: some View {
            Section {
                ForEach(EventAlertPlan.offeredLeads, id: \.self) { lead in
                    Toggle(Self.eventLeadLabel(lead), isOn: eventLeadBinding(lead))
                        .accessibilityIdentifier("settings.eventAlert.\(lead)")
                }
            } footer: {
                if let footer = Self.eventReminderFooter(leads: settings.eventAlertLeads) { Text(footer) }
            }
    }
    #if BANANA_MODULE_PODCASTS
    @ViewBuilder private var transcriptsSection: some View {
            Section {
                Picker("Local fallback", selection: $transcriptionEngine) {
                    ForEach(LocalTranscriptionEngine.allCases) { engine in
                        Text(engine.title).tag(engine)
                    }
                }
                .onChange(of: transcriptionEngine) { _, engine in
                    LocalTranscriptionEngine.selected = engine
                    TranscriptCoordinator.shared.scheduleOvernight()
                }
                if transcriptionEngine == .parakeet {
                    Text("Downloads 565 MB on first use")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if SpeakerLabelling.available {
                    Toggle("Label who\u{2019}s speaking", isOn: $labelsSpeakers)
                        .onChange(of: labelsSpeakers) { _, on in SpeakerLabelling.enabled = on }
                        .accessibilityIdentifier("settings.speakerLabels")
                    if labelsSpeakers {
                        Text("Downloads 21 MB on first use")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Podcast Transcripts")
            } footer: {
                Text("Used when a show has no transcript. Set per device.")
            }
    }
    #endif
    #if BANANA_MODULE_PODCASTS
    @ViewBuilder private var autoSleepSection: some View {
            Section {
                Picker("Fade-out after", selection: $settings.sleepTimerMinutes) {
                    ForEach(AppSettings.sleepDurationOptions, id: \.self) { Text("\($0) min").tag($0) }
                }
                Toggle(isOn: $settings.autoSleepTimer) {
                    Text("Auto-start at bedtime")
                }
                if settings.autoSleepTimer {
                    Picker("Bedtime after", selection: $settings.autoSleepAfterHour) {
                        ForEach([20, 21, 22, 23], id: \.self) { Text(hourLabel($0)).tag($0) }
                    }
                }
            } header: {
                Text("Auto-Sleep at Night")
            }
    }
    #endif
    #if BANANA_MODULE_WORKOUTS
    @ViewBuilder private var fitnessUnitsSection: some View {
            Section {
                Picker("Distance", selection: $settings.distanceUnit) {
                    ForEach(DistanceUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
                Picker("Pool length", selection: $settings.poolLength) {
                    ForEach(PoolLength.allCases) { length in
                        Text(length.label).tag(length)
                    }
                }
                .id("workouts.pool")
            } header: {
                Text("Units")
            } footer: {
                Text("Your Apple Watch uses these.")
            }
    }
    #endif
    private var humanizedGoogleError: String? {
        let degraded = !googleCalendar.accountsToSignInAgain.isEmpty || !googleCalendar.accountsWithUnreadableCalendars.isEmpty
        guard let error = GoogleCalendarError.displayableAccountError(
            googleCalendar.lastError,
            isConnected: googleCalendar.isConnected,
            hasCalendars: !googleCalendar.calendars.isEmpty,
            hasDegradedAccounts: degraded
        ) else { return nil }
        if error.lowercased().hasPrefix("calendar list unreadable:") {
            let count = max(googleCalendar.accountsWithUnreadableCalendars.count, 1)
            return "Couldn\u{2019}t load calendars for \(count) account\(count == 1 ? "" : "s"). Try refreshing or reconnecting."
        }
        return error
    }

    @ViewBuilder private var googleCalendarSection: some View {
            Section {
                if googleCalendar.isConnected {
                    ForEach(googleCalendar.accounts) { account in
                        let owned = googleCalendar.calendars.filter {
                            $0.accountEmail.lowercased() == account.id
                        }
                        let needsReconnect = googleCalendar.accountsToSignInAgain.contains(account.id)
                        let unreadable = googleCalendar.accountsWithUnreadableCalendars.contains(account.id)
                        let broken = needsReconnect || unreadable || owned.isEmpty
                        let statusText: String = {
                            if needsReconnect { return "Reconnect needed" }
                            if unreadable { return "Couldn\u{2019}t load calendars" }
                            if owned.isEmpty { return "No calendars" }
                            return "\(owned.count) calendar\(owned.count == 1 ? "" : "s")"
                        }()
                        HStack(alignment: .center, spacing: DS.Space.m) {
                            ZStack {
                                Circle().fill(Color.primary.opacity(DS.Tint.soft))
                                Text(String(account.email.prefix(1)).uppercased())
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(width: DS.Row.avatar, height: DS.Row.avatar)
                            .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: DS.Space.hair) {
                                Text(verbatim: TaskCalendarChoice.wrappingLabel(account.email))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityLabel(Text(verbatim: account.email))
                                HStack(spacing: DS.Space.xs + 2) {
                                    StatusDot(status: broken ? .attention : .ok)
                                    Text(statusText)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            if broken {
                                Button("Reconnect…") { reconnect(account.email) }
                                    #if os(macOS)
                                    .buttonStyle(.bordered)
                                    #else
                                    .buttonStyle(.secondary)
                                    #endif
                            }
                            Menu {
                                if !broken {
                                    Button { reconnect(account.email) } label: {
                                        Label("Reconnect…", systemImage: "arrow.clockwise")
                                    }
                                }
                                Button(role: .destructive) { accountPendingDisconnect = account.email } label: {
                                    Label("Disconnect", systemImage: "person.crop.circle.badge.minus")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .foregroundStyle(.secondary)
                            }
                            #if os(macOS)
                            .buttonStyle(.plain)
                            .tint(.secondary)
                            #else
                            .iconButton()
                            #endif
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("Actions for \(account.email)")
                        }
                        #if os(iOS)
                        .padding(.vertical, DS.Space.xs)
                        #endif
                        .swipeActions {
                            Button("Reconnect…") { reconnect(account.email) }
                                .tint(DS.Palette.accent)
                            Button("Disconnect", role: .destructive) {
                                accountPendingDisconnect = account.email
                            }
                        }
                        if needsReconnect, let reason = googleCalendar.reconnectReasons[account.id] {
                            Text(GoogleTokenMinter.reconnectGuidance(for: reason))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    #if os(macOS)
                    HStack(spacing: DS.Space.s) {
                        Button("Refresh") {
                            Task {
                                await googleCalendar.refresh()
                                await smart.refreshCalendarAuthorization()
                                await occurrences.recompute()
                            }
                        }
                        .disabled(googleCalendar.isWorking)
                        if googleCalendar.accounts.count > 1 {
                            Menu("More…") {
                                Button("Disconnect All Accounts…", role: .destructive) {
                                    confirmDisconnectAll = true
                                }
                            }
                            .fixedSize()
                        }
                        Spacer(minLength: DS.Space.s)
                        Button("Add Account…") {
                            Task {
                                await googleCalendar.connect()
                                await smart.refreshCalendarAuthorization()
                                await occurrences.recompute()
                            }
                        }
                        .accessibilityIdentifier("settings.addGoogleAccount")
                    }
                    #else
                    Button {
                        Task {
                            await googleCalendar.connect()
                            await smart.refreshCalendarAuthorization()
                            await occurrences.recompute()
                        }
                    } label: {
                        Text("Add Account…")
                    }
                    .accessibilityIdentifier("settings.addGoogleAccount")
                    Button {
                        Task {
                            await googleCalendar.refresh()
                            await smart.refreshCalendarAuthorization()
                            await occurrences.recompute()
                        }
                    } label: {
                        Text("Refresh Google Accounts")
                    }
                    if googleCalendar.accounts.count > 1 {
                        Button(role: .destructive) {
                            confirmDisconnectAll = true
                        } label: {
                            Text("Disconnect All Accounts…")
                        }
                    }
                    #endif
                } else {
                    #if os(macOS)
                    LabeledContent("Google account") {
                        Button(googleCalendar.suggestedAccountEmail.map { "Continue as \($0)" } ?? GoogleScopes.connectTitle) {
                            Task {
                                await googleCalendar.connect()
                                await smart.refreshCalendarAuthorization()
                                await occurrences.recompute()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    #else
                    if googleCalendar.suggestedAccountEmail != nil {
                        Text("Used on another device").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button {
                        Task {
                            await googleCalendar.connect()
                            await smart.refreshCalendarAuthorization()
                            await occurrences.recompute()
                        }
                    } label: {
                        if let email = googleCalendar.suggestedAccountEmail {
                            Text("Continue as \(email)").fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(GoogleScopes.connectTitle)
                        }
                    }
                    #endif
                }

                if googleCalendar.isWorking {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Contacting Google…")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                if googleCalendar.isConnected { Text("Google") }
            } footer: {
                if let error = humanizedGoogleError {
                    Text(error)
                        .foregroundStyle(DS.Palette.danger)
                } else if !bananaAccount.isSignedIn, !needsBananaSignIn, let error = bananaAccount.lastError {
                    Text(error)
                        .foregroundStyle(DS.Palette.danger)
                        .accessibilityIdentifier("settings.google.accountError")
                }
            }
            .confirmationDialog(
                "Disconnect \(accountPendingDisconnect ?? "this account")?",
                isPresented: Binding(
                    get: { accountPendingDisconnect != nil },
                    set: { if !$0 { accountPendingDisconnect = nil } }),
                titleVisibility: .visible
            ) {
                Button("Disconnect on All Devices", role: .destructive) {
                    guard let email = accountPendingDisconnect else { return }
                    Task {
                        await googleCalendar.disconnect(email: email)
                        await smart.refreshCalendarAuthorization()
                        await occurrences.recompute()
                    }
                }
            } message: {
                Text("This removes the account on your iPhone and Mac. Existing Busy copies remain in Google Calendar until removed.")
            }
            .confirmationDialog(
                "Disconnect every Google account?",
                isPresented: $confirmDisconnectAll,
                titleVisibility: .visible
            ) {
                Button("Disconnect All Accounts", role: .destructive) {
                    Task {
                        await googleCalendar.disconnect()
                        await smart.refreshCalendarAuthorization()
                        await occurrences.recompute()
                    }
                }
            } message: {
                Text("This signs Banana out of Google on your iPhone and Mac. Existing Busy copies remain in Google Calendar until removed.")
            }
    }
    private var calendarCoverageSection: some View {
        Section("Display") {
            NavigationLink("Calendars") { IndividualCalendarsView() }
                .id("calendar.visibility")
                .accessibilityIdentifier("settings.individualCalendars")
            NavigationLink("All-Day Events") { AllDayCalendarsView() }
                .id("calendar.allDay")
                .accessibilityIdentifier("settings.allDayEvents")
            NavigationLink("Colors") { CalendarColorsView() }
                .id("calendar.colors")
                .accessibilityIdentifier("settings.calendarColors")
        }
    }

    private var calendarSchedulingSection: some View {
        Section("Scheduling") {
            NavigationLink {
                BookingSettingsView()
            } label: {
                if let bookingSummary {
                    LabeledContent("Booking", value: bookingSummary)
                } else {
                    Text("Booking")
                }
            }
            .accessibilityIdentifier("settings.page.booking")
            NavigationLink {
                TravelSettingsView()
            } label: {
                LabeledContent("Travel", value: smart.settings.transitMode.label)
            }
            .accessibilityIdentifier("settings.page.travel")
            NavigationLink {
                SmartScheduleView().navigationTitle(SettingsPage.wake.title)
            } label: {
                LabeledContent("Wake & Bedtime", value: smart.settings.enabled ? "On" : "Off")
            }
            .accessibilityIdentifier("settings.page.wake")
            NavigationLink {
                Form {
                    eventRemindersSection
                }
                .settingsFormStyle()
                .navigationTitle("Event Reminders")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            } label: {
                LabeledContent("Event Reminders", value: eventRemindersSummary)
            }
            .id("calendar.reminders")
            NavigationLink {
                Form {
                    availabilitySection
                }
                .settingsFormStyle()
                .navigationTitle("Busy Blocks")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
            } label: {
                LabeledContent("Busy Blocks", value: busyBlocksSummary)
            }
            .id("calendar.busy")
        }
    }

    #if os(macOS) && BANANA_MODULE_NOTES
    private var macMeetingsSection: some View {
        Section("Meetings") {
            Toggle("Detect meetings", isOn: $meetingDetectionEnabled)
            if meetingDetectionEnabled {
                Toggle("Capture meeting audio", isOn: $meetingSystemAudioEnabled)
            }
        }
    }
    #endif

    @ViewBuilder private var plannerSection: some View {
            Section {
                Picker("Week starts on", selection: $smart.settings.weekStartWeekday) {
                    Text("Monday").tag(2)
                    Text("Saturday").tag(7)
                    Text("Sunday").tag(1)
                }
                .id("calendar.week")
                #if os(macOS)
                Toggle("Morning briefing", isOn: $settings.macMorningBriefing)
                    .id("calendar.briefing")
                Toggle("Next meeting in the menu bar", isOn: $showsMenuBarAgenda)
                    .id("calendar.menu")
                Toggle("Second time zone while traveling", isOn: $showsTripTimeZone)
                    .id("calendar.zone")
                if showsTripTimeZone {
                    let homeZone = TimeZone(identifier: homeTimeZoneID) ?? TripTimeZone.home
                    if homeZone.identifier != TimeZone.current.identifier {
                        LabeledContent("Home time zone") {
                            HStack(spacing: 8) {
                                Text(TripTimeZone.displayName(homeZone))
                                    .foregroundStyle(.secondary)
                                Button("Use \(TripTimeZone.displayName(.current))") {
                                    homeTimeZoneID = TimeZone.current.identifier
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                #endif
            }
    }
    #if BANANA_MODULE_WORKOUTS
    @ViewBuilder private var appleHealthSection: some View {
            if !DeviceRole.current.isHub {
                Section {
                    LabeledContent("Status") {
                        HStack(spacing: DS.Space.xs + 2) {
                            StatusDot(status: hubStatus.status.healthConnected == true ? .ok : .off)
                            Text(phoneStatus.healthLine)
                        }
                    }
                    LabeledContent("Workouts synced", value: "\(WorkoutEntry.merge(summaries: [], health: health.workouts).count)")
                } header: {
                    Text("Apple Health")
                } footer: {
                    Text("Access and Workout cleanup are on your iPhone.")
                }
            }
            #if os(iOS)
            if DeviceRole.current.isHub {
            Section {
                if health.isImporting {
                    LabeledContent("Importing health data") { ProgressView() }
                }
                if health.hasData {
                    LabeledContent("Imported workouts", value: "\(WorkoutEntry.merge(summaries: [], health: health.workouts).count)")
                }
                NavigationLink {
                    WorkoutCleanupView()
                } label: {
                    Text("Workout Cleanup")
                }
                Button {
                    Task { await health.connect() }
                } label: {
                    Label {
                        Text(health.didAttemptImport || health.hasData ? "Update Apple Health access" : "Connect Apple Health")
                            .foregroundStyle(Color.primary)
                    } icon: {
                        Image(systemName: "arrow.clockwise.heart")
                    }
                }
                .disabled(health.isImporting)
            } header: {
                Text("Apple Health")
            } footer: {
                if health.didAttemptImport && !health.hasData && !health.isImporting {
                    Text("Check workout access in Settings › Privacy & Security › Health › Banana.")
                }
            }
            }
            #endif
    }
    #endif
    #if BANANA_MODULE_PODCASTS
    private var watchSection: some View {
        let watchConnected = phoneStatus.isWatchConnected
        let watchStatusText = watchConnected ? phoneStatus.watchLine : "Not connected"
        return Section("Podcast Downloads") {
            Picker("Audio quality", selection: $settings.watchAudioQuality) {
                ForEach(WatchAudioQuality.allCases) { quality in
                    Text(quality.label).tag(quality)
                }
            }
            if !DeviceRole.current.isHub {
                LabeledContent("Status") {
                    HStack(spacing: DS.Space.xs + 2) {
                        StatusDot(status: watchConnected ? .ok : .off)
                        Text(watchStatusText)
                            .foregroundStyle(.secondary)
                    }
                }
                #if os(macOS)
                LabeledContent("Sync via iPhone") {
                    Button(watchTransferRequested ? "Requested" : "Sync Now") {
                        HubStatusStore.shared.request(.watchResync)
                        watchTransferRequested = true
                    }
                    .disabled(!watchConnected || watchTransferRequested)
                }
                .id("watch.transfer")
                .task(id: watchTransferRequested) {
                    guard watchTransferRequested else { return }
                    try? await Task.sleep(for: .seconds(3))
                    watchTransferRequested = false
                }
                #else
                Button {
                    HubStatusStore.shared.request(.watchResync)
                    ToastCenter.shared.notify("Watch transfer requested")
                } label: {
                    Label("Request transfer from iPhone", systemImage: "iphone")
                }
                .id("watch.transfer")
                #endif
            }
            #if os(iOS)
            if DeviceRole.current.isHub { watchTransfer.id("watch.transfer") }
            #endif
        }
    }

    #if os(iOS)
    @ViewBuilder private var watchTransfer: some View {
        let count = connectivity.episodesInFlight
        if count > 0 {
            ProgressView("Syncing \(count) episode\(count == 1 ? "" : "s") to Apple Watch…")
        } else {
            let pending = downloads.watchPendingCount
            if pending > 0 {
                Text("Waiting for Apple Watch to confirm \(pending) episode\(pending == 1 ? "" : "s")")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button {
                downloads.resyncWatch()
                connectivity.refreshTransferCount()
            } label: {
                Label("Send downloads to Apple Watch", systemImage: "arrow.up.circle")
            }
        }
    }
    #endif
    #endif
    @ViewBuilder private var diagnosticsSection: some View {
            Section("Analytics & Diagnostics") {
                if Telemetry.shared.canSend {
                    Toggle("Share analytics & crash reports", isOn: $sharesUsage)
                        .onChange(of: sharesUsage) { _, on in if !on { Telemetry.shared.turnedOff(); DiagnosticReports.shared.turnedOff(); ProblemReporter.shared.turnedOff() } }
                        .accessibilityIdentifier("settings.shareUsage")
                }
                NavigationLink("Diagnostic Logs") { PlaybackLogView() }
                NavigationLink("Calendar Diagnostics") { CalendarDiagnosticsView() }
                if !problemReporter.pendingUserReports.isEmpty {
                    NavigationLink {
                        PendingProblemReportsView()
                    } label: {
                        LabeledContent("Unsent Reports", value: "\(problemReporter.pendingUserReports.count)")
                    }
                    .accessibilityIdentifier("settings.unsentReports")
                }
            }
            .task { await problemReporter.refreshPendingUserReports() }
    }

    @ViewBuilder private var privacySection: some View {
        Section("Legal") {
            externalLinkRow("Privacy Policy", destination: Telemetry.privacyURL)
            externalLinkRow("Terms of Use", destination: Telemetry.termsURL)
            NavigationLink("Acknowledgements") {
                Form { creditsSection }
                    .settingsFormStyle()
                    .navigationTitle("Acknowledgements")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            }
            .id("about.credits")
        }
    }

    private func externalLinkRow(_ title: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            #if os(iOS)
            .frame(minHeight: DS.Row.minHeight)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var creditsSection: some View {
            ForEach(Credits.groups) { group in
                Section(group.title) {
                    ForEach(group.entries) { entry in
                        externalLinkRow(entry.title, destination: entry.url)
                    }
                }
            }
    }

    static var bundleVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    #if os(macOS)
    private var macAboutHeader: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 68, height: 68)
                .accessibilityHidden(true)
            VStack(spacing: 2) {
                Text("Banana")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Version \(Self.bundleVersion)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity)
    }
    #endif

    @ViewBuilder private var versionsSection: some View {
        #if os(iOS)
        Section {
            LabeledContent("This \(DeviceRole.current.name)", value: Self.bundleVersion)
            #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
            if DeviceRole.current.isHub, let watch = connectivity.watchVersion {
                LabeledContent("Apple Watch", value: watch)
                if watch != Self.bundleVersion {
                    Label {
                        Text("The Watch is running a different build. Reinstall it from the Watch app on iPhone so both sides match.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.Palette.warning)
                    }
                    .font(.footnote)
                }
            }
            #endif
        } header: {
            Text("Versions")
        }
        #else
        EmptyView()
        #endif
    }

    @ViewBuilder private var availabilitySection: some View {
        Section {
            if !calendarWriteBack.calendarAuthorized {
                Text("Connect a Google account in Accounts.")
                    .foregroundStyle(.secondary)
            } else if calendarWriteBack.writableCalendars.isEmpty {
                Text("No writable calendars available")
                    .foregroundStyle(.secondary)
            } else {
                legacyAdoptionRows
                writeBackControls
            }
        } footer: {
            Text("Banana never edits events it didn\u{2019}t create.")
        }
        if calendarWriteBack.calendarAuthorized && !calendarWriteBack.writableCalendars.isEmpty && calendarWriteBack.enabled {
            Section {
                #if os(macOS)
                LabeledContent("Busy blocks") {
                    Button("Rebuild…") {
                        confirmPurge = true
                    }
                    .accessibilityIdentifier("settings.rebuildBusyBlocks")
                    .disabled(!calendarWriteBack.adoptionPermitsWriting || calendarWriteBack.rebuilding)
                }
                #else
                Button("Rebuild Busy Blocks…") {
                    confirmPurge = true
                }
                .accessibilityIdentifier("settings.rebuildBusyBlocks")
                .disabled(!calendarWriteBack.adoptionPermitsWriting || calendarWriteBack.rebuilding)
                #endif
            }
            .confirmationDialog("Rebuild busy blocks?", isPresented: $confirmPurge,
                                titleVisibility: .visible) {
                Button("Remove and Rewrite", role: .destructive) {
                    Task {
                        await calendarWriteBack.purgeMarkedBlocks()
                        occurrences.requestRecompute(reason: "busy blocks rebuilt")
                    }
                }
            } message: {
                Text("Removes every busy block Banana has written, on every calendar, then writes them again from your current schedule. For a moment that time is bookable.")
            }
        }
    }

    @ViewBuilder private var legacyAdoptionRows: some View {
        switch calendarWriteBack.adoption {
        case .awaitingConfirmation(let report):
            VStack(alignment: .leading, spacing: 6) {
                Label("Take over \(report.adopted) older busy block\(report.adopted == 1 ? "" : "s")?", systemImage: "arrow.triangle.merge")
                Text(report.confirmationSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task {
                    await calendarWriteBack.confirmLegacyAdoption()
                    occurrences.requestRecompute(reason: "legacy blocks adopted")
                }
            } label: {
                Label("Take Over Blocks", systemImage: "checkmark.circle")
            }
            Button("Skip", role: .destructive) {
                calendarWriteBack.skipLegacyAdoption()
                occurrences.requestRecompute(reason: "legacy adoption skipped")
            }
        case .running(let done, let total):
            VStack(alignment: .leading, spacing: 6) {
                if total > 0 {
                    ProgressView(value: Double(done), total: Double(total))
                    Text("Taking over older busy blocks: \(done) of \(total). If you leave, Banana picks up where it stopped.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        ProgressView()
                        Text("Finding older busy blocks in Google…").foregroundStyle(.secondary)
                    }
                }
            }
        case .finished(let report) where report.examined > 0:
            Text("Older blocks: \(report.adopted + report.alreadyAdopted) taken over, \(report.examined - report.adopted - report.alreadyAdopted) left alone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var writeBackControls: some View {
        let calendars = calendarWriteBack.writableCalendars
        let labels = TaskCalendarChoice.labels(calendars.map { ($0.id, $0.title, $0.sourceTitle) }) {
            GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0
        }
        Toggle(isOn: Binding(
            get: { calendarWriteBack.enabled },
            set: { enabled in
                if enabled {
                    if calendarWriteBack.setEnabled(true) {
                        occurrences.requestRecompute(reason: "write-back changed")
                    }
                } else {
                    confirmDisableWriteBack = true
                }
            }
        )) {
            Text("Copy busy blocks to calendars")
        }
        .confirmationDialog("Turn off busy blocks?", isPresented: $confirmDisableWriteBack,
                            titleVisibility: .visible) {
            Button("Turn Off and Remove Blocks", role: .destructive) {
                calendarWriteBack.setEnabled(false)
            }
        } message: {
            Text("Every busy block Banana wrote is removed from your calendars, on every device’s behalf. That time becomes bookable.")
        }

        Picker("Show task titles in", selection: Binding(
            get: { calendarWriteBack.liveCalendarID },
            set: { id in
                calendarWriteBack.selectLiveCalendar(id)
                if calendarWriteBack.enabled {
                    occurrences.requestRecompute(reason: "write-back calendar changed")
                }
            }
        )) {
            Text("None")
                .tag(String?.none)
            ForEach(calendars) { calendar in
                let label = labels[calendar.id] ?? calendar.displayName
                Text(verbatim: TaskCalendarChoice.wrappingLabel(label))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text(verbatim: label))
                    .tag(String?.some(calendar.id))
            }
        }
        #if os(iOS)
        .pickerStyle(.navigationLink)
        #else
        .pickerStyle(.menu)
        #endif
        .accessibilityIdentifier("settings.taskDetailsCalendar")

        if calendarWriteBack.enabled {
            NavigationLink("Calendars") {
                Form { WriteBackCalendarPicker() }
                    .settingsFormStyle()
                    .navigationTitle("Calendars")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            }

            Toggle(isOn: $smart.settings.reserveTaskTime) {
                Text("Reserve time for tasks")
            }
            if !smart.settings.reserveTaskTime {
                Text("Tasks make no busy blocks.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var permissionsSection: some View {
        Section {
            ForEach(setup.checklist.rows.filter { row in
                #if os(macOS)
                row.item != .calendar
                #else
                true
                #endif
            }) { row in
                permissionRow(for: row)
                    .id("permission." + permissionTitle(for: row.item))
            }
            #if os(macOS)
            macVoicePermissionRows
            #endif
        } header: {
            if !DeviceRole.current.isHub { Text("This \(DeviceRole.current.name)") }
        }
        .task {
            await onboarding.refresh()
            #if os(macOS)
            refreshMacVoicePermissions()
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            #if os(macOS)
            if phase == .active { refreshMacVoicePermissions() }
            #endif
        }
        if !DeviceRole.current.isHub { phoneStatusSection }
    }

    #if os(macOS)
    private func refreshMacVoicePermissions() {
        macMicrophoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        macAccessibilityGranted = AXIsProcessTrusted()
        macSystemAudioGranted = CGPreflightScreenCaptureAccess()
    }

    @ViewBuilder private var macVoicePermissionRows: some View {
        macSystemPermissionRow(
            title: "Microphone",
            detail: "Dictation and voice notes",
            symbol: "mic.fill",
            granted: macMicrophoneStatus == .authorized,
            actionTitle: macMicrophoneStatus == .notDetermined ? "Allow" : "Open Settings…"
        ) {
            if macMicrophoneStatus == .notDetermined {
                Task {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                    refreshMacVoicePermissions()
                }
            } else {
                MacPermissionGuide.shared.show(onboarding: onboarding, selected: .microphone)
            }
        }
        #if BANANA_FEATURE_VOICE
        if MacVoiceCapabilities.supportsSystemWideDictation {
            macSystemPermissionRow(
                title: "Accessibility",
                detail: "System-wide dictation shortcut",
                symbol: "accessibility",
                granted: macAccessibilityGranted,
                actionTitle: "Open Settings…"
            ) {
                MacPermissionGuide.shared.show(onboarding: onboarding, selected: .accessibility)
            }
        }
        #if BANANA_MODULE_NOTES
        macSystemPermissionRow(
            title: "Meeting Audio",
            detail: "Capture audio from other participants",
            symbol: "speaker.wave.2.fill",
            granted: macSystemAudioGranted,
            actionTitle: "Open Settings…"
        ) {
            MacPermissionGuide.shared.show(onboarding: onboarding, selected: .systemAudio)
        }
        #endif
        #endif
    }

    private func macSystemPermissionRow(
        title: String,
        detail: String,
        symbol: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.s))
            : AnyLayout(HStackLayout(spacing: DS.Space.m))
        return layout {
            HStack(spacing: DS.Space.m) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if granted {
                HStack(spacing: DS.Space.xs + 2) {
                    StatusDot(status: .ok)
                    Text("Allowed").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(title) allowed")
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
            }
        }
    }
    #endif

    private var phoneStatus: PhoneStatusText { PhoneStatusText(status: hubStatus.status) }

    @ViewBuilder private var phoneStatusSection: some View {
        let text = phoneStatus
        Section {
            if modules.fitnessEligible {
                phonePermissionRow(
                    title: "Apple Health",
                    symbol: "heart.fill",
                    allowed: hubStatus.status.healthConnected == true,
                    status: hubStatus.status.healthConnected == true ? "Allowed" : "Not allowed"
                )
            }
            phonePermissionRow(
                title: "Alarms",
                symbol: "alarm.fill",
                allowed: hubStatus.status.alarmsAllowed == true,
                status: hubStatus.status.alarmsAllowed == true ? "Allowed" : (hubStatus.status.alarmsAllowed == false ? "Not allowed" : "Not reported")
            )
            phonePermissionRow(
                title: "Notifications",
                symbol: "bell.badge.fill",
                allowed: hubStatus.status.notificationsAllowed == true,
                status: text.notificationsLine
            )
            if text.watchLine != "Not reported yet" {
                phonePermissionRow(
                    title: "Apple Watch",
                    symbol: "applewatch",
                    allowed: true,
                    status: text.watchLine
                )
            }
        } header: {
            Text("Your iPhone")
        } footer: {
            Text("Manage iPhone permissions in Settings on your iPhone.")
        }
    }

    private func phonePermissionRow(title: String, symbol: String, allowed: Bool, status: String) -> some View {
        HStack(spacing: DS.Space.m) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: DS.Space.s)
            HStack(spacing: DS.Space.xs + 2) {
                StatusDot(status: allowed ? .ok : .off)
                Text(status).foregroundStyle(.secondary)
            }
        }
    }

    private enum PermissionIcon {
        case google
        case symbol(String)
    }

    @ViewBuilder
    private func permissionRow(for row: SetupChecklist.Row) -> some View {
        let item = row.item
        let state = row.state
        let title = permissionTitle(for: item)
        let settings = permissionSettingsLink(for: item)
        let accountAction = item == .calendar ? "Sign in with Google" : nil
        let icon = permissionIcon(for: item)
        let granted = state.isGranted
        let stacked = dynamicTypeSize.isAccessibilitySize || (accountAction != nil && !granted)
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DS.Space.s))
            : AnyLayout(HStackLayout(spacing: DS.Space.m))
        layout {
            HStack(spacing: DS.Space.m) {
                switch icon {
                case .google:
                    Image("GoogleG").renderingMode(.original).resizable().scaledToFit()
                        .frame(width: 20, height: 20)
                        .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                        .background(.white, in: .rect(cornerRadius: DS.Radius.chip))
                        .accessibilityHidden(true)
                case let .symbol(name):
                    Image(systemName: name)
                        .foregroundStyle(.secondary)
                        .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(permissionDetail(for: item)).font(.caption).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            switch state.settingsAction(askedWithoutAnswer: askedWithoutAnswer.contains(item)) {
            case .allowed:
                HStack(spacing: DS.Space.xs + 2) {
                    StatusDot(status: .ok)
                    Text(accountAction == nil ? "Allowed" : "Connected").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accountAction == nil ? "\(title) allowed" : "\(title) connected")
            case .openHealth:
                Button("Open Health") {
                    if let url = URL(string: "x-apple-health://") { openURL(url) }
                }
                #if os(macOS)
                .buttonStyle(.bordered)
                #else
                .buttonStyle(.secondary)
                #endif
            case .openSettings:
                #if os(macOS)
                Button(settings != .app ? "Open Settings…" : "Open Settings") {
                    if settings != .app { MacPermissionGuide.shared.show(onboarding: onboarding, selected: settings) }
                    else { openURL(settings.url) }
                }
                .buttonStyle(.bordered)
                #else
                Button("Open Settings") {
                    openURL(settings.url)
                }
                .buttonStyle(.secondary)
                #endif
            case .connect:
                Button(accountAction ?? "Allow") {
                    Task {
                        await connectPermission(item)
                        if item == .calendar { return }
                        await onboarding.refresh()
                        try? await Task.sleep(for: .milliseconds(600))
                        await onboarding.refresh()
                        if !setup.state(of: item).isGranted {
                            askedWithoutAnswer.insert(item)
                            ToastCenter.shared.notify("\(title) didn\u{2019}t turn on \u{2014} use Open Settings to allow it")
                        }
                    }
                }
                #if os(macOS)
                .buttonStyle(.bordered)
                #else
                .buttonStyle(.secondary)
                #endif
            }
        }
    }

    private func permissionTitle(for item: SetupItem) -> String {
        switch item {
        case .calendar: "Google"
        case .reminders: "Reminders"
        case .health: "Health"
        case .location: "Location"
        case .notifications: "Notifications"
        case .music: "Apple Music"
        case .alarms: "Alarms"
        }
    }

    private func permissionIcon(for item: SetupItem) -> PermissionIcon {
        switch item {
        case .calendar: .google
        case .reminders: .symbol("checklist")
        case .health: .symbol("heart.fill")
        case .location: .symbol("location.fill")
        case .notifications: .symbol("bell.badge.fill")
        case .music: .symbol("music.note")
        case .alarms: .symbol("alarm.waves.left.and.right.fill")
        }
    }

    private func permissionDetail(for item: SetupItem) -> String {
        switch item {
        case .calendar: GoogleScopes.serviceNames.formatted(.list(type: .and))
        case .reminders: "Your tasks on the timeline"
        case .health: "Workouts, sleep and recovery"
        case .location: "Local weather and travel times"
        case .notifications: "Leave-by nudges and routine cues"
        case .music: "Start a routine with your own music"
        case .alarms: "Wake cues that ring through Silent Mode"
        }
    }

    private func permissionSettingsLink(for item: SetupItem) -> SystemSettingsLink {
        switch item {
        case .reminders: .reminders
        case .location: .location
        case .notifications: .notifications
        case .music: .music
        case .calendar, .health, .alarms: .app
        }
    }

    private func connectPermission(_ item: SetupItem) async {
        switch item {
        case .calendar:
            await smart.requestCalendarAccess()
        case .reminders:
            _ = await onboarding.requestReminders()
            _ = await occurrences.requestRemindersAccess()
        case .health:
            #if BANANA_MODULE_WORKOUTS
            await health.connect()
            #else
            break
            #endif
        case .location:
            onboarding.requestLocation()
        case .notifications:
            _ = await onboarding.requestNotifications()
        case .music:
            #if BANANA_MODULE_PODCASTS
            await music.requestAuthorization()
            #else
            break
            #endif
        case .alarms:
            #if os(iOS)
            await alarms.requestAuthorization()
            #else
            break
            #endif
        }
    }

    @ViewBuilder private var bananaAccountSection: some View {
        if BananaService.isAvailable, bananaAccount.isSignedIn {
            Section {
                #if os(macOS)
                HStack(spacing: DS.Space.m) {
                    StatusDot(status: .ok)
                    Text("Signed in")
                    Spacer(minLength: DS.Space.s)
                    Button("Sign Out") { confirmingSignOut = true }
                        .disabled(bananaAccount.working)
                        .accessibilityIdentifier("settings.bananaAccount.signOut")
                }
                #endif
                if SpaceSyncFlag.isOn {
                    CloudHistoryNotice()
                    MigrationProgressLine()
                }
                if SpaceSyncFlag.isOn, spaceQuestions.engineRunning, SpaceSyncQuestions.appliesToBuild() {
                    Toggle("Sync health data", isOn: Binding(get: { spaceQuestions.consentShown },
                                                            set: { spaceQuestions.setConsent($0) }))
                        .disabled(spaceQuestions.sending)
                        .accessibilityIdentifier("settings.bananaAccount.healthSync")
                } else if SpaceSyncFlag.isOn, spaceQuestions.declinedChange != nil {
                    #if os(macOS)
                    LabeledContent("Cloud sync") {
                        Button("Sync This Device") { spaceQuestions.askAgain() }
                            .accessibilityIdentifier("settings.bananaAccount.syncDevice")
                    }
                    #else
                    Button("Sync This Device") { spaceQuestions.askAgain() }
                        .accessibilityIdentifier("settings.bananaAccount.syncDevice")
                    #endif
                }
                #if os(macOS)
                LabeledContent("Account deletion") {
                    Button("Delete Account…", role: .destructive) { confirmingAccountDelete = true }
                        .disabled(bananaAccount.working)
                        .accessibilityIdentifier("settings.bananaAccount.delete")
                }
                #else
                Button("Sign Out") { confirmingSignOut = true }
                    .disabled(bananaAccount.working)
                    .accessibilityIdentifier("settings.bananaAccount.signOut")
                Button("Delete Account…", role: .destructive) { confirmingAccountDelete = true }
                    .disabled(bananaAccount.working)
                    .accessibilityIdentifier("settings.bananaAccount.delete")
                #endif
                if let error = bananaAccount.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.danger)
                }
            } header: {
                Text("Banana Account")
            }
            .confirmationDialog("Sign out of Banana?", isPresented: $confirmingSignOut,
                                titleVisibility: .visible) {
                Button("Sign Out on All Devices", role: .destructive) {
                    Task { await bananaAccount.signOut() }
                }
            }
            .confirmationDialog("Delete your Banana account?", isPresented: $confirmingAccountDelete,
                                titleVisibility: .visible) {
                Button("Delete Account", role: .destructive) {
                    Task { _ = await bananaAccount.deleteAccount() }
                }
            } message: {
                Text("This permanently deletes your Banana account and synced data. You\u{2019}ll confirm by signing in with Google.")
            }
            .task { await bananaAccount.refresh() }
        } else if needsBananaSignIn, let email = googleCalendar.accounts.first?.email {
            Section {
                HStack(spacing: DS.Space.m) {
                    StatusDot(status: .attention)
                    Text("Signed out")
                    Spacer(minLength: DS.Space.s)
                    Button("Sign In") { reconnect(email) }
                        #if os(macOS)
                        .buttonStyle(.borderedProminent)
                        #else
                        .buttonStyle(.secondary)
                        #endif
                        .disabled(googleCalendar.isWorking || bananaAccount.working)
                        .accessibilityIdentifier("settings.bananaAccount.signIn")
                }
                if let error = bananaAccount.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.danger)
                        .accessibilityIdentifier("settings.bananaAccount.error")
                }
            } header: {
                Text("Banana Account")
            }
        }
    }

    private func reconnect(_ email: String) {
        Task {
            await googleCalendar.reconnect(email: email)
            await smart.refreshCalendarAuthorization()
            await occurrences.recompute()
        }
    }

    private func refreshWriteBack() {
        let wasEnabled = calendarWriteBack.enabled
        calendarWriteBack.refreshCalendars()
        Task { await smart.refreshCalendarAuthorization() }
        if !wasEnabled, calendarWriteBack.enabled {
            occurrences.requestRecompute(reason: "write-back default enabled")
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(hour: hour, minute: 0)) ?? Date()
        return date.formatted(.dateTime.hour().minute())
    }
}

#if os(macOS) && BANANA_AI && !BANANA_PUBLIC
private struct MailOvernightDraftSettingsSection: View {
    let accounts: [GoogleAccountCredential]
    @ObservedObject private var drafts = MailOvernightDraftScheduler.shared

    var body: some View {
        Section("Reply Drafts") {
            Toggle("Prepare reply drafts overnight", isOn: Binding(
                get: { drafts.enabled },
                set: { drafts.setEnabled($0) }
            ))
            .accessibilityIdentifier("settings.mailOvernightDrafts")
            if drafts.enabled, accounts.count > 1 {
                ForEach(accounts) { account in
                    Toggle(account.email, isOn: Binding(
                        get: { drafts.isEnabled(for: account.id) },
                        set: { drafts.setEnabled($0, account: account.id) }
                    ))
                    .accessibilityIdentifier("settings.mailOvernightDrafts.\(account.id)")
                }
            }
            if let summary = drafts.visibleRunSummary, let text = summary.statusText {
                HStack(spacing: DS.Space.s) {
                    Image(systemName: summary.hasFailures ? "exclamationmark.triangle.fill" : "sparkles")
                        .foregroundStyle(summary.hasFailures ? DS.Palette.warning : DS.Palette.accent)
                        .accessibilityHidden(true)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(summary.hasFailures ? .primary : .secondary)
                    Spacer(minLength: 0)
                    Button { drafts.dismissRunSummary() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss overnight status")
                    .accessibilityIdentifier(MailID.overnightRunDismiss)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(MailID.overnightRunStatus)
            }
        }
    }
}
#endif

struct SettingsValueLabel: View {
    let title: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(title).fixedSize()
                Spacer(minLength: 0)
                Text(value).foregroundStyle(.secondary).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(value).font(.subheadline).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
    }
}

struct SettingsNavigationLabel: View {
    let page: SettingsPage
    let summary: String?

    var body: some View {
        Label {
            if let summary {
                SettingsValueLabel(title: page.title, value: summary)
            } else {
                Text(page.title)
            }
        } icon: {
            Image(systemName: page.symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .labelStyle(.titleAndIcon)
        .accessibilityElement(children: .combine)
    }
}

struct SettingsResultLabel: View {
    let result: SettingsSearchResult

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(result.page.title)
                if !result.matches.isEmpty {
                    Text(result.preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        } icon: {
            Image(systemName: result.page.symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .labelStyle(.titleAndIcon)
        #if os(iOS)
        .frame(minHeight: DS.Row.minHeight)
        #endif
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: ([result.page.title] + result.matches).joined(separator: ", ")))
    }
}

struct TravelSettingsView: View {
    @EnvironmentObject private var smart: SmartScheduleStore
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var calendarWriteBack = CalendarWriteBack.shared
    @ObservedObject private var hubStatus = HubStatusStore.shared

    var body: some View {
        Form {
            TravelLocationsSection()
            Section("Directions") {
                Picker("Travel mode", selection: $smart.settings.transitMode) {
                    ForEach(TransitMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .id("travel.mode")
                Picker("Directions app", selection: $settings.mapsProvider) {
                    Text("Ask the first time").tag(MapsProvider?.none)
                    Text("Apple Maps").tag(MapsProvider?.some(.apple))
                    Text("Google Maps").tag(MapsProvider?.some(.google))
                }
                .id("travel.directions")
                Toggle("Walk trips under \(PlaceDistance.text(Double(smart.settings.walkShortTripMeters)))", isOn: $smart.settings.walkShortTrips)
                    .id("travel.walk")
            }
            Section {
                #if BANANA_FEATURE_TRIP_LEARNING
                learnFromTripsRow.id("travel.learning")
                if smart.settings.learnedTravel.tripsLearned > 0 {
                    Text(learnedSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                #endif
                Toggle("Block travel time", isOn: $smart.settings.blockTravelTime)
                    .disabled(!calendarWriteBack.enabled)
                    .id("travel.block")
            } header: {
                Text("Travel Time")
            } footer: {
                if !calendarWriteBack.enabled {
                    Text("Turn on Busy Blocks in Calendar to block travel time.")
                }
            }
        }
        .settingsFormStyle()
        .navigationTitle("Travel")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    #if BANANA_FEATURE_TRIP_LEARNING
    @ViewBuilder private var learnFromTripsRow: some View {
        let wanted = smart.settings.learnFromTrips
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Toggle(isOn: Binding(
                get: { wanted },
                set: { on in
                    smart.settings.learnFromTrips = on
                    #if os(iOS)
                    if DeviceRole.current.isHub { Task { await TripLearningService.shared.apply(prompting: true) } }
                    #endif
                }
            )) {
                Text("Learn from my trips")
            }
            if let caption = hubStatus.status.tripLearning.caption(wanted: wanted, onHub: DeviceRole.current.isHub) {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    #endif

    private var learnedSummary: String {
        let learned = smart.settings.learnedTravel
        var parts = ["Learned from \(learned.tripsLearned) trip\(learned.tripsLearned == 1 ? "" : "s")"]
        for mode in TransitMode.allCases {
            guard let factor = learned.factors[mode.rawValue],
                  (learned.factorSamples[mode.rawValue] ?? 0) >= TripLearning.minimumFactorSamples else { continue }
            parts.append("\(mode.label): \(String(format: "%.2g", factor))\u{00D7} Apple Maps")
        }
        return parts.joined(separator: " \u{00B7} ")
    }

}

#if os(macOS)
private struct MacSettingsWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.apply() }

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window,
                      window.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" else { return }
                if window.toolbarStyle != .unified {
                    window.toolbarStyle = .unified
                }
            }
        }
    }
}
#endif

extension View {
    @ViewBuilder func settingsFormStyle() -> some View {
        #if os(macOS)
        self.formStyle(.grouped)
            .formControls()
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        #else
        self.readableColumn().formControls().shellBottomBarClearance()
        #endif
    }
}

private struct PendingProblemReportsView: View {
    @ObservedObject private var reporter = ProblemReporter.shared
    @State private var retrying: Set<String> = []

    var body: some View {
        Group {
            if reporter.pendingUserReports.isEmpty {
                ContentUnavailableView("No Unsent Reports", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    ForEach(reporter.pendingUserReports) { report in
                        Section {
                            VStack(alignment: .leading, spacing: DS.Space.s) {
                                Text(report.note.isEmpty ? report.page.capitalized : report.note)
                                    .lineLimit(3)
                                HStack(spacing: DS.Space.s) {
                                    Text(report.status == .refused ? "Refused by server" : "Waiting to send")
                                        .foregroundStyle(report.status == .refused ? .red : .secondary)
                                    Text(report.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .foregroundStyle(.secondary)
                                }
                                .font(.footnote)
                                HStack(spacing: DS.Space.m) {
                                    Button("Retry") {
                                        Task { await retry(report.id) }
                                    }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("settings.unsentReports.retry")
                                    Button("Edit") {
                                        Task {
                                            if let full = await reporter.userReport(id: report.id) {
                                                ProblemReportCenter.shared.reopen(full)
                                            }
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("settings.unsentReports.reopen")
                                    Button("Delete", role: .destructive) {
                                        Task { await reporter.discard(id: report.id) }
                                    }
                                    .buttonStyle(.bordered)
                                    .accessibilityIdentifier("settings.unsentReports.delete")
                                }
                                .disabled(retrying.contains(report.id))
                            }
                            .padding(.vertical, DS.Space.xs)
                        }
                    }
                }
                .settingsFormStyle()
            }
        }
        .navigationTitle("Unsent Reports")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await reporter.refreshPendingUserReports() }
    }

    @MainActor
    private func retry(_ id: String) async {
        retrying.insert(id)
        defer { retrying.remove(id) }
        await ProblemReportCenter.shared.retryReport(id: id)
    }
}
