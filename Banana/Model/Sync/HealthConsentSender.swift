import Foundation

@MainActor
final class HealthConsentSender {
    typealias Send = @MainActor (Bool) async -> Bool
    typealias Confirmed = @MainActor (Bool) async -> Void

    private let defaults: UserDefaults
    private let send: Send
    private let confirmed: Confirmed
    private let journal: @MainActor (String) -> Void
    private var account: String?
    private(set) var sending = false
    var changed: @MainActor () -> Void = {}
    private let delay: (Int) -> TimeInterval
    private let sleep: UploadRetry.Sleep
    private lazy var retry = UploadRetry(delay: delay, sleep: sleep) { [weak self] in await self?.deliver() ?? true }

    init(defaults: UserDefaults = .standard,
         delay: @escaping (Int) -> TimeInterval = { RetryPause.delay(streak: $0, jitter: RetryPause.jitter()) },
         sleep: @escaping UploadRetry.Sleep = { try? await Task.sleep(for: .seconds($0)) },
         send: @escaping Send, confirmed: @escaping Confirmed, journal: @escaping @MainActor (String) -> Void = { _ in }) {
        self.defaults = defaults
        self.send = send
        self.confirmed = confirmed
        self.journal = journal
        self.delay = delay
        self.sleep = sleep
    }

    static func pendingKey(_ account: String) -> String { "spaceSync.healthConsentPending.\(account)" }

    func pending(for account: String) -> Bool? {
        defaults.object(forKey: Self.pendingKey(account)) as? Bool
    }

    var pending: Bool? { account.flatMap(pending(for:)) }

    func use(account: String?) {
        guard self.account != account else { return resend() }
        self.account = account
        retry.stop()
        changed()
        resend()
    }

    func answer(_ on: Bool, account: String) {
        defaults.set(on, forKey: Self.pendingKey(account))
        journal("Health consent \(on ? "given" : "withdrawn") here: saved, sending")
        if self.account != account {
            self.account = account
            retry.stop()
        }
        changed()
        retry.now()
    }

    func resend() {
        guard pending != nil else { return }
        retry.now()
    }

    func settled() async {
        await retry.settled()
    }

    private func deliver() async -> Bool {
        while let account, let on = pending(for: account) {
            sending = true
            changed()
            let reached = await send(on)
            sending = false
            changed()
            guard reached else {
                journal("Health consent \(on ? "given" : "withdrawn") didn't reach the service: kept, sending again later (try \(retry.failures + 1))")
                return false
            }
            guard self.account == account else { return true }
            guard pending(for: account) == on else { continue }
            defaults.removeObject(forKey: Self.pendingKey(account))
            await confirmed(on)
            journal("Health consent \(on ? "given" : "withdrawn"): the service has it")
            changed()
        }
        return true
    }
}
