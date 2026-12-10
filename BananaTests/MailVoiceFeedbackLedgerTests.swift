#if !BANANA_PUBLIC
import XCTest

final class MailVoiceFeedbackLedgerTests: XCTestCase {
    func testClassifierDistinguishesUnchangedLightModerateHeavyAndFactOnlyEdits() {
        let nowMillis: Int64 = 1_765_000_000_000

        let exact = MailVoiceFeedbackClassifier.classifySentDraft(
            generated: "yes, Thursday works for me.",
            finalSent: "yes, Thursday works for me."
        )
        XCTAssertEqual(exact.outcome, .sentUnchanged)
        XCTAssertEqual(exact.editRatio, 0.0, accuracy: 1e-6)

        let light = MailVoiceFeedbackClassifier.classifySentDraft(
            generated: "yes i can join the architecture review meeting tomorrow morning at ten.",
            finalSent: "yes i can join the architecture review call tomorrow morning at ten."
        )
        XCTAssertEqual(light.outcome, .sentLightlyEdited)
        XCTAssertLessThan(light.editRatio, MailVoiceFeedbackClassifier.lightEditThreshold)

        let moderate = MailVoiceFeedbackClassifier.classifySentDraft(
            generated: "sounds good, i will send the updated notes before friday afternoon.",
            finalSent: "sounds good, i will share the latest notes before friday morning."
        )
        XCTAssertEqual(moderate.outcome, .sentModeratelyEdited)
        XCTAssertGreaterThanOrEqual(moderate.editRatio, MailVoiceFeedbackClassifier.lightEditThreshold)
        XCTAssertLessThanOrEqual(moderate.editRatio, MailVoiceFeedbackClassifier.heavyEditThreshold)

        let moderateEvent = MailVoiceDraftEvent(
            id: "mod-1",
            account: "noor@plan.example",
            register: "directRecipient",
            inboundPrompt: "Can you send the notes?",
            generatedDraft: "sounds good, i will send the updated notes before friday afternoon.",
            finalSentBody: "sounds good, i will share the latest notes before friday morning.",
            outcome: moderate.outcome,
            editRatio: moderate.editRatio,
            createdAtMillis: nowMillis
        )
        let moderateRecords = MailVoiceFeedbackClassifier.ktoRecords(from: moderateEvent, referenceDateMillis: nowMillis)
        XCTAssertEqual(moderateRecords.count, 1)
        XCTAssertEqual(moderateRecords.first?.desirable, true)
        XCTAssertEqual(moderateRecords.first?.completion, moderateEvent.finalSentBody)

        let heavy = MailVoiceFeedbackClassifier.classifySentDraft(
            generated: "Dear Sam, thank you for reaching out about the timeline. I would be happy to discuss next steps.",
            finalSent: "works for me, let's sync at 2pm."
        )
        XCTAssertEqual(heavy.outcome, .sentHeavilyRewritten)
        XCTAssertGreaterThan(heavy.editRatio, MailVoiceFeedbackClassifier.heavyEditThreshold)

        let factOnly = MailVoiceFeedbackClassifier.classifySentDraft(
            generated: "I will send the $500 invoice to sam@plan.example on March 12 at 2pm via https://old.example/1.",
            finalSent: "I will send the $750 invoice to alex@plan.example on April 3 at 4:30pm via https://new.example/2."
        )
        XCTAssertEqual(factOnly.outcome, .sentFactOnlyEdit)

        let factEvent = MailVoiceDraftEvent(
            id: "fact-1",
            account: "noor@plan.example",
            register: "directRecipient",
            inboundPrompt: "Send invoice details?",
            generatedDraft: "I will send the $500 invoice to sam@plan.example on March 12 at 2pm via https://old.example/1.",
            finalSentBody: "I will send the $750 invoice to alex@plan.example on April 3 at 4:30pm via https://new.example/2.",
            outcome: .sentFactOnlyEdit,
            editRatio: factOnly.editRatio,
            createdAtMillis: nowMillis
        )
        XCTAssertTrue(MailVoiceFeedbackClassifier.ktoRecords(from: factEvent, referenceDateMillis: nowMillis).isEmpty)
    }

    func testRegeneratedGateRejectedAndDeletedWithoutReplyKTOEmissions() {
        let nowMillis: Int64 = 1_765_000_000_000

        let regenerated = MailVoiceDraftEvent(
            id: "regen-1",
            account: "noor@plan.example",
            register: "external",
            inboundPrompt: "Lunch Thursday?",
            generatedDraft: "Hope this finds you well! Let's reconnect soon.",
            finalSentBody: nil,
            outcome: .regenerated,
            editRatio: nil,
            createdAtMillis: nowMillis
        )
        let regenRecords = MailVoiceFeedbackClassifier.ktoRecords(from: regenerated, referenceDateMillis: nowMillis)
        XCTAssertEqual(regenRecords.count, 1)
        XCTAssertEqual(regenRecords.first?.desirable, false)
        XCTAssertEqual(regenRecords.first?.source, "regenerated")

        let rejected = MailVoiceDraftEvent(
            id: "gate-1",
            account: "noor@plan.example",
            register: "external",
            inboundPrompt: "Lunch Thursday?",
            generatedDraft: "Here's a draft reply:\nYes, works.",
            finalSentBody: nil,
            outcome: .gateRejected,
            editRatio: nil,
            createdAtMillis: nowMillis
        )
        let rejectedRecords = MailVoiceFeedbackClassifier.ktoRecords(from: rejected, referenceDateMillis: nowMillis)
        XCTAssertEqual(rejectedRecords.count, 1)
        XCTAssertEqual(rejectedRecords.first?.desirable, false)
        XCTAssertEqual(rejectedRecords.first?.source, "gateRejected")

        let deleted = MailVoiceDraftEvent(
            id: "del-1",
            account: "noor@plan.example",
            register: "external",
            inboundPrompt: "Newsletter update",
            generatedDraft: "thanks for the update.",
            finalSentBody: nil,
            outcome: .deletedWithoutReply,
            editRatio: nil,
            createdAtMillis: nowMillis
        )
        XCTAssertTrue(MailVoiceFeedbackClassifier.ktoRecords(from: deleted, referenceDateMillis: nowMillis).isEmpty)
    }

    func testRetrainPolicyThresholdsCooldownAndModelChanges() {
        let nowMillis: Int64 = 1_765_000_000_000
        let day: Int64 = 86_400_000

        XCTAssertEqual(
            MailVoiceRetrainPolicy.evaluate(MailVoiceRetrainInput(
                cleanSentCount: 149,
                newCleanSentSinceLastTrain: 149,
                newKTOOutcomesSinceLastTrain: 20,
                lastTrainedAtMillis: nil,
                nowMillis: nowMillis,
                trainedBaseModelID: nil,
                activeBaseModelID: "qwen3.5-4b-v6"
            )),
            .skip(reason: "insufficient_sent_history")
        )

        XCTAssertEqual(
            MailVoiceRetrainPolicy.evaluate(MailVoiceRetrainInput(
                cleanSentCount: 150,
                newCleanSentSinceLastTrain: 150,
                newKTOOutcomesSinceLastTrain: 0,
                lastTrainedAtMillis: nil,
                nowMillis: nowMillis,
                trainedBaseModelID: nil,
                activeBaseModelID: "qwen3.5-4b-v6"
            )),
            .train(reason: "cold_start")
        )

        XCTAssertEqual(
            MailVoiceRetrainPolicy.evaluate(MailVoiceRetrainInput(
                cleanSentCount: 200,
                newCleanSentSinceLastTrain: 5,
                newKTOOutcomesSinceLastTrain: 2,
                lastTrainedAtMillis: nowMillis - 3 * day,
                nowMillis: nowMillis,
                trainedBaseModelID: "qwen3.5-4b-v5",
                activeBaseModelID: "qwen3.5-4b-v6"
            )),
            .train(reason: "base_model_changed")
        )

        XCTAssertEqual(
            MailVoiceRetrainPolicy.evaluate(MailVoiceRetrainInput(
                cleanSentCount: 200,
                newCleanSentSinceLastTrain: 50,
                newKTOOutcomesSinceLastTrain: 25,
                lastTrainedAtMillis: nowMillis - 10 * day,
                nowMillis: nowMillis,
                trainedBaseModelID: "qwen3.5-4b-v6",
                activeBaseModelID: "qwen3.5-4b-v6"
            )),
            .skip(reason: "cooldown_active")
        )

        XCTAssertEqual(
            MailVoiceRetrainPolicy.evaluate(MailVoiceRetrainInput(
                cleanSentCount: 210,
                newCleanSentSinceLastTrain: 10,
                newKTOOutcomesSinceLastTrain: 5,
                lastTrainedAtMillis: nowMillis - 15 * day,
                nowMillis: nowMillis,
                trainedBaseModelID: "qwen3.5-4b-v6",
                activeBaseModelID: "qwen3.5-4b-v6"
            )),
            .skip(reason: "no_significant_drift")
        )

        XCTAssertEqual(
            MailVoiceRetrainPolicy.evaluate(MailVoiceRetrainInput(
                cleanSentCount: 230,
                newCleanSentSinceLastTrain: 30,
                newKTOOutcomesSinceLastTrain: 2,
                lastTrainedAtMillis: nowMillis - 15 * day,
                nowMillis: nowMillis,
                trainedBaseModelID: "qwen3.5-4b-v6",
                activeBaseModelID: "qwen3.5-4b-v6"
            )),
            .train(reason: "new_voice_evidence")
        )

        XCTAssertEqual(
            MailVoiceRetrainPolicy.evaluate(MailVoiceRetrainInput(
                cleanSentCount: 205,
                newCleanSentSinceLastTrain: 5,
                newKTOOutcomesSinceLastTrain: 15,
                lastTrainedAtMillis: nowMillis - 15 * day,
                nowMillis: nowMillis,
                trainedBaseModelID: "qwen3.5-4b-v6",
                activeBaseModelID: "qwen3.5-4b-v6"
            )),
            .train(reason: "new_voice_evidence")
        )
    }

    func testFeedbackStoreAppendLoadPruneExportAndPurge() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-ledger-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MailVoiceFeedbackStore(baseDirectory: root)
        let nowMillis: Int64 = 1_765_000_000_000
        let day: Int64 = 86_400_000
        let account = "noor@plan.example"

        let expired = MailVoiceDraftEvent(
            id: "old-1",
            account: account,
            register: "external",
            inboundPrompt: "Old ping",
            generatedDraft: "yes, sounds good.",
            finalSentBody: "yes, sounds good.",
            outcome: .sentUnchanged,
            editRatio: 0.0,
            createdAtMillis: nowMillis - 600 * day
        )
        let recentRewritten = MailVoiceDraftEvent(
            id: "recent-1",
            account: account,
            register: "directRecipient",
            inboundPrompt: "Can we meet Thursday?",
            generatedDraft: "Hope this finds you well! Happy to meet Thursday afternoon.",
            finalSentBody: "thursday 2pm works.",
            outcome: .sentHeavilyRewritten,
            editRatio: 0.85,
            createdAtMillis: nowMillis - 2 * day
        )
        let recentDeleted = MailVoiceDraftEvent(
            id: "recent-2",
            account: account,
            register: "external",
            inboundPrompt: "Monthly receipt",
            generatedDraft: "got it, thanks.",
            finalSentBody: nil,
            outcome: .deletedWithoutReply,
            editRatio: nil,
            createdAtMillis: nowMillis - 1 * day
        )

        try store.append(expired)
        try store.append(recentRewritten)
        try store.append(recentDeleted)

        let active = try store.loadEvents(account: account, nowMillis: nowMillis)
        XCTAssertEqual(active.map(\.id), ["recent-1", "recent-2"])

        try store.pruneExpired(account: account, nowMillis: nowMillis)
        let exportURL = root.appendingPathComponent("exports/kto_train.jsonl")
        let exportedCount = try store.exportKTOJSONL(account: account, to: exportURL, nowMillis: nowMillis)
        XCTAssertEqual(exportedCount, 2)

        let lines = try String(contentsOf: exportURL, encoding: .utf8).split(whereSeparator: \.isNewline)
        XCTAssertEqual(lines.count, 2)
        let decoded = try lines.map { try JSONDecoder().decode(MailVoiceKTORecord.self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded.map(\.desirable), [false, true])
        XCTAssertEqual(decoded.map(\.source), ["rewritten_draft", "final_sent"])

        try store.purge(account: account)
        XCTAssertTrue(try store.loadEvents(account: account, nowMillis: nowMillis).isEmpty)
    }

    func testStoredAccountsDecodeHexAndPurgeAll() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-ledger-all-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MailVoiceFeedbackStore(baseDirectory: root)
        let nowMillis: Int64 = 1_765_000_000_000

        XCTAssertNil(MailVoiceFeedbackStore.decodeAccountHex("default"))
        XCTAssertNil(MailVoiceFeedbackStore.decodeAccountHex("abc"))
        XCTAssertNil(MailVoiceFeedbackStore.decodeAccountHex("zz"))
        XCTAssertNil(MailVoiceFeedbackStore.decodeAccountHex("6E6F"))
        XCTAssertEqual(MailVoiceFeedbackStore.decodeAccountHex("6162"), "ab")

        try store.append(MailVoiceDraftEvent(
            id: "ev-1",
            account: "Noor@Plan.Example",
            register: "external",
            inboundPrompt: "Ping",
            generatedDraft: "Sure.",
            finalSentBody: "Sure.",
            outcome: .sentUnchanged,
            editRatio: 0.0,
            createdAtMillis: nowMillis
        ))
        try store.append(MailVoiceDraftEvent(
            id: "ev-2",
            account: "work@acme.example",
            register: "sameDomain",
            inboundPrompt: "Status?",
            generatedDraft: "On track.",
            finalSentBody: "On track.",
            outcome: .sentUnchanged,
            editRatio: 0.0,
            createdAtMillis: nowMillis
        ))
        XCTAssertEqual(store.storedAccounts(), ["noor@plan.example", "work@acme.example"])

        try store.purgeAll()
        XCTAssertTrue(store.storedAccounts().isEmpty)
        XCTAssertTrue(try store.loadEvents(account: "noor@plan.example", nowMillis: nowMillis).isEmpty)
        XCTAssertTrue(try store.loadEvents(account: "work@acme.example", nowMillis: nowMillis).isEmpty)

        let bounded = MailVoiceFeedbackClassifier.boundedInboundPrompt(
            instruction: String(repeating: "a ", count: 220),
            quotedEmail: String(repeating: "b ", count: 500)
        )
        XCTAssertLessThanOrEqual(bounded.count, 1_010)
        XCTAssertNil(MailVoiceFeedbackClassifier.gateRejectedEvent(
            account: "   ",
            register: "external",
            inboundPrompt: "Ping?",
            generatedDraft: "Hope this finds you well!",
            nowMillis: nowMillis
        ))
        let gateEvent = MailVoiceFeedbackClassifier.gateRejectedEvent(
            account: "  Noor@Plan.Example ",
            register: "external",
            inboundPrompt: "Ping?",
            generatedDraft: "Hope this finds you well!",
            nowMillis: nowMillis
        )
        XCTAssertEqual(gateEvent?.account, "noor@plan.example")
        XCTAssertEqual(gateEvent?.outcome, .gateRejected)
    }
}
#endif
