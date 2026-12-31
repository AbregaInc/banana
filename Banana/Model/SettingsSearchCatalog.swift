import Foundation

enum SettingsPage: String, CaseIterable, Hashable, Sendable {
    case accounts, ai, modules, calendar, booking, travel, wake, podcasts, workouts, food, mail, appIcon, watch, dictation, permissions, desktopLink, about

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

    var parent: SettingsPage? {
        switch self {
        case .booking, .travel, .wake: .calendar
        default: nil
        }
    }

    func title(isMac: Bool) -> String {
        switch self {
        case .accounts: "Accounts"
        case .ai: "AI"
        case .modules: "Features"
        case .calendar: "Calendar"
        case .booking: "Booking"
        case .travel: "Travel"
        case .wake: "Wake & Bedtime"
        case .podcasts: "Podcasts"
        case .workouts: "Workouts"
        case .food: "Food"
        case .mail: "Mail"
        case .appIcon: isMac ? "Dock Icon" : "App icon"
        case .watch: "Apple Watch"
        case .dictation: "Dictation"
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
        case .ai: "sparkles"
        case .modules: "square.grid.2x2.fill"
        case .calendar: "calendar"
        case .booking: "link"
        case .travel: "car.fill"
        case .wake: "alarm.fill"
        case .podcasts: "headphones"
        case .workouts: "figure.run"
        case .food: "fork.knife"
        case .mail: "envelope.fill"
        case .appIcon: "dock.rectangle"
        case .watch: "applewatch"
        case .dictation: "waveform"
        case .permissions: "hand.raised.fill"
        case .desktopLink: "desktopcomputer"
        case .about: "info.circle.fill"
        }
    }
}

enum SettingsGroup: String, CaseIterable, Identifiable, Sendable {
    case essentials, activities, devices, general

    var id: Self { self }

    var heading: String? {
        switch self {
        case .essentials, .activities: nil
        case .devices: "Devices"
        case .general: "General"
        }
    }

    var pages: [SettingsPage] {
        switch self {
        case .essentials: [.accounts, .ai, .modules]
        case .activities: [.calendar, .mail, .travel, .booking, .wake, .workouts, .food, .podcasts]
        case .devices: [.desktopLink, .watch]
        case .general: [.appIcon, .dictation, .permissions, .about]
        }
    }

    func pages(in visible: Set<SettingsPage>) -> [SettingsPage] {
        pages.filter(visible.contains)
    }

    func topLevelPages(in visible: Set<SettingsPage>) -> [SettingsPage] {
        pages.filter { visible.contains($0) && $0.parent == nil }
    }
}

struct SettingsSearchResult: Identifiable, Equatable, Sendable {
    let page: SettingsPage
    let matches: [String]
    let anchor: String?
    var id: SettingsPage { page }
    var preview: String {
        let visible = matches.prefix(2).joined(separator: " · ")
        let remaining = matches.count - 2
        return remaining > 0 ? visible + " +\(remaining)" : visible
    }
}

struct SettingsSearchEntry: Identifiable, Equatable, Sendable {
    let title: String
    let page: SettingsPage
    let keywords: [String]
    var anchor: String? = nil

    var id: String { "\(page.rawValue):\(title)" }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    func rank(query: String, tokens: [Substring], pageTitle: String) -> Int? {
        let label = Self.normalized(title)
        if label == query { return 0 }
        if label.hasPrefix(query + " ") { return 1 }
        let words = Self.normalized(keywords.joined(separator: " "))
        let fields = label + " " + words
        if tokens.allSatisfy({ fields.contains($0) }) {
            if (" " + fields + " ").contains(" " + query + " ") { return 2 }
            if label.hasPrefix(query) { return 3 }
            return 4
        }
        return tokens.allSatisfy { fields.contains($0) || pageTitle.contains($0) } ? 5 : nil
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
        var isPhone = false
        var enabledWake = false
        var recoveryAvailable = false
        var hasBothLocations = false
        var moduleNames: [String] = []
        var permissionNames: [String] = []
        var hasUnsentReports = false
        var supportsMeetingCapture = false
        var supportsSystemDictation = false

        func includes(_ page: SettingsPage) -> Bool {
            guard shownPages.contains(page) else { return false }
            switch page {
            case .ai: return build.isMac && build.hasAI
            case .dictation: return build.hasVoice
            case .mail: return build.hasMail
            case .desktopLink: return build.hasDesktopLink
            default: return true
            }
        }
    }

    static func entries(for context: Context) -> [SettingsSearchEntry] {
        var list: [SettingsSearchEntry] = []

        if context.build.hasVoice {
            list.append(.init(title: "Offline dictation", page: .dictation, keywords: ["voice", "speech", "model", "download", "optimize", "optimise", "speech to text"]))
            list.append(.init(title: "Personal vocabulary", page: .dictation, keywords: ["words", "term", "names"], anchor: "voice.vocabulary"))
            list.append(.init(title: "Spoken shortcuts", page: .dictation, keywords: ["expansion", "phrase"], anchor: "voice.shortcuts"))
            list.append(.init(title: "Corrections", page: .dictation, keywords: ["replace", "heard as", "aliases", "alias"], anchor: "voice.corrections"))
            if context.build.isMac {
                list.append(.init(title: "Microphone", page: .dictation, keywords: ["input", "bluetooth", "headset", "mute audio"], anchor: "voice.microphone"))
                if context.supportsSystemDictation {
                    list.append(.init(title: "System-wide dictation", page: .dictation, keywords: ["keyboard shortcut", "accessibility"]))
                }
                if context.supportsMeetingCapture {
                    list.append(.init(title: "Capture meeting audio", page: .dictation, keywords: ["detect meetings", "record"], anchor: "voice.meetings"))
                }
            }
        }

        if context.build.hasTripLearning {
            list.append(.init(title: "Learn from my trips", page: .travel, keywords: ["learn", "visits", "motion", "real times", "pace"], anchor: "travel.learning"))
        }

        if context.build.isMac && context.build.hasAI {
            list.append(.init(title: "Model", page: .ai, keywords: ["local", "model", "AI", "download", "Gemma", "Nemotron", "Qwen", "Claude", "Codex", "Antigravity", "subscription", "reasoning", "effort", "assistant"], anchor: "ai.model"))
        }

        if context.build.hasDesktopLink {
            list.append(.init(title: "Desktop Link", page: .desktopLink, keywords: ["desktop link", "mac", "pair", "QR", "Tailscale", "cloud relay", "share", "connected devices"]))
        }

        if context.build.hasMail {
            list.append(.init(title: "Email accounts", page: .mail, keywords: ["gmail", "connect", "check mail", "add account"]))
            list.append(.init(title: "New mail notifications", page: .mail, keywords: ["mail", "email", "notifications", "alerts", "banners", "push"], anchor: "mail.notifications"))
            if context.build.isMac && context.build.hasAI {
                list.append(.init(title: "Prepare reply drafts overnight", page: .mail, keywords: ["mail", "email", "draft", "drafts", "reply", "overnight", "ai", "automatic"], anchor: "mail.overnight"))
            }
        }

        if context.build.hasWhatsApp && context.whatsAppAvailable {
            list.append(.init(title: "WhatsApp", page: .accounts, keywords: ["messages", "chat", "linked device", "connect", "QR", "encrypted cloud sync"], anchor: "accounts.whatsapp"))
        }

        list.append(contentsOf: [
            .init(title: SettingsPage.appIcon.title(isMac: context.build.isMac), page: .appIcon, keywords: ["app icon", "logo", "appearance", "eyes", "gaze", "dock"]),
            .init(title: "Features", page: .modules, keywords: ["modules", "features", "tabs", "hide", "show", "turn off", "open at login"]),
            .init(title: "Record where I listen", page: .podcasts, keywords: ["location", "gps", "route", "privacy"]),
            .init(title: "Skip ads automatically", page: .podcasts, keywords: ["ads", "advert", "sponsor", "promo", "intro", "skip"]),
            .init(title: "Local fallback", page: .podcasts, keywords: ["transcript engine", "transcription", "parakeet", "speech", "on-device"], anchor: "podcasts.transcripts"),
        ])

        if context.speakerLabellingAvailable {
            list.append(.init(title: "Label who\u{2019}s speaking", page: .podcasts, keywords: ["who's speaking", "speaker", "speakers", "diarization", "transcript", "labeling", "labelling"], anchor: "podcasts.transcripts"))
        }

        list.append(contentsOf: [
            .init(title: "Fade-out after", page: .podcasts, keywords: ["minutes", "sleep timer", "duration"], anchor: "podcasts.sleep"),
            .init(title: "Auto-sleep at night", page: .podcasts, keywords: ["bedtime", "fade", "sleep timer"], anchor: "podcasts.sleep"),
            .init(title: "Distance", page: .workouts, keywords: ["units", "metric", "imperial", "miles", "kilometers", "distance"]),
            .init(title: "Pool length", page: .workouts, keywords: ["swim", "yards", "meters", "laps", "pool"], anchor: "workouts.pool"),
            .init(title: "Apple Health", page: .workouts, keywords: ["workouts", "fitness", "import", "health"], anchor: "workouts.health"),
            .init(title: "Find meal photos automatically", page: .food, keywords: ["photos", "meals", "library", "nutrition", "food", "starting from", "date"]),
            .init(title: "Ask about new meal photos", page: .food, keywords: ["photos", "meals", "notifications", "alerts", "ask", "food"]),
            .init(title: "Booking link", page: .booking, keywords: ["booking", "book", "link", "calendly", "schedule", "handle", "share", "copy"]),
            .init(title: "Booking types", page: .booking, keywords: ["meeting", "length", "hours", "zoom", "meet", "phone", "in person", "notice", "buffer", "gap", "bookable", "book ahead", "places", "time zone"], anchor: "booking.types"),
            .init(title: "Directions app", page: .travel, keywords: ["maps", "google maps", "apple maps", "navigation"], anchor: "travel.directions"),
            .init(title: "Event reminders", page: .calendar, keywords: ["notifications", "alerts", "starting soon"], anchor: "calendar.reminders"),
            .init(title: "Google", page: .accounts, keywords: ["google calendar", "calendar", "connect", "oauth", "gmail", "account", "sign in", "reconnect"]),
            .init(title: "Calendars", page: .calendar, keywords: ["visibility", "accounts", "toggle", "enable", "disable", "exclude", "shared", "private busy", "blocks my time", "notifications", "mute", "notify"], anchor: "calendar.visibility"),
            .init(title: "All-day events", page: .calendar, keywords: ["accounts", "all day", "all-day", "calendar", "events", "busy", "coverage"], anchor: "calendar.allDay"),
            .init(title: "Calendar colors", page: .calendar, keywords: ["accounts", "color", "colors", "colour", "colours", "palette", "tint", "calendar"], anchor: "calendar.colors"),
            .init(title: "Banana account", page: .accounts, keywords: ["account", "sign in", "instant updates", "push", "sync"], anchor: "accounts.banana"),
        ])

        if context.isPhone && !context.build.isMac {
            list.append(.init(title: "Workout cleanup", page: .workouts, keywords: ["duplicates", "health", "swim", "25 yards"], anchor: "workouts.health"))
            list.append(.init(title: "Send downloads to Apple Watch", page: .watch, keywords: ["transfer", "audio", "episodes"], anchor: "watch.transfer"))
        } else {
            list.append(.init(title: "Request transfer from iPhone", page: .watch, keywords: ["send downloads", "apple watch", "sync", "audio", "episodes"], anchor: "watch.transfer"))
        }
        if context.hasUnsentReports {
            list.append(.init(title: "Unsent Reports", page: .about, keywords: ["retry", "problem", "feedback"], anchor: "about.diagnostics"))
        }
        if context.canSyncHealth {
            list.append(.init(title: "Sync Health", page: .accounts, keywords: ["health", "sync", "apple health", "consent", "account", "banana"], anchor: "accounts.banana"))
        }

        if context.canSyncDevice {
            list.append(.init(title: "Sync this device", page: .accounts, keywords: ["sync", "device", "space", "account", "banana"], anchor: "accounts.banana"))
        }

        if context.isBananaAccountSignedIn {
            list.append(.init(title: "Delete account", page: .accounts, keywords: ["remove account", "close account"], anchor: "accounts.banana"))
            list.append(.init(title: "Sign out", page: .accounts, keywords: ["sign out", "logout", "log out", "account", "banana"], anchor: "accounts.banana"))
        }

        list.append(contentsOf: [
            .init(title: "Calendar Diagnostics", page: .about, keywords: ["accounts", "google", "excluded", "permission", "troubleshoot", "calendars", "calendar diagnostics"], anchor: "about.diagnostics"),
            .init(title: "Task details calendar", page: .calendar, keywords: ["task titles", "private", "write-back"], anchor: "calendar.busy"),
            .init(title: "Busy blocks", page: .calendar, keywords: ["busy", "write-back", "blocks", "availability", "free"], anchor: "calendar.busy"),
            .init(title: "Calendars receiving busy blocks", page: .calendar, keywords: ["shared calendar", "family", "spam", "exclude", "busy blocks"], anchor: "calendar.busy"),
            .init(title: "Reserve time for tasks", page: .calendar, keywords: ["reminders", "tasks", "blockers", "reserve", "busy"], anchor: "calendar.busy"),
            .init(title: "Week starts on", page: .calendar, keywords: ["week start", "monday", "sunday", "saturday", "first day"], anchor: "calendar.week"),
        ])

        if context.build.isMac {
            list.append(contentsOf: [
                .init(title: "Show morning briefing on Mac", page: .calendar, keywords: ["morning briefing", "mac", "wake", "recap"], anchor: "calendar.briefing"),
                .init(title: "Next meeting in the menu bar", page: .calendar, keywords: ["menu bar", "menubar", "mac", "next meeting", "join", "shortcut"], anchor: "calendar.menu"),
                .init(title: "Second time zone while traveling", page: .calendar, keywords: ["travel", "traveling", "travelling", "time zone", "timezone", "home time zone", "trip", "clock"], anchor: "calendar.zone"),
            ])
        }

        if context.hasBothLocations {
            list.append(.init(title: "Default starting point", page: .travel, keywords: ["origin", "leave from", "start", "home", "work"], anchor: "travel.start"))
        }
        let wakeControls: [(String, [String], String)] = [
            ("Sleep target", ["hours", "fall asleep", "wake before meeting", "prep"], "sleep"),
            ("Adapt to sleep & recovery", ["rest", "adaptive"], "recovery"),
            ("Account for travel time", ["leave-by alerts", "leave by", "meeting"], "travel"),
            ("Commute nudges", ["travel", "heads-up", "commute alerts", "buffer"], "commute"),
            ("Wake window", ["earliest", "default wake", "no meetings"], "window"),
            ("Days without meetings", ["off days", "sleep in", "weekend", "no alarm", "later"], "daysOff"),
            ("Bedtime reminder", ["wind down", "wind-down nudge"], "bedtime")
        ]
        for (title, keywords, anchor) in wakeControls {
            if anchor == "recovery" && !context.recoveryAvailable { continue }
            list.append(.init(title: title, page: .wake, keywords: keywords, anchor: context.enabledWake ? "wake." + anchor : "wake.enabled"))
        }
        list.append(contentsOf: [
            .init(title: "Plan my wake and bedtime", page: .wake, keywords: ["wake", "alarm", "bedtime", "sleep", "morning", "smart schedule"]),
            .init(title: "Block travel time", page: .travel, keywords: ["travel", "commute", "busy", "calendar"], anchor: "travel.block"),
            .init(title: "Usually by", page: .travel, keywords: ["transit", "drive", "walk", "mode", "subway", "car"], anchor: "travel.mode"),
            .init(title: "Walk short trips", page: .travel, keywords: ["walk", "walking", "distance", "nearby"], anchor: "travel.walk"),
            .init(title: "Saved places", page: .travel, keywords: ["remembered", "place", "location", "address"], anchor: "travel.places"),
            .init(title: "Work", page: .travel, keywords: ["office", "work address", "workplace", "location", "commute"], anchor: "travel.work"),
            .init(title: "Home", page: .travel, keywords: ["home", "address", "location", "commute"], anchor: "travel.home"),
            .init(title: "Audio quality", page: .watch, keywords: ["watch", "bitrate", "sync", "quality", "re-sync"]),
            .init(title: "Permissions", page: .permissions, keywords: ["allow", "access", "privacy"]),
            .init(title: "Versions", page: .about, keywords: ["version", "build", "watch build"]),
        ])

        if context.build.isMac && context.build.isDirectMac {
            list.append(.init(title: "Updates", page: .about, keywords: ["update", "updates", "automatic", "download", "install", "check for updates", "sparkle"], anchor: "about.updates"))
        }

        if context.canShareUsage {
            list.append(.init(title: "Share usage", page: .about, keywords: ["telemetry", "analytics", "diagnostics", "usage", "privacy", "data"], anchor: "about.privacy"))
        }

        list.append(contentsOf: [
            .init(title: "Privacy Policy", page: .about, keywords: ["privacy", "policy", "data", "legal"], anchor: "about.privacy"),
            .init(title: "Terms", page: .about, keywords: ["terms", "service", "legal", "tos", "agreement"], anchor: "about.privacy"),
            .init(title: "Diagnostics", page: .about, keywords: ["playback log", "diagnostics", "debug", "stall", "log"], anchor: "about.diagnostics"),
            .init(title: "Credits", page: .about, keywords: ["licenses", "licences", "attribution", "open source"], anchor: "about.credits"),
        ])

        for name in context.moduleNames {
            list.append(.init(title: name, page: .modules, keywords: ["show", "hide", "turn off"], anchor: "module." + name))
        }
        for name in context.permissionNames {
            list.append(.init(title: name, page: .permissions, keywords: ["allow", "access"], anchor: "permission." + name))
        }
        return list.filter { context.includes($0.page) }
    }

    static func results(for query: String, in context: Context) -> [SettingsSearchEntry] {
        let normalized = SettingsSearchEntry.normalized(query)
        let tokens = normalized.split(separator: " ")
        guard !tokens.isEmpty else { return [] }
        let pageTitles = Dictionary(uniqueKeysWithValues: context.shownPages.map {
            ($0, SettingsSearchEntry.normalized($0.title(isMac: context.build.isMac)))
        })
        let hits = entries(for: context).compactMap { entry -> (SettingsSearchEntry, Int)? in
            guard let title = pageTitles[entry.page],
                  let rank = entry.rank(query: normalized, tokens: tokens, pageTitle: title) else { return nil }
            return (entry, rank)
        }
        return hits.sorted { $0.1 < $1.1 }.map(\.0)
    }

    static func destinations(for query: String, in context: Context) -> [SettingsSearchResult] {
        let normalized = SettingsSearchEntry.normalized(query)
        guard !normalized.isEmpty else { return [] }
        let hits = results(for: query, in: context)
        let groups = Dictionary(grouping: hits, by: \.page)
        var ordered: [SettingsPage] = []
        for page in SettingsGroup.allCases.flatMap(\.pages) where context.includes(page) {
            let name = SettingsSearchEntry.normalized(page.title(isMac: context.build.isMac))
            if name == normalized { ordered.append(page) }
        }
        for hit in hits where !ordered.contains(hit.page) { ordered.append(hit.page) }
        return ordered.map { page in
            let name = page.title(isMac: context.build.isMac)
            let isPage = SettingsSearchEntry.normalized(name).contains(normalized)
            let items = groups[page] ?? []
            let labels = isPage ? [] : items.map(\.title).filter { $0 != name }
            return SettingsSearchResult(page: page, matches: labels, anchor: isPage ? nil : items.first?.anchor)
        }
    }
}
