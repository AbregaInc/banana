import Foundation
import MetricKit

@MainActor
final class DiagnosticReports: NSObject, MXMetricManagerSubscriber {
    static let shared = DiagnosticReports()
    private var started = false
    private var sending = false

    static func start() {
        guard !shared.started else { return }
        shared.started = true
        MXMetricManager.shared.add(shared)
        shared.send()
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let reports = payloads.flatMap(Self.reports(from:))
        Task { @MainActor in
            self.add(reports)
            Self.onDiagnostics?(reports)
        }
    }

    static var onDiagnostics: (([Report]) -> Void)?

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        let reports = payloads.map { Report(kind: "metrics", signature: nil, payload: $0.jsonRepresentation()) }
        Task { @MainActor in self.add(reports) }
    }

    struct Report: Codable, Equatable {
        var kind: String
        var signature: String?
        var payload: Data
    }

    nonisolated static func reports(from payload: MXDiagnosticPayload) -> [Report] {
        var out: [Report] = []
        for d in payload.crashDiagnostics ?? [] {
            let signature = [d.exceptionType.map { "type \($0)" }, d.signal.map { "signal \($0)" },
                             d.exceptionCode.map { "code \($0)" }, d.terminationReason]
                .compactMap { $0 }.joined(separator: " · ")
            out.append(Report(kind: "crash", signature: signature.isEmpty ? nil : String(signature.prefix(200)),
                              payload: d.jsonRepresentation()))
        }
        for d in payload.hangDiagnostics ?? [] {
            out.append(Report(kind: "hang", signature: nil, payload: d.jsonRepresentation()))
        }
        for d in payload.cpuExceptionDiagnostics ?? [] {
            out.append(Report(kind: "cpu", signature: nil, payload: d.jsonRepresentation()))
        }
        for d in payload.diskWriteExceptionDiagnostics ?? [] {
            out.append(Report(kind: "disk", signature: nil, payload: d.jsonRepresentation()))
        }
        return out
    }

    nonisolated static let mostWaiting = 20
    nonisolated static let mostPayload = 60_000

    private var outbox: URL { AppSupport.directory.appendingPathComponent("diagnostics-outbox.json") }

    private func waiting() -> [Report] {
        (try? Data(contentsOf: outbox)).flatMap { try? JSONDecoder().decode([Report].self, from: $0) } ?? []
    }

    private func keep(_ reports: [Report]) {
        if reports.isEmpty { try? FileManager.default.removeItem(at: outbox); return }
        if let data = try? JSONEncoder().encode(reports) { try? data.write(to: outbox, options: .atomic) }
    }

    private func add(_ reports: [Report]) {
        guard Telemetry.shared.enabled else { return }
        keep(Self.trimmed(waiting() + reports))
        send()
    }

    nonisolated static func trimmed(_ reports: [Report]) -> [Report] {
        Array(reports.filter { $0.payload.count <= mostPayload }.suffix(mostWaiting))
    }

    func send() {
        guard Telemetry.shared.enabled, !sending, let host = BananaService.host else { return }
        let batch = Array(waiting().prefix(10))
        guard !batch.isEmpty, let body = Self.body(batch, platform: Telemetry.platform, channel: Telemetry.channel,
                                                   version: Telemetry.version, os: Self.osVersion) else { return }
        let request = BananaService.request(.diagnostics(body), host: host, session: nil)
        sending = true
        Task {
            let status = (try? await URLSession.shared.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
            sending = false
            guard let status, [204, 400, 413].contains(status) else { return }
            var left = waiting()
            for report in batch { if let i = left.firstIndex(of: report) { left.remove(at: i) } }
            keep(left)
            if status == 204, !left.isEmpty { send() }
        }
    }

    func turnedOff() { keep([]) }

    nonisolated static func body(_ reports: [Report], platform: String, channel: String, version: String, os: String) -> Data? {
        let items: [[String: Any]] = reports.compactMap { report in
            guard let payload = try? JSONSerialization.jsonObject(with: report.payload) as? [String: Any] else { return nil }
            var item: [String: Any] = ["kind": report.kind, "payload": payload]
            if let signature = report.signature { item["signature"] = signature }
            return item
        }
        guard !items.isEmpty else { return nil }
        let batch: [String: Any] = ["platform": platform, "channel": channel, "version": version, "os": os, "reports": items]
        return try? JSONSerialization.data(withJSONObject: batch, options: [.sortedKeys])
    }

    nonisolated static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
