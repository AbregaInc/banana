import Foundation

struct FeatureAccessPolicy: Codable, Equatable, Sendable {
    var version: Int
    var issuedAt: Double
    var expiresAt: Double
    var enabled: [String]
    var persistent: [String]? = nil

    static func releasedFeatures(channel: String?, includesEmail: Bool) -> [String]? {
        guard channel == "stable" || channel == "appstore" else { return nil }
        return includesEmail ? ["calendarCloud", "email"] : ["calendarCloud"]
    }

    static let productionFeatures: [String]? = {
        #if DEBUG || BANANA_BETA || BANANA_DEVELOPMENT || PI_DEVELOPMENT
        return nil
        #else
        let channel = Bundle.main.object(forInfoDictionaryKey: "BananaReleaseChannel") as? String
        #if BANANA_MODULE_EMAIL
        return releasedFeatures(channel: channel, includesEmail: true)
        #else
        return releasedFeatures(channel: channel, includesEmail: false)
        #endif
        #endif
    }()

    func scoped(to released: [String]?) -> Self {
        guard let released else { return self }
        let features = lifetime > 0 ? released : []
        return Self(version: version, issuedAt: issuedAt, expiresAt: expiresAt, enabled: features, persistent: features)
    }

    var hasPersistentMail: Bool {
        isPersistent("email")
    }

    var hasPersistentWhatsApp: Bool {
        isPersistent("whatsapp")
    }

    func isPersistent(_ feature: String) -> Bool {
        (feature == "email" || feature == "whatsapp")
            && lifetime > 0 && enabled.contains(feature) && persistent?.contains(feature) == true
    }

    var lifetime: TimeInterval {
        guard version == 1, issuedAt.isFinite, expiresAt.isFinite else { return 0 }
        return max(0, min(15 * 60, (expiresAt - issuedAt) / 1000))
    }
}

struct FeatureAccessCache: Codable, Equatable {
    var context: String
    var account: String
    var policy: FeatureAccessPolicy
    var receivedAt: Date
    var mailAccounts: [String]? = nil

    func accepts(account nextAccount: String, policy nextPolicy: FeatureAccessPolicy) -> Bool {
        account != nextAccount || !policy.issuedAt.isFinite || nextPolicy.issuedAt >= policy.issuedAt
    }

    var lastOffers: [String: Date]? = nil
    static let visibilityGrace: TimeInterval = 24 * 60 * 60
    static let knownFeatures = ["email", "calendarCloud", "whatsapp", "fitness"]

    init(context: String, account: String, policy: FeatureAccessPolicy, receivedAt: Date,
         previous: FeatureAccessCache? = nil) {
        self.context = context; self.account = account; self.policy = policy; self.receivedAt = receivedAt
        var offers: [String: Date] = [:]
        let previous = previous.flatMap { $0.context == context && $0.account == account ? $0 : nil }
        for feature in Self.knownFeatures {
            if policy.lifetime > 0, policy.enabled.contains(feature) {
                offers[feature] = receivedAt.addingTimeInterval(policy.lifetime)
            } else if previous?.policy.isPersistent(feature) == true {
                offers[feature] = receivedAt
            } else if let end = previous?.lastOfferEnd(feature) {
                offers[feature] = min(end, receivedAt)
            }
        }
        lastOffers = offers.isEmpty ? nil : offers
    }

    private func matches(_ feature: String, context expected: String?) -> Bool {
        expected != nil && context == expected && !account.isEmpty && Self.knownFeatures.contains(feature)
    }

    private func lastOfferEnd(_ feature: String) -> Date? {
        if let end = lastOffers?[feature], end.timeIntervalSince1970.isFinite { return end }
        guard policy.lifetime > 0, policy.enabled.contains(feature) else { return nil }
        return receivedAt.addingTimeInterval(policy.lifetime)
    }

    func visibilityDeadline(_ feature: String, context expected: String?) -> Date? {
        guard feature != "fitness", matches(feature, context: expected), !policy.isPersistent(feature),
              let end = lastOfferEnd(feature) else { return nil }
        return end.addingTimeInterval(Self.visibilityGrace)
    }

    func offers(_ feature: String, context expected: String?, now: Date) -> Bool {
        if allows(feature, context: expected, now: now) { return true }
        guard now.timeIntervalSince(receivedAt) >= 0, let deadline = visibilityDeadline(feature, context: expected) else { return false }
        return now.timeIntervalSince(deadline) < 0
    }

    func allows(_ feature: String, context expected: String?, now: Date) -> Bool {
        guard matches(feature, context: expected), policy.enabled.contains(feature) else { return false }
        let age = now.timeIntervalSince(receivedAt)
        guard age >= 0 else { return false }
        return policy.isPersistent(feature) || age < policy.lifetime
    }

    func fitnessDeadline(context: String?, now: Date) -> Date? {
        guard allows("fitness", context: context, now: now) else { return nil }
        return receivedAt.addingTimeInterval(policy.lifetime)
    }

}

struct GoogleAccountCapabilities: Codable, Equatable, Hashable {
    var calendarRead: Bool
    var calendarWrite: Bool
    var calendarList: Bool
    var mailRead: Bool
    var mailModify: Bool
    var mailSend: Bool
}

final class FeatureAccessGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: FeatureAccessCache?
    private var context: String?
    func update(_ cached: FeatureAccessCache?, context: String?) {
        lock.lock(); defer { lock.unlock() }
        self.cached = cached; self.context = context
    }
    func allows(_ feature: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cached?.allows(feature, context: context, now: now) == true
    }
}
