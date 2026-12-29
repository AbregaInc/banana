import Combine
import Foundation

@MainActor
final class SpaceSyncQuestions: ObservableObject {
    static let shared = SpaceSyncQuestions()

    static let consentVersion = "health-2026-10-19"

    @Published var askingConsent = false
    @Published private(set) var consentGiven = false { didSet { if consentGiven != oldValue { consentChanged(consentGiven) } } }
    var consentChanged: (Bool) -> Void = { _ in }
    @Published private(set) var engineRunning = false
    @Published var blockedTypes: Set<String> = []
    var historyBlocked: Bool { !blockedTypes.isEmpty }
    @Published private(set) var declinedChange: SyncAccountChange?
    @Published private(set) var sending = false
    @Published private(set) var pendingConsent: Bool?
    @Published var askingAccountChange = false
    @Published var askingDataOwner = false

    private let defaults: UserDefaults
    private var account: String?
    var hasHealthData: () -> Bool = { false }
    private lazy var consent: HealthConsentSender = {
        let sender = HealthConsentSender(
            defaults: defaults,
            send: { on in await BananaAccount.shared.setHealthConsent(on, version: SpaceSyncQuestions.consentVersion) },
            confirmed: { [weak self] on in
                if on { await MoveOver.grantHealthConsent() } else { await MoveOver.withdrawHealthConsent() }
                self?.consentGiven = on
            },
            journal: { PlaybackDiagnostics.shared.log("☁️ space", $0) })
        sender.changed = { [weak self, weak sender] in
            guard let self, let sender else { return }
            if self.sending != sender.sending { self.sending = sender.sending }
            if self.pendingConsent != sender.pending { self.pendingConsent = sender.pending }
        }
        return sender
    }()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var consentShown: Bool { pendingConsent ?? consentGiven }

    func engineStarted(account: String, consent: Bool) {
        self.account = account
        engineRunning = true
        declinedChange = nil
        consentGiven = consent
        consentChanged(consent)
        MoveOver.onHealthConsentChanged = { [weak self] granted in
            Task { @MainActor in
                self?.consentGiven = granted
                if granted { self?.askingConsent = false }
            }
        }
        self.consent.use(account: account)
    }

    func engineStopped() {
        account = nil
        engineRunning = false
        blockedTypes.removeAll()
        askingConsent = false
        consent.use(account: nil)
    }

    func resendConsent() {
        consent.resend()
    }

    nonisolated static func appliesToBuild() -> Bool { AppModule.healthConsentApplies() && FeatureAccessStore.fitnessAllowed }

    private func askedKey(_ account: String) -> String { "spaceSync.healthConsentAsked.\(account)" }

    func healthWaiting() {
        guard hasHealthData() else { return }
        askIfDue()
    }

    func healthUsed() {
        askIfDue()
    }

    private func askIfDue() {
        guard SpaceSyncFlag.isOn, Self.appliesToBuild(), let account, !consentGiven, !sending, !askingConsent,
              consent.pending(for: account) == nil, !defaults.bool(forKey: askedKey(account)) else { return }
        askingConsent = true
    }

    func answerConsent(_ yes: Bool) {
        askingConsent = false
        if let account { defaults.set(true, forKey: askedKey(account)) }
        if yes { setConsent(true) }
    }

    func setConsent(_ on: Bool) {
        guard let account else { return }
        consent.answer(on, account: account)
    }

    private(set) var accountChange: SyncAccountChange?
    private func declinedKey(_ account: String) -> String { "spaceSync.accountChangeDeclined.\(account)" }

    @discardableResult
    func accountChanged(_ change: SyncAccountChange) -> Bool {
        guard !defaults.bool(forKey: declinedKey(change.to)) else {
            declinedChange = change
            return false
        }
        accountChange = change
        switch change.origin {
        case .thisApp: askingAccountChange = true
        case .stableApp: askingDataOwner = true
        }
        return true
    }

    enum AccountChangeAnswer { case keep, clear, dontSync }

    func answerAccountChange(_ answer: AccountChangeAnswer) {
        askingAccountChange = false
        askingDataOwner = false
        guard let change = accountChange else { return }
        accountChange = nil
        switch answer {
        case .keep:
            SpaceSyncLaunch.keepDataThenStart(as: change.to)
        case .clear:
            SpaceSyncLaunch.clearDeviceThenStart(from: change.from, to: change.to)
        case .dontSync:
            defaults.set(true, forKey: declinedKey(change.to))
            declinedChange = change
            PlaybackDiagnostics.shared.log("☁️ space", "another account: the person chose not to sync it here")
        }
    }

    func askAgain() {
        guard let change = declinedChange else { return }
        defaults.removeObject(forKey: declinedKey(change.to))
        declinedChange = nil
        accountChanged(change)
    }
}
