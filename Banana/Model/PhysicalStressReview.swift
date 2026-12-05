import Foundation

#if STRESS_DEVICE_AUDIT && !DEBUG
#error("STRESS_DEVICE_AUDIT requires DEBUG fixture and provider-write guards")
#endif

enum PhysicalStressReview {
    static let bundleIdentifier = "com.boris.banana.stressreview"

    static func permits(arguments: [String], bundleID: String?) -> Bool {
        let surfaces = ["--plan", "--mail", "--notes", "--library"].filter(arguments.contains)
        guard bundleID == bundleIdentifier,
              arguments.contains("--disable-icloud"),
              surfaces.count == 1,
              arguments.contains("--stress-actionable-calendar"),
              let index = arguments.firstIndex(of: "--stress-days"),
              arguments.indices.contains(index + 1),
              let days = Int(arguments[index + 1]), (1...365).contains(days) else { return false }
        return !arguments.contains("--day-real-calendar")
            && !arguments.contains("--verify-timeline")
            && !arguments.contains("--occurrences")
    }

    static func requireValidLaunch() {
        precondition(permits(arguments: ProcessInfo.processInfo.arguments,
                             bundleID: Bundle.main.bundleIdentifier),
                     "Physical stress review requires its isolated app identity and guarded fixture launch")
    }
}
