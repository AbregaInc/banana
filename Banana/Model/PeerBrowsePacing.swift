#if BANANA_MODULE_PODCASTS
import Foundation

enum PeerBrowsePacing {
    static let linger: TimeInterval = 20
    static let restartGap: TimeInterval = 2
    static let requestTimeout: TimeInterval = 0.75
    static let settingsWindow: TimeInterval = 8

    static func needsBrowser(pending: Bool, settings: PeerSettingsDelivery, now: Date, inBackground: Bool) -> Bool {
        guard !inBackground else { return false }
        return pending || settings.wantsBrowser(now: now)
    }

    static func startDelay(now: Date, lastStopped: Date?) -> TimeInterval {
        guard let lastStopped else { return 0 }
        return max(0, restartGap - now.timeIntervalSince(lastStopped))
    }
}

struct PeerSettingsDelivery: Equatable {
    private(set) var until: Date?
    private(set) var owed = false

    mutating func broadcast(now: Date, inBackground: Bool) {
        if inBackground {
            owed = true
        } else {
            owed = false
            until = now.addingTimeInterval(PeerBrowsePacing.settingsWindow)
        }
    }

    mutating func enteredForeground(now: Date) -> Bool {
        guard owed else { return false }
        owed = false
        until = now.addingTimeInterval(PeerBrowsePacing.settingsWindow)
        return true
    }

    mutating func enteredBackground(now: Date) {
        if wantsBrowser(now: now) { owed = true }
        until = nil
    }

    func wantsBrowser(now: Date) -> Bool {
        until.map { $0 > now } ?? false
    }
}
#endif
