import Foundation

enum VoiceFailure: LocalizedError {
    case permission, recording, empty, interrupted, busy, changed, answer

    var errorDescription: String? {
        switch self {
        case .permission: "Allow microphone access in System Settings."
        case .recording: "Couldn't record audio."
        case .empty: "No speech detected."
        case .interrupted: "Recording interrupted."
        case .busy: "The microphone is in use."
        case .changed: "The text or selection changed."
        case .answer: "No spoken reply."
        }
    }
}

enum JSONRecordStream {
    static func forEach(at url: URL, _ handle: (Data) throws -> Void) throws {
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return }
        try handle(data)
    }
}

enum PerformanceSummary {
    static func providerModel(_ request: String) -> String { "model" }
    static func tool(_ request: String) -> String { "tool" }
}

final class PerformanceTelemetry: @unchecked Sendable {
    struct Interval {}
    static let shared = PerformanceTelemetry()
    func begin(_ name: String) -> Interval { Interval() }
    func finish(_ interval: Interval?, outcome: String, counts: [String: Int]) {}
    func finish(_ interval: Interval?, name: String, outcome: String, inputBytes: Int, outputBytes: Int?) {}
}
