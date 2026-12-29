import Foundation

struct SyncAccountBinding {
    static let key = "spaceSyncAccount"
    static let testFlightKey = "spaceSyncAccount.testflight"

    static let current = SyncAccountBinding(
        defaults: .standard,
        sharesSettingsWithStable: Bundle.main.object(forInfoDictionaryKey: "BananaReleaseChannel") as? String == "testflight",
        hasSyncedHere: { FileManager.default.fileExists(atPath: RecordMirror.url(account: $0).path(percentEncoded: false)) })

    let defaults: UserDefaults
    let sharesSettingsWithStable: Bool
    let hasSyncedHere: (String) -> Bool

    var account: String? {
        let shared = defaults.string(forKey: Self.key)
        guard sharesSettingsWithStable else { return shared }
        return defaults.string(forKey: Self.testFlightKey) ?? shared.flatMap { hasSyncedHere($0) ? $0 : nil }
    }

    func change(signingInAs new: String) -> SyncAccountChange? {
        if let account {
            return account == new ? nil : SyncAccountChange(from: account, to: new, origin: .thisApp)
        }
        guard sharesSettingsWithStable, let other = defaults.string(forKey: Self.key), other != new else { return nil }
        return SyncAccountChange(from: other, to: new, origin: .stableApp)
    }

    func bind(_ account: String) {
        defaults.set(account, forKey: sharesSettingsWithStable ? Self.testFlightKey : Self.key)
    }

    func bindAfterClearing(_ account: String) {
        bind(account)
        defaults.set(account, forKey: Self.key)
    }

    func forget(_ account: String) {
        let keys = sharesSettingsWithStable ? [Self.testFlightKey, Self.key] : [Self.key]
        for key in keys where defaults.string(forKey: key) == account { defaults.removeObject(forKey: key) }
    }
}

struct SyncAccountChange: Equatable {
    enum Origin { case thisApp, stableApp }

    var from: String
    var to: String
    var origin: Origin
}
