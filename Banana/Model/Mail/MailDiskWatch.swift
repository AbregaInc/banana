#if !BANANA_PUBLIC
import Foundation

final class MailDiskWatch: @unchecked Sendable {

    private let floor: Int64
    private let clock: MailClock
    private let freeBytes: @Sendable () -> Int64

    private let lock = NSLock()
    private var answer = MailDiskState.ok
    private var lastRead: Date?
    private var written: Int64 = 0

    init(floor: Int64, clock: MailClock, freeBytes: @escaping @Sendable () -> Int64) {
        self.floor = floor
        self.clock = clock
        self.freeBytes = freeBytes
    }

    func state() -> MailDiskState {
        MailMainQueueGuard.requireOffMainQueue("MailDiskWatch.state", store: nil)

        lock.lock(); defer { lock.unlock() }
        let now = clock.now
        if isTimeToRead(now: now) {
            answer = MailDiskRules.state(free: freeBytes(), floor: floor, was: answer)
            lastRead = now
            written = 0
        }
        return answer
    }

    func wrote(_ bytes: Int64) {
        lock.lock(); defer { lock.unlock() }
        written += max(0, bytes)
    }

    private func isTimeToRead(now: Date) -> Bool {
        guard let lastRead else { return true }
        let seconds = now.timeIntervalSince(lastRead)
        return seconds < 0 || MailDiskRules.shouldReadFreeSpace(secondsSinceLastRead: seconds,
                                                                 bytesWrittenSinceLastRead: written)
    }
}

#endif
