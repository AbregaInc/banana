import Foundation

@main struct PipelineFixture {
    @MainActor static func main() async throws {
        Telemetry.platform = CommandLine.arguments[1]
        Telemetry.channel = CommandLine.arguments[2]
        let name = "artificial-telemetry-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let collector = PerformanceTelemetry(defaults: defaults, post: { body in
            var line = body
            line.append(10)
            try? FileHandle.standardOutput.write(contentsOf: line)
            return 204
        })
        defer { collector.stop(); defaults.removePersistentDomain(forName: name) }
        let samples: [PerformanceTelemetry.Measurement] = PerformanceTelemetry.Feature.allCases.flatMap { kind -> [PerformanceTelemetry.Measurement] in
            switch kind {
            case .mailComposer: return ["overnightDraftShown", "overnightReviewOpened", "overnightQuestionsShown", "overnightAnswered", "manualNoteShown", "dismissed"].map { .init(kind, outcome: $0) }
            case .overnightDraft: return ["drafted", "skipped", "needsOwner", "memoryDeferred"].map { .init(kind, outcome: $0) }
            case .overnightPass: return [.init(kind, outcome: "memoryDeferred", durationMs: 25)]
            case .mailReply: return [.init(kind, outcome: "drafted", durationMs: 4020), .init(kind, outcome: "questions", durationMs: 3114)]
            case .dictationStop: return [.init(kind, outcome: "success", durationMs: 7_600, source: .reused), .init(kind, outcome: "success", durationMs: 120, source: .reused)]
            case .dictationReady: return [.init(kind, outcome: "denied", durationMs: 12)]
            case .dictationInsert, .dictationRetryInsert, .dictationPlace:
                return [.init(kind, outcome: "success", durationMs: 140, source: .inApp),
                        .init(kind, outcome: "reviewRequired", durationMs: 7200, source: .inApp)]
            case .dictationSetup: return [.init(kind, outcome: "success", durationMs: 83_000, source: .prepare)]
            case .meetingAnswer: return [.init(kind, outcome: "abstained", durationMs: 340)]
            case .assistantSubmit: return [.init(kind, outcome: "accepted", durationMs: 250, source: .local),
                                           .init(kind, outcome: "reviewRequired", durationMs: 32, source: .local)]
            case .voiceDelivery: return [.init(kind, outcome: "success", durationMs: 87),
                                         .init(kind, outcome: "failure", durationMs: 200, source: .inApp),
                                         .init(kind, outcome: "reviewRequired", durationMs: 45)]
            default: return [.init(kind, outcome: "success", durationMs: 87)]
            }
        }
        Telemetry.shared.enabled = false
        collector.features(samples)
        precondition(collector.waiting().isEmpty)
        Telemetry.shared.enabled = true
        collector.features(samples)
        collector.features(samples)
        collector.feature(.mailComposer, outcome: "PRIVATE_MARKER")
        collector.feature(.dictationStop, outcome: "reviewRequired", durationMs: 35)
        collector.feature(.dictationInsert, outcome: "PRIVATE_MARKER", durationMs: 35, source: .inApp)
        collector.feature(.dictationPlace, outcome: "success", durationMs: 35, source: .system)
        collector.feature(.dictationCapture, outcome: "success", durationMs: -1)
        precondition(collector.waiting().first?.summaries.count == samples.count)
        collector.send()
        await collector.settled()
        precondition(collector.waiting().isEmpty)
        collector.features(samples)
        Telemetry.shared.enabled = false
        collector.removeUsageSummaries()
        precondition(collector.waiting().isEmpty)
    }
}
