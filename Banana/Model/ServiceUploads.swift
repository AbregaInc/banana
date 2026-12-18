import Foundation
import Network

@MainActor
enum ServiceUploads {
    private static var started = false
    private static let path = NWPathMonitor()
    private static var online: Bool?

    static let alertClears = AlertClearOutbox(
        file: AppSupport.directory.appendingPathComponent("alert-clears.json"),
        journal: { PlaybackDiagnostics.shared.log("🔔 alert clear", $0) })

    private static let alertClearRetry = UploadRetry {
        await alertClears.flush { target in await BananaAccount.shared.deliverAlertClear(target) }
    }

    static func start() {
        guard !started else { return }
        started = true
        Telemetry.shared.journal = { PlaybackDiagnostics.shared.log("📊 usage", $0) }
        PerformanceTelemetry.shared.journal = { PlaybackDiagnostics.shared.log("📊 performance", $0) }
        path.pathUpdateHandler = { path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in network(satisfied: satisfied) }
        }
        path.start(queue: DispatchQueue(label: "com.boris.banana.service-uploads.path", qos: .utility))
        flush()
    }

    static func cameForward() {
        flush()
    }

    static func clear(_ target: AlertClear.Target) {
        alertClears.add(target)
        alertClearRetry.now()
    }

    private static func network(satisfied: Bool) {
        defer { online = satisfied }
        guard satisfied, online == false else { return }
        PlaybackDiagnostics.shared.log("☁️ uploads", "network is back: sending what waits")
        flush()
        Telemetry.shared.send()
    }

    private static func flush() {
        DiagnosticReports.shared.send()
        PerformanceTelemetry.shared.send()
        alertClearRetry.now()
        SpaceSyncQuestions.shared.resendConsent()
    }
}
