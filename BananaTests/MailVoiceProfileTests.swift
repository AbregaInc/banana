#if !BANANA_PUBLIC
import XCTest

final class MailVoiceProfileTests: XCTestCase {
    func testFiltersOutBoilerplateAndRequiresMinimumCleanSamples() {
        let dirty = [
            MailVoiceSample(text: "I am away from the office until Monday with limited access to email.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 10, isReply: true),
            MailVoiceSample(text: "---------- Forwarded message ---------\nFrom: noor@plan.example\nSee below", recipientAddresses: ["sam@plan.example"], sentAtMillis: 20, isReply: false),
            MailVoiceSample(text: "https://calendar.plan.example/events/12345", recipientAddresses: ["sam@plan.example"], sentAtMillis: 30, isReply: true),
            MailVoiceSample(text: "Noor reacted via Gmail", recipientAddresses: ["sam@plan.example"], sentAtMillis: 35, isReply: true),
            MailVoiceSample(text: "Ok", recipientAddresses: ["sam@plan.example"], sentAtMillis: 40, isReply: true),
            MailVoiceSample(text: "Sounds good.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 50, isReply: true),
            MailVoiceSample(text: "Works for me.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 60, isReply: true),
        ]
        XCTAssertNil(MailVoiceProfile.build(from: dirty, targetRecipients: ["sam@plan.example"]))

        let valid = dirty + [
            MailVoiceSample(text: "Let's meet Thursday at 3pm.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 70, isReply: true),
        ]
        let profile = MailVoiceProfile.build(from: valid, targetRecipients: ["sam@plan.example"])
        XCTAssertNotNil(profile)
        XCTAssertEqual(profile?.metrics.sampleCount, 3)
        XCTAssertEqual(profile?.register, .directRecipient)
    }

    func testRegisterHierarchyPrefersDirectThenSameDomainThenExternalIgnoringWebmail() {
        let samples = [
            MailVoiceSample(text: "Hey Sam, let's ship it Friday.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 100, isReply: true),
            MailVoiceSample(text: "Hey Sam, works on my end.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 101, isReply: true),
            MailVoiceSample(text: "Hey Sam, merged the fix.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 102, isReply: true),
            MailVoiceSample(text: "Team sync moved to 2pm.", recipientAddresses: ["alex@plan.example"], sentAtMillis: 103, isReply: true),
            MailVoiceSample(text: "I pushed the branch.", recipientAddresses: ["lee@plan.example"], sentAtMillis: 104, isReply: true),
            MailVoiceSample(text: "See you at dinner tonight!", recipientAddresses: ["friend@gmail.com"], sentAtMillis: 105, isReply: true),
            MailVoiceSample(text: "Running ten minutes late.", recipientAddresses: ["pal@gmail.com"], sentAtMillis: 106, isReply: true),
            MailVoiceSample(text: "Grabbing coffee on the way.", recipientAddresses: ["neighbor@gmail.com"], sentAtMillis: 107, isReply: true),
        ]

        let direct = MailVoiceProfile.build(from: samples, targetRecipients: ["sam@plan.example"], ownerDomains: ["plan.example"])
        XCTAssertEqual(direct?.register, .directRecipient)
        XCTAssertEqual(direct?.metrics.sampleCount, 3)

        let sameOrg = MailVoiceProfile.build(from: samples, targetRecipients: ["newbie@plan.example"], ownerDomains: ["plan.example"])
        XCTAssertEqual(sameOrg?.register, .sameDomain)
        XCTAssertEqual(sameOrg?.sharesOwnerDomain, true)
        XCTAssertEqual(sameOrg?.metrics.sampleCount, 5)

        let webmail = MailVoiceProfile.build(from: samples, targetRecipients: ["stranger@gmail.com"], ownerDomains: ["plan.example"])
        XCTAssertEqual(webmail?.register, .external)
        XCTAssertEqual(webmail?.metrics.sampleCount, 8)
    }

    func testPersonalClicheContrastPreservesGenuineEmDashHabit() {
        let emDashUserSamples = [
            MailVoiceSample(text: "yes — let's do 2pm tomorrow.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 1, isReply: true),
            MailVoiceSample(text: "makes sense — I'll update the doc.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 2, isReply: true),
            MailVoiceSample(text: "sounds good, thanks!", recipientAddresses: ["noor@plan.example"], sentAtMillis: 3, isReply: true),
            MailVoiceSample(text: "happy to check once i'm back.", recipientAddresses: ["noor@plan.example"], sentAtMillis: 4, isReply: true),
        ]
        let profile = MailVoiceProfile.build(from: emDashUserSamples, targetRecipients: ["noor@plan.example"])
        XCTAssertNotNil(profile)
        XCTAssertEqual(profile?.metrics.emDashRate ?? 0, 0.5, accuracy: 1e-6)
        XCTAssertFalse(profile?.avoidedAICliches.contains("em_dash") ?? true)
        XCTAssertTrue(profile?.avoidedAICliches.contains("hope_this_finds_you_well") ?? false)
        XCTAssertEqual(profile?.metrics.lowercaseStartRate, 1.0)
        XCTAssertGreaterThan(profile?.metrics.contractionRate ?? 0, 0.4)
    }

    func testPromptGuidanceBoundsAndGroundingIsolation() {
        let samples = [
            MailVoiceSample(text: "Hi Sam, the $999 deposit link is https://secret-exemplar.example/pay and we signed 42 units.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 100, isReply: true),
            MailVoiceSample(text: "Hi Sam, let's lock Tuesday at 4pm for the follow-up.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 200, isReply: true),
            MailVoiceSample(text: "Hi Sam, thanks for sending the notes over.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 300, isReply: true),
            MailVoiceSample(text: "Hi Sam, looks good to me—ship whenever ready.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 400, isReply: true),
        ]
        let profile = MailVoiceProfile.build(from: samples, targetRecipients: ["sam@plan.example"])!
        let compact = profile.promptGuidance(compact: true)
        let full = profile.promptGuidance(compact: false)
        let rulesOnly = profile.promptGuidance(compact: true, includeExemplars: false)
        XCTAssertLessThanOrEqual(compact.count, 650)
        XCTAssertLessThanOrEqual(rulesOnly.count, 650)
        XCTAssertLessThanOrEqual(full.count, 1400)
        XCTAssertTrue(full.contains("Owner voice reference (style only; never copy facts, dates, links, or commitments from these examples):"))
        XCTAssertTrue(rulesOnly.contains("Owner voice ("))
        XCTAssertTrue(rulesOnly.contains("Avoid:"))
        XCTAssertTrue(rulesOnly.contains("recipient first name"))
        XCTAssertTrue(rulesOnly.contains("avoid bare \"Hi.\""))
        XCTAssertFalse(rulesOnly.contains("Owner voice reference"))
        XCTAssertFalse(rulesOnly.contains("secret-exemplar.example"))
        XCTAssertTrue(profile.metrics.topGreetings.contains("Hi"))

        let inboundOnly = "Can we meet tomorrow?"
        XCTAssertThrowsError(try MailDraftPrompt.checkGroundingDetailed(
            in: "The $999 deposit link is https://secret-exemplar.example/pay.",
            suppliedText: "Write my reply.\n" + inboundOnly,
            authorInstruction: "Write my reply.",
            requestedPassages: []
        ))
    }

    func testLookbackCutoffsDropStaleGeneralSamplesButKeepTwoYearDirectHistory() {
        let nowMillis: Int64 = 1_765_000_000_000
        let day: Int64 = 86_400_000

        let oldDirect = [
            MailVoiceSample(text: "yes, let's lock Tuesday at 2pm.", recipientAddresses: ["sam@plan.example"], sentAtMillis: nowMillis - 600 * day, isReply: true),
            MailVoiceSample(text: "sounds good on the proposal.", recipientAddresses: ["sam@plan.example"], sentAtMillis: nowMillis - 610 * day, isReply: true),
            MailVoiceSample(text: "i can review the contract tonight.", recipientAddresses: ["sam@plan.example"], sentAtMillis: nowMillis - 620 * day, isReply: true),
        ]

        let directProfile = MailVoiceProfile.build(
            from: oldDirect,
            targetRecipients: ["sam@plan.example"],
            ownerDomains: ["plan.example"],
            referenceDateMillis: nowMillis
        )
        XCTAssertEqual(directProfile?.register, .directRecipient)
        XCTAssertEqual(directProfile?.metrics.sampleCount, 3)

        let sameDomainTooOld = MailVoiceProfile.build(
            from: oldDirect,
            targetRecipients: ["newbie@plan.example"],
            ownerDomains: ["plan.example"],
            referenceDateMillis: nowMillis
        )
        XCTAssertNil(sameDomainTooOld)

        let staleAndFresh = oldDirect + [
            MailVoiceSample(text: "fresh reply one here.", recipientAddresses: ["alex@outside.example"], sentAtMillis: nowMillis - 10 * day, isReply: true),
            MailVoiceSample(text: "fresh reply two here.", recipientAddresses: ["alex@outside.example"], sentAtMillis: nowMillis - 20 * day, isReply: true),
            MailVoiceSample(text: "fresh reply three here.", recipientAddresses: ["alex@outside.example"], sentAtMillis: nowMillis - 30 * day, isReply: true),
        ]
        let externalProfile = MailVoiceProfile.build(
            from: staleAndFresh,
            targetRecipients: ["stranger@another-org.example"],
            ownerDomains: ["plan.example"],
            referenceDateMillis: nowMillis
        )
        XCTAssertEqual(externalProfile?.register, .external)
        XCTAssertEqual(externalProfile?.metrics.sampleCount, 3)
        XCTAssertFalse(externalProfile?.exemplars.contains("yes, let's lock Tuesday at 2pm.") ?? true)
    }

    func testRecencyWeightingShiftsMetricsTowardRecentStyle() {
        let nowMillis: Int64 = 1_765_000_000_000
        let day: Int64 = 86_400_000

        let samples = [
            MailVoiceSample(text: "Dear Partner, thank you for the comprehensive quarterly report and I will review every detail carefully tomorrow morning.", recipientAddresses: ["noor@plan.example"], sentAtMillis: nowMillis - 500 * day, isReply: true),
            MailVoiceSample(text: "Dear Partner, we have reviewed your detailed proposal and we appreciate all the context you shared earlier today.", recipientAddresses: ["noor@plan.example"], sentAtMillis: nowMillis - 510 * day, isReply: true),
            MailVoiceSample(text: "Dear Partner, I wanted to follow up regarding the upcoming architecture meeting and timeline adjustments.", recipientAddresses: ["noor@plan.example"], sentAtMillis: nowMillis - 520 * day, isReply: true),
            MailVoiceSample(text: "sounds good, let's ship it.", recipientAddresses: ["noor@plan.example"], sentAtMillis: nowMillis - 3 * day, isReply: true),
            MailVoiceSample(text: "yes, 2pm works for me.", recipientAddresses: ["noor@plan.example"], sentAtMillis: nowMillis - 5 * day, isReply: true),
            MailVoiceSample(text: "merged the branch just now.", recipientAddresses: ["noor@plan.example"], sentAtMillis: nowMillis - 7 * day, isReply: true),
        ]

        let profile = MailVoiceProfile.build(
            from: samples,
            targetRecipients: ["noor@plan.example"],
            referenceDateMillis: nowMillis
        )
        XCTAssertNotNil(profile)
        XCTAssertGreaterThan(profile?.metrics.lowercaseStartRate ?? 0, 0.75)
        XCTAssertLessThan(profile?.metrics.greetingRate ?? 1, 0.25)
        XCTAssertLessThanOrEqual(profile?.metrics.medianWordCount ?? 99, 7)
    }

    func testSignOffDetectionAndPromptGuidance() {
        let signedSamples = [
            MailVoiceSample(text: "Hey Sam,\nTuesday at 3pm works.\nNoor", recipientAddresses: ["sam@plan.example"], sentAtMillis: 100, isReply: true),
            MailVoiceSample(text: "Hi Sam,\nI've sent the updated brief.\nNoor", recipientAddresses: ["sam@plan.example"], sentAtMillis: 200, isReply: true),
            MailVoiceSample(text: "Hey Sam,\nLet's reconnect next week.\nThanks,\nNoor", recipientAddresses: ["sam@plan.example"], sentAtMillis: 300, isReply: true),
            MailVoiceSample(text: "Hey Sam,\nLooks good to me.\nNoor", recipientAddresses: ["sam@plan.example"], sentAtMillis: 400, isReply: true),
        ]
        let signedProfile = MailVoiceProfile.build(from: signedSamples, targetRecipients: ["sam@plan.example"])!
        XCTAssertGreaterThan(signedProfile.metrics.signOffRate, 0.9)
        XCTAssertEqual(signedProfile.metrics.topSignOff, "Noor")
        let signedCompact = signedProfile.promptGuidance(compact: true)
        let signedFull = signedProfile.promptGuidance(compact: false)
        XCTAssertLessThanOrEqual(signedCompact.count, 650)
        XCTAssertLessThanOrEqual(signedFull.count, 1400)
        XCTAssertTrue(signedFull.contains("sign-off: end with \"Noor\" on its own line"))

        let bareSamples = [
            MailVoiceSample(text: "Sounds good to me.", recipientAddresses: ["alex@plan.example"], sentAtMillis: 100, isReply: true),
            MailVoiceSample(text: "Let's meet tomorrow morning.", recipientAddresses: ["alex@plan.example"], sentAtMillis: 200, isReply: true),
            MailVoiceSample(text: "Yes, Tuesday works great.", recipientAddresses: ["alex@plan.example"], sentAtMillis: 300, isReply: true),
            MailVoiceSample(text: "Thanks for sending the update.\nTomorrow", recipientAddresses: ["alex@plan.example"], sentAtMillis: 400, isReply: true),
        ]
        let bareProfile = MailVoiceProfile.build(from: bareSamples, targetRecipients: ["alex@plan.example"])!
        XCTAssertEqual(bareProfile.metrics.signOffRate, 0.0, accuracy: 1e-6)
        XCTAssertNil(bareProfile.metrics.topSignOff)
        XCTAssertTrue(bareProfile.promptGuidance(compact: true).contains("usually omits sign-offs"))
    }

    func testPromptGuidanceIncludesEmDashRuleOnlyWhenAvoided() {
        let noDashSamples = [
            MailVoiceSample(text: "Hey Sam,\nTuesday at 3pm works.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 100, isReply: true),
            MailVoiceSample(text: "Hi Sam,\nSounds good to me.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 200, isReply: true),
            MailVoiceSample(text: "Hey Sam,\nI sent it over.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 300, isReply: true),
            MailVoiceSample(text: "Hey Sam,\nLet me know.", recipientAddresses: ["sam@plan.example"], sentAtMillis: 400, isReply: true),
        ]
        let noDashProfile = MailVoiceProfile.build(from: noDashSamples, targetRecipients: ["sam@plan.example"])!
        XCTAssertTrue(noDashProfile.avoidedAICliches.contains("em_dash"))
        XCTAssertTrue(noDashProfile.promptGuidance(compact: true).contains("em-dashes (—)"))
        XCTAssertTrue(noDashProfile.promptGuidance(compact: false).contains("em-dashes (—)"))

        let emDashSamples = [
            MailVoiceSample(text: "Hey Alex,\nTuesday works — let's do 3pm.", recipientAddresses: ["alex@plan.example"], sentAtMillis: 100, isReply: true),
            MailVoiceSample(text: "Hi Alex,\nSounds good — thanks!", recipientAddresses: ["alex@plan.example"], sentAtMillis: 200, isReply: true),
            MailVoiceSample(text: "Hey Alex,\nSent over — check your inbox.", recipientAddresses: ["alex@plan.example"], sentAtMillis: 300, isReply: true),
            MailVoiceSample(text: "Hey Alex,\nLet me know — happy to adjust.", recipientAddresses: ["alex@plan.example"], sentAtMillis: 400, isReply: true),
        ]
        let emDashProfile = MailVoiceProfile.build(from: emDashSamples, targetRecipients: ["alex@plan.example"])!
        XCTAssertFalse(emDashProfile.avoidedAICliches.contains("em_dash"))
        XCTAssertFalse(emDashProfile.promptGuidance(compact: true).contains("em-dashes (—)"))
        XCTAssertFalse(emDashProfile.promptGuidance(compact: false).contains("em-dashes (—)"))
    }
}
#endif
