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
    @Published private(set) var declinedChange: (from: String, to: String)?
    @Published private(set) var sending = false
    @Published var askingAccountChange = false

    private let defaults: UserDefaults
    private var account: String?
    var hasHealthData: () -> Bool = { false }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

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
    }

    func engineStopped() {
        account = nil
        engineRunning = false
        askingConsent = false
    }

    nonisolated static func appliesToBuild() -> Bool { AppModule.healthConsentApplies() }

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
              !defaults.bool(forKey: askedKey(account)) else { return }
        askingConsent = true
    }

    func answerConsent(_ yes: Bool) {
        askingConsent = false
        if let account { defaults.set(true, forKey: askedKey(account)) }
        if yes { setConsent(true) }
    }

    func setConsent(_ on: Bool) {
        guard !sending, account != nil else { return }
        sending = true
        Task { @MainActor in
            defer { sending = false }
            guard await BananaAccount.shared.setHealthConsent(on, version: Self.consentVersion) else {
                PlaybackDiagnostics.shared.log("☁️ space", "the Health consent didn't reach the service; nothing changed")
                return
            }
            if on {
                await MoveOver.grantHealthConsent()
            } else {
                await MoveOver.withdrawHealthConsent()
            }
            consentGiven = on
            PlaybackDiagnostics.shared.log("☁️ space", on ? "Health consent given" : "Health consent withdrawn")
        }
    }

    private(set) var accountChange: (from: String, to: String)?
    private func declinedKey(_ account: String) -> String { "spaceSync.accountChangeDeclined.\(account)" }

    @discardableResult
    func accountChanged(from old: String, to new: String) -> Bool {
        guard !defaults.bool(forKey: declinedKey(new)) else {
            declinedChange = (old, new)
            return false
        }
        accountChange = (old, new)
        askingAccountChange = true
        return true
    }

    func answerAccountChange(clear: Bool) {
        askingAccountChange = false
        guard let change = accountChange else { return }
        accountChange = nil
        if clear {
            SpaceSyncLaunch.clearDeviceThenStart(from: change.from, to: change.to)
        } else {
            defaults.set(true, forKey: declinedKey(change.to))
            declinedChange = change
            PlaybackDiagnostics.shared.log("☁️ space", "another account: the person chose not to sync it here")
        }
    }

    func askAgain() {
        guard let change = declinedChange else { return }
        defaults.removeObject(forKey: declinedKey(change.to))
        declinedChange = nil
        accountChanged(from: change.from, to: change.to)
    }
}
