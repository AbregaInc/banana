import Foundation
import os

enum LaunchClock {
    private static let log = Logger(subsystem: "com.boris.banana", category: "launch")

    private static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let tv = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }()

    nonisolated(unsafe) private static var seen = Set<String>()
    private static let lock = NSLock()

    static func mark(_ name: StaticString) {
        let key = "\(name)"
        lock.lock()
        let isFirst = seen.insert(key).inserted
        lock.unlock()
        guard isFirst else { return }
        let ms = Int(Date().timeIntervalSince(processStart) * 1000)
        log.notice("⏱ \(key, privacy: .public) +\(ms)ms")
        PlaybackDiagnostics.shared.log("⏱ \(key)", "+\(ms)ms")
    }
}
