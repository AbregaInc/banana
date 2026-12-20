import Foundation

enum SetupItem: String, CaseIterable, Identifiable, Codable {
    case calendar, reminders, alarms, notifications, location, health, music

    var id: String { rawValue }

    static func list(
        isHub: Bool,
        modules: ModuleChoice = .everything,
        available: Set<AppModule> = AppModule.carried
    ) -> [SetupItem] {
        let device = isHub ? allCases : allCases.filter { $0 != .health && $0 != .alarms }
        return device.filter { item in
            guard let module = item.module else { return true }
            return available.contains(module) && modules.includes(module)
        }
    }

    var module: AppModule? {
        switch self {
        case .health: .workouts
        case .music: .podcasts
        default: nil
        }
    }

    var carriedBy: AppModule? { module }
}

enum SetupState: Equatable {
    case todo
    case done
    case refused
    case asked

    var isGranted: Bool { self == .done }
    var isBlocked: Bool { self == .refused }
    var isAsked: Bool { self == .asked }

    func settingsAction(askedWithoutAnswer: Bool) -> PermissionRowAction {
        switch self {
        case .done: .allowed
        case .asked: .openHealth
        case .refused: .openSettings
        case .todo: askedWithoutAnswer ? .openSettings : .connect
        }
    }
}

enum PermissionRowAction: Equatable {
    case allowed
    case openHealth
    case openSettings
    case connect
}

enum PermissionAuthorization: Equatable {
    case notDetermined
    case authorized
    case refused
}

struct PermissionSnapshot: Equatable {
    var calendarConnected = false
    var remindersRecorded: RemindersAccess.Recorded = .notDetermined
    var remindersAskedAndNotAllowed = false
    var alarms: PermissionAuthorization = .notDetermined
    var notifications: PermissionAuthorization = .notDetermined
    var location: LocationUse.Standing = .notAsked
    var health: SetupState = .todo
    var music: PermissionAuthorization = .notDetermined

    func state(of item: SetupItem) -> SetupState {
        switch item {
        case .calendar:
            calendarConnected ? .done : .todo
        case .reminders:
            RemindersAccess.state(recorded: remindersRecorded, askedAndNotAllowed: remindersAskedAndNotAllowed)
        case .alarms:
            Self.state(for: alarms)
        case .notifications:
            Self.state(for: notifications)
        case .location:
            switch location {
            case .allowed: .done
            case .refused: .refused
            case .notAsked, .unknown: .todo
            }
        case .health:
            health
        case .music:
            Self.state(for: music)
        }
    }

    func checklist(
        isHub: Bool,
        modules: ModuleChoice = .everything,
        available: Set<AppModule> = AppModule.carried
    ) -> SetupChecklist {
        SetupChecklist(items: SetupItem.list(isHub: isHub, modules: modules, available: available)) {
            state(of: $0)
        }
    }

    private static func state(for authorization: PermissionAuthorization) -> SetupState {
        switch authorization {
        case .authorized: .done
        case .refused: .refused
        case .notDetermined: .todo
        }
    }
}

enum PermissionCopy {
    static func sectionFooter(isMac: Bool) -> String {
        isMac ? "macOS asks only the first time." : "iOS asks only the first time."
    }
}

struct SetupChecklist: Equatable {
    struct Row: Equatable, Identifiable {
        let item: SetupItem
        let state: SetupState
        var id: String { item.rawValue }
    }

    let rows: [Row]

    init(items: [SetupItem], state: (SetupItem) -> SetupState) {
        rows = items.map { Row(item: $0, state: state($0)) }
    }

    var total: Int { rows.count }
    var done: Int { rows.filter { $0.state == .done }.count }
    var missing: Int { rows.filter { $0.state != .done }.count }

    var hasTodo: Bool { rows.contains { $0.state == .todo } }

    var hasTodoBesidesCalendar: Bool {
        rows.contains { $0.state == .todo && $0.item != .calendar }
    }

    func state(of item: SetupItem) -> SetupState? {
        rows.first { $0.item == item }?.state
    }

    var summary: String { "\(done) of \(total) set up" }

    func showsLine(hidden: Bool) -> Bool { hasTodo && !hidden }

    var showsMenuItem: Bool { hasTodo }
}

enum HealthAccess {
    static func state(asked: Bool, hasData: Bool, canSave: Bool) -> SetupState {
        if hasData || canSave { return .done }
        return asked ? .asked : .todo
    }
}

enum RemindersAccess {
    enum Recorded { case notDetermined, refused, allowed }

    static func state(recorded: Recorded, askedAndNotAllowed: Bool) -> SetupState {
        switch recorded {
        case .allowed: .done
        case .refused: .refused
        case .notDetermined: askedAndNotAllowed ? .refused : .todo
        }
    }
}
