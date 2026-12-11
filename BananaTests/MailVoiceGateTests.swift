#if !BANANA_PUBLIC
import XCTest

final class MailVoiceGateTests: XCTestCase {
    private func crispProfile(emDashRate: Double = 0.0, greetingRate: Double = 0.0) -> MailVoiceProfile {
        let samples: [MailVoiceSample] = [
            MailVoiceSample(text: emDashRate > 0 ? "yes — 2pm works." : "yes, 2pm works.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 1, isReply: true),
            MailVoiceSample(text: greetingRate > 0 ? "Hello, I can review tonight." : "i can review tonight.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 2, isReply: true),
            MailVoiceSample(text: "sounds good to me.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 3, isReply: true),
        ]
        return MailVoiceProfile.build(from: samples, targetRecipients: ["noor@plan.example"])!
    }

    func testHardRejectionsForEmptyPlaceholderPreambleAndLoop() {
        let profile = crispProfile()
        XCTAssertFalse(MailVoiceGate.evaluate("   ", inboundText: "Hi?", profile: profile).passedHardChecks)
        XCTAssertFalse(MailVoiceGate.evaluate("See you on [Insert Date].", inboundText: "When?", profile: profile).passedHardChecks)
        XCTAssertFalse(MailVoiceGate.evaluate("Here's a draft reply:\nYes, works.", inboundText: "Tuesday?", profile: profile).passedHardChecks)
        XCTAssertFalse(MailVoiceGate.evaluate("Sure, here is a draft:\nYes.", inboundText: "Tuesday?", profile: profile).passedHardChecks)
        XCTAssertFalse(MailVoiceGate.evaluate("the time is the time is the time is the time", inboundText: "When?", profile: profile).passedHardChecks)
        XCTAssertFalse(MailVoiceGate.evaluate("Hi Peer, I tried calling 00000000000000000000", inboundText: "Call me?", profile: profile).passedHardChecks)
        XCTAssertFalse(MailVoiceGate.evaluate("ok ok ok ok ok", inboundText: "Works?", profile: profile).passedHardChecks)

        let leakedHeaderEval = MailVoiceGate.evaluate("Subject: Re: Sync\nSounds good.", inboundText: "Sync tomorrow?", profile: profile)
        XCTAssertFalse(leakedHeaderEval.passedHardChecks)
        XCTAssertTrue(leakedHeaderEval.violations.contains(where: { $0.code == "leaked_header" }))
        let headerHint = MailVoiceGate.retryHint(for: leakedHeaderEval)
        XCTAssertNotNil(headerHint)
        XCTAssertTrue(headerHint?.contains("Subject:") ?? false)

        let placeholderHint = MailVoiceGate.retryHint(
            for: MailVoiceGate.evaluate("See you on [Insert Date].", inboundText: "When?", profile: profile)
        )
        XCTAssertNotNil(placeholderHint)
        XCTAssertTrue(placeholderHint?.contains("bracketed placeholders") ?? false)

        XCTAssertTrue(MailVoiceGate.evaluate("Sure, Tuesday at 2pm works.", inboundText: "Tuesday at 2pm?", profile: profile).passedHardChecks)
    }

    func testPenalizesEmailAISlopAndHonorsPersonalizedEmDashHabit() {
        let noDashProfile = crispProfile(emDashRate: 0.0)
        let emDashProfile = crispProfile(emDashRate: 0.5)

        let slopDraft = "Hope this finds you well! Thank you for reaching out. I'd be happy to help — it's not just about speed, it's about trust. Please don't hesitate to reach out if you have any further questions."
        let evalNoDash = MailVoiceGate.evaluate(slopDraft, inboundText: "Can you check the contract?", profile: noDashProfile)
        let codes = Set(evalNoDash.violations.map(\.code))
        XCTAssertTrue(evalNoDash.passedHardChecks)
        XCTAssertTrue(codes.contains("hope_this_finds_you_well"))
        XCTAssertTrue(codes.contains("thank_you_for_reaching_out"))
        XCTAssertTrue(codes.contains("happy_to_help"))
        XCTAssertTrue(codes.contains("ai_antithesis"))
        XCTAssertTrue(codes.contains("dont_hesitate"))
        XCTAssertTrue(codes.contains("em_dash"))
        XCTAssertLessThan(evalNoDash.score, 0.25)

        let dashedDraft = "yes — let's do Thursday afternoon."
        let penalizesUnfamiliarDash = MailVoiceGate.evaluate(dashedDraft, inboundText: "Thursday?", profile: noDashProfile)
        let preservesPersonalDash = MailVoiceGate.evaluate(dashedDraft, inboundText: "Thursday?", profile: emDashProfile)
        XCTAssertTrue(penalizesUnfamiliarDash.violations.contains(where: { $0.code == "em_dash" }))
        XCTAssertFalse(preservesPersonalDash.violations.contains(where: { $0.code == "em_dash" }))
        XCTAssertEqual(preservesPersonalDash.score, 1.0, accuracy: 1e-6)
    }

    func testDetectsLengthInflationInboundRecapAndFormalGreetingMismatch() {
        let profile = crispProfile(emDashRate: 0.0, greetingRate: 0.0)
        let inbound = "Can you review the architecture proposal before Thursday's engineering meeting and confirm the database migration timeline?"
        let inflatedRecap = "Dear Alex,\nRegarding your message about the architecture proposal before Thursday's engineering meeting and database migration timeline, I wanted to follow up carefully. " +
            Array(repeating: "Everything looks aligned across the schedule.", count: 14).joined(separator: " ")

        let eval = MailVoiceGate.evaluate(inflatedRecap, inboundText: inbound, profile: profile)
        let codes = Set(eval.violations.map(\.code))
        XCTAssertTrue(codes.contains("formal_greeting_mismatch"))
        XCTAssertTrue(codes.contains("inbound_recap"))
        XCTAssertTrue(codes.contains("length_inflation"))

        let hint = MailVoiceGate.retryHint(for: eval)
        XCTAssertNotNil(hint)
        XCTAssertLessThanOrEqual(hint?.count ?? 999, 220)
    }

    func testSelectBestRanksDeterministicWinnerAndFailsClosedWhenAllInvalid() {
        let profile = crispProfile()
        let candidates = [
            "Here's a draft:\nYes, works.",
            "Hope this finds you well! Thank you for reaching out — yes, works.",
            "Yes, 2pm works for me.",
        ]
        let chosen = MailVoiceGate.selectBest(candidates, inboundText: "Does 2pm work?", profile: profile)
        XCTAssertEqual(chosen?.index, 2)
        XCTAssertEqual(chosen?.draft, "Yes, 2pm works for me.")
        XCTAssertEqual(chosen?.evaluation.score ?? 0, 1.0, accuracy: 1e-6)

        XCTAssertNil(MailVoiceGate.selectBest(["", "[Insert Date]"], inboundText: "When?", profile: profile))
    }
}
#endif
