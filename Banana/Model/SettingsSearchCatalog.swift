import Foundation

enum SettingsPage: String, CaseIterable, Hashable, Sendable {
    case accounts, modules, calendar, booking, travel, wake, podcasts, workouts, food, mail, appIcon, watch, permissions, desktopLink, about

    var module: AppModule? {
        switch self {
        case .podcasts: .podcasts
        case .workouts: .workouts
        case .food: .food
        case .mail: .email
        default: nil
        }
    }

    func isCarried(by modules: Set<AppModule>) -> Bool {
        switch self {
        case .watch: modules.contains(AppModule.owner(of: .watchSettings))
        default: module.map(modules.contains) ?? true
        }
    }

    func title(isMac: Bool) -> String {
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
        case .mail: "Mail"
        case .appIcon: isMac ? "Dock icon" : "App icon"
        case .watch: "Apple Watch"
        case .permissions: "Permissions"
        case .desktopLink: "Desktop Link"
        case .about: "About"
        }
    }

    var title: String {
        title(isMac: SettingsSearchCatalog.BuildFlags.current.isMac)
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
        case .mail: "envelope.fill"
        case .appIcon: "app"
        case .watch: "applewatch"
        case .permissions: "hand.raised.fill"
        case .desktopLink: "desktopcomputer"
        case .about: "info.circle.fill"
        }
    }
}

struct SettingsSearchEntry: Identifiable, Equatable, Sendable {
    let title: String
    let page: SettingsPage
    let keywords: [String]
    var requiresWhatsApp = false

    var id: String { "\(page.rawValue):\(title)" }

    static func normalizedTokens(_ text: String) -> [String] {
        text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    func matches(_ query: String, isMac: Bool = SettingsSearchCatalog.BuildFlags.current.isMac) -> Bool {
        let queryTokens = Self.normalizedTokens(query)
        guard !queryTokens.isEmpty else { return false }
        let fields = ([title, page.title(isMac: isMac)] + keywords).map {
            $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        return queryTokens.allSatisfy { token in
            fields.contains { $0.contains(token) }
        }
    }
}

enum SettingsSearchCatalog {
    struct BuildFlags: Equatable, Sendable {
        var isMac: Bool
        var isDirectMac: Bool
        var hasAI: Bool
        var hasTripLearning: Bool
        var hasVoice: Bool
        var hasDesktopLink: Bool
        var hasMail: Bool
        var hasWhatsApp: Bool

        static var current: BuildFlags {
            BuildFlags(
                isMac: {
                    #if os(macOS)
                    true
                    #else
                    false
                    #endif
                }(),
                isDirectMac: {
                    #if os(macOS) && BANANA_DIRECT
                    true
                    #else
                    false
                    #endif
                }(),
                hasAI: {
                    #if BANANA_AI
                    true
                    #else
                    false
                    #endif
                }(),
                hasTripLearning: {
                    #if BANANA_FEATURE_TRIP_LEARNING
                    true
                    #else
                    false
                    #endif
                }(),
                hasVoice: {
                    #if BANANA_FEATURE_VOICE
                    true
                    #else
                    false
                    #endif
                }(),
                hasDesktopLink: {
                    #if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
                    true
                    #else
                    false
                    #endif
                }(),
                hasMail: {
                    #if !BANANA_PUBLIC
                    true
                    #else
                    false
                    #endif
                }(),
                hasWhatsApp: {
                    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                    true
                    #else
                    false
                    #endif
                }()
            )
        }
    }

    struct Context: Equatable, Sendable {
        var build: BuildFlags = .current
        var shownPages: Set<SettingsPage>
        var whatsAppAvailable: Bool = false
        var canShareUsage: Bool = true
        var isBananaAccountSignedIn: Bool = false
        var canSyncHealth: Bool = false
        var canSyncDevice: Bool = false
        var speakerLabellingAvailable: Bool = true
    }

    static func entries(for context: Context) -> [SettingsSearchEntry] {
        var list: [SettingsSearchEntry] = []

        if context.build.hasVoice {
            list.append(.init(title: "Offline dictation", page: .permissions, keywords: ["voice", "microphone", "speech", "dictation", "shortcut", "vocabulary"]))
        }

        if context.build.hasTripLearning {
            list.append(.init(title: "Learn from my trips", page: .travel, keywords: ["learn", "visits", "motion", "real times", "pace"]))
        }

        if context.build.hasDesktopLink {
            list.append(.init(title: "Desktop Link", page: .desktopLink, keywords: ["assistant", "mac", "model", "pair", "QR", "Tailscale"]))
            if context.build.isMac {
                list.append(.init(title: "Local model", page: .desktopLink, keywords: ["local", "model", "AI", "download", "Gemma", "Nemotron", "Qwen", "assistant"]))
            }
        }

        if context.build.hasMail {
            list.append(.init(title: "Mail notifications", page: .mail, keywords: ["mail", "email", "notifications", "alerts", "banners", "push"]))
            if context.build.isMac && context.build.hasAI {
                list.append(.init(title: "Prepare reply drafts overnight", page: .mail, keywords: ["mail", "email", "draft", "drafts", "reply", "overnight", "ai", "automatic"]))
            }
        }

        if context.build.hasWhatsApp {
            list.append(.init(title: "WhatsApp", page: .mail, keywords: ["whatsapp", "messages", "chat", "link", "connect", "qr"], requiresWhatsApp: true))
        }

        list.append(contentsOf: [
            .init(title: SettingsPage.appIcon.title(isMac: context.build.isMac), page: .appIcon, keywords: ["app icon", "logo", "appearance", "eyes", "gaze", "dock"]),
            .init(title: "Modules", page: .modules, keywords: ["modules", "features", "tabs", "hide", "show", "turn off", "food", "workouts", "podcasts", "notes"]),
            .init(title: "Record where I listen", page: .podcasts, keywords: ["location", "gps", "route", "privacy"]),
            .init(title: "Skip ads automatically", page: .podcasts, keywords: ["ads", "advert", "sponsor", "promo", "intro", "skip"]),
            .init(title: "Local fallback", page: .podcasts, keywords: ["transcript engine", "transcription", "parakeet", "speech", "on-device"]),
        ])

        if context.speakerLabellingAvailable {
            list.append(.init(title: "Label who\u{2019}s speaking", page: .podcasts, keywords: ["who's speaking", "speaker", "speakers", "diarization", "transcript", "labeling", "labelling"]))
        }

        list.append(contentsOf: [
            .init(title: "Auto-sleep at night", page: .podcasts, keywords: ["bedtime", "fade", "sleep timer"]),
            .init(title: "Units", page: .workouts, keywords: ["metric", "imperial", "miles", "kilometers", "distance"]),
            .init(title: "Pool length", page: .workouts, keywords: ["swim", "yards", "meters", "laps", "pool"]),
            .init(title: "Workout cleanup", page: .workouts, keywords: ["duplicates", "duplicate", "health", "swim", "25 yards"]),
            .init(title: "Apple Health", page: .workouts, keywords: ["workouts", "fitness", "import", "health"]),
            .init(title: "Find meal photos automatically", page: .food, keywords: ["photos", "meals", "library", "nutrition", "food"]),
            .init(title: "Ask about new meal photos", page: .food, keywords: ["photos", "meals", "notifications", "alerts", "ask", "food"]),
            .init(title: "Booking link", page: .booking, keywords: ["booking", "book", "link", "calendly", "schedule", "handle", "share"]),
            .init(title: "Booking types", page: .booking, keywords: ["meeting", "length", "hours", "zoom", "meet", "phone", "in person", "notice", "buffer"]),
            .init(title: "Directions app", page: .calendar, keywords: ["maps", "google maps", "apple maps", "navigation"]),
            .init(title: "Event reminders", page: .calendar, keywords: ["notifications", "alerts", "starting soon"]),
            .init(title: "Google Calendar", page: .accounts, keywords: ["connect", "oauth", "gmail", "account", "sign in", "reconnect"]),
            .init(title: "Calendar visibility", page: .accounts, keywords: ["toggle", "enable", "disable", "exclude", "shared", "wife", "husband", "notifications", "mute", "notify"]),
            .init(title: "All-day events", page: .accounts, keywords: ["all day", "all-day", "calendar", "events", "busy", "coverage"]),
            .init(title: "Calendar colors", page: .accounts, keywords: ["color", "colors", "colour", "colours", "palette", "tint", "calendar"]),
            .init(title: "Banana account", page: .accounts, keywords: ["account", "delete account", "instant updates", "push", "sync"]),
        ])

        if context.canSyncHealth {
            list.append(.init(title: "Sync Health", page: .accounts, keywords: ["health", "sync", "apple health", "consent", "account", "banana"]))
        }

        if context.canSyncDevice {
            list.append(.init(title: "Sync this device", page: .accounts, keywords: ["sync", "device", "space", "account", "banana"]))
        }

        if context.isBananaAccountSignedIn {
            list.append(.init(title: "Sign out", page: .accounts, keywords: ["sign out", "logout", "log out", "account", "banana"]))
        }

        list.append(contentsOf: [
            .init(title: "Calendar diagnostics", page: .accounts, keywords: ["accounts", "google", "excluded", "permission", "troubleshoot", "calendars"]),
            .init(title: "Task details calendar", page: .calendar, keywords: ["task titles", "private", "write-back"]),
            .init(title: "Busy blocks", page: .calendar, keywords: ["busy", "write-back", "blocks", "availability", "free"]),
            .init(title: "Calendars receiving busy blocks", page: .calendar, keywords: ["shared calendar", "family", "spam", "exclude", "busy blocks"]),
            .init(title: "Reserve time for tasks", page: .calendar, keywords: ["reminders", "tasks", "blockers", "reserve", "busy"]),
            .init(title: "Week starts on", page: .calendar, keywords: ["week start", "monday", "sunday", "saturday", "first day"]),
        ])

        if context.build.isMac {
            list.append(contentsOf: [
                .init(title: "Show morning briefing on Mac", page: .calendar, keywords: ["morning briefing", "mac", "wake", "recap"]),
                .init(title: "Next meeting in the menu bar", page: .calendar, keywords: ["menu bar", "menubar", "mac", "next meeting", "join", "shortcut"]),
                .init(title: "Second time zone while traveling", page: .calendar, keywords: ["travel", "traveling", "travelling", "time zone", "timezone", "home time zone", "trip", "clock"]),
            ])
        }

        list.append(contentsOf: [
            .init(title: "Plan my wake and bedtime", page: .wake, keywords: ["wake", "alarm", "bedtime", "sleep", "morning", "smart schedule"]),
            .init(title: "Block travel time", page: .travel, keywords: ["travel", "commute", "busy", "calendar"]),
            .init(title: "Usually by", page: .travel, keywords: ["transit", "drive", "walk", "mode", "subway", "car"]),
            .init(title: "Walk short trips", page: .travel, keywords: ["walk", "walking", "distance", "nearby"]),
            .init(title: "Places", page: .travel, keywords: ["gym", "place", "where", "location", "address", "chelsea"]),
            .init(title: "Home", page: .travel, keywords: ["home", "address", "location", "commute"]),
            .init(title: "Watch audio quality", page: .watch, keywords: ["watch", "bitrate", "sync", "quality", "re-sync"]),
            .init(title: "Permissions", page: .permissions, keywords: ["location", "notifications", "reminders", "health", "music", "alarms", "allow"]),
            .init(title: "Versions", page: .about, keywords: ["version", "build", "watch build"]),
        ])

        if context.build.isMac && context.build.isDirectMac {
            list.append(.init(title: "Updates", page: .about, keywords: ["update", "updates", "automatic", "download", "install", "check for updates", "sparkle"]))
        }

        if context.canShareUsage {
            list.append(.init(title: "Share usage", page: .about, keywords: ["telemetry", "analytics", "diagnostics", "usage", "privacy", "data"]))
        }

        list.append(contentsOf: [
            .init(title: "Privacy Policy", page: .about, keywords: ["privacy", "policy", "data", "legal"]),
            .init(title: "Terms", page: .about, keywords: ["terms", "service", "legal", "tos", "agreement"]),
            .init(title: "Diagnostics", page: .about, keywords: ["playback log", "diagnostics", "debug", "stall", "log"]),
            .init(title: "Credits", page: .about, keywords: ["licenses", "licences", "attribution", "open source"]),
        ])

        return list.filter {
            context.shownPages.contains($0.page) && (!$0.requiresWhatsApp || context.whatsAppAvailable)
        }
    }

    static func results(for query: String, in context: Context) -> [SettingsSearchEntry] {
        entries(for: context).filter { $0.matches(query, isMac: context.build.isMac) }
    }
}
