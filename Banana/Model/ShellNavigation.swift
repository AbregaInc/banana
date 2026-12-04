import Combine
import Foundation

struct MailShellState: Codable, Equatable {
    var open: String?
}

struct ShellState: Codable, Equatable {
    typealias Tab = AppSection

    enum WorkoutsRoute: Codable, Hashable {
        static func available(_ stack: [WorkoutsRoute], guidedPlans: Bool = Features.guidedPlans) -> [WorkoutsRoute] {
            guard !guidedPlans else { return stack }
            return Array(stack.prefix { route in
                switch route {
                case .guidedPlans, .plan, .coach: return false
                default: return true
                }
            })
        }

        case workout(String)
        case guidedPlans
        case plan(UUID)
        case coach(UUID)
        case sleep
        case trends(window: Int)
        case trend(String, window: Int)
    }

    var tab: Tab = .plan
    var workouts: [WorkoutsRoute] = []
    var notes: [UUID] = []
    var library: [UUID] = []
    var nutritionSection: String?
    var nutritionCapture: String?
    var noteComposer: String?
    var nutritionDay: Date?
    var mail: MailShellState?
    var savedAt: Date?

    init(tab: Tab = .plan, workouts: [WorkoutsRoute] = [], notes: [UUID] = [], library: [UUID] = [],
         nutritionSection: String? = nil, nutritionCapture: String? = nil, noteComposer: String? = nil,
         nutritionDay: Date? = nil, mail: MailShellState? = nil, savedAt: Date? = nil) {
        self.tab = tab
        self.workouts = workouts
        self.notes = notes
        self.library = library
        self.nutritionSection = nutritionSection
        self.nutritionCapture = nutritionCapture
        self.noteComposer = noteComposer
        self.nutritionDay = nutritionDay
        self.mail = mail
        self.savedAt = savedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tab = try c.decodeIfPresent(Tab.self, forKey: .tab) ?? .plan
        workouts = WorkoutsRoute.available((try? c.decodeIfPresent([WorkoutsRoute].self, forKey: .workouts)) ?? [])
        notes = try c.decodeIfPresent([UUID].self, forKey: .notes) ?? []
        library = try c.decodeIfPresent([UUID].self, forKey: .library) ?? []
        nutritionSection = try c.decodeIfPresent(String.self, forKey: .nutritionSection)
        nutritionCapture = try c.decodeIfPresent(String.self, forKey: .nutritionCapture)
        noteComposer = try c.decodeIfPresent(String.self, forKey: .noteComposer)
        nutritionDay = try c.decodeIfPresent(Date.self, forKey: .nutritionDay)
        mail = try? c.decodeIfPresent(MailShellState.self, forKey: .mail)
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt)
    }

    static let restoreWindow: TimeInterval = 60 * 60

    static func restored(from data: Data?, now: Date = Date()) -> ShellState {
        guard let data,
              let saved = try? JSONDecoder().decode(ShellState.self, from: data),
              let savedAt = saved.savedAt,
              now.timeIntervalSince(savedAt) >= 0,
              now.timeIntervalSince(savedAt) <= restoreWindow
        else { return ShellState() }
        return saved
    }

    static func pruned(_ stack: [UUID], known: Set<UUID>) -> [UUID] {
        guard !known.isEmpty else { return stack }
        return stack.filter(known.contains)
    }
}

@MainActor
final class ShellNavigation: ObservableObject {
    static let shared = ShellNavigation()

    static let defaultsKey = "shellState"

    @Published var state: ShellState {
        didSet { if state != oldValue { save() } }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        #if DEBUG
        if defaults === UserDefaults.standard, Self.isDirectedLaunch {
            self.state = ShellState()
            return
        }
        #endif
        self.state = ShellState.restored(from: defaults.data(forKey: Self.defaultsKey), now: now)
    }

    #if DEBUG
    static var isDirectedLaunch: Bool {
        let arguments = ProcessInfo.processInfo.arguments.dropFirst()
        return arguments.contains { $0.hasPrefix("--") } && !arguments.contains("--restore-state")
    }
    #endif

    func save(now: Date = Date()) {
        var stamped = state
        stamped.savedAt = now
        guard let data = try? JSONEncoder().encode(stamped) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

@MainActor
enum Drafts {
    static var foodPhrase = ""
    static var note = ""
    static var noteFor = ""
}
