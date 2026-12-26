import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

enum Intelligence {

    enum Need: Equatable, Sendable {
        case structuring
        case knowledge
        case vision
    }

    enum Route: Equatable, Sendable {
        case cloud
        case device
        case none
    }

    struct Availability: Equatable, Sendable {
        var deviceAvailable = false
        var deviceSupportsVision = false
        var cloudAvailable = false
        var cloudQuotaReached = false

        static let deviceOnly = Availability(deviceAvailable: true)
        static let nothing = Availability()

        var cloudUsable: Bool { cloudAvailable && !cloudQuotaReached }
    }

    static func route(_ need: Need, given availability: Availability) -> Route {
        switch need {
        case .vision:
            if availability.cloudUsable { return .cloud }
            if availability.deviceAvailable && availability.deviceSupportsVision { return .device }
            return .none

        case .knowledge:
            if availability.cloudUsable { return .cloud }
            if availability.deviceAvailable { return .device }
            return .none

        case .structuring:
            if availability.deviceAvailable { return .device }
            if availability.cloudUsable { return .cloud }
            return .none
        }
    }
}

extension Intelligence {
    static func privacyNote(for availability: Availability, device: String = DeviceRole.current.name) -> String {
        availability.cloudUsable
            ? "Read on this \(device), or by Apple’s Private Cloud Compute for anything it can’t place on its own."
            : "Nothing leaves this \(device)."
    }

    static func progressNote(for route: Route, device: String = DeviceRole.current.name) -> String {
        route == .cloud ? "Reading that with Apple Intelligence…" : "Reading that on this \(device)…"
    }

    static var privacyNote: String { privacyNote(for: current) }
}

extension Intelligence {
    static var current: Availability {
        #if canImport(FoundationModels)
        var availability = Availability()
        availability.deviceAvailable = SystemLanguageModel.default.availability == .available

        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
            availability.deviceSupportsVision =
                SystemLanguageModel.default.capabilities.contains(.vision)
            let cloud = PrivateCloudComputeLanguageModel()
            availability.cloudAvailable = cloud.isAvailable && CloudModelGuard.entitled && !CloudModelGuard.isBlocked
            availability.cloudQuotaReached = cloud.quotaUsage.isLimitReached
        }
        return availability
        #else
        return .nothing
        #endif
    }
}

#if canImport(FoundationModels)
extension Intelligence {
    static func session(for need: Need,
                        instructions: String,
                        tools: [any Tool] = [],
                        availability: Availability = Intelligence.current)
    -> (session: LanguageModelSession, route: Route)? {
        switch route(need, given: availability) {
        case .none:
            return nil
        case .cloud:
            if #available(iOS 27.0, macOS 27.0, visionOS 27.0, watchOS 27.0, *) {
                return (LanguageModelSession(model: PrivateCloudComputeLanguageModel(), tools: tools,
                                             instructions: instructions), .cloud)
            }
            return (LanguageModelSession(tools: tools, instructions: instructions), .device)
        case .device:
            return (LanguageModelSession(tools: tools, instructions: instructions), .device)
        }
    }

    static func promptCharacterBudget(forContextTokens tokens: Int) -> Int {
        max(1_000, (tokens / 2) * 7 / 2)
    }

    static func contextTokens(for route: Route) -> Int {
        switch route {
        case .none: return 0
        case .cloud: return 32_768
        case .device: return SystemLanguageModel.default.contextSize
        }
    }

    static func promptCharacterBudget(for route: Route) -> Int {
        guard route != .none else { return 0 }
        return promptCharacterBudget(forContextTokens: contextTokens(for: route))
    }
}
#endif

extension Intelligence {
    static func withTimeout<T: Sendable>(
        seconds: UInt64, route: Route = .device, operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await guardingCloud(route) { try await withTimeout(seconds: seconds, operation) }
    }

    static func guardingCloud<T>(_ route: Route, _ call: () async throws -> T) async rethrows -> T {
        let start = ContinuousClock.now
        do {
            if route == .cloud { CloudModelGuard.begin() }
            defer { if route == .cloud { CloudModelGuard.end() } }
            let result = try await call()
            recordGeneration(route, since: start, outcome: Task.isCancelled ? "cancelled" : "success")
            return result
        } catch {
            recordGeneration(route, since: start, outcome: Task.isCancelled || error is CancellationError ? "cancelled" : "failure")
            throw error
        }
    }

    private static func recordGeneration(_ route: Route, since start: ContinuousClock.Instant, outcome: String) {
        let elapsed = Int(PerformanceSummary.elapsed(start))
        Task { @MainActor in
            PerformanceTelemetry.shared.feature(.structuredGeneration, outcome: outcome, durationMs: elapsed,
                                                source: route == .cloud ? .appleCloud : .appleDevice)
        }
    }

    private static func withTimeout<T: Sendable>(
        seconds: UInt64, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw TimedOut()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw TimedOut() }
            return result
        }
    }

    struct TimedOut: Error {}
}

enum CloudModelGuard {
    static var entitled: Bool { isEntitled(flag: Bundle.main.object(forInfoDictionaryKey: "BananaPrivateCloudCompute")) }

    static func isEntitled(flag: Any?) -> Bool { (flag as? Bool) == true }

    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }
    private static var inFlightURL: URL { directory.appending(path: "cloud-model-call-in-flight") }
    private static var blockedURL: URL { directory.appending(path: "cloud-model-blocked-os") }

    static var osBuild: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static var isBlocked: Bool {
        (try? String(contentsOf: blockedURL, encoding: .utf8)) == osBuild
    }

    @discardableResult
    static func checkAtLaunch() -> Bool {
        guard FileManager.default.fileExists(atPath: inFlightURL.path(percentEncoded: false)) else { return false }
        try? FileManager.default.removeItem(at: inFlightURL)
        try? osBuild.write(to: blockedURL, atomically: true, encoding: .utf8)
        return true
    }

    static func begin() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data().write(to: inFlightURL)
    }

    static func end() {
        try? FileManager.default.removeItem(at: inFlightURL)
    }
}

