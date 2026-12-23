#if PI_DEVELOPMENT && !BANANA_AI
#error("PiDevelopment requires BANANA_LOCAL_AI=YES; use Release for a public build.")
#endif
import Combine
import Foundation
import SwiftUI

@MainActor
final class ModuleStore: ObservableObject {
    static let shared = ModuleStore()

    @Published private(set) var choice: ModuleChoice
    @Published private var emailEligible = false
    @Published private(set) var whatsAppEligible = false
    private var featureObservation: AnyCancellable?
    private var whatsAppObservation: AnyCancellable?
    @Published private(set) var fitnessEligible = FeatureAccessStore.fitnessAllowed
    private var fitnessObservation: AnyCancellable?

    var emailAlwaysOn: Bool { AppModule.email.isAvailable && emailVisible }

    var effectiveChoice: ModuleChoice { choice.resolved(emailVisible: emailVisible).allowingFitness(fitnessEligible) }
    var selectable: [AppModule] { AppModule.selectable.filter { fitnessEligible || !AppModule.healthConsentModules.contains($0) } }

    private var emailVisible: Bool {
        FeatureAccessPolicy.productionFeatures?.contains("email") ?? (emailEligible || Self.fixtureEmail)
    }
    private static let fixtureEmail: Bool = {
        #if DEBUG || MAIL_FIXTURES
        let arguments = Set(ProcessInfo.processInfo.arguments)
        return !arguments.isDisjoint(with: ["--stress-days", "--mail", "--mail-fresh", "--mail-fixtures"])
        #else
        return false
        #endif
    }()

    private static let key = "modules"
    private static let usesCloud = !ProcessInfo.processInfo.arguments.contains("--disable-icloud")
    private let cloud = LegacyKVS.shared
    #if DEBUG
    private var pinned = false
    #endif

    private init() {
        #if BANANA_UNRELEASED
        LaunchClock.mark("banana-unreleased-modules-built-in")
        #endif
        #if BANANA_AI
        LaunchClock.mark("banana-local-ai-built-in")
        #endif
        choice = Self.stored() ?? .everything
        fitnessObservation = FeatureAccessStore.shared.$fitnessDeadline.map { _ in FeatureAccessStore.fitnessAllowed }
            .removeDuplicates().sink { [weak self] allowed in
                guard self?.fitnessEligible != allowed else { return }
                self?.fitnessEligible = allowed
            }
        featureObservation = FeatureAccessStore.shared.$emailOffered.removeDuplicates().sink { [weak self] allowed in
            guard self?.emailEligible != allowed else { return }
            self?.emailEligible = allowed
        }
        whatsAppObservation = FeatureAccessStore.shared.$whatsAppAvailable.removeDuplicates().sink { [weak self] allowed in
            guard self?.whatsAppEligible != allowed else { return }
            self?.whatsAppEligible = allowed
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "--modules"), i + 1 < arguments.count {
            choice = Self.parse(arguments[i + 1])
            pinned = true
        }
        #endif
        LegacyKVS.observeExternalChanges(tier: .personal) { [weak self] in self?.applyFromCloud() }
    }

    var hasChoice: Bool {
        #if DEBUG
        if pinned { return true }
        #endif
        return Self.stored() != nil
    }

    func includes(_ module: AppModule) -> Bool { effectiveChoice.includes(module) }

    func set(_ choice: ModuleChoice) {
        #if DEBUG
        if pinned { self.choice = choice; return }
        #endif
        guard choice != self.choice || !hasChoice else { return }
        if choice != self.choice { self.choice = choice }
        guard let data = try? JSONEncoder().encode(choice) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
        if Self.usesCloud {
            cloud.set(data, forKey: Self.key)
            cloud.synchronize()
        }
        SyncReport.changed(Self.syncType, [Self.syncID])
    }

    static let syncType = "core.modules"
    static let syncID = "modules"

    func resetForAccountChange() {
        UserDefaults.standard.removeObject(forKey: Self.key)
        #if DEBUG
        if pinned { return }
        #endif
        if choice != .everything { choice = .everything }
    }

    func applySynced(_ choice: ModuleChoice) {
        #if DEBUG
        if pinned { return }
        #endif
        guard choice != self.choice || !hasChoice else { return }
        set(choice)
    }

    func set(_ module: AppModule, on: Bool) {
        guard !module.isAlwaysOn, (!on || selectable.contains(module)) else { return }
        set(choice.setting(module, on: on))
    }

    func settleForExistingInstall(onboardingCompleted: Bool) {
        if Self.usesCloud {
            cloud.synchronize()
            applyFromCloud()
        }
        guard onboardingCompleted, !hasChoice else { return }
        set(.everything)
    }

    private func applyFromCloud() {
        #if DEBUG
        if pinned { return }
        #endif
        guard Self.usesCloud, let data = cloud.data(forKey: Self.key),
              let remote = try? JSONDecoder().decode(ModuleChoice.self, from: data) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
        if remote != choice {
            choice = remote
            LegacyCloud.applyingFromCloud { SyncReport.changed(Self.syncType, [Self.syncID]) }
        }
    }

    private static func stored() -> ModuleChoice? {
        let data = UserDefaults.standard.data(forKey: key) ?? (usesCloud ? LegacyKVS.shared.data(forKey: key) : nil)
        return data.flatMap { try? JSONDecoder().decode(ModuleChoice.self, from: $0) }
    }

    #if DEBUG
    static func parse(_ text: String) -> ModuleChoice {
        if text == "everything" { return .everything }
        let modules = text.split(separator: ",").compactMap { AppModule(rawValue: String($0)) }
        return .choosing(Set(modules))
    }
    #endif
}

extension AppModule {
    var tint: Color {
        switch self {
        case .workouts: DS.Palette.Brand.green
        case .food: DS.Palette.Feature.food
        case .notes: DS.Palette.Brand.orange
        case .podcasts: DS.Palette.Brand.blue
        case .email: DS.Palette.Brand.blue
        }
    }
}
