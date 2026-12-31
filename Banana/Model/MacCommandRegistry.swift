import Foundation

struct MacCommandSurface: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let commandMenu = Self(rawValue: 1 << 0)
    static let shortcutsSheet = Self(rawValue: 1 << 1)
    static let menuBar = Self(rawValue: 1 << 2)
}

enum MacCommandMenuGroup: String, CaseIterable, Equatable, Hashable, Sendable {
    case goTo = "Go to"
    case create = "Create"
    case events = "Events"
    case view = "View"
    case open = "Open"
    case banana = "Banana"
}

enum MacShortcutsGroup: String, CaseIterable, Equatable, Hashable, Sendable {
    case anywhere = "Anywhere"
    case navigation = "Navigation"
    case view = "View"
    case go = "Go"
    case calendar = "Calendar"
    case events = "Events"
}

enum MacCommandAction: Equatable, Hashable, Sendable {
    case calendar(MacCalendarAction)
    case openSection(AppSection)
    case openSettings
    case focusSearch
    case toggleChat
    case toggleSidebar
    case copyBookingLink
    case showMorningBriefing
    case showCommandMenu
    case showShortcuts
    case reportProblem
    case newItem
    case mailBack
    case undoToast
}

struct MacCommandContext: Equatable, Sendable {
    var section: AppSection
    var modules: ModuleChoice
    var showsAssistant: Bool
    var hasOpenInspector: Bool
    var canShareBookingLink: Bool
    var aiAvailable: Bool
    var mailAvailable: Bool
    var whatsAppEligible: Bool

    init(
        section: AppSection = .plan,
        modules: ModuleChoice = .everything,
        showsAssistant: Bool = false,
        hasOpenInspector: Bool = false,
        canShareBookingLink: Bool = false,
        aiAvailable: Bool = Self.defaultAIAvailable,
        mailAvailable: Bool = Self.defaultMailAvailable,
        whatsAppEligible: Bool = false
    ) {
        self.section = section
        self.modules = modules
        self.showsAssistant = showsAssistant
        self.hasOpenInspector = hasOpenInspector
        self.canShareBookingLink = canShareBookingLink
        self.aiAvailable = aiAvailable
        self.mailAvailable = mailAvailable
        self.whatsAppEligible = whatsAppEligible
    }

    static var defaultAIAvailable: Bool {
        #if BANANA_AI
        true
        #else
        false
        #endif
    }

    static var defaultMailAvailable: Bool {
        #if BANANA_UNRELEASED
        true
        #else
        false
        #endif
    }
}

struct MacCommandDescriptor: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
    let menuBarTitle: String
    let symbol: String
    let menuShortcut: MacShortcut?
    let commandMenuShortcut: String?
    let shortcutsDisplay: String?
    let menuGroup: MacCommandMenuGroup?
    let shortcutsGroup: MacShortcutsGroup?
    let surfaces: MacCommandSurface
    let action: MacCommandAction
    let isEnabledInMenuBar: Bool

    init(
        id: String,
        title: String,
        menuBarTitle: String? = nil,
        symbol: String,
        menuShortcut: MacShortcut? = nil,
        commandMenuShortcut: String? = nil,
        shortcutsDisplay: String? = nil,
        menuGroup: MacCommandMenuGroup? = nil,
        shortcutsGroup: MacShortcutsGroup? = nil,
        surfaces: MacCommandSurface,
        action: MacCommandAction,
        isEnabledInMenuBar: Bool = true
    ) {
        self.id = id
        self.title = title
        self.menuBarTitle = menuBarTitle ?? title
        self.symbol = symbol
        self.menuShortcut = menuShortcut
        self.commandMenuShortcut = commandMenuShortcut ?? menuShortcut?.display
        self.shortcutsDisplay = shortcutsDisplay ?? menuShortcut?.display ?? commandMenuShortcut
        self.menuGroup = menuGroup
        self.shortcutsGroup = shortcutsGroup
        self.surfaces = surfaces
        self.action = action
        self.isEnabledInMenuBar = isEnabledInMenuBar
    }
}

struct MacShortcutsGroupSection: Identifiable, Equatable, Sendable {
    let group: MacShortcutsGroup
    let entries: [MacCommandDescriptor]

    var id: MacShortcutsGroup { group }
}

enum MacCommandRegistry {
    static func newItemTitle(section: AppSection, whatsAppEligible: Bool) -> String {
        if section != .mail { return "New Event" }
        return whatsAppEligible ? "New Email" : "New Message"
    }

    static func searchTitle(aiAvailable: Bool) -> String {
        aiAvailable ? "Search or Ask" : "Search"
    }

    static func chatTitle(showsAssistant: Bool) -> String {
        showsAssistant ? "Hide Chat" : "Show Chat"
    }

    static let viewMenuCommands: [MacCommandDescriptor] = [
        MacCommandDescriptor(
            id: "menu-view-day",
            title: "Day",
            symbol: "rectangle",
            menuShortcut: MacShortcut(key: .character("1"), modifiers: [.command, .option]),
            shortcutsGroup: .view,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.dayView)
        ),
        MacCommandDescriptor(
            id: "menu-view-3-days",
            title: "3 Days",
            symbol: "calendar.day.timeline.left",
            menuShortcut: MacShortcut(key: .character("3"), modifiers: [.command, .option]),
            shortcutsGroup: .view,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.span(3))
        ),
        MacCommandDescriptor(
            id: "menu-view-5-days",
            title: "5 Days",
            symbol: "calendar.day.timeline.left",
            menuShortcut: MacShortcut(key: .character("5"), modifiers: [.command, .option]),
            shortcutsGroup: .view,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.span(5))
        ),
        MacCommandDescriptor(
            id: "menu-view-week",
            title: "Week",
            symbol: "rectangle.split.3x1",
            menuShortcut: MacShortcut(key: .character("7"), modifiers: [.command, .option]),
            shortcutsGroup: .view,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.weekView)
        ),
    ]

    static let goMenuCommands: [MacCommandDescriptor] = [
        MacCommandDescriptor(
            id: "menu-go-previous",
            title: "Previous",
            symbol: "chevron.left",
            menuShortcut: MacShortcut(key: .leftArrow, modifiers: [.command, .option]),
            shortcutsGroup: .go,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.previousPeriod)
        ),
        MacCommandDescriptor(
            id: "menu-go-next",
            title: "Next",
            symbol: "chevron.right",
            menuShortcut: MacShortcut(key: .rightArrow, modifiers: [.command, .option]),
            shortcutsGroup: .go,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.nextPeriod)
        ),
        MacCommandDescriptor(
            id: "menu-go-today",
            title: "Today",
            symbol: "calendar",
            menuShortcut: MacShortcut(key: .character("t"), modifiers: .command),
            shortcutsGroup: .go,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.today)
        ),
        MacCommandDescriptor(
            id: "menu-go-date",
            title: "Jump to Date\u{2026}",
            symbol: "calendar.badge.clock",
            menuShortcut: MacShortcut(key: .character("g"), modifiers: [.command, .shift]),
            shortcutsGroup: .go,
            surfaces: [.menuBar, .shortcutsSheet],
            action: .calendar(.pickDate)
        ),
    ]

    static func sectionCommands(for context: MacCommandContext) -> [MacCommandDescriptor] {
        let enabledSections = AppSection.macShortcuts
            .filter { $0.isShown(with: context.modules) }
            .prefix(9)
        return Array(enabledSections.enumerated()).map { index, section in
            let digit = Character(String(index + 1))
            let shortcut = MacShortcut(key: .character(digit), modifiers: .command)
            return MacCommandDescriptor(
                id: "section-\(section.rawValue)",
                title: "Open \(section.title)",
                menuBarTitle: section.title,
                symbol: section.symbol,
                menuShortcut: shortcut,
                menuGroup: .open,
                shortcutsGroup: .navigation,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .openSection(section)
            )
        }
    }

    static func commands(for context: MacCommandContext) -> [MacCommandDescriptor] {
        var entries: [MacCommandDescriptor] = [
            MacCommandDescriptor(
                id: "command-menu",
                title: "Command Menu\u{2026}",
                symbol: "command",
                menuShortcut: MacShortcut(key: .character("k"), modifiers: .command),
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .shortcutsSheet],
                action: .showCommandMenu
            ),
            MacCommandDescriptor(
                id: "shortcuts",
                title: "Keyboard Shortcuts",
                symbol: "keyboard",
                menuShortcut: MacShortcut(key: .character("/"), modifiers: .command),
                commandMenuShortcut: "?",
                shortcutsDisplay: "? / ⌘/",
                menuGroup: .banana,
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .showShortcuts
            ),
            MacCommandDescriptor(
                id: "open-settings",
                title: "Open Settings",
                symbol: "gearshape",
                menuShortcut: MacShortcut(key: .character(","), modifiers: .command),
                menuGroup: .open,
                shortcutsGroup: .anywhere,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .openSettings
            ),
            MacCommandDescriptor(
                id: "search",
                title: searchTitle(aiAvailable: context.aiAvailable),
                symbol: "magnifyingglass",
                menuShortcut: MacShortcut(key: .character("f"), modifiers: .command),
                menuGroup: .banana,
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .focusSearch
            ),
        ]

        if context.aiAvailable {
            entries.append(
                MacCommandDescriptor(
                    id: "toggle-chat",
                    title: chatTitle(showsAssistant: context.showsAssistant),
                    symbol: "bubble.left.and.bubble.right",
                    menuShortcut: MacShortcut(key: .character("j"), modifiers: .command),
                    menuGroup: .view,
                    shortcutsGroup: .anywhere,
                    surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                    action: .toggleChat
                )
            )
        }

        entries.append(contentsOf: [
            MacCommandDescriptor(
                id: "toggle-sidebar",
                title: "Toggle Sidebar",
                symbol: "sidebar.leading",
                menuGroup: .view,
                surfaces: [.commandMenu],
                action: .toggleSidebar
            ),
            MacCommandDescriptor(
                id: "undo",
                title: "Undo",
                symbol: "arrow.uturn.backward",
                menuShortcut: MacShortcut(key: .character("z"), modifiers: .command),
                shortcutsGroup: .anywhere,
                surfaces: [.shortcutsSheet],
                action: .undoToast
            ),
            MacCommandDescriptor(
                id: "new-item",
                title: newItemTitle(section: context.section, whatsAppEligible: context.whatsAppEligible),
                symbol: "plus",
                menuShortcut: MacShortcut(key: .character("n"), modifiers: .command),
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .shortcutsSheet],
                action: .newItem
            ),
            MacCommandDescriptor(
                id: "new-task",
                title: "New Task",
                symbol: "checklist",
                menuShortcut: MacShortcut(key: .character("n"), modifiers: [.command, .shift]),
                menuGroup: .create,
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .calendar(.newTask)
            ),
            MacCommandDescriptor(
                id: "refresh",
                title: "Refresh Calendar",
                symbol: "arrow.clockwise",
                menuShortcut: MacShortcut(key: .character("r"), modifiers: .command),
                menuGroup: .banana,
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .calendar(.refresh)
            ),
            MacCommandDescriptor(
                id: "briefing",
                title: "Morning Briefing",
                symbol: "sun.max",
                menuShortcut: MacShortcut(key: .character("m"), modifiers: [.command, .shift]),
                menuGroup: .banana,
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .showMorningBriefing
            ),
            MacCommandDescriptor(
                id: "booking-link",
                title: "Copy Booking Link",
                symbol: "link",
                menuShortcut: MacShortcut(key: .character("l"), modifiers: [.command, .shift]),
                menuGroup: .events,
                shortcutsGroup: .anywhere,
                surfaces: context.canShareBookingLink ? [.menuBar, .commandMenu, .shortcutsSheet] : [.menuBar, .shortcutsSheet],
                action: .copyBookingLink,
                isEnabledInMenuBar: context.canShareBookingLink
            ),
            MacCommandDescriptor(
                id: "join",
                title: "Join Next Meeting",
                symbol: "video",
                commandMenuShortcut: "⌃⌘J",
                shortcutsDisplay: "⌃⌘J",
                menuGroup: .events,
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .calendar(.joinNextMeeting)
            ),
            MacCommandDescriptor(
                id: "report-problem",
                title: "Report a Problem\u{2026}",
                symbol: "exclamationmark.bubble",
                menuShortcut: MacShortcut(key: .character("r"), modifiers: [.command, .shift]),
                shortcutsGroup: .anywhere,
                surfaces: [.menuBar, .shortcutsSheet],
                action: .reportProblem
            ),
        ])

        entries.append(contentsOf: sectionCommands(for: context))
        entries.append(contentsOf: viewMenuCommands)

        if context.mailAvailable {
            entries.append(
                MacCommandDescriptor(
                    id: "mail-back",
                    title: "Back",
                    symbol: "chevron.left",
                    menuShortcut: MacShortcut(key: .character("["), modifiers: .command),
                    shortcutsGroup: .go,
                    surfaces: [.menuBar, .shortcutsSheet],
                    action: .mailBack
                )
            )
        }

        entries.append(contentsOf: goMenuCommands)

        entries.append(contentsOf: [
            MacCommandDescriptor(
                id: "today",
                title: "Go to Today",
                symbol: "calendar",
                commandMenuShortcut: "T",
                menuGroup: .goTo,
                shortcutsGroup: .calendar,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.today)
            ),
            MacCommandDescriptor(
                id: "go-to-date",
                title: "Jump to Date\u{2026}",
                symbol: "calendar.badge.clock",
                commandMenuShortcut: "G",
                menuGroup: .goTo,
                shortcutsGroup: .calendar,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.pickDate)
            ),
            MacCommandDescriptor(
                id: "next",
                title: "Next Week",
                symbol: "arrow.right",
                commandMenuShortcut: "J",
                menuGroup: .goTo,
                shortcutsGroup: .calendar,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.nextPeriod)
            ),
            MacCommandDescriptor(
                id: "previous",
                title: "Previous Week",
                symbol: "arrow.left",
                commandMenuShortcut: "K",
                menuGroup: .goTo,
                shortcutsGroup: .calendar,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.previousPeriod)
            ),
            MacCommandDescriptor(
                id: "day",
                title: "Day View",
                symbol: "rectangle",
                commandMenuShortcut: "D",
                menuGroup: .view,
                shortcutsGroup: .calendar,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.dayView)
            ),
            MacCommandDescriptor(
                id: "week",
                title: "Week View",
                symbol: "rectangle.split.3x1",
                commandMenuShortcut: "W",
                menuGroup: .view,
                shortcutsGroup: .calendar,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.weekView)
            ),
            MacCommandDescriptor(
                id: "span-range",
                title: "Number of Days Shown",
                symbol: "calendar.day.timeline.left",
                shortcutsDisplay: "1 – 7",
                shortcutsGroup: .calendar,
                surfaces: [.shortcutsSheet],
                action: .calendar(.span(7))
            ),
            MacCommandDescriptor(
                id: "new-event",
                title: "New Event",
                symbol: "plus",
                commandMenuShortcut: "C",
                menuGroup: .create,
                shortcutsGroup: .calendar,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.newEvent)
            ),
            MacCommandDescriptor(
                id: "share",
                title: "Share Availability\u{2026}",
                symbol: "calendar.badge.checkmark",
                commandMenuShortcut: "S",
                menuGroup: .create,
                shortcutsGroup: .calendar,
                surfaces: [.menuBar, .commandMenu, .shortcutsSheet],
                action: .calendar(.shareAvailability)
            ),
        ])

        for days in 2...7 {
            entries.append(
                MacCommandDescriptor(
                    id: "span-\(days)",
                    title: "Show \(days) Days",
                    symbol: "calendar.day.timeline.left",
                    commandMenuShortcut: "\(days)",
                    menuGroup: .view,
                    surfaces: [.commandMenu],
                    action: .calendar(.span(days))
                )
            )
        }

        let rsvpSurfaces: MacCommandSurface = context.hasOpenInspector
            ? [.commandMenu, .shortcutsSheet]
            : [.shortcutsSheet]

        entries.append(contentsOf: [
            MacCommandDescriptor(
                id: "next-event",
                title: "Next Event",
                symbol: "arrow.down",
                commandMenuShortcut: "N",
                menuGroup: .events,
                shortcutsGroup: .events,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.nextEvent)
            ),
            MacCommandDescriptor(
                id: "previous-event",
                title: "Previous Event",
                symbol: "arrow.up",
                commandMenuShortcut: "B",
                menuGroup: .events,
                shortcutsGroup: .events,
                surfaces: [.commandMenu, .shortcutsSheet],
                action: .calendar(.previousEvent)
            ),
            MacCommandDescriptor(
                id: "accept",
                title: "Reply Yes to Invitation",
                symbol: "checkmark.circle",
                commandMenuShortcut: "E Y",
                shortcutsDisplay: "E then Y",
                menuGroup: .events,
                shortcutsGroup: .events,
                surfaces: rsvpSurfaces,
                action: .calendar(.respond(.accepted))
            ),
            MacCommandDescriptor(
                id: "decline",
                title: "Reply No to Invitation",
                symbol: "xmark.circle",
                commandMenuShortcut: "E N",
                shortcutsDisplay: "E then N",
                menuGroup: .events,
                shortcutsGroup: .events,
                surfaces: rsvpSurfaces,
                action: .calendar(.respond(.declined))
            ),
            MacCommandDescriptor(
                id: "maybe",
                title: "Reply Maybe to Invitation",
                symbol: "questionmark.circle",
                commandMenuShortcut: "E M",
                shortcutsDisplay: "E then M",
                menuGroup: .events,
                shortcutsGroup: .events,
                surfaces: rsvpSurfaces,
                action: .calendar(.respond(.tentative))
            ),
            MacCommandDescriptor(
                id: "close-inspector",
                title: "Close Event Panel",
                symbol: "xmark",
                shortcutsDisplay: "Esc",
                shortcutsGroup: .events,
                surfaces: [.shortcutsSheet],
                action: .calendar(.closeInspector)
            ),
        ])

        return entries
    }

    static func command(id: String, in context: MacCommandContext) -> MacCommandDescriptor? {
        commands(for: context).first { $0.id == id }
    }

    static func commandMenuEntries(for context: MacCommandContext) -> [MacCommandDescriptor] {
        commands(for: context).filter { $0.surfaces.contains(.commandMenu) }
    }

    static func menuBarEntries(for context: MacCommandContext) -> [MacCommandDescriptor] {
        commands(for: context).filter { $0.surfaces.contains(.menuBar) }
    }

    static func shortcutsGroups(for context: MacCommandContext) -> [MacShortcutsGroupSection] {
        let sheetEntries = commands(for: context).filter { $0.surfaces.contains(.shortcutsSheet) }
        return MacShortcutsGroup.allCases.compactMap { group in
            let rows = sheetEntries.filter { $0.shortcutsGroup == group }
            return rows.isEmpty ? nil : MacShortcutsGroupSection(group: group, entries: rows)
        }
    }
}
