import Combine
import Foundation
import Network
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
final class ProblemReporter: ObservableObject {
    static let shared = ProblemReporter()

    @Published private(set) var pendingUserReports: [ProblemReportOutbox.PendingReport] = []

    let outbox = ProblemReportOutbox(folder: AppSupport.directory.appending(path: "problem-reports", directoryHint: .isDirectory),
                                     journal: { PlaybackDiagnostics.shared.log($0, $1) })
    private var started = false
    private let path = NWPathMonitor()
    private lazy var retry = ProblemReportRetry(isActive: { ProblemReporter.onScreen }, waiting: { [outbox] in await !outbox.isEmpty() },
                                                flush: { ProblemReporter.shared.flush(promptly: $0) })

    var automatic: Bool { !ProblemReportOutbox.isAutomatedTestProcess() && Telemetry.shared.enabled }

    static func start() {
        let reporter = shared
        guard !reporter.started else { return }
        reporter.started = true
        HangDetector.shared.onHang = { seconds, stack in
            Task { @MainActor in ProblemReporter.shared.hang(seconds: seconds, stack: stack) }
        }
        HangDetector.shared.install { ProblemReporter.shared.automatic }
        DiagnosticReports.onDiagnostics = { reports in ProblemReporter.shared.metricKit(reports) }
        Task { await reporter.refreshPendingUserReports() }
        reporter.flush()
        guard !ProblemReportOutbox.isAutomatedTestProcess() else { return }
        reporter.path.pathUpdateHandler = { path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in ProblemReporter.shared.retry.network(satisfied: satisfied) }
        }
        reporter.path.start(queue: DispatchQueue(label: "com.boris.banana.problem-reports.path", qos: .utility))
    }

    func cameForward() {
        retry.cameForward()
    }

    func spike(_ detector: ProblemReport.Detector, signature: String?, numbers: [String: ProblemReport.Value],
               stack: String? = nil, extra: [ProblemReport.Attachment] = []) {
        guard automatic else { return }
        let page = Self.page
        let device = Self.device
        let outbox = outbox
        Task.detached(priority: .utility) {
            guard await outbox.allow(detector.rawValue) else { return }
            var report = ProblemReport(kind: .spike, detector: detector, signature: signature, page: page, numbers: numbers)
            report.attachments = extra
            if let log = await Self.scrubbedLog() { report.attachments.append(log) }
            if let stack, let file = ProblemReport.Attachment.text(.stack, stack) { report.attachments.append(file) }
            await outbox.add(report, device: device)
            await MainActor.run { ProblemReporter.shared.flush() }
        }
    }

    private func hang(seconds: Double, stack: String?) {
        spike(.hang, signature: stack.flatMap(MainThreadSampler.signature(of:)),
              numbers: ProblemReport.hangNumbers(seconds: seconds, onScreen: Self.onScreen), stack: stack)
    }

    static var onScreen: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #elseif os(macOS)
        NSApplication.shared.isActive
        #else
        true
        #endif
    }

    func metricKit(_ reports: [DiagnosticReports.Report]) {
        for report in reports {
            let detector: ProblemReport.Detector
            switch report.kind {
            case "crash": detector = .metricKitCrash
            case "hang": detector = .metricKitHang
            case "cpu": detector = .metricKitCPU
            case "disk": detector = .metricKitDisk
            default: continue
            }
            let payload = ProblemReport.Attachment.Name.metricKit.most >= report.payload.count
                ? [ProblemReport.Attachment(name: .metricKit, type: "application/json", data: report.payload)] : []
            spike(detector, signature: report.signature, numbers: [:], extra: payload)
        }
    }

    @discardableResult
    func send(_ report: ProblemReport,
              preparing parts: ProblemReportPreparation = .start(screenshot: nil, log: { await ProblemReporter.scrubbedLog() }, page: nil))
        -> Task<ProblemReportOutbox.Delivery, Never>? {
        guard !ProblemReportOutbox.isAutomatedTestProcess() else {
            parts.cancel()
            return Task { .sent(id: report.id, omitted: []) }
        }
        var parts = parts
        if report.attachments.contains(where: { $0.name == .log }) {
            parts.log?.cancel()
            parts.log = nil
        }
        guard let delivery = outbox.submit(report, device: Self.device, preparing: parts,
                                           host: BananaService.host, transport: Self.transport) else { return nil }
        #if os(iOS)
        let background = AppBackgroundTask(named: "problem report")
        #endif
        return Task { @MainActor in
            let result = await delivery.value
            if result.isQueued { retry.keepTrying() }
            await refreshPendingUserReports()
            #if os(iOS)
            background.end()
            #endif
            return result
        }
    }

    @discardableResult
    func refreshPendingUserReports() async -> [ProblemReportOutbox.PendingReport] {
        let reports = await outbox.pendingUserReports()
        if pendingUserReports != reports { pendingUserReports = reports }
        return reports
    }

    func pendingReports() async -> [ProblemReportOutbox.PendingReport] {
        await refreshPendingUserReports()
    }

    func userReport(id: String) async -> ProblemReport? {
        await outbox.userReport(id: id)
    }

    func retry(id: String) async -> ProblemReportOutbox.Delivery? {
        guard !ProblemReportOutbox.isAutomatedTestProcess() else { return .sent(id: id, omitted: []) }
        let result = await outbox.retry(id: id, host: BananaService.host, transport: Self.transport)
        if result?.isQueued == true { retry.keepTrying() }
        await refreshPendingUserReports()
        return result
    }

    @discardableResult
    func discard(id: String) async -> Bool {
        let removed = await outbox.discard(id: id)
        await refreshPendingUserReports()
        return removed
    }

    func rate(_ rating: ProblemReport.Rating) {
        rate(ProblemReport(kind: .rating, rating: rating, page: AppSection.assistant.rawValue))
    }

    func rate(_ report: ProblemReport) {
        guard automatic, report.kind == .rating, report.note == nil, report.attachments.isEmpty else { return }
        let device = Self.device
        let outbox = outbox
        Task.detached(priority: .utility) {
            await outbox.add(report, device: device)
            await MainActor.run { ProblemReporter.shared.flush() }
        }
    }

    func flush(promptly: Bool = false) {
        guard !ProblemReportOutbox.isAutomatedTestProcess() else { return }
        guard let host = BananaService.host else { return }
        let automatic = automatic
        let outbox = outbox
        Task.detached(priority: .utility) {
            _ = await outbox.send(host: host, transport: Self.transport, automatic: automatic, promptly: promptly)?.value
            if await !outbox.isEmpty() { await ProblemReporter.shared.retry.keepTrying() }
            await ProblemReporter.shared.refreshPendingUserReports()
        }
    }

    func turnedOff() {
        let outbox = outbox
        Task.detached(priority: .utility) { await outbox.discard(automaticOnly: true) }
    }

    nonisolated static let transport: ProblemReportOutbox.Transport = { request in
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    nonisolated static func scrubbedLog() async -> ProblemReport.Attachment? {
        let lines = ReportScrubber.scrub(lines: await PlaybackDiagnostics.shared.tail(200))
        return ProblemReport.Attachment.text(.log, lines.joined(separator: "\n"))
    }

    static var page: String {
        #if os(macOS)
        MacNavigator.shared.section.rawValue
        #else
        ShellNavigation.shared.state.tab.rawValue
        #endif
    }

    static var device: ProblemReport.Device {
        ProblemReport.Device(platform: Telemetry.platform, channel: Telemetry.channel,
                             variant: AppVariant.current == .beta ? "beta" : "stable",
                             version: Telemetry.version, os: DiagnosticReports.osVersion, model: model)
    }

    nonisolated static var model: String {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "Simulator"
        #elseif os(macOS)
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var bytes = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        return String(cString: bytes)
        #else
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
    }
}
