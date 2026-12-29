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

struct MailOvernightAccountRotation: Codable {
    private let nightStart: Date
    private let offset: Int

    static func resume(_ data: Data?, night: MailDraftNight) -> Self {
        guard let data, let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.nightStart == night.start, saved.offset >= 0 else {
            return Self(nightStart: night.start, offset: 0)
        }
        return saved
    }

    func order(_ accounts: [String]) -> [String] {
        guard accounts.count > 1 else { return accounts }
        let start = offset % accounts.count
        return Array(accounts.dropFirst(start) + accounts.prefix(start))
    }

    func afterMemoryPause(count: Int) -> Data? {
        guard count > 1 else { return nil }
        let next = (offset % count + 1) % count
        return try? JSONEncoder().encode(Self(nightStart: nightStart, offset: next))
    }
}

struct MailOvernightScan: Codable {
    let nightStart: Date
    var before: MailOrderKey?
    var notBefore: Date?
    var processed = Set<MailMessageID>()
    var failures: [MailMessageID: Int]?
    var failedMessages: Set<MailMessageID>?

    mutating func attempted(_ message: MailMessageID, failed: Bool, limit: Int) {
        var counts = failures ?? [:]
        counts[message, default: 0] += 1
        if failed || counts[message, default: 0] >= limit {
            if failedMessages == nil { failedMessages = [] }
            failedMessages?.insert(message)
        }
        if counts[message, default: 0] >= limit {
            counts[message] = nil
            processed.insert(message)
        }
        failures = counts.isEmpty ? nil : counts
    }

    mutating func completed(_ message: MailMessageID) {
        processed.insert(message)
        failures?[message] = nil
        failedMessages?.remove(message)
    }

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
    var ruleSkipped = 0
    var ruleAbstained = 0
    var abstained = 0
    var noRecipient = 0

    var noReply: Int { notNeeded + ruleSkipped }
    var skipped: Int { ruleAbstained + abstained + noRecipient }

    func line(account: String, model: String) -> String? {
        let parts = [(drafted, "drafted"), (notNeeded, "no reply needed"),
                     (ruleSkipped, "rule skipped"), (ruleAbstained, "rule abstained"),
                     (abstained, "model abstained"), (noRecipient, "no recipient"), (needsOwner, "needs you"), (failed, "failed")]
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
    var nightStart: Date? = nil
    var memoryDeferred: Bool? = nil
    var skipped: Int? = nil

    func accumulating(_ previous: Self?) -> Self {
        guard let previous, let nightStart, nightStart == previous.nightStart else { return self }
        var result = self
        result.drafted += previous.drafted
        result.notNeeded += previous.notNeeded
        result.needsOwner += previous.needsOwner
        if let count = previous.skipped { result.skipped = (result.skipped ?? 0) + count }
        return result
    }

    var hasActivity: Bool {
        hasNewResult || notNeeded > 0 || (skipped ?? 0) > 0
    }

    func preservesDismissal(of previous: Self?) -> Bool {
        guard let nightStart, nightStart == previous?.nightStart else { return false }
        return !hasNewResult
    }

    private var hasNewResult: Bool {
        memoryDeferred == true || drafted > 0 || needsOwner > 0 || hasFailures
    }

    var hasFailures: Bool {
        failed > 0 || !errors.isEmpty
    }

    var deliveryStatusText: String? {
        var delivery = self
        delivery.needsOwner = 0
        return delivery.statusText
    }

    var statusText: String? {
        var parts: [String] = []
        if drafted > 0 { parts.append(drafted == 1 ? "1 draft" : "\(drafted) drafts") }
        if needsOwner > 0 { parts.append(needsOwner == 1 ? "1 needs review" : "\(needsOwner) need review") }
        if failed > 0 { parts.append(failed == 1 ? "1 failed" : "\(failed) failed") }
        if memoryDeferred == true { parts.append("paused for memory") }
        if parts.isEmpty, let firstError = errors.first, !firstError.isEmpty {
            return "Overnight drafting failed · \(firstError)"
        }
        if let skipped, skipped > 0 { parts.append("\(skipped) skipped") }
        guard !parts.isEmpty else { return nil }
        let prefix = hasFailures || (drafted == 0 && needsOwner == 0) ? "Overnight drafting: " : "Overnight drafts: "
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
