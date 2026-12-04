import Foundation

enum MenuBarAgendaSetting {
    static let key = "menuBarAgendaEnabled"
    static let legacyKey = "menuBarAgenda.enabled"

    static func migrateLegacyKey(in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: key) == nil,
              let old = defaults.object(forKey: legacyKey) as? Bool else { return }
        defaults.set(old, forKey: key)
    }
}
