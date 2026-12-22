import Foundation

enum AppModule: String, CaseIterable, Identifiable, Sendable {
    case workouts, food, notes, podcasts, email
    var id: String { rawValue }

    var title: String {
        switch self {
        case .workouts: "Workouts and sleep"
        case .food: "Food"
        case .notes: "Notes"
        case .podcasts: "Podcasts"
        case .email: "Email"
        }
    }

    var symbol: String {
        switch self {
        case .workouts: AppSection.workouts.symbol
        case .food: AppSection.nutrition.symbol
        case .notes: AppSection.notes.symbol
        case .podcasts: "headphones"
        case .email: "envelope.fill"
        }
    }
    static var isBetaBuild: Bool {
        #if BANANA_BETA
        true
        #else
        false
        #endif
    }

    static let carried: Set<AppModule> = {
        var modules = Set<AppModule>()
        #if BANANA_MODULE_WORKOUTS
        modules.insert(.workouts)
        #endif
        #if BANANA_MODULE_FOOD
        modules.insert(.food)
        #endif
        #if BANANA_MODULE_NOTES
        modules.insert(.notes)
        #endif
        #if BANANA_MODULE_PODCASTS
        modules.insert(.podcasts)
        #endif
        #if BANANA_MODULE_EMAIL
        modules.insert(.email)
        #endif
        return modules
    }()

    var compileCondition: String { "BANANA_MODULE_\(rawValue.uppercased())" }

    static func named(inSetting setting: String) -> [AppModule] {
        let names = Set(setting.split(whereSeparator: \.isWhitespace).map(String.init))
        return allCases.filter { names.contains($0.compileCondition) }
    }

    var isAvailable: Bool { Self.carried.contains(self) }
    var isAlwaysOn: Bool { self == .email }

    enum Dependent: CaseIterable {
        case watchSettings
        case workoutStartTrigger
    }

    static func owner(of dependent: Dependent) -> AppModule {
        switch dependent {
        case .watchSettings: .podcasts
        case .workoutStartTrigger: .workouts
        }
    }
    static var selectable: [AppModule] { allCases.filter { $0.isAvailable && !$0.isAlwaysOn } }

    static let healthConsentModules: Set<AppModule> = [.workouts, .food]
    static func healthConsentApplies(_ modules: Set<AppModule> = carried) -> Bool {
        !healthConsentModules.isDisjoint(with: modules)
    }
    func statusLabel(inBeta: Bool) -> String? { inBeta ? "Beta" : nil }
    var statusLabel: String? { statusLabel(inBeta: Self.isBetaBuild) }

}

enum ModuleChoice: Equatable, Sendable {
    case everything
    case only(Set<String>)

    func includes(_ module: AppModule) -> Bool {
        guard module.isAvailable else { return false }
        switch self {
        case .everything: return true
        case .only(let names): return names.contains(module.rawValue)
        }
    }

    var enabled: [AppModule] { AppModule.allCases.filter(includes) }

    var isEverything: Bool { self == .everything }

    func allowingFitness(_ granted: Bool) -> ModuleChoice {
        guard !granted else { return self }
        let body = AppModule.healthConsentModules.map(\.rawValue)
        switch self {
        case .everything: return .only(Set(AppModule.allCases.map(\.rawValue)).subtracting(body))
        case .only(let names): return .only(names.subtracting(body))
        }
    }

    static func choosing(_ modules: Set<AppModule>) -> ModuleChoice {
        Set(AppModule.selectable).isSubset(of: modules) ? .everything : .only(Set(modules.map(\.rawValue)))
    }

    func setting(_ module: AppModule, on: Bool) -> ModuleChoice {
        guard module.isAvailable, !module.isAlwaysOn else { return self }
        var names: Set<String>
        switch self {
        case .everything: names = Set(AppModule.allCases.map(\.rawValue))
        case .only(let chosen): names = chosen
        }
        if on { names.insert(module.rawValue) } else { names.remove(module.rawValue) }
        let known = Set(AppModule.selectable.map(\.rawValue))
        return known.isSubset(of: names) ? .everything : .only(names)
    }

    func resolved(emailAvailable: Bool = AppModule.email.isAvailable, emailVisible: Bool) -> ModuleChoice {
        guard emailAvailable else { return self }
        if emailVisible {
            switch self {
            case .everything: return .everything
            case .only(let names):
                let combined = names.union([AppModule.email.rawValue])
                let allAvailable = Set(AppModule.allCases.filter { $0 == .email ? emailAvailable : $0.isAvailable }.map(\.rawValue))
                return allAvailable.isSubset(of: combined) ? .everything : .only(combined)
            }
        }
        switch self {
        case .everything: return .only(Set(AppModule.allCases.filter { $0 != .email }.map(\.rawValue)))
        case .only(let names): return .only(names.subtracting([AppModule.email.rawValue]))
        }
    }

    static let planOnly = ModuleChoice.only([])
}

extension ModuleChoice: Codable {
    private enum CodingKeys: String, CodingKey { case everything, only }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        if try box.decodeIfPresent(Bool.self, forKey: .everything) == true {
            self = .everything
        } else {
            self = .only(Set(try box.decodeIfPresent([String].self, forKey: .only) ?? []))
        }
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .everything: try box.encode(true, forKey: .everything)
        case .only(let names): try box.encode(names.sorted(), forKey: .only)
        }
    }
}

extension AppSection {
    var requiresBodyAccess: Bool { module.map(AppModule.healthConsentModules.contains) ?? false }

    var module: AppModule? {
        switch self {
        case .workouts, .sleep, .trends: .workouts
        case .mail: .email
        case .nutrition: .food
        case .notes: .notes
        case .library: .podcasts
        case .plan, .routines, .settings, .review, .assistant: nil
        }
    }

    func isShown(with choice: ModuleChoice) -> Bool {
        #if !BANANA_AI
        if self == .assistant { return false }
        #endif
        if self == .review { return !ReviewSubject.shown(with: choice).isEmpty }
        return module.map(choice.includes) ?? true
    }

    func shown(with choice: ModuleChoice) -> AppSection { isShown(with: choice) ? self : .plan }

    static func sidebar(with choice: ModuleChoice) -> [AppSection] {
        sidebar.filter { $0.isShown(with: choice) }
    }

    static func macSidebar(with choice: ModuleChoice) -> [AppSection] {
        macSidebar.filter { $0.isShown(with: choice) }
    }
}

extension ReviewSubject {
    var module: AppModule {
        switch self {
        case .fitness, .sleep: .workouts
        case .food: .food
        case .listening: .podcasts
        }
    }

    static func ordered(for section: AppSection, with choice: ModuleChoice) -> [ReviewSubject] {
        ordered(for: section).filter { choice.includes($0.module) }
    }

    static func shown(with choice: ModuleChoice) -> [ReviewSubject] {
        allCases.filter { choice.includes($0.module) }
    }
}

extension AddKind {
    static func groups(for current: AppSection,
                       with choice: ModuleChoice) -> [(section: AppSection, kinds: [AddKind])] {
        groups(for: current).filter { $0.section.isShown(with: choice) }
    }
}

extension BodyPage {
    var module: AppModule { self == .workouts ? .workouts : .food }

    static func choices(wide: Bool, with choice: ModuleChoice) -> [BodyPage] {
        choices(wide: wide).filter { choice.includes($0.module) }
    }

    static func isShown(with choice: ModuleChoice) -> Bool {
        choice.includes(.workouts) || choice.includes(.food)
    }
}
