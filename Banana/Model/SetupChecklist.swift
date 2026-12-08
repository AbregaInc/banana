import Foundation

enum SetupItem: String, CaseIterable, Identifiable, Codable {
    case calendar, reminders, alarms, notifications, location, health, music

    var id: String { rawValue }

    static func list(isHub: Bool, modules: ModuleChoice = .everything) -> [SetupItem] {
        let device = isHub ? allCases : allCases.filter { $0 != .health && $0 != .alarms }
        return device.filter { ($0.module.map(modules.includes) ?? true) && ($0.carriedBy?.isAvailable ?? true) }
    }

    var module: AppModule? { self == .health ? .workouts : nil }

    var carriedBy: AppModule? {
        switch self {
        case .health: .workouts
        case .music: .podcasts
        default: nil
        }
    }
}

enum SetupState: Equatable {
    case todo
    case done
    case refused
    case asked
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
