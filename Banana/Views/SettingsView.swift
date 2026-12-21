import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

private struct SettingsSearchEntry: Identifiable {
    let title: String
    let page: SettingsView.SettingsPage
    let keywords: [String]
    var requiresWhatsApp = false
    var id: String { title }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return false }
        return ([title, page.title] + keywords).contains { $0.lowercased().contains(q) }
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
    private static let tripLearningEntries: [SettingsSearchEntry] = {
        #if BANANA_FEATURE_TRIP_LEARNING
        [.init(title: "Learn from my trips", page: .travel, keywords: ["learn", "visits", "motion", "real times", "pace"])]
        #else
        []
        #endif
    }()

    private static let dictationEntries: [SettingsSearchEntry] = {
        #if BANANA_FEATURE_VOICE
        [
            .init(title: "Offline dictation", page: .permissions, keywords: ["voice", "microphone", "speech", "dictation", "shortcut", "vocabulary"]),
        ]
        #else
        []
        #endif
    }()

    private static let desktopLinkEntries: [SettingsSearchEntry] = {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        #if os(macOS)
        [
            .init(title: "Desktop Link", page: .desktopLink, keywords: ["assistant", "mac", "model", "pair", "QR", "Tailscale"]),
            .init(title: "Local model", page: .desktopLink, keywords: ["local", "model", "AI", "download", "Gemma", "Nemotron", "Qwen", "assistant"]),
        ]
        #else
        [.init(title: "Desktop Link", page: .desktopLink, keywords: ["assistant", "mac", "model", "pair", "QR", "Tailscale"])]
        #endif
        #else
        []
        #endif
    }()

    private static let mailEntries: [SettingsSearchEntry] = {
        #if !BANANA_PUBLIC
        #if os(macOS) && BANANA_AI
        [
            .init(title: "Mail notifications", page: .mail, keywords: ["mail", "email", "notifications", "alerts", "banners", "push"]),
            .init(title: "Prepare reply drafts overnight", page: .mail, keywords: ["mail", "email", "draft", "drafts", "reply", "overnight", "ai", "automatic"]),
        ]
        #else
        [.init(title: "Mail notifications", page: .mail, keywords: ["mail", "email", "notifications", "alerts", "banners", "push"])]
        #endif
        #else
        []
        #endif
    }()

    private static let whatsAppEntries: [SettingsSearchEntry] = {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        [.init(title: "WhatsApp", page: .mail, keywords: ["whatsapp", "messages", "chat", "link", "connect", "qr"], requiresWhatsApp: true)]
        #else
        []
        #endif
    }()

    fileprivate static let searchIndex: [SettingsSearchEntry] = dictationEntries + tripLearningEntries + desktopLinkEntries + mailEntries + whatsAppEntries + [
        .init(title: SettingsPage.appIcon.title, page: .appIcon, keywords: ["app icon", "logo", "appearance", "eyes", "gaze", "dock"]),
        .init(title: "Modules", page: .modules, keywords: ["modules", "features", "tabs", "hide", "show", "turn off", "food", "workouts", "podcasts", "notes"]),
        .init(title: "Record where I listen", page: .podcasts, keywords: ["location", "gps", "route", "privacy"]),
        .init(title: "Skip ads automatically", page: .podcasts, keywords: ["ads", "advert", "sponsor", "promo", "intro", "skip"]),
        .init(title: "Transcript engine", page: .podcasts, keywords: ["transcription", "parakeet", "speech", "on-device"]),
        .init(title: "Auto-sleep at night", page: .podcasts, keywords: ["bedtime", "fade", "sleep timer"]),
        .init(title: "Units", page: .workouts, keywords: ["metric", "imperial", "miles", "kilometers", "distance"]),
        .init(title: "Pool length", page: .workouts, keywords: ["swim", "yards", "meters", "laps", "pool"]),
        .init(title: "Workout cleanup", page: .workouts, keywords: ["duplicates", "duplicate", "health", "swim", "25 yards"]),
        .init(title: "Apple Health", page: .workouts, keywords: ["workouts", "fitness", "import", "health"]),
        .init(title: "Find meal photos automatically", page: .food, keywords: ["photos", "meals", "library", "nutrition", "food"]),
        .init(title: "Booking link", page: .booking, keywords: ["booking", "book", "link", "calendly", "schedule", "handle", "share"]),
        .init(title: "Booking types", page: .booking, keywords: ["meeting", "length", "hours", "zoom", "meet", "phone", "in person", "notice", "buffer"]),
        .init(title: "Directions app", page: .calendar, keywords: ["maps", "google maps", "apple maps", "navigation"]),
        .init(title: "Event reminders", page: .calendar, keywords: ["notifications", "alerts", "starting soon"]),
        .init(title: "Google Calendar", page: .accounts, keywords: ["connect", "oauth", "gmail", "account", "sign in", "reconnect"]),
        .init(title: "Calendar visibility", page: .accounts, keywords: ["toggle", "enable", "disable", "exclude", "shared", "wife", "husband", "notifications", "mute", "notify"]),
        .init(title: "Banana account", page: .accounts, keywords: ["account", "delete account", "instant updates", "push", "sync"]),
        .init(title: "Calendar diagnostics", page: .accounts, keywords: ["accounts", "google", "excluded", "permission", "troubleshoot", "calendars"]),
        .init(title: "Task details calendar", page: .calendar, keywords: ["task titles", "private", "write-back"]),
        .init(title: "Busy blocks", page: .calendar, keywords: ["busy", "write-back", "blocks", "availability", "free"]),
        .init(title: "Calendars receiving busy blocks", page: .calendar, keywords: ["shared calendar", "family", "spam", "exclude", "busy blocks"]),
        .init(title: "Reserve time for tasks", page: .calendar, keywords: ["reminders", "tasks", "blockers", "reserve", "busy"]),
        .init(title: "Week starts on", page: .calendar, keywords: ["week start", "monday", "sunday", "saturday", "first day"]),
        .init(title: "Show morning briefing on Mac", page: .calendar, keywords: ["morning briefing", "mac", "wake", "recap"]),
        .init(title: "Plan my wake and bedtime", page: .wake, keywords: ["wake", "alarm", "bedtime", "sleep", "morning", "smart schedule"]),
        .init(title: "Block travel time", page: .travel, keywords: ["travel", "commute", "busy", "calendar"]),
        .init(title: "Usually by", page: .travel, keywords: ["transit", "drive", "walk", "mode", "subway", "car"]),
        .init(title: "Walk short trips", page: .travel, keywords: ["walk", "walking", "distance", "nearby"]),
        .init(title: "Places", page: .travel, keywords: ["gym", "place", "where", "location", "address", "chelsea"]),
        .init(title: "Home", page: .travel, keywords: ["home", "address", "location", "commute"]),
        .init(title: "Watch audio quality", page: .watch, keywords: ["watch", "bitrate", "sync", "quality", "re-sync"]),
        .init(title: "Permissions", page: .permissions, keywords: ["location", "notifications", "reminders", "health", "music", "alarms", "allow"]),
        .init(title: "Versions", page: .about, keywords: ["version", "build", "watch build"]),
        .init(title: "Playback log", page: .about, keywords: ["diagnostics", "debug", "stall", "log"]),
        .init(title: "Credits", page: .about, keywords: ["licenses", "licences", "attribution", "open source"]),
    ]
    var showsDoneButton = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.bottomBarShell) private var bottomBarShell
    @EnvironmentObject var settings: AppSettings

    private static func eventReminderFooter(leads: [Int]) -> String? {
        leads.isEmpty ? nil : "Your calendar app may alert you too."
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
    @State private var confirmingAccountDelete = false
    @State private var confirmingSignOut = false
    #if BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
    @AppStorage(LocalTranscriptionEngine.defaultsKey)
    private var transcriptionEngine: LocalTranscriptionEngine = .apple
    @State private var labelsSpeakers = SpeakerLabelling.enabled
    #endif
    @State private var showingHomePicker = false
    @State private var settingsSearch = ""

    @State private var purgedCount = 0
    @State private var showPurgeResult = false
    @State private var confirmPurge = false
    @State private var confirmDisableWriteBack = false
    @State private var confirmDisconnectAll = false
    @State private var accountPendingDisconnect: String?
    @State private var askedWithoutAnswer: Set<String> = []
    @Environment(\.openURL) private var openURL
    @AppStorage(Telemetry.shareUsageKey) private var sharesUsage = Telemetry.sharesUsageByDefault
    #if os(macOS)
    @AppStorage(MenuBarAgendaSetting.key) private var showsMenuBarAgenda = true
    @AppStorage(TripTimeZone.enabledKey) private var showsTripTimeZone = true
    @AppStorage(TripTimeZone.homeKey) private var homeTimeZoneID = ""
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
        #if os(macOS)
        macBody
        #else
        if usesTwoPanes {
            padBody
        } else {
            phoneBody
        }
        #endif
    }

    #if os(macOS)
    @AppStorage("macSettingsPage") private var storedMacPage: SettingsPage = .accounts

    private var selectedPage: SettingsPage? {
        get { isShown(storedMacPage) ? storedMacPage : .accounts }
        nonmutating set { if let newValue { storedMacPage = newValue } }
    }
    #elseif DEBUG
    @State private var selectedPage: SettingsPage? = Self.previewPage ?? .accounts
    #else
    @State private var selectedPage: SettingsPage? = .accounts
    #endif

    @ViewBuilder private var pageRows: some View {
        Section {
            #if os(macOS)
            sidebarRow(.accounts)
            #else
            HStack(spacing: DS.Space.s) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(accountTitle).lineLimit(googleCalendar.accounts.isEmpty ? nil : 1)
                    HStack(spacing: DS.Space.xs) {
                        StatusDot(status: accountStatus.status)
                        Text(accountStatus.word).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, DS.Space.xs)
            .tag(SettingsPage.accounts)
            #endif
        }
        Section("Features") {
            #if !BANANA_PUBLIC
            ForEach([SettingsPage.modules, .calendar, .booking, .travel, .wake, .mail, .podcasts, .workouts, .food].filter(isShown), id: \.self) { sidebarRow($0) }
            #else
            ForEach([SettingsPage.modules, .calendar, .booking, .travel, .wake, .podcasts, .workouts, .food].filter(isShown), id: \.self) { sidebarRow($0) }
            #endif
        }
        Section("General") {
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            sidebarRow(.desktopLink)
            #endif
            ForEach([SettingsPage.appIcon, .watch, .permissions].filter(isShown), id: \.self) { sidebarRow($0) }
        }
        Section { sidebarRow(.about) }
    }

    private var pagePane: some View {
        NavigationStack {
            if !settingsSearch.isEmpty {
                Form { searchResults }.settingsFormStyle()
                    #if os(macOS)
                    .navigationTitle("Search")
                    #endif
            } else if let selectedPage {
                #if os(macOS)
                page(selectedPage)
                #else
                page(selectedPage).toolbar(removing: .title)
                #endif
            }
        }
        .id(settingsSearch.isEmpty ? selectedPage?.rawValue ?? "" : "search")
    }

    #if os(iOS)
    private var padBody: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $selectedPage) { pageRows }
                .listStyle(.insetGrouped)
                .pageNavigationTitle("Settings", presented: showsDoneButton)
                .searchable(text: $settingsSearch, placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Search settings")
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 400)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            pagePane
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: modules.effectiveChoice) { leaveHiddenPage() }
        .task { refreshWriteBack() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshWriteBack() }
        }
        .sheet(isPresented: $showingHomePicker) {
            HomeLocationPicker()
        }
    }
    #endif

    #if os(macOS)
    private var macBody: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding(
                get: { selectedPage },
                set: { selection in
                    guard let selection else { return }
                    selectedPage = selection
                    settingsSearch = ""
                }
            )) {
                pageRows
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("settings.sidebar")
            .navigationSplitViewColumnWidth(min: 200, ideal: 224, max: 264)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            pagePane
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(text: $settingsSearch, placement: .toolbar, prompt: "Search settings")
        .frame(minWidth: 760, idealWidth: 860, minHeight: 520, idealHeight: 660)
        .task { refreshWriteBack() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshWriteBack() }
        }
        .sheet(isPresented: $showingHomePicker) {
            HomeLocationPicker()
        }
    }
    #endif

    private func isShown(_ page: SettingsPage) -> Bool {
        if page == .appIcon { return PlatformAppIcon.isSupported }
        if page == .modules, modules.selectable.isEmpty { return false }
        guard page.isCarried(by: AppModule.carried) else { return false }
        return page.module.map(modules.includes) ?? true
    }

    private func leaveHiddenPage() {
        if let selectedPage, !isShown(selectedPage) { self.selectedPage = .accounts }
    }

    private func sidebarRow(_ page: SettingsPage) -> some View {
        #if os(macOS)
        let label = Label(page.title, systemImage: page.symbol)
        #else
        let label = HStack(spacing: DS.Space.s) {
            IconTile(systemImage: page.symbol, tint: page.tint, size: 22)
            Text(page.title)
        }
        #endif
        return label
            .tag(page)
            .accessibilityIdentifier("settings.page.\(page.rawValue)")
    }

    #if os(iOS)
    private var phoneBody: some View {
        NavigationStack {
            Form {
                if !settingsSearch.isEmpty {
                    searchResults
                } else {
                    accountSection
                    featuresSection
                    generalSection
                    aboutSection
                }
            }
            .searchable(text: $settingsSearch, prompt: "Search settings")
            .settingsFormStyle()
            .shellBottomBarClearance()
            .pageNavigationTitle("Settings", presented: showsDoneButton)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDoneButton {
                    SheetClose { dismiss() }
                }
            }
            .task {
                refreshWriteBack()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshWriteBack() }
            }
            .sheet(isPresented: $showingHomePicker) {
                HomeLocationPicker()
            }
            #if DEBUG
            .navigationDestination(item: $previewDestination) { page($0) }
            #endif
        }
        .environment(\.bottomBarShell, showsDoneButton ? false : bottomBarShell)
    }
    #if DEBUG
    @State private var previewDestination = Self.previewPage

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

    enum SettingsPage: String, Hashable {
        case accounts, modules, calendar, booking, travel, wake, podcasts, workouts, food, appIcon, watch, permissions
        #if !BANANA_PUBLIC
        case mail
        #endif
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        case desktopLink
        #endif
        case about

        var module: AppModule? {
            switch self {
            case .podcasts: .podcasts
            case .workouts: .workouts
            case .food: .food
            #if !BANANA_PUBLIC
            case .mail: .email
            #endif
            default: nil
            }
        }

        func isCarried(by modules: Set<AppModule>) -> Bool {
            switch self {
            case .watch: modules.contains(AppModule.owner(of: .watchSettings))
            default: module.map(modules.contains) ?? true
            }
        }

        var title: String {
            switch self {
            case .accounts: "Accounts & calendars"
            case .modules: "Modules"
            case .calendar: "Calendar"
            case .booking: "Booking"
            case .travel: "Travel"
            case .wake: "Wake & bedtime"
            case .podcasts: "Podcasts"
            case .workouts: "Workouts"
            case .food: "Food"
            #if !BANANA_PUBLIC
            case .mail: "Mail"
            #endif
            case .appIcon:
                #if os(macOS)
                "Dock icon"
                #else
                "App icon"
                #endif
            case .watch: "Apple Watch"
            case .permissions: "Permissions"
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            case .desktopLink: "Desktop Link"
            #endif
            case .about: "About"
            }
        }

        var symbol: String {
            switch self {
            case .accounts: "person.crop.circle"
            case .modules: "square.grid.2x2.fill"
            case .calendar: "calendar"
            case .booking: "link"
            case .travel: "car.fill"
            case .wake: "alarm.fill"
            case .podcasts: "headphones"
            case .workouts: "figure.run"
            case .food: "fork.knife"
            #if !BANANA_PUBLIC
            case .mail: "envelope.fill"
            #endif
            case .appIcon: "app"
            case .watch: "applewatch"
            case .permissions: "hand.raised.fill"
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            case .desktopLink: "desktopcomputer"
            #endif
            case .about: "info.circle.fill"
            }
        }

        var tint: Color {
            switch self {
            case .calendar: DS.Palette.Feature.calendar
            case .booking: DS.Palette.Feature.booking
            case .travel: DS.Palette.Feature.travel
            case .wake: DS.Palette.Feature.wake
            case .podcasts: DS.Palette.Feature.podcasts
            case .workouts: DS.Palette.Feature.workouts
            case .food: DS.Palette.Feature.food
            #if !BANANA_PUBLIC
            case .mail: AppModule.email.tint
            #endif
            case .accounts, .modules, .appIcon, .watch, .permissions, .about: DS.Palette.Feature.system
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            case .desktopLink: DS.Palette.Feature.system
            #endif
            }
        }
    }

    private func page(_ page: SettingsPage) -> AnyView {
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        if page == .desktopLink { return AnyView(DesktopLinkSettings()) }
        #endif
        if page == .wake {
            return AnyView(SmartScheduleView().navigationTitle(page.title))
        }
        if page == .booking {
            return AnyView(BookingSettingsView())
        }
        return AnyView(pageForm(page))
    }

    private func pageForm(_ page: SettingsPage) -> some View {
        Form { pageSections(page) }
            .settingsFormStyle()
            .shellBottomBarClearance()
            .navigationTitle(page.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
    }

    private func pageSections(_ page: SettingsPage) -> AnyView {
        switch page {
        case .accounts:
            AnyView(Group {
                googleCalendarSection
                #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                WhatsAppSettingsSection()
                #elseif os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                MobileWhatsAppSettings()
                #endif
                bananaAccountSection
                calendarCoverageSection
            })
        case .calendar:
            AnyView(Group {
                availabilitySection
                eventRemindersSection
                plannerSection
                meetingsSection
                macMenuBarSection
                tripTimeZoneSection
            })
        case .appIcon:
            AnyView(AppIconChoices())
        case .modules:
            AnyView(modulesSection)
        case .travel:
            AnyView(travelSection)
        #if BANANA_MODULE_PODCASTS
        case .podcasts:
            AnyView(Group {
                podcastsSection
                transcriptsSection
                autoSleepSection
            })
        case .watch:
            AnyView(watchSection)
        #endif
        #if BANANA_MODULE_WORKOUTS
        case .workouts:
            AnyView(Group {
                fitnessUnitsSection
                appleHealthSection
            })
        #endif
        #if BANANA_MODULE_FOOD
        case .food:
            AnyView(Group {
                MealPhotoScanSettingsSection()
                Section {} footer: {
                    Text("Taken recommends no supplement or dose.")
                }
            })
        #endif
        #if !BANANA_PUBLIC
        case .mail:
            AnyView(mailSection)
        #endif
        case .permissions:
            AnyView(Group {
                permissionsSection
                #if BANANA_FEATURE_VOICE
                DictationSettings()
                #endif
            })
        case .about:
            AnyView(Group {
                #if DEBUG
                if DemoEntryButton.isEnabled { Section { DemoEntryButton() } }
                #endif
                versionsSection
                #if os(macOS) && BANANA_DIRECT
                DirectMacUpdateSettings()
                #endif
                privacySection
                diagnosticsSection
                creditsSection
            })
        case .wake, .booking:
            AnyView(EmptyView())
        #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        case .desktopLink:
            AnyView(EmptyView())
        #endif
        #if !(BANANA_MODULE_PODCASTS && BANANA_MODULE_WORKOUTS && BANANA_MODULE_FOOD && !BANANA_PUBLIC)
        default:
            AnyView(EmptyView())
        #endif
        }
    }

    private var searchResults: some View {
        let hits = Self.searchIndex.filter {
            $0.matches(settingsSearch) && isShown($0.page) && (!$0.requiresWhatsApp || featureAccess.whatsAppAvailable)
        }
        let grouped = Dictionary(grouping: hits, by: \.page)
        let pages = hits.reduce(into: [SettingsPage]()) { pages, hit in
            if !pages.contains(hit.page) { pages.append(hit.page) }
        }
        return Section {
            if pages.isEmpty {
                Text("No settings match \u{201C}\(settingsSearch)\u{201D}.")
                    .foregroundStyle(.secondary)
            }
            ForEach(pages, id: \.self) { destination in
                let matches = grouped[destination, default: []].map(\.title).filter { $0 != destination.title }
                Group {
                    if usesTwoPanes {
                        Button {
                            selectedPage = destination
                            settingsSearch = ""
                        } label: { searchHitLabel(destination, matches: matches) }
                        .buttonStyle(.plain)
                    } else {
                        NavigationLink { page(destination) } label: { searchHitLabel(destination, matches: matches) }
                    }
                }
                .accessibilityIdentifier("settings.result." + destination.rawValue)
            }
        }
    }

    private func searchHitLabel(_ destination: SettingsPage, matches: [String]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(destination.title)
            if !matches.isEmpty {
                Text(matches.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(DS.Palette.quietText)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var accountSection: some View {
        Section {
            NavigationLink { page(.accounts) } label: {
                HStack(spacing: DS.Space.m) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: DS.Row.avatar))
                        .foregroundStyle(.secondary)
                        .frame(width: DS.Row.glyphTile, height: DS.Row.glyphTile)
                    VStack(alignment: .leading, spacing: DS.Space.hair) {
                        Text(accountTitle)
                            .font(.headline)
                            .lineLimit(googleCalendar.accounts.isEmpty ? nil : 1)
                        HStack(spacing: DS.Space.xs + 2) {
                            StatusDot(status: accountStatus.status)
                            Text(accountStatus.word)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, DS.Space.xs)
            }
            .accessibilityIdentifier("settings.accounts")
        }
    }

    private var accountTitle: String {
        guard let first = googleCalendar.accounts.first else { return SettingsPage.accounts.title }
        let others = googleCalendar.accounts.count - 1
        return others > 0 ? "\(first.email) + \(others) more" : first.email
    }

    private var needsBananaSignIn: Bool {
        #if DEBUG
        if SmartScheduleStore.isStoreCapture { return false }
        #endif
        return BananaService.isAvailable && !bananaAccount.isSignedIn && googleCalendar.isConnected
    }

    private var accountStatus: (status: ConnectionStatus, word: String) {
        if !bananaAccount.isSignedIn, bananaAccount.lastError != nil { return (.attention, "Couldn\u{2019}t sign in") }
        if !googleCalendar.isConnected { return (.off, "Not connected") }
        if needsBananaSignIn { return (.attention, "Signed out") }
        if !googleCalendar.accountsToSignInAgain.isEmpty { return (.attention, "Reconnect needed") }
        if googleCalendar.isWorking { return (.working, "Syncing") }
        let calendars = googleCalendar.calendars.count
        return (.ok, "Live \u{00B7} \(calendars) calendar\(calendars == 1 ? "" : "s")")
    }

    private var featuresSection: some View {
        Section("Features") {
            if isShown(.modules) {
                let onCount = modules.selectable.filter(modules.includes).count
                featureRow(.modules, value: onCount == modules.selectable.count ? "All on" : "\(onCount) on")
            }
            featureRow(.calendar, value: calendarWriteBack.enabled ? "Busy blocks on" : "Busy blocks off")
            featureRow(.booking, value: bookingSummary)
            featureRow(.travel, value: travelSummary)
            featureRow(.wake, value: smart.settings.enabled ? "On" : "Off")
            if isShown(.podcasts) {
                featureRow(.podcasts, value: settings.automaticAdSkip ? "Ad skip on" : "Ad skip off")
            }
            if isShown(.workouts) {
                featureRow(.workouts, value: settings.poolLength.label)
            }
            if isShown(.food) {
                featureRow(.food, value: settings.mealPhotoScanEnabled ? "Finding photos" : "Photos off")
            }
            #if !BANANA_PUBLIC
            if isShown(.mail) {
                featureRow(.mail, value: settings.mailNotificationsEnabled ? "Alerts on" : "Alerts off")
            }
            #endif
        }
    }

    #if !BANANA_PUBLIC
    @ViewBuilder private var mailSection: some View {
        MailAccountsSettingsSection()
        Section {
            Toggle("New mail notifications", isOn: $settings.mailNotificationsEnabled)
                .accessibilityIdentifier("settings.mailNotifications")
                .onChange(of: settings.mailNotificationsEnabled) { _, on in
                    if on { Task { await MailPushes.requestPermissionIfUndecided() } }
                }
                .task { MailApplication.shared.start() }
        }
        #if os(macOS) && BANANA_AI
        MailOvernightDraftSettingsSection(accounts: googleCalendar.accounts)
        #endif
        #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        WhatsAppSettingsSection()
        #elseif os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        MobileWhatsAppSettings()
        #endif
    }
    #endif

    private var modulesSection: some View {
        Section {
            HStack(spacing: DS.Space.m) {
                IconTile(systemImage: AppSection.plan.symbol, tint: DS.Palette.Brand.yellow, glyph: DS.Palette.Brand.ink)
                Text("Plan")
                Spacer(minLength: DS.Space.s)
                Text("Always on").foregroundStyle(.secondary)
            }
            if modules.emailAlwaysOn {
                HStack(spacing: DS.Space.m) {
                    IconTile(systemImage: AppModule.email.symbol, tint: AppModule.email.tint)
                    Text(AppModule.email.title)
                    Spacer(minLength: DS.Space.s)
                    Text("Always on").foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("settings.module.email.alwaysOn")
            }
            ForEach(modules.selectable) { module in
                Toggle(isOn: Binding(get: { modules.includes(module) },
                                     set: { modules.set(module, on: $0) })) {
                    HStack(spacing: DS.Space.m) {
                        IconTile(systemImage: module.symbol, tint: module.tint)
                        Text(module.title)
                        Spacer(minLength: DS.Space.s)
                        if let status = module.statusLabel {
                            Text(status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(!module.isAvailable)
                .accessibilityIdentifier("settings.module.\(module.rawValue)")
            }
        }
    }

    private var missingPermissions: Int {
        var granted = [smart.calendarAuthorized, occurrences.remindersAuthorized,
                       onboarding.locationGranted, onboarding.notificationsGranted]
        #if BANANA_MODULE_PODCASTS
        granted.append(music.isAuthorized)
        #endif
        #if os(iOS)
        if DeviceRole.current.isHub {
            granted.append(alarms.isAuthorized)
            #if BANANA_MODULE_WORKOUTS
            granted.append(health.setupState == .done)
            #endif
        }
        #endif
        return granted.filter { !$0 }.count
    }

    private var bookingSummary: String? {
        booking.handle.map { "/\($0)" }
    }

    private var travelSummary: String {
        let places = smart.settings.savedPlaces.count
        return smart.settings.transitMode.label + (places > 0 ? " \u{00B7} \(places) place\(places == 1 ? "" : "s")" : "")
    }

    private var generalSection: some View {
        Section("General") {
            #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
            featureRow(.desktopLink, value: nil)
            #endif
            if isShown(.appIcon) { featureRow(.appIcon, value: nil) }
            if isShown(.watch) { featureRow(.watch, value: settings.watchAudioQuality.label) }
            featureRow(.permissions, value: missingPermissions == 0 ? "All allowed" : "\(missingPermissions) off")
        }
    }

    private var aboutSection: some View {
        Section {
            featureRow(.about, value: Self.bundleVersion)
        }
    }

    private func featureRow(_ page: SettingsPage, value: String?) -> some View {
        NavigationLink { self.page(page) } label: {
            settingsRow(page.title, symbol: page.symbol, tint: page.tint, value: value)
        }
    }

    private func settingsRow(_ title: String, symbol: String, tint: Color, value: String?) -> some View {
        HStack(spacing: DS.Space.m) {
            IconTile(systemImage: symbol, tint: tint)
            Text(title)
                .layoutPriority(1)
            Spacer(minLength: DS.Space.s)
            if let value {
                Text(value)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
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

    private var travelSection: some View {
        Section {
            Picker(selection: $smart.settings.transitMode) {
                ForEach(TransitMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            } label: {
                Text("Usually by")
            }
            Toggle(isOn: $smart.settings.walkShortTrips) {
                Text("Walk short trips")
            }
            NavigationLink {
                SavedPlacesView()
            } label: {
                HStack {
                    Text("Places")
                    Spacer()
                    Text(smart.settings.savedPlaces.isEmpty ? "None yet" : "\(smart.settings.savedPlaces.count)")
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                showingHomePicker = true
            } label: {
                HStack {
                    Text("Home")
                    Spacer()
                    Text(smart.settings.homeLabel ?? "Set\u{2026}").foregroundStyle(.secondary)
                }
            }
            .tint(.primary)
            Toggle(isOn: $smart.settings.blockTravelTime) {
                Text("Block travel time")
            }
            .disabled(!calendarWriteBack.enabled)
            #if BANANA_FEATURE_TRIP_LEARNING
            learnFromTripsRow
            if smart.settings.learnedTravel.tripsLearned > 0 {
                Text(learnedSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            #endif
        } footer: {
            Text(calendarWriteBack.enabled
                 ? "Anything under \(PlaceDistance.text(Double(smart.settings.walkShortTripMeters))) is a walk."
                 : "Block travel time needs Busy blocks, under Calendar.")
        }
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
            } header: {
                Text("Event reminders")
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
                Text("Podcast transcripts")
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
                Text("Auto-sleep at night")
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
            } footer: {
                Text("Your Apple Watch uses these.")
            }
    }
    #endif
    @ViewBuilder private var meetingsSection: some View {
            Section {
                Picker("Directions app", selection: $settings.mapsProvider) {
                    Text("Ask the first time").tag(MapsProvider?.none)
                    Text("Apple Maps").tag(MapsProvider?.some(.apple))
                    Text("Google Maps").tag(MapsProvider?.some(.google))
                }
            } header: {
                Text("Meetings")
            }
    }
    @ViewBuilder private var googleCalendarSection: some View {
            Section {
                if googleCalendar.isConnected {
                    ForEach(googleCalendar.accounts) { account in
                        let owned = googleCalendar.calendars.filter {
                            $0.accountEmail.lowercased() == account.id
                        }
                        let needsReconnect = googleCalendar.accountsToSignInAgain.contains(account.id)
                        let broken = needsReconnect || owned.isEmpty
                        HStack(spacing: DS.Space.m) {
                            ZStack {
                                Circle().fill(Color.primary.opacity(DS.Tint.soft))
                                Text(String(account.email.prefix(1)).uppercased())
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(width: DS.Row.avatar, height: DS.Row.avatar)
                            VStack(alignment: .leading, spacing: DS.Space.hair) {
                                Text(account.email).lineLimit(1)
                                HStack(spacing: DS.Space.xs + 2) {
                                    StatusDot(status: broken ? .attention : .ok)
                                    Text(broken
                                         ? (needsReconnect ? "Reconnect needed" : "No calendars")
                                         : "Live \u{00B7} \(owned.count) calendar\(owned.count == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: DS.Space.s)
                            if broken {
                                Button("Reconnect") { reconnect(account.email) }
                                    .buttonStyle(.secondary)
                            }
                            Menu {
                                Button { reconnect(account.email) } label: {
                                    Label("Reconnect", systemImage: "arrow.clockwise")
                                }
                                Button(role: .destructive) { accountPendingDisconnect = account.email } label: {
                                    Label("Disconnect", systemImage: "person.crop.circle.badge.minus")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .iconButton()
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("Actions for \(account.email)")
                        }
                        .padding(.vertical, DS.Space.xs)
                        .swipeActions {
                            Button("Reconnect") { reconnect(account.email) }
                                .tint(DS.Palette.accent)
                            Button("Disconnect", role: .destructive) {
                                accountPendingDisconnect = account.email
                            }
                        }
                        if needsReconnect, let reason = googleCalendar.reconnectReasons[account.id] {
                            Text("Google said: \(reason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !googleCalendar.accountsNeedingReconnect.isEmpty {
                        Text("Banana can't read one of these accounts, so it is leaving your busy blocks alone rather than removing coverage it can't verify. Reconnect to resume.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        Task {
                            await googleCalendar.connect()
                            await smart.refreshCalendarAuthorization()
                            await occurrences.recompute()
                        }
                    } label: {
                        Text("Add another Google account")
                    }
                    .accessibilityIdentifier("settings.addGoogleAccount")
                    Button {
                        Task {
                            await googleCalendar.refresh()
                            await smart.refreshCalendarAuthorization()
                            await occurrences.recompute()
                        }
                    } label: {
                        Text("Refresh Google calendars")
                    }
                    .confirmationDialog(
                        "Disconnect \(accountPendingDisconnect ?? "this account")?",
                        isPresented: Binding(
                            get: { accountPendingDisconnect != nil },
                            set: { if !$0 { accountPendingDisconnect = nil } }),
                        titleVisibility: .visible
                    ) {
                        Button("Disconnect, on every device", role: .destructive) {
                            guard let email = accountPendingDisconnect else { return }
                            Task {
                                await googleCalendar.disconnect(email: email)
                                await smart.refreshCalendarAuthorization()
                                await occurrences.recompute()
                            }
                        }
                    } message: {
                        Text("Accounts are shared across your devices, so this removes it from your iPhone and Mac too. Its calendars stop counting toward your availability until you sign in again. Existing Busy copies remain in Google Calendar. Turn off busy copying and finish cleanup before disconnecting if you want those copies removed.")
                    }
                    Button(role: .destructive) {
                        confirmDisconnectAll = true
                    } label: {
                        Text("Disconnect all Google accounts")
                    }
                    .confirmationDialog(
                        "Disconnect every Google account?",
                        isPresented: $confirmDisconnectAll,
                        titleVisibility: .visible
                    ) {
                        Button("Disconnect all, on every device", role: .destructive) {
                            Task {
                                await googleCalendar.disconnect()
                                await smart.refreshCalendarAuthorization()
                                await occurrences.recompute()
                            }
                        }
                    } message: {
                        Text("Your accounts are shared across your devices, so this signs Banana out of Google on your iPhone and Mac too. Banana stops reading your calendars and stops protecting your availability until you sign in again. Existing Busy copies remain in Google Calendar. Turn off busy copying and finish cleanup first if you want them removed.")
                    }
                } else {
                    if let email = googleCalendar.suggestedAccountEmail {
                        HStack {
                            Text("Used on another device")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(email)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Button {
                        Task {
                            await googleCalendar.connect()
                            await smart.refreshCalendarAuthorization()
                            await occurrences.recompute()
                        }
                    } label: {
                        if let email = googleCalendar.suggestedAccountEmail {
                            Text("Continue as \(email)")
                        } else {
                            Text(GoogleScopes.connectTitle)
                        }
                    }
                }

                if googleCalendar.isWorking {
                    HStack {
                        ProgressView()
                        Text("Contacting Google…")
                            .foregroundStyle(.secondary)
                    }
                }
                if let error = googleCalendar.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.danger)
                } else if !bananaAccount.isSignedIn, !needsBananaSignIn, let error = bananaAccount.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DS.Palette.danger)
                        .accessibilityIdentifier("settings.google.accountError")
                }
            } header: {
                if googleCalendar.isConnected { Text("Google Calendar") }
            }
    }
    @ViewBuilder private var calendarCoverageSection: some View {
            Section {
                NavigationLink {
                    IndividualCalendarsView()
                } label: {
                    Text("Calendar visibility")
                }
                .accessibilityIdentifier("settings.individualCalendars")
                NavigationLink {
                    AllDayCalendarsView()
                } label: {
                    Text("All-day events")
                }
                .accessibilityIdentifier("settings.allDayEvents")
                NavigationLink {
                    CalendarColorsView()
                } label: {
                    Text("Calendar colours")
                }
                .accessibilityIdentifier("settings.calendarColors")
                NavigationLink {
                    CalendarDiagnosticsView()
                } label: {
                    Text("Calendar diagnostics")
                }
            } header: {
                Text("Calendar coverage")
            }
    }
    @ViewBuilder private var macMenuBarSection: some View {
        #if os(macOS)
            Section {
                Toggle(isOn: $showsMenuBarAgenda) {
                    Text("Next meeting in the menu bar")
                }
            } footer: {
                Text("⌃⌘J joins the next meeting from any app.")
            }
        #endif
    }
    @ViewBuilder private var tripTimeZoneSection: some View {
        #if os(macOS)
            Section {
                Toggle(isOn: $showsTripTimeZone) {
                    Text("Second time zone while traveling")
                }
                LabeledContent("Home time zone") {
                    HStack(spacing: 8) {
                        Text(TimeZone(identifier: homeTimeZoneID)?.identifier ?? TripTimeZone.home.identifier)
                            .foregroundStyle(.secondary)
                        if homeTimeZoneID != TimeZone.current.identifier {
                            Button("Use \(TimeZone.current.identifier)") {
                                homeTimeZoneID = TimeZone.current.identifier
                            }
                        }
                    }
                }
            } footer: {
                Text("Shows the other zone\u{2019}s hours beside yours on a trip.")
            }
        #endif
    }
    @ViewBuilder private var plannerSection: some View {
            Section {
                Picker("Week starts on", selection: $smart.settings.weekStartWeekday) {
                    Text("Monday").tag(2)
                    Text("Saturday").tag(7)
                    Text("Sunday").tag(1)
                }
                #if os(macOS)
                Toggle("Show morning briefing on Mac", isOn: $settings.macMorningBriefing)
                #endif
            } header: {
                Text("Planner")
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
                LabeledContent("Status") {
                    HStack(spacing: DS.Space.xs + 2) {
                        StatusDot(status: health.hasData ? .ok : .off)
                        Text(health.hasData ? "Connected" : "No data")
                    }
                }
                if health.hasData {
                    LabeledContent("Workouts", value: "\(WorkoutEntry.merge(summaries: [], health: health.workouts).count)")
                }
                NavigationLink {
                    WorkoutCleanupView()
                } label: {
                    Text("Workout cleanup")
                }
                Button {
                    Task { await health.connect() }
                } label: {
                    Text(health.isImporting ? "Checking…" : "Check / reconnect access")
                }
                .disabled(health.isImporting)
                #if os(iOS)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text("Open iOS Settings")
                }
                #endif
            } header: {
                Text("Apple Health")
            } footer: {
                Text("Workouts missing? Allow them in Settings › Privacy & Security › Health.")
            }
            }
            #endif
    }
    #endif
    #if BANANA_MODULE_PODCASTS
    @ViewBuilder private var watchSection: some View {
            if !DeviceRole.current.isHub {
                Section {
                    Picker("Audio quality", selection: $settings.watchAudioQuality) {
                        ForEach(WatchAudioQuality.allCases) { quality in
                            Text(quality.label).tag(quality)
                        }
                    }
                    LabeledContent("Apple Watch", value: phoneStatus.watchLine)
                    Button {
                        HubStatusStore.shared.request(.watchResync)
                        ToastCenter.shared.notify("Your iPhone will send them to the Watch")
                    } label: {
                        Text("Send downloads to Apple Watch")
                    }
                } footer: {
                    Text("Your iPhone sends them next time it\u{2019}s open.")
                }
            }
            #if os(iOS)
            if DeviceRole.current.isHub {
            Section {
                Picker("Audio quality", selection: $settings.watchAudioQuality) {
                    ForEach(WatchAudioQuality.allCases) { quality in
                        Text(quality.label).tag(quality)
                    }
                }
                if connectivity.episodesInFlight > 0 {
                    HStack {
                        ProgressView()
                        Text("Syncing \(connectivity.episodesInFlight) episode\(connectivity.episodesInFlight == 1 ? "" : "s") to Apple Watch…")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    let pending = downloads.watchPendingCount
                    if pending > 0 {
                        Text("\(pending) episode\(pending == 1 ? "" : "s") not yet confirmed on the Watch")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        downloads.resyncWatch()
                        connectivity.refreshTransferCount()
                    } label: {
                        Text("Send downloads to Apple Watch")
                    }
                }
            } footer: {
                Text("Speech is fine at 32\u{2013}48 kbps.")
            }
            }
            #endif
    }
    #endif
    @ViewBuilder private var diagnosticsSection: some View {
            Section {
                NavigationLink("Diagnostics") { PlaybackLogView() }
            }
    }
    @ViewBuilder private var privacySection: some View {
        Section {
            if Telemetry.shared.canSend {
                Toggle("Share usage", isOn: $sharesUsage)
                    .onChange(of: sharesUsage) { _, on in if !on { Telemetry.shared.turnedOff(); DiagnosticReports.shared.turnedOff(); ProblemReporter.shared.turnedOff() } }
                    .accessibilityIdentifier("settings.shareUsage")
            }
            Link("Privacy Policy", destination: Telemetry.privacyURL)
            Link("Terms", destination: Telemetry.termsURL)
        }
    }

    @ViewBuilder private var creditsSection: some View {
            ForEach(Credits.groups) { group in
                Section(group.title) {
                    ForEach(group.entries) { entry in
                        Link(entry.title, destination: entry.url)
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

    private var versionsSection: some View {
        Section {
            LabeledContent("This \(DeviceRole.current.name)", value: Self.bundleVersion)
            #if os(iOS)
            #if BANANA_MODULE_WORKOUTS || BANANA_MODULE_PODCASTS || BANANA_MODULE_NOTES
            if !DeviceRole.current.isHub {
                EmptyView()
            } else if let watch = connectivity.watchVersion {
                LabeledContent("Apple Watch", value: watch)
                if watch != Self.bundleVersion {
                    Label {
                        Text("The Watch is running a different build. Reinstall it from the Watch app on iPhone so both sides match.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.Palette.warning)
                    }
                    .font(.footnote)
                }
            } else {
                LabeledContent("Apple Watch", value: "Not reported yet")
                    .foregroundStyle(.secondary)
            }
            #endif
            #endif
        } header: {
            Text("Versions")
        }
    }

    @ViewBuilder private var availabilitySection: some View {
        Section {
            if !calendarWriteBack.calendarAuthorized {
                Text("Needs a Google account")
                    .foregroundStyle(.secondary)
            } else if calendarWriteBack.writableCalendars.isEmpty {
                Text("No writable calendars available")
                    .foregroundStyle(.secondary)
            } else {
                legacyAdoptionRows
                heldRemovalRows
                writeBackControls
            }

            if let error = calendarWriteBack.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(DS.Palette.danger)
            }
        } header: {
            Text("Busy blocks")
        } footer: {
            Text("Banana never edits events it didn\u{2019}t create.")
        }
    }

    @ViewBuilder private var legacyAdoptionRows: some View {
        switch calendarWriteBack.adoption {
        case .awaitingConfirmation(let report):
            VStack(alignment: .leading, spacing: 6) {
                Label("Take over \(report.adopted) older busy block\(report.adopted == 1 ? "" : "s")?", systemImage: "arrow.triangle.merge")
                Text("Found in Google and ready to tag as Banana’s: \(report.adopted). Nothing else about them changes. Left alone: \(report.examined - report.adopted - report.alreadyAdopted) (already gone \(report.goneFromAppleCalendar), not on a connected Google calendar \(report.notOnGoogle), not found \(report.notFoundInGoogle), failed a safety check \(report.failedChecks)).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task {
                    await calendarWriteBack.confirmLegacyAdoption()
                    occurrences.requestRecompute(reason: "legacy blocks adopted")
                }
            } label: {
                Label("Take them over", systemImage: "checkmark.circle")
            }
            Button("Skip — leave them as they are", role: .destructive) {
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

    @ViewBuilder private var heldRemovalRows: some View {
        if calendarWriteBack.heldRemovalCount > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text("\(calendarWriteBack.heldRemovalCount) busy blocks waiting to be removed")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.Palette.warning)
                }
                Text("Banana would remove a large share of its blocks at once, so it is holding them until you confirm. If a calendar or account recently stopped showing meetings, fix that first — removing these would make that time bookable.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button("Remove them", role: .destructive) {
                calendarWriteBack.approveHeldRemovals()
                occurrences.requestRecompute(reason: "held removals approved")
            }
        }
    }

    @ViewBuilder private var writeBackControls: some View {
        let calendars = calendarWriteBack.writableCalendars
        let labels = TaskCalendarChoice.labels(calendars.map { ($0.id, $0.title, $0.sourceTitle) }) {
            GoogleCalendarIDs.rawCalendarID(from: $0) ?? $0
        }
        Picker("Task details calendar", selection: Binding(
            get: { calendarWriteBack.liveCalendarID },
            set: { id in
                calendarWriteBack.selectLiveCalendar(id)
                if calendarWriteBack.enabled {
                    occurrences.requestRecompute(reason: "write-back calendar changed")
                }
            }
        )) {
            Text("Hide task titles everywhere")
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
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
        .pickerStyle(.inline)
        .accessibilityIdentifier("settings.taskDetailsCalendar")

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
            Text("Busy blocks")
        }
        .confirmationDialog("Turn off busy blocks?", isPresented: $confirmDisableWriteBack,
                            titleVisibility: .visible) {
            Button("Turn off and remove Banana’s blocks", role: .destructive) {
                calendarWriteBack.setEnabled(false)
            }
        } message: {
            Text("Every busy block Banana wrote is removed from your calendars, on every device’s behalf. That time becomes bookable.")
        }

        if !calendarWriteBack.enabled {
            Button(calendarWriteBack.cleanupRunning ? "Removing Banana’s busy copies…" : "Remove remaining Banana busy copies", role: .destructive) {
                Task { await calendarWriteBack.retryCleanup() }
            }
            .disabled(calendarWriteBack.cleanupRunning)
            Text("Reconnect every affected Google account first. This removes only copies marked as written by this Banana app, across all dates on connected writable calendars. Original appointments stay. Copying remains off.")
                .font(.footnote).foregroundStyle(.secondary)
            if calendarWriteBack.cleanupPending {
                Text("Cleanup is pending. Keep accounts connected and retry if a read or deletion fails.")
                    .font(.footnote)
            }
            if calendarWriteBack.cleanupRemovedCount > 0 {
                Text("Removed \(calendarWriteBack.cleanupRemovedCount) Banana copies in the last cleanup attempt.")
                    .font(.footnote)
            }
            if let error = calendarWriteBack.lastError {
                Text(error).font(.footnote).foregroundStyle(DS.Palette.danger)
            }
        }

        if calendarWriteBack.enabled {
            DisclosureGroup {
                WriteBackCalendarPicker()
            } label: {
                Text("Calendars receiving busy blocks")
            }

            Button {
                confirmPurge = true
            } label: {
                Text("Rebuild busy blocks")
            }
            .accessibilityIdentifier("settings.rebuildBusyBlocks")
            .disabled(!calendarWriteBack.adoptionPermitsWriting)
            .confirmationDialog("Rebuild busy blocks?", isPresented: $confirmPurge,
                                titleVisibility: .visible) {
                Button("Remove and rewrite", role: .destructive) {
                    Task {
                        purgedCount = await calendarWriteBack.purgeMarkedBlocks()
                        showPurgeResult = true
                        occurrences.requestRecompute(reason: "busy blocks rebuilt")
                    }
                }
            } message: {
                Text("Removes every busy block Banana has written, on every calendar, then writes them again from your current schedule. For a moment that time is bookable.")
            }
            .alert("Busy blocks rebuilt", isPresented: $showPurgeResult) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(purgedCount == 0
                     ? "No Banana busy blocks were found to remove. Your calendars will be rewritten from your current schedule."
                     : "Removed \(purgedCount) block\(purgedCount == 1 ? "" : "s"). They will be written again from your current schedule.")
            }

            Toggle(isOn: $smart.settings.reserveTaskTime) {
                Text("Reserve time for tasks")
            }
            if !smart.settings.reserveTaskTime {
                Text("Tasks make no busy blocks.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Status") {
                HStack(spacing: DS.Space.xs + 2) {
                    StatusDot(status: .ok)
                    Text("Active")
                }
            }
        }
    }

    @ViewBuilder private var permissionsSection: some View {
        Section {
            permissionRow(
                title: "Google", icon: .google,
                granted: smart.calendarAuthorized,
                detail: GoogleScopes.serviceNames.formatted(.list(type: .and)),
                accountAction: "Sign in with Google"
            ) { await smart.requestCalendarAccess() }

            permissionRow(
                title: "Reminders", icon: .symbol("checklist", .blue),
                granted: occurrences.remindersAuthorized,
                detail: "Your tasks on the timeline",
                settings: .reminders
            ) { await occurrences.requestRemindersAccess() }

            #if BANANA_MODULE_WORKOUTS
            if DeviceRole.current.isHub {
            permissionRow(
                title: "Health", icon: .symbol("heart.fill", .pink),
                granted: health.setupState == .done,
                detail: "Workouts, sleep and recovery",
                asked: health.setupState == .asked
            ) { await health.connect() }
            }
            #endif

            permissionRow(
                title: "Location", icon: .symbol("location.fill", .blue),
                granted: onboarding.locationGranted,
                detail: "Local weather and travel times",
                blocked: onboarding.locationDenied,
                settings: .location
            ) { onboarding.requestLocation() }

            permissionRow(
                title: "Notifications", icon: .symbol("bell.badge.fill", .red),
                granted: onboarding.notificationsGranted,
                detail: "Leave-by nudges and routine cues",
                blocked: onboarding.notificationsDenied,
                settings: .notifications
            ) { _ = await onboarding.requestNotifications() }

            #if BANANA_MODULE_PODCASTS
            permissionRow(
                title: "Apple Music", icon: .symbol("music.note", .pink),
                granted: music.isAuthorized,
                detail: "Start a routine with your own music",
                settings: .music
            ) { await music.requestAuthorization() }
            #endif

            #if os(iOS)
            if DeviceRole.current.isHub {
            permissionRow(
                title: "Alarms", icon: .symbol("alarm.waves.left.and.right.fill", .orange),
                granted: alarms.isAuthorized,
                detail: "Wake cues that ring through Silent Mode"
            ) { await alarms.requestAuthorization() }
            }
            #endif
        } header: {
            if !DeviceRole.current.isHub { Text("This \(DeviceRole.current.name)") }
        }
        .task { await onboarding.refresh() }
        if !DeviceRole.current.isHub { phoneStatusSection }
    }

    private var phoneStatus: PhoneStatusText { PhoneStatusText(status: hubStatus.status) }

    @ViewBuilder private var phoneStatusSection: some View {
        let text = phoneStatus
        Section {
            LabeledContent("Apple Health", value: text.healthLine)
            LabeledContent("Alarms", value: text.alarmsLine)
            LabeledContent("Notifications", value: text.notificationsLine)
            LabeledContent("Apple Watch", value: text.watchLine)
        } header: {
            Text("Your iPhone")
        } footer: {
            Text("Change them on your iPhone.")
        }
    }

    private enum PermissionIcon {
        case google
        case symbol(String, Color)
    }

    @ViewBuilder
    private func permissionRow(
        title: String,
        icon: PermissionIcon,
        granted: Bool,
        detail: String,
        accountAction: String? = nil,
        blocked: Bool = false,
        settings: SystemSettingsLink = .app,
        asked: Bool = false,
        connect: @escaping () async -> Void
    ) -> some View {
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
                case let .symbol(name, tint):
                    IconTile(systemImage: name, tint: tint)
                        .accessibilityHidden(true)
                }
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
                    Text(accountAction == nil ? "Allowed" : "Connected").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accountAction == nil ? "\(title) allowed" : "\(title) connected")
            } else if let accountAction {
                Button(accountAction) { Task { await connect() } }
                    .buttonStyle(.secondary)
            } else if asked {
                Button("Open Health") {
                    if let url = URL(string: "x-apple-health://") { openURL(url) }
                }
                .buttonStyle(.secondary)
            } else if blocked || askedWithoutAnswer.contains(title) {
                Button("Open Settings") {
                    #if os(macOS)
                    if settings != .app { MacPermissionGuide.shared.show(onboarding: onboarding, selected: settings) }
                    else { openURL(settings.url) }
                    #else
                    openURL(settings.url)
                    #endif
                }
                    .buttonStyle(.secondary)
            } else {
                Button("Connect") {
                    Task {
                        await connect()
                        await onboarding.refresh()
                        try? await Task.sleep(for: .milliseconds(600))
                        await onboarding.refresh()
                        if !permissionGranted(title) {
                            askedWithoutAnswer.insert(title)
                            ToastCenter.shared.notify("\(title) didn\u{2019}t turn on \u{2014} use Open Settings to allow it")
                        }
                    }
                }
                .buttonStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var bananaAccountSection: some View {
        if BananaService.isAvailable, bananaAccount.isSignedIn {
            Section {
                LabeledContent("Calendar changes", value: bananaAccount.updatesAreInstant ? "Instant" : "Every 2 minutes")
                    .accessibilityIdentifier("settings.bananaAccount.updates")
                if SpaceSyncFlag.isOn { MigrationProgressLine() }
                if SpaceSyncFlag.isOn, spaceQuestions.engineRunning, SpaceSyncQuestions.appliesToBuild() {
                    Toggle("Sync Health", isOn: Binding(get: { spaceQuestions.consentShown },
                                                        set: { spaceQuestions.setConsent($0) }))
                        .disabled(spaceQuestions.sending)
                        .accessibilityIdentifier("settings.bananaAccount.healthSync")
                } else if SpaceSyncFlag.isOn, spaceQuestions.declinedChange != nil {
                    Button("Sync this device") { spaceQuestions.askAgain() }
                        .accessibilityIdentifier("settings.bananaAccount.syncDevice")
                }
                Button("Sign out") { confirmingSignOut = true }
                    .disabled(bananaAccount.working)
                    .accessibilityIdentifier("settings.bananaAccount.signOut")
                    .confirmationDialog("Sign out of Banana?", isPresented: $confirmingSignOut,
                                        titleVisibility: .visible) {
                        Button("Sign out, on every device", role: .destructive) {
                            Task { await bananaAccount.signOut() }
                        }
                    }
                Button("Delete account", role: .destructive) { confirmingAccountDelete = true }
                    .disabled(bananaAccount.working)
                    .accessibilityIdentifier("settings.bananaAccount.delete")
                if let error = bananaAccount.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Banana account")
            }
            .confirmationDialog("Delete your Banana account?", isPresented: $confirmingAccountDelete,
                                titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task { _ = await bananaAccount.deleteAccount() }
                }
            } message: {
                Text("Confirm by signing in with Google.")
            }
            .task { await bananaAccount.refresh() }
        } else if needsBananaSignIn, let email = googleCalendar.accounts.first?.email {
            Section {
                HStack(spacing: DS.Space.m) {
                    StatusDot(status: .attention)
                    Text("Signed out")
                    Spacer(minLength: DS.Space.s)
                    Button("Sign in") { reconnect(email) }
                        .buttonStyle(.secondary)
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
                Text("Banana account")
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

    private func permissionGranted(_ title: String) -> Bool {
        switch title {
        case "Notifications": onboarding.notificationsGranted
        case "Location": onboarding.locationGranted
        case "Reminders": occurrences.remindersAuthorized
        #if BANANA_MODULE_PODCASTS
        case "Apple Music": music.isAuthorized
        #endif
        default: true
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
        Section("Reply drafts") {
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
        self.readableColumn().formControls()
        #endif
    }
}
