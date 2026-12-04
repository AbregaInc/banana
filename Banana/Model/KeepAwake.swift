#if os(iOS)
import UIKit

@MainActor
enum KeepAwake {
    private static var holders = 0

    static func acquire() {
        holders += 1
        UIApplication.shared.isIdleTimerDisabled = true
    }

    static func release() {
        assert(holders > 0, "KeepAwake.release() without a matching acquire() — an unbalanced release would clear another holder's assertion")
        holders = max(0, holders - 1)
        if holders == 0 { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

@MainActor
final class AppBackgroundTask {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(named name: String, expired: (@MainActor () -> Void)? = nil) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                expired?()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
