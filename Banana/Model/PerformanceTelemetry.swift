import Foundation
import Darwin
import MetricKit
import os
#if canImport(StateReporting)
import StateReporting
#endif

@MainActor
final class PerformanceTelemetry {
    static let shared = PerformanceTelemetry()
    private let defaults: UserDefaults
    private let key = "anonymousPerformanceSummariesV1"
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
    private let session: URLSession
    private let available: @MainActor () -> Bool

    init(defaults: UserDefaults = .standard, session: URLSession? = nil,
         available: @escaping @MainActor () -> Bool = {
             Telemetry.shared.performanceEnabled && !AppSupport.isPiVerification && !AppSupport.isPiUITest
         }) {
        self.defaults = defaults
        self.session = session ?? URLSession(configuration: Self.configuration)
        self.available = available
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
        keep(PerformanceSummary.merged(waiting(), PerformanceSummary(fields: PerformanceSummary.collectedFields(fields))))
        if scheduled == nil {
            scheduled = Task {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                scheduled = nil
                send()
            }
        }
    }

    private func waiting() -> [PerformanceSummary] {
        guard defaults.string(forKey: key + "Version") == Telemetry.version,
              let data = defaults.data(forKey: key), data.count <= 262144 else { return [] }
        return Array(((try? JSONDecoder().decode([PerformanceSummary].self, from: data)) ?? [])
            .filter { (1...10000).contains($0.count) }
            .map { PerformanceSummary(fields: PerformanceSummary.collectedFields($0.fields), count: $0.count) }.prefix(128))
    }

    private func keep(_ items: [PerformanceSummary]) {
        if items.isEmpty {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: key + "Version")
        } else if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: key)
            defaults.set(Telemetry.version, forKey: key + "Version")
        }
    }

    func send() {
        guard available(), sending == nil, let host = BananaService.host else { return }
        let batch = Array(waiting().prefix(10))
        guard !batch.isEmpty else { return }
        let reports = batch.compactMap { item -> DiagnosticReports.Report? in
            var payload: [String: Any] = item.fields
            payload["count"] = item.count
            guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
            return DiagnosticReports.Report(kind: "performance", signature: nil, payload: data)
        }
        guard let body = DiagnosticReports.body(reports, platform: Telemetry.platform, channel: Telemetry.channel,
            version: Telemetry.version, os: String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)) else { return }
        let request = BananaService.request(.performance(body), host: host, session: nil)
        let generation = epoch
        sending = Task {
            let status = (try? await session.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
            guard generation == epoch else { return }
            sending = nil
            guard let status, [204, 400, 413].contains(status) else { return }
            var left = waiting()
            for item in batch {
                if let index = left.firstIndex(where: { $0.fields == item.fields }) {
                    left[index].count -= item.count
                    if left[index].count <= 0 { left.remove(at: index) }
                }
            }
            keep(left)
            if status == 204, !left.isEmpty { send() }
        }
    }

    func stop() {
        epoch += 1
        scheduled?.cancel()
        scheduled = nil
        sending?.cancel()
        sending = nil
        keep([])
        for operation in active.keys { state(operation, busy: false) }
        active.removeAll()
    }
}
