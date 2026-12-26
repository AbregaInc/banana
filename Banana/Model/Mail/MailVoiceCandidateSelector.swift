#if !BANANA_PUBLIC
import Foundation

enum MailVoiceContext: Equatable, Sendable {
    case automatic
    case resolved(MailVoiceProfile?)
}

enum MailVoiceCandidateSelector {
    struct InvalidDraft: LocalizedError {
        var errorDescription: String? { "Banana couldn’t write a complete reply." }
    }

    static let defaultMaxCandidates = 3
    static let earlyAcceptScore = 0.92

    private static let pickerDefaultPrompt = "Decide how to handle this email: call ask_owner if an owner decision, choice, off-thread fix or action, or missing fact is needed; call no_reply_needed if automated, closing, or already answered; or call submit_reply only if all needed facts are already clear."

    static func voiceGuidanceBlock(
        voiceProfile: MailVoiceProfile?,
        retryHint: String?,
        compact: Bool,
        includeExemplars: Bool = true
    ) -> String? {
        var sections: [String] = []
        if let guidance = voiceProfile?.promptGuidance(compact: compact, includeExemplars: includeExemplars).trimmingCharacters(in: .whitespacesAndNewlines),
           !guidance.isEmpty {
            sections.append(guidance)
        }
        if let hint = retryHint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hint.isEmpty {
            sections.append("Style adjustment: \(hint)")
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n")
    }

    static func taskWithVoiceGuidance(
        baseTask: String,
        picker: Bool = false,
        voiceProfile: MailVoiceProfile?,
        retryHint: String?,
        compact: Bool,
        includeExemplars: Bool = true
    ) -> String {
        guard let block = voiceGuidanceBlock(
            voiceProfile: voiceProfile,
            retryHint: retryHint,
            compact: compact,
            includeExemplars: includeExemplars
        ) else {
            return baseTask
        }
        let trimmed = baseTask.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase = (picker && (trimmed.isEmpty || trimmed == "Write my reply.")) ? pickerDefaultPrompt : baseTask
        return effectiveBase + "\n\n" + block
    }

    static func choose<Run>(
        maxCandidates: Int = defaultMaxCandidates,
        inboundText: String,
        profile: MailVoiceProfile?,
        shouldContinue: () -> Bool = { true },
        draftText: (Run) -> String?,
        onRejected: ((_ draft: String, _ evaluation: MailVoiceGate.Evaluation) -> Void)? = nil,
        generate: (_ attempt: Int, _ retryHint: String?) async throws -> Run
    ) async throws -> Run {
        let attempts = max(1, maxCandidates)
        let first = try await generate(0, nil)
        guard let firstDraft = draftText(first) else {
            return first
        }

        var bestRun = first
        var bestDraft = firstDraft
        var bestEvaluation = MailVoiceGate.evaluate(firstDraft, inboundText: inboundText, profile: profile)
        if bestEvaluation.passedHardChecks && bestEvaluation.score >= earlyAcceptScore && bestEvaluation.violations.isEmpty {
            return bestRun
        }

        for attempt in 1..<attempts {
            try Task.checkCancellation()
            guard shouldContinue() else { break }

            let hint = MailVoiceGate.retryHint(for: bestEvaluation)
            let nextRun: Run
            do {
                nextRun = try await generate(attempt, hint)
            } catch let error as MailModelResourceFailure {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                break
            }

            guard let nextDraft = draftText(nextRun) else {
                if !bestEvaluation.passedHardChecks {
                    onRejected?(bestDraft, bestEvaluation)
                    return nextRun
                }
                continue
            }

            let nextEvaluation = MailVoiceGate.evaluate(nextDraft, inboundText: inboundText, profile: profile)
            if MailVoiceGate.isBetter(nextEvaluation, than: bestEvaluation) {
                onRejected?(bestDraft, bestEvaluation)
                bestRun = nextRun
                bestDraft = nextDraft
                bestEvaluation = nextEvaluation
                if bestEvaluation.passedHardChecks && bestEvaluation.score >= earlyAcceptScore && bestEvaluation.violations.isEmpty {
                    break
                }
            } else if !nextEvaluation.passedHardChecks || !nextEvaluation.violations.isEmpty {
                onRejected?(nextDraft, nextEvaluation)
            }
        }

        guard bestEvaluation.passedHardChecks else {
            onRejected?(bestDraft, bestEvaluation)
            throw InvalidDraft()
        }
        return bestRun
    }
}
#endif
