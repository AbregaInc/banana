#if !BANANA_PUBLIC
import Foundation

struct MailDraftNight {
    let start: Date
    let end: Date

    static func current(at date: Date, calendar: Calendar = .current) -> Self? {
        let hour = calendar.component(.hour, from: date)
        guard hour >= 22 || hour < 6 else { return nil }
        let day = calendar.startOfDay(for: date)
        guard let evening = calendar.date(byAdding: .day, value: hour < 6 ? -1 : 0, to: day),
              let start = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: evening),
              let morning = calendar.date(byAdding: .day, value: 1, to: evening),
              let end = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: morning) else { return nil }
        return Self(start: start, end: end)
    }
}

struct MailOvernightScan: Codable {
    let nightStart: Date
    var before: MailOrderKey?
    var notBefore: Date?
    var processed = Set<MailMessageID>()
    var failures: [MailMessageID: Int]?

    static func resume(_ data: Data?, night: MailDraftNight) -> Self {
        guard let data, let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.nightStart == night.start else { return Self(nightStart: night.start) }
        return saved
    }
}

struct MailOvernightTally: Equatable, Codable, Sendable {
    var drafted = 0
    var notNeeded = 0
    var needsOwner = 0
    var failed = 0

    func line(account: String, model: String) -> String? {
        let parts = [(drafted, "drafted"), (notNeeded, "no reply needed"), (needsOwner, "needs you"), (failed, "failed")]
            .filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }
        guard !parts.isEmpty else { return nil }
        return "\(account): " + parts.joined(separator: " · ") + " · " + model
    }
}

struct MailOvernightRunSummary: Equatable, Codable, Sendable {
    var finishedAt: Date
    var drafted: Int
    var notNeeded: Int
    var needsOwner: Int
    var failed: Int
    var errors: [String]

    var hasActivity: Bool {
        drafted > 0 || notNeeded > 0 || needsOwner > 0 || failed > 0 || !errors.isEmpty
    }

    var hasFailures: Bool {
        failed > 0 || !errors.isEmpty
    }

    var statusText: String? {
        var parts: [String] = []
        if drafted > 0 { parts.append(drafted == 1 ? "1 draft" : "\(drafted) drafts") }
        if needsOwner > 0 { parts.append(needsOwner == 1 ? "1 needs review" : "\(needsOwner) need review") }
        if failed > 0 { parts.append(failed == 1 ? "1 failed" : "\(failed) failed") }
        if parts.isEmpty, let firstError = errors.first, !firstError.isEmpty {
            return "Overnight drafting failed · \(firstError)"
        }
        guard !parts.isEmpty else { return nil }
        let prefix = hasFailures ? "Overnight drafting: " : "Overnight drafts: "
        return prefix + parts.joined(separator: " · ")
    }
}

struct MailOvernightDraftPreferences: Equatable, Sendable {
    static let enabledKey = "mailOvernightDraftsEnabled"
    static let disabledAccountsKey = "mailOvernightDraftDisabledAccounts"

    var enabled: Bool
    var disabledAccounts: Set<String>

    init(enabled: Bool = true, disabledAccounts: Set<String> = []) {
        self.enabled = enabled
        self.disabledAccounts = Set(disabledAccounts.map(Self.normalize).filter { !$0.isEmpty })
    }

    static func read(from defaults: UserDefaults = .standard) -> Self {
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        let disabled = defaults.stringArray(forKey: disabledAccountsKey) ?? []
        return Self(enabled: enabled, disabledAccounts: Set(disabled))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(disabledAccounts.sorted(), forKey: Self.disabledAccountsKey)
    }

    func isEnabled(for account: String) -> Bool {
        let key = Self.normalize(account)
        return enabled && !key.isEmpty && !disabledAccounts.contains(key)
    }

    mutating func setEnabled(_ on: Bool) {
        enabled = on
    }

    mutating func setEnabled(_ on: Bool, account: String) {
        let key = Self.normalize(account)
        guard !key.isEmpty else { return }
        if on {
            disabledAccounts.remove(key)
            if !enabled { enabled = true }
        } else {
            disabledAccounts.insert(key)
        }
    }

    func enabledAccounts(from connected: [String]) -> [String] {
        guard enabled else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        for raw in connected {
            let key = Self.normalize(raw)
            guard !key.isEmpty, !disabledAccounts.contains(key), seen.insert(key).inserted else { continue }
            result.append(key)
        }
        return result.sorted()
    }

    private static func normalize(_ account: String) -> String {
        account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
#endif
