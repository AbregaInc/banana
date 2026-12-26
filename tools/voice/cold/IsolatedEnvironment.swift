import Foundation
import FluidAudio

enum VoiceVocabulary {
    static func currentSnapshotTerms(hints: [String]) -> [String] { hints }
    static func currentAliases() -> [String] { [] }
    static func currentShortcuts() -> [String] { [] }
    static func correct(_ text: String, terms: [String], aliases: [String], shortcuts: [String]) -> String { text }
}

enum VoiceSession {
    static func diagnostics(_ category: String, _ message: String) {}
}

struct PerformanceTelemetry {
    enum Source: String { case demand, prepare, prewarm }
    enum Feature { case dictationLoad }
    static let shared = PerformanceTelemetry()
    func feature(_ feature: Feature, outcome: String, durationMs: Int, source: Source) {}
}

enum TurnDetector {
    enum Decision: Equatable, Sendable { case listen, finish, empty }
}
