import Foundation

@MainActor enum Telemetry {
    static let shared = State()
    final class State { var enabled = false; var performanceEnabled = true }
    static let platform = "mac"
    static let channel = "dev"
    static let version = "1.0 (1)"
}
@MainActor enum AppSupport { static var isPiVerification = false; static var isPiUITest = false }
enum BananaService {
    static let host: String? = "telemetry.invalid"
    enum Call { case performance(Data) }
    static func request(_ call: Call, host: String, session: String?) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://telemetry.invalid/v1/performance")!)
        request.httpMethod = "POST"
        if case let .performance(data) = call { request.httpBody = data }
        return request
    }
}
enum DiagnosticReports {
    struct Report { let kind: String; let signature: String?; let payload: Data }
    static func body(_ reports: [Report], platform: String, channel: String, version: String, os: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["reports": reports.map { ["kind": $0.kind, "payload": (try? JSONSerialization.jsonObject(with: $0.payload)) ?? [:]] }, "platform": platform, "channel": channel, "version": version, "os": os])
    }
}
