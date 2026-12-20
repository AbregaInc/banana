#if !BANANA_PUBLIC
import Foundation

struct SystemMailClock: MailClock {

    init() {}

    var now: Date { Date() }

    func sleep(until deadline: Date) async throws {
        while true {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSince(now)
            if remaining <= 0 { return }
            try await Task.sleep(for: .seconds(remaining), clock: ContinuousClock())
        }
    }
}

#endif
