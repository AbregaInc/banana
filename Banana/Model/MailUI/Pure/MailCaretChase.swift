#if !BANANA_PUBLIC
import Foundation

enum MailCaretChase {
    static let attempts = 60
    static let turn: Duration = .milliseconds(16)

    @MainActor
    @discardableResult
    static func run(isWanted: () -> Bool, isThere: () -> Bool, ask: () -> Void, landed: () -> Void,
                    pause: () async -> Void = { try? await Task.sleep(for: MailCaretChase.turn) }) async -> Int {
        var asks = 0
        await pause()
        while isWanted() {
            if isThere() {
                landed()
                return asks
            }
            guard asks < attempts else { return asks }
            ask()
            asks += 1
            await pause()
        }
        return asks
    }
}

#endif
