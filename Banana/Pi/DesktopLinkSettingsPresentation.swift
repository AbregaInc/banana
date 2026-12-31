import Foundation

enum LocalModelSettingsPresentation {
    static func capacitySummary(
        usesAppleIntelligence: Bool,
        contextWindow: Int?,
        subscriptionProvider: SubscriptionCLIProvider? = nil
    ) -> String {
        if let subscriptionProvider {
            return capacitySummary(
                usesAppleIntelligence: false,
                contextWindow: subscriptionProvider.defaultContextWindow,
                subscriptionProvider: nil
            )
        }
        guard !usesAppleIntelligence, let contextWindow else {
            return "Standard conversations"
        }
        if contextWindow >= 16_384 {
            return "Long conversations"
        }
        if contextWindow > 4_096 {
            return "Extended conversations"
        }
        return "Standard conversations"
    }

    static func engineLabel(
        usesAppleIntelligence: Bool,
        serverModel: String?,
        supportsMlxServe: Bool,
        subscriptionProvider: SubscriptionCLIProvider? = nil
    ) -> String {
        if let subscriptionProvider {
            return subscriptionProvider.engineLabel
        }
        guard !usesAppleIntelligence, let serverModel else {
            return "Apple Intelligence"
        }
        if supportsMlxServe && serverModel.hasPrefix("mlxserve/") {
            return "mlx-serve"
        }
        return supportsMlxServe ? "mlx-serve" : "Python MLX"
    }

    static func contextLabel(
        usesAppleIntelligence: Bool,
        contextWindow: Int?,
        subscriptionProvider: SubscriptionCLIProvider? = nil
    ) -> String {
        if let subscriptionProvider {
            return contextLabel(
                usesAppleIntelligence: false,
                contextWindow: subscriptionProvider.defaultContextWindow,
                subscriptionProvider: nil
            )
        }
        guard !usesAppleIntelligence, let contextWindow else {
            return "4K tokens"
        }
        if contextWindow < 1_024 {
            return "\(contextWindow) tokens"
        }
        return "\(contextWindow / 1_024)K tokens"
    }

    static func metricsSummary(
        decodeTokensPerSecond: Double?,
        ttftMs: Int?,
        cachedPromptTokens: Int?,
        totalMs: Int? = nil
    ) -> String {
        var parts: [String] = []
        if let tps = decodeTokensPerSecond, tps.isFinite, tps > 0, tps < Double(Int.max) {
            parts.append("\(Int(tps.rounded())) tok/s")
        }
        if let ttftMs {
            parts.append("\(ttftMs) ms first token")
        } else if let totalMs {
            parts.append("\(totalMs) ms total")
        }
        if let cached = cachedPromptTokens, cached > 0 {
            parts.append("\(cached) cached")
        }
        return parts.joined(separator: " · ")
    }
}

#if BANANA_AI && !PI_DEVELOPMENT && !BANANA_DEVELOPMENT
enum TailscaleAddressValidation: Equatable, Sendable {
    case valid(String)
    case invalid(String)

    static let formatGuidance = "Enter a Tailscale IPv4 address between 100.64.0.0 and 100.127.255.255, such as 100.64.0.10."

    static func validate(_ input: String) -> Self {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .valid("")
        }
        if DesktopPeerLink.tailnetEndpoint(trimmed) != nil {
            return .valid(trimmed)
        }
        return .invalid(formatGuidance)
    }
}
#endif

enum DesktopLinkErrorSection: String, Hashable, Sendable {
    case connectedMac
    case awayFromHome
    case manualPairing
    case thisMac
}

enum DesktopLinkErrorRecovery: Equatable, Sendable {
    case retryConnectionCheck
    case retryTailscaleSave
    case retryManualPairing
    case retryScanner
    case openSettings
    case retryLaunchAtLogin(enabled: Bool)
    case dismissOnly
}

struct DesktopLinkSectionError: Equatable, Sendable {
    let section: DesktopLinkErrorSection
    let message: String
    let recovery: DesktopLinkErrorRecovery
}

struct DesktopLinkErrorState: Equatable, Sendable {
    private var errorsBySection: [DesktopLinkErrorSection: DesktopLinkSectionError] = [:]

    subscript(section: DesktopLinkErrorSection) -> DesktopLinkSectionError? {
        errorsBySection[section]
    }

    var isEmpty: Bool {
        errorsBySection.isEmpty
    }

    mutating func set(
        _ message: String,
        in section: DesktopLinkErrorSection,
        recovery: DesktopLinkErrorRecovery = .dismissOnly
    ) {
        errorsBySection[section] = DesktopLinkSectionError(
            section: section,
            message: message,
            recovery: recovery
        )
    }

    mutating func clear(_ section: DesktopLinkErrorSection) {
        errorsBySection.removeValue(forKey: section)
    }

    mutating func clearAll() {
        errorsBySection.removeAll()
    }
}
