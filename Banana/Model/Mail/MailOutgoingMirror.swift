import Foundation

enum MailOutgoingMirror {
    static let key = "mailOutgoingWork"

    static func isSet(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    static func record(_ waiting: Bool, in defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: key) != waiting else { return }
        defaults.set(waiting, forKey: key)
    }
}
