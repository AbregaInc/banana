#if BANANA_FEATURE_VOICE
import Foundation

struct DictationDecoder: Sendable {
    var final: @Sendable (_ samples: [Float], _ hints: [String]) async throws -> DictationOutcome
    var partial: @Sendable (_ samples: [Float], _ hints: [String]) async throws -> String

    static let shared = DictationDecoder(
        final: { samples, hints in try await DictationModel.shared.transcribeDetailed(samples, hints: hints) },
        partial: { samples, hints in try await DictationModel.shared.transcribePartial(samples, hints: hints) }
    )
}

struct DictationReport: Equatable, Sendable {
    enum Source: String, Sendable {
        case reused, decoded, chunked
    }

    var source: Source
    var stopToTextMs: Int
    var stages: DictationStages
    var captureFinishMs = 0
    var finalWaitMs: Int { max(0, stopToTextMs - captureFinishMs) }

    var line: String {
        "\(source.rawValue) stop→text \(stopToTextMs) ms · load \(stages.loadMs) · recognize \(stages.recognizeMs) · refine \(stages.refineMs) · capture finish \(captureFinishMs) · final wait \(finalWaitMs) · decoder slot \(stages.slotWaitMs)"
    }
}

struct LiveDictationResult: Sendable {
    var text: String
    var report: DictationReport
}

@MainActor
final class LiveDictation {
    private let hints: [String]
    private let decoder: DictationDecoder
    private let onPartial: @MainActor (String) -> Void
    private var chunkTask: Task<[String], Error>?
    private var partialTask: Task<Void, Never>?
    private var lastPartialSeconds = 0
    private var speculation: (input: [Float], task: Task<DictationOutcome, Error>)?
    private(set) var speculationsStarted = 0

    init(hints: [String], decoder: DictationDecoder = .shared, onPartial: @escaping @MainActor (String) -> Void) {
        self.hints = hints
        self.decoder = decoder
        self.onPartial = onPartial
    }

    func observe(
        seconds: Int,
        chunks: [[Float]],
        speechPaused: Bool = false,
        settledSpeech: [Float]?,
        liveSamples: @escaping @Sendable () async -> [Float]?
    ) {
        for chunk in chunks {
            let previous = chunkTask
            let decoder = decoder, hints = hints
            chunkTask = Task {
                var accumulated = try await previous?.value ?? []
                let part = try await decoder.final(chunk, hints).text
                if !part.isEmpty { accumulated.append(part) }
                return accumulated
            }
        }
        guard chunkTask == nil else { return }
        if let settledSpeech {
            speculate(on: settledSpeech)
            return
        }
        guard !speechPaused, seconds >= 1, seconds - lastPartialSeconds >= 1, partialTask == nil else { return }
        lastPartialSeconds = seconds
        let decoder = decoder, hints = hints
        partialTask = Task { [weak self] in
            defer { Task { @MainActor [weak self] in self?.partialTask = nil } }
            guard let samples = await liveSamples(),
                  let partial = try? await decoder.partial(samples, hints),
                  !partial.isEmpty,
                  !Task.isCancelled else { return }
            await MainActor.run { [weak self] in self?.onPartial(partial) }
        }
    }

    private func speculate(on input: [Float]) {
        if let speculation, speculation.input == input { return }
        speculation?.task.cancel()
        let decoder = decoder, hints = hints
        let task = Task { try await decoder.final(input, hints) }
        speculation = (input, task)
        speculationsStarted += 1
        Task { [weak self] in
            guard let outcome = try? await task.value, !outcome.text.isEmpty, !task.isCancelled else { return }
            await MainActor.run { [weak self] in self?.onPartial(outcome.text) }
        }
    }

    func finalText(samples: [Float]?, chunkedRemaining: [Float]?, stoppedAt: ContinuousClock.Instant) async throws -> LiveDictationResult? {
        let captureFinishMs = Self.milliseconds(since: stoppedAt)
        partialTask?.cancel()
        partialTask = nil
        if chunkTask != nil || chunkedRemaining != nil {
            speculation?.task.cancel()
            speculation = nil
            var parts = try await chunkTask?.value ?? []
            if let chunkedRemaining, !chunkedRemaining.isEmpty {
                let part = try await decoder.final(chunkedRemaining, hints).text
                if !part.isEmpty { parts.append(part) }
            }
            return LiveDictationResult(
                text: CohereChunkJoiner.join(parts),
                report: DictationReport(source: .chunked, stopToTextMs: Self.milliseconds(since: stoppedAt), stages: DictationStages(), captureFinishMs: captureFinishMs)
            )
        }
        guard let samples else { return nil }
        let outcome: DictationOutcome
        let source: DictationReport.Source
        if let speculation, speculation.input == samples {
            outcome = try await speculation.task.value
            source = .reused
        } else {
            speculation?.task.cancel()
            outcome = try await decoder.final(samples, hints)
            source = .decoded
        }
        speculation = nil
        return LiveDictationResult(
            text: outcome.text,
            report: DictationReport(source: source, stopToTextMs: Self.milliseconds(since: stoppedAt), stages: outcome.stages, captureFinishMs: captureFinishMs)
        )
    }

    func cancel() {
        partialTask?.cancel()
        partialTask = nil
        chunkTask?.cancel()
        chunkTask = nil
        speculation?.task.cancel()
        speculation = nil
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds) * 1_000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
    }
}
#endif
