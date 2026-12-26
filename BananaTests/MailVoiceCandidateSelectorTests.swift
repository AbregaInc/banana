#if !BANANA_PUBLIC
import XCTest

final class MailVoiceCandidateSelectorTests: XCTestCase {
    private func sampleProfile() -> MailVoiceProfile {
        let samples = [
            MailVoiceSample(text: "Tuesday at 2pm works.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 1, isReply: true),
            MailVoiceSample(text: "Let's keep it brief.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 2, isReply: true),
            MailVoiceSample(text: "Sounds good to me.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 3, isReply: true),
        ]
        return MailVoiceProfile.build(from: samples, targetRecipients: ["noor@plan.example"])!
    }

    func testEarlyExitOnCleanAttemptZero() async throws {
        var calls = 0
        let outcome = try await MailVoiceCandidateSelector.choose(
            inboundText: "Does Tuesday work?",
            profile: sampleProfile(),
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            generate: { attempt, hint in
                calls += 1
                XCTAssertEqual(attempt, 0)
                XCTAssertNil(hint)
                return MailAIOutcome.draft("Tuesday at 2pm works.")
            }
        )
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(outcome, .draft("Tuesday at 2pm works."))
    }

    func testNonDraftOutcomePassesThroughImmediately() async throws {
        var calls = 0
        let outcome = try await MailVoiceCandidateSelector.choose(
            inboundText: "Which room should we book?",
            profile: sampleProfile(),
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            generate: { _, _ in
                calls += 1
                return MailAIOutcome.note("Ask the owner which room.")
            }
        )
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(outcome, .note("Ask the owner which room."))
    }

    func testRetriesWithHintAndSelectsCleanerDraft() async throws {
        var receivedHints: [String?] = []
        let candidates: [MailAIOutcome] = [
            .draft("Hope this finds you well! Thank you for reaching out — Tuesday works."),
            .draft("Happy to help with that! Tuesday works."),
            .draft("Tuesday works for me."),
        ]
        let chosen = try await MailVoiceCandidateSelector.choose(
            maxCandidates: 3,
            inboundText: "Does Tuesday work?",
            profile: sampleProfile(),
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            generate: { attempt, hint in
                receivedHints.append(hint)
                return candidates[attempt]
            }
        )
        XCTAssertEqual(receivedHints.count, 3)
        XCTAssertNil(receivedHints[0])
        XCTAssertNotNil(receivedHints[1])
        XCTAssertEqual(chosen, .draft("Tuesday works for me."))
    }

    func testNeverReturnsAnInvalidFirstDraftAfterARetryFails() async throws {
        do {
            _ = try await MailVoiceCandidateSelector.choose(
                inboundText: "When?",
                profile: nil,
                draftText: { (text: String) in text },
                generate: { attempt, _ in
                    if attempt == 0 { return "Dear [Name], see you soon." }
                    throw URLError(.timedOut)
                }
            )
            XCTFail("Returned a rejected draft")
        } catch is MailVoiceCandidateSelector.InvalidDraft {}
    }

    func testPreservesAttemptZeroIfRetryThrowsTransientError() async throws {
        enum DummyError: Error { case transient }
        var attempts = 0
        let chosen = try await MailVoiceCandidateSelector.choose(
            maxCandidates: 3,
            inboundText: "Does Tuesday work?",
            profile: sampleProfile(),
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            generate: { attempt, _ in
                attempts += 1
                if attempt == 0 {
                    return MailAIOutcome.draft("Hope this finds you well! Tuesday works.")
                }
                throw DummyError.transient
            }
        )
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(chosen, .draft("Hope this finds you well! Tuesday works."))
    }

    func testStopsRetriesWhenShouldContinueBecomesFalse() async throws {
        var attempts = 0
        var allow = true
        let chosen = try await MailVoiceCandidateSelector.choose(
            maxCandidates: 3,
            inboundText: "Does Tuesday work?",
            profile: sampleProfile(),
            shouldContinue: { allow },
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            generate: { _, _ in
                attempts += 1
                allow = false
                return MailAIOutcome.draft("Hope this finds you well! Tuesday works.")
            }
        )
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(chosen, .draft("Hope this finds you well! Tuesday works."))
    }

    func testTaskWithVoiceGuidancePreservesBarePickerPrompt() {
        let profile = sampleProfile()
        let preserved = MailVoiceCandidateSelector.taskWithVoiceGuidance(
            baseTask: "Write my reply.",
            picker: true,
            voiceProfile: profile,
            retryHint: nil,
            compact: true
        )
        XCTAssertTrue(preserved.hasPrefix("Decide how to handle this email:"))
        XCTAssertTrue(preserved.contains("Owner voice reference"))

        let unchanged = MailVoiceCandidateSelector.taskWithVoiceGuidance(
            baseTask: "Draft a reply to the selected message.",
            picker: true,
            voiceProfile: nil,
            retryHint: nil,
            compact: false
        )
        XCTAssertEqual(unchanged, "Draft a reply to the selected message.")
    }

    func testTaskWithVoiceGuidanceHonorsIncludeExemplarsFalse() {
        let profile = sampleProfile()
        let rulesOnly = MailVoiceCandidateSelector.taskWithVoiceGuidance(
            baseTask: "Write my reply.",
            picker: false,
            voiceProfile: profile,
            retryHint: nil,
            compact: true,
            includeExemplars: false
        )
        XCTAssertTrue(rulesOnly.contains("Owner voice ("))
        XCTAssertFalse(rulesOnly.contains("Owner voice reference"))
    }

    func testOnRejectedCapturesDisplacedAndViolatingDraftsAndSkipsCleanEarlyAccept() async throws {
        var cleanRejected: [String] = []
        _ = try await MailVoiceCandidateSelector.choose(
            inboundText: "Does Tuesday work?",
            profile: sampleProfile(),
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            onRejected: { draft, _ in cleanRejected.append(draft) },
            generate: { _, _ in MailAIOutcome.draft("Tuesday at 2pm works.") }
        )
        XCTAssertTrue(cleanRejected.isEmpty)

        var retryRejected: [String] = []
        let candidates: [MailAIOutcome] = [
            .draft("Happy to help with that! Tuesday works."),
            .draft("Hope this finds you well! Thank you for reaching out — Happy to help with that!"),
            .draft("Tuesday works for me."),
        ]
        let chosen = try await MailVoiceCandidateSelector.choose(
            maxCandidates: 3,
            inboundText: "Does Tuesday work?",
            profile: sampleProfile(),
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            onRejected: { draft, _ in retryRejected.append(draft) },
            generate: { attempt, _ in candidates[attempt] }
        )
        XCTAssertEqual(chosen, .draft("Tuesday works for me."))
        XCTAssertEqual(retryRejected, [
            "Hope this finds you well! Thank you for reaching out — Happy to help with that!",
            "Happy to help with that! Tuesday works.",
        ])

        var hardRejected: [String] = []
        let hardFallback = try await MailVoiceCandidateSelector.choose(
            maxCandidates: 2,
            inboundText: "When?",
            profile: sampleProfile(),
            draftText: { (item: MailAIOutcome) in
                if case .draft(let text) = item { return text }
                return nil
            },
            onRejected: { draft, _ in hardRejected.append(draft) },
            generate: { attempt, _ in
                attempt == 0 ? MailAIOutcome.draft("See [Insert Date].") : MailAIOutcome.note("Ask owner.")
            }
        )
        XCTAssertEqual(hardFallback, .note("Ask owner."))
        XCTAssertEqual(hardRejected, ["See [Insert Date]."])
    }
}
#endif
