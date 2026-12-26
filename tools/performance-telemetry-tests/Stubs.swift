import Foundation

@MainActor enum Telemetry {
    static let shared = State()
    final class State { var enabled = false; var performanceEnabled = true }
    static var platform = "mac"
    static var channel = "dev"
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
