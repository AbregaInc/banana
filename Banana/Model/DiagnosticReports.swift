import Foundation
import MetricKit

@MainActor
final class DiagnosticReports: NSObject, MXMetricManagerSubscriber {
    typealias Report = DiagnosticReport

    static let shared = DiagnosticReports()
    private var started = false

    nonisolated let outbox = DiagnosticOutbox(
        file: AppSupport.directory.appendingPathComponent("diagnostics-outbox.json"),
        journal: { PlaybackDiagnostics.shared.log("📊 diagnostics", $0) })

    private lazy var retry = UploadRetry { [outbox] in
        guard Telemetry.shared.enabled, let host = BananaService.host else { return true }
        let platform = Telemetry.platform, channel = Telemetry.channel, version = Telemetry.version, os = Self.osVersion
        return await Task.detached(priority: .utility) {
            await outbox.drain(
                post: { body in
                    let request = BananaService.request(.diagnostics(body), host: host, session: nil)
                    return (try? await URLSession.shared.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
                },
                body: { DiagnosticOutbox.body($0, platform: platform, channel: channel, version: version, os: os) })
        }.value
    }

    static func start() {
        guard !shared.started else { return }
        shared.started = true
        MXMetricManager.shared.add(shared)
        shared.send()
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let reports = payloads.flatMap(Self.reports(from:))
        keep(reports)
        Task { @MainActor in
            Self.onDiagnostics?(reports)
            self.send()
        }
    }

    static var onDiagnostics: (([Report]) -> Void)?

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
        keep(payloads.map { Report(kind: "metrics", signature: nil, payload: $0.jsonRepresentation()) })
        Task { @MainActor in self.send() }
    }

    private nonisolated func keep(_ reports: [Report]) {
        guard !reports.isEmpty else { return }
        guard Telemetry.sharesUsage() else {
            PlaybackDiagnostics.shared.log("📊 diagnostics", "not saved \(reports.count) (\(DiagnosticOutbox.kinds(reports))): sharing is off")
            return
        }
        outbox.add(reports)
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

    func send() {
        retry.now()
    }

    func turnedOff() {
        retry.stop()
        outbox.clear(reason: "sharing turned off")
    }

    nonisolated static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
