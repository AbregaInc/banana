import Combine
import CryptoKit
import Foundation

@MainActor
final class FeatureAccessStore: ObservableObject {
    static let shared = FeatureAccessStore()
    nonisolated static let network = FeatureAccessGate()
    @Published private(set) var emailAvailable = false
    @Published private(set) var publishedMailContext: String?
    @Published private(set) var emailOffered = false
    @Published private(set) var whatsAppAvailable = FeatureAccessStore.picturesMessages
    @Published private(set) var whatsAppOffered = false
    @Published private(set) var policyLoaded = false
    @Published private(set) var fitnessDeadline: Date?
    nonisolated static var fitnessAllowed: Bool {
        #if BANANA_BETA && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
        network.allows("fitness")
        #else
        true
        #endif
    }
    private let key = "featureAccess.sessionPolicy.v1"
    private let defaults: UserDefaults
    private let now: () -> Date
    var reportTransition: ((String) -> Void)?
    private var lastTransition: String?

    private let releasedFeatures: [String]?

    init(defaults: UserDefaults = .standard, releasedFeatures: [String]? = FeatureAccessPolicy.productionFeatures,
         now: @escaping () -> Date = Date.init) {
        self.defaults = defaults; self.now = now
        self.releasedFeatures = releasedFeatures
    }
    private var context: String?
    private var cached: FeatureAccessCache?
    private var expiry: Task<Void, Never>?

    func bind(session: String?, host: String?) {
        let next = session.flatMap { session in host.map { host in
            SHA256.hash(data: Data((host + "\n" + session).utf8)).map { String(format: "%02x", $0) }.joined()
        } }
        guard next != context else { publish(); return }
        context = next
        cached = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(FeatureAccessCache.self, from: $0) }
        reportTransition?("binding signedIn=\(next != nil) cachedPolicy=\(cached != nil) cacheMatches=\(cached?.context == next)")
        if cached?.context != next { cached = nil; defaults.removeObject(forKey: key) }
        if let releasedFeatures, var restored = cached {
            restored.policy = restored.policy.scoped(to: releasedFeatures)
            restored.lastOffers = nil
            cached = restored
        }
        publish()
    }

    func receive(account: String, policy: FeatureAccessPolicy?, mailAccounts: [String]? = nil) {
        if let context {
            if let policy, cached?.accepts(account: account, policy: policy) == false { return }
            let floor = cached?.policy.issuedAt ?? 0
            let policy = policy ?? FeatureAccessPolicy(version: 0, issuedAt: floor, expiresAt: floor, enabled: [])
            cached = FeatureAccessCache(context: context, account: account, policy: policy.scoped(to: releasedFeatures),
                                        receivedAt: now(), previous: cached)
            cached?.mailAccounts = mailAccounts
            if let data = try? JSONEncoder().encode(cached) { defaults.set(data, forKey: key) }
        } else { cached = nil; defaults.removeObject(forKey: key) }
        publish()
    }

    #if DEBUG
    private static let picturesMessages = ["--ui-preview", "--mail-fixtures"].allSatisfy(ProcessInfo.processInfo.arguments.contains)
        && !Set(["--messages-open-chat", "--messages-lanes"]).isDisjoint(with: ProcessInfo.processInfo.arguments)
    #else
    private static let picturesMessages = false
    #endif

    func allows(_ feature: String) -> Bool {
        cached?.allows(feature, context: context, now: now()) == true
    }

    var calendarReadContext: String? { featureContext("calendarCloud") }
    var mailContext: String? { featureContext("email") }

    var cachedMailAccounts: [String]? {
        guard let cached, cached.offers("email", context: context, now: now()) else { return nil }
        return cached.mailAccounts
    }
    private func featureContext(_ feature: String) -> String? {
        guard allows(feature), let cached else { return nil }
        return cached.context + ":" + cached.account
    }

    private func publish() {
        Self.network.update(cached, context: context)
        expiry?.cancel()
        let time = now()
        let nextFitness = cached?.fitnessDeadline(context: context, now: time)
        if fitnessDeadline != nextFitness { fitnessDeadline = nextFitness }
        let offered = cached?.offers("email", context: context, now: time) == true
        if emailOffered != offered { emailOffered = offered }
        let available = allows("email")
        if emailAvailable != available { emailAvailable = available }
        if publishedMailContext != mailContext { publishedMailContext = mailContext }
        let nextWhatsAppOffered = cached?.offers("whatsapp", context: context, now: time) == true
        if whatsAppOffered != nextWhatsAppOffered { whatsAppOffered = nextWhatsAppOffered }
        let nextWhatsAppAvailable = allows("whatsapp") || Self.picturesMessages
        if whatsAppAvailable != nextWhatsAppAvailable { whatsAppAvailable = nextWhatsAppAvailable }
        let loaded = cached != nil
        if policyLoaded != loaded { policyLoaded = loaded }
        let reason = cached == nil ? "no-policy" : cached?.policy.lifetime == 0 ? "invalid-policy"
            : cached?.policy.enabled.contains("email") == false ? "not-enabled"
            : cached?.policy.hasPersistentMail == true ? "persistent" : available ? "fresh" : "expired"
        let transition = "email live=\(available) visible=\(offered) grace=\(offered && !available) reason=\(reason) whatsapp=\(nextWhatsAppAvailable)"
        if transition != lastTransition {
            lastTransition = transition
            reportTransition?(transition)
        }
        guard let cached else { return }
        let needsTimedAuthDeadline = cached.policy.enabled.contains {
            ($0 == "email" && !cached.policy.hasPersistentMail) ||
            ($0 == "whatsapp" && !cached.policy.hasPersistentWhatsApp)
        }
        let authorizationEnd = needsTimedAuthDeadline ? cached.receivedAt.addingTimeInterval(cached.policy.lifetime) : nil
        let deadlines = [
            authorizationEnd,
            nextFitness,
            cached.visibilityDeadline("email", context: context),
            cached.visibilityDeadline("whatsapp", context: context)
        ].compactMap { $0 }
        guard let remaining = deadlines.map({ $0.timeIntervalSince(time) }).filter({ $0 > 0 }).min(),
              remaining.isFinite else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            self?.publish()
        }
    }
}
