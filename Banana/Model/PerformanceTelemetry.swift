import Foundation
import Darwin
import MetricKit
import os
#if canImport(StateReporting)
import StateReporting
#endif

@MainActor
final class PerformanceTelemetry {
    typealias Post = @Sendable (Data) async -> Int?

    struct Waiting: Codable, Equatable {
        var version: String
        var summaries: [PerformanceSummary]
    }

    static let shared = PerformanceTelemetry()
    static let mostVersions = 4
    static let mostPerBatch = 10
    private let defaults: UserDefaults
    private let key = "anonymousPerformanceSummariesV2"
    private let legacyKey = "anonymousPerformanceSummariesV1"
    private var sending: Task<Void, Never>?
    private var scheduled: Task<Void, Never>?
    private var epoch = 0
    private var active: [String: Int] = [:]
    private static let log = MXMetricManager.makeLogHandle(category: "AssistantPerformance")
    private static let configuration: URLSessionConfiguration = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpAdditionalHeaders = ["User-Agent": "BananaPerformance/1"]
        return config
    }()
    private let post: Post
    private let available: @MainActor () -> Bool
    private let version: @MainActor () -> String
    var journal: @MainActor (String) -> Void = { _ in }

    init(defaults: UserDefaults = .standard, post: Post? = nil,
         available: @escaping @MainActor () -> Bool = {
             Telemetry.shared.performanceEnabled && !AppSupport.isPiVerification && !AppSupport.isPiUITest
         },
         version: @escaping @MainActor () -> String = { Telemetry.version }) {
        self.defaults = defaults
        self.post = post ?? Self.servicePost(session: URLSession(configuration: Self.configuration))
        self.available = available
        self.version = version
    }

    private static func servicePost(session: URLSession) -> Post {
        { body in
            guard let host = BananaService.host else { return nil }
            let request = BananaService.request(.performance(body), host: host, session: nil)
            return (try? await session.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        }
    }

    private static let chipInfo: (String, String) = {
        var bytes = [CChar](repeating: 0, count: 128)
        var size = bytes.count
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return ("other", "other") }
        let raw = String(cString: bytes)
        let family = ["M1", "M2", "M3", "M4", "M5"].first { raw.hasPrefix("Apple " + $0) } ?? "other"
        let variant = family == "other" ? "other" : raw.contains("Ultra") ? "ultra" : raw.contains("Max") ? "max" : raw.contains("Pro") ? "pro" : "base"
        return (family, variant)
    }()

    struct Interval {
        let start: ContinuousClock.Instant
        let operation: String
        let signpost: OSSignpostID
        let epoch: Int
    }

    func begin(_ operation: String) -> Interval? {
        guard available(), ["model", "tool", "load", "queue", "turn"].contains(operation) else { return nil }
        let id = OSSignpostID(log: Self.log)
        if operation == "model" { mxSignpost(.begin, log: Self.log, name: "Model", signpostID: id) }
        active[operation, default: 0] += 1
        state(operation, busy: true)
        return Interval(start: .now, operation: operation, signpost: id, epoch: epoch)
    }

    private func state(_ operation: String, busy: Bool) {
        #if canImport(StateReporting)
        if #available(iOS 27, macOS 27, *) {
            let reporter = StateReporter<Never, Never>.reporter(for: "banana.assistant." + operation)
            reporter.reportTransition(to: busy ? "busy" : nil)
        }
        #endif
    }

    func finish(_ interval: Interval?, name: String = "none", outcome: String, inputBytes: Int? = nil, outputBytes: Int? = nil, counts: [String: Int] = [:]) {
        guard let interval else { return }
        if interval.operation == "model" { mxSignpost(.end, log: Self.log, name: "Model", signpostID: interval.signpost) }
        guard interval.epoch == epoch else { return }
        active[interval.operation] = max(0, (active[interval.operation] ?? 1) - 1)
        state(interval.operation, busy: active[interval.operation] != 0)
        var summary = ["operation": interval.operation, "name": name, "outcome": outcome,
                "duration": PerformanceSummary.milliseconds(PerformanceSummary.elapsed(interval.start)),
                "inputBytes": PerformanceSummary.size(inputBytes), "outputBytes": PerformanceSummary.size(outputBytes),
                "hasInput": inputBytes.map { $0 > 0 ? "yes" : "no" } ?? "unknown",
                "hasOutput": outputBytes.map { $0 > 0 ? "yes" : "no" } ?? "unknown"]
        for key in ["modelCalls", "toolCalls"] {
            if let value = counts[key] { summary[key] = PerformanceSummary.calls(value) }
        }
        record(summary)
    }

    func record(_ fields: [String: String]) {
        guard available(), !AppSupport.isPiVerification else { return }
        var fields = fields
        let gib = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        fields["memory"] = gib < 8 ? "lt8" : gib < 16 ? "8-15" : gib < 24 ? "16-23" : gib < 32 ? "24-31" : gib < 64 ? "32-63" : "64+"
        fields["thermal"] = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
        fields["lowPower"] = ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off"
        fields["chip"] = Self.chipInfo.0
        fields["chipClass"] = Self.chipInfo.1
        fields["schema"] = "1"
        add(PerformanceSummary(fields: PerformanceSummary.collectedFields(fields)))
        if scheduled == nil {
            scheduled = Task {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                scheduled = nil
                send()
            }
        }
    }

    private func add(_ summary: PerformanceSummary) {
        let current = version()
        var all = waiting()
        if let index = all.firstIndex(where: { $0.version == current }) {
            let merged = PerformanceSummary.merged(all[index].summaries, summary)
            all[index].summaries = merged.summaries
            if merged.lost > 0 {
                journal("dropped \(merged.lost) count(s) of \(summary.fields["operation"] ?? "?"): \(all[index].summaries.count) kinds or \(PerformanceSummary.mostCount) each are kept")
            }
        } else {
            all.append(Waiting(version: current, summaries: [summary]))
        }
        if all.count > Self.mostVersions {
            let dropped = all.prefix(all.count - Self.mostVersions)
            for old in dropped {
                journal("dropped \(old.summaries.reduce(0) { $0 + $1.count }) count(s) for \(old.version): more than \(Self.mostVersions) versions waiting")
            }
            all.removeFirst(dropped.count)
        }
        keep(all)
    }

    func waiting() -> [Waiting] {
        if let data = defaults.data(forKey: key) {
            guard let stored = try? JSONDecoder().decode([Waiting].self, from: data) else {
                journal("dropped unreadable summaries (\(data.count) B)")
                defaults.removeObject(forKey: key)
                return []
            }
            return stored.map(sanitized).filter { !$0.summaries.isEmpty }
        }
        guard let data = defaults.data(forKey: legacyKey) else { return [] }
        let legacyVersion = defaults.string(forKey: legacyKey + "Version")
        let summaries = (try? JSONDecoder().decode([PerformanceSummary].self, from: data)) ?? []
        defaults.removeObject(forKey: legacyKey)
        defaults.removeObject(forKey: legacyKey + "Version")
        guard let legacyVersion, !summaries.isEmpty else {
            if !summaries.isEmpty { journal("dropped \(summaries.count) summaries kept without a version") }
            return []
        }
        let migrated = [sanitized(Waiting(version: legacyVersion, summaries: summaries))].filter { !$0.summaries.isEmpty }
        keep(migrated)
        return migrated
    }

    private func sanitized(_ waiting: Waiting) -> Waiting {
        let valid = waiting.summaries.filter { (1...PerformanceSummary.mostCount).contains($0.count) }
        if valid.count < waiting.summaries.count {
            journal("dropped \(waiting.summaries.count - valid.count) summaries for \(waiting.version) with an impossible count")
        }
        return Waiting(version: waiting.version,
                       summaries: valid.map { PerformanceSummary(fields: PerformanceSummary.collectedFields($0.fields), count: $0.count) })
    }

    private func keep(_ all: [Waiting]) {
        let left = all.filter { !$0.summaries.isEmpty }
        if left.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(left) {
            defaults.set(data, forKey: key)
        }
    }

    func send() {
        guard available(), sending == nil else { return }
        guard let oldest = waiting().first else { return }
        let batch = Array(oldest.summaries.prefix(Self.mostPerBatch))
        let generation = epoch
        sending = Task {
            let sent = await deliver(batch, version: oldest.version, generation: generation)
            guard generation == epoch else { return }
            sending = nil
            if sent, !waiting().isEmpty { send() }
        }
    }

    func settled() async {
        while let task = sending { await task.value }
    }

    private func body(_ batch: [PerformanceSummary], version: String) -> Data? {
        let reports = batch.compactMap { item -> DiagnosticReport? in
            var payload: [String: Any] = item.fields
            payload["count"] = item.count
            guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
            return DiagnosticReport(kind: "performance", signature: nil, payload: data)
        }
        return DiagnosticOutbox.body(reports, platform: Telemetry.platform, channel: Telemetry.channel,
                                     version: version, os: String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion))
    }

    private func deliver(_ batch: [PerformanceSummary], version: String, generation: Int) async -> Bool {
        guard let body = body(batch, version: version) else {
            subtract(batch, version: version)
            journal("dropped \(batch.count) summaries for \(version): they could not be encoded")
            return true
        }
        let status = await post(body)
        guard generation == epoch else { return false }
        switch status {
        case let code? where (200..<300).contains(code):
            subtract(batch, version: version)
            journal("sent \(batch.reduce(0) { $0 + $1.count }) count(s) in \(batch.count) summaries for \(version)")
            return true
        case let code? where code == 400 || code == 413:
            if batch.count > 1 {
                journal("the service answered \(code) to \(batch.count) summaries for \(version): sending them in halves")
                let half = batch.count / 2
                guard await deliver(Array(batch[..<half]), version: version, generation: generation) else { return false }
                return await deliver(Array(batch[half...]), version: version, generation: generation)
            }
            subtract(batch, version: version)
            journal("dropped \(batch[0].count) count(s) of \(batch[0].fields["operation"] ?? "?") for \(version): the service answered \(code)")
            return true
        default:
            journal("failed (\(status.map { "answered \($0)" } ?? "no answer")), keeping summaries for \(version)")
            return false
        }
    }

    private func subtract(_ batch: [PerformanceSummary], version: String) {
        var all = waiting()
        guard let entry = all.firstIndex(where: { $0.version == version }) else { return }
        for item in batch {
            if let index = all[entry].summaries.firstIndex(where: { $0.fields == item.fields }) {
                all[entry].summaries[index].count -= item.count
                if all[entry].summaries[index].count <= 0 { all[entry].summaries.remove(at: index) }
            }
        }
        keep(all)
    }

    func stop() {
        epoch += 1
        scheduled?.cancel()
        scheduled = nil
        sending?.cancel()
        sending = nil
        let dropped = waiting().reduce(0) { $0 + $1.summaries.reduce(0) { $0 + $1.count } }
        keep([])
        if dropped > 0 { journal("dropped \(dropped) count(s): performance sharing stopped") }
        for operation in active.keys { state(operation, busy: false) }
        active.removeAll()
    }
}
