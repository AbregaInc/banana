#if !BANANA_PUBLIC
import XCTest

final class MailVoiceAdapterStoreTests: XCTestCase {
    private func makeAdapterDir(
        at url: URL,
        weights: Data = Data(repeating: 0x2A, count: 64),
        config: [String: Any]? = nil
    ) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try weights.write(to: url.appendingPathComponent("adapters.safetensors"), options: .atomic)
        let cfg = config ?? [
            "fine_tune_type": "lora",
            "num_layers": 8,
            "lora_parameters": ["rank": 8, "scale": 2.0, "dropout": 0.0],
        ]
        let cfgData = try JSONSerialization.data(withJSONObject: cfg, options: [.sortedKeys])
        try cfgData.write(to: url.appendingPathComponent("adapter_config.json"), options: .atomic)
    }

    func testValidationRejectsMissingEmptyOversizedAndMalformedAdapters() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-adapter-val-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let missingWeights = root.appendingPathComponent("missing-weights")
        try FileManager.default.createDirectory(at: missingWeights, withIntermediateDirectories: true)
        XCTAssertThrowsError(try MailVoiceAdapterStore.validateAdapterDirectory(missingWeights)) { error in
            XCTAssertEqual(error as? MailVoiceAdapterValidationError, .missingWeights)
        }

        let emptyWeights = root.appendingPathComponent("empty-weights")
        try makeAdapterDir(at: emptyWeights, weights: Data())
        XCTAssertThrowsError(try MailVoiceAdapterStore.validateAdapterDirectory(emptyWeights)) { error in
            XCTAssertEqual(error as? MailVoiceAdapterValidationError, .emptyWeights)
        }

        let oversized = root.appendingPathComponent("oversized")
        try makeAdapterDir(at: oversized, weights: Data(repeating: 1, count: 128))
        XCTAssertThrowsError(try MailVoiceAdapterStore.validateAdapterDirectory(oversized, maxBytes: 64)) { error in
            XCTAssertEqual(error as? MailVoiceAdapterValidationError, .oversizedWeights)
        }

        let missingConfig = root.appendingPathComponent("missing-config")
        try FileManager.default.createDirectory(at: missingConfig, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 16).write(to: missingConfig.appendingPathComponent("adapters.safetensors"))
        XCTAssertThrowsError(try MailVoiceAdapterStore.validateAdapterDirectory(missingConfig)) { error in
            XCTAssertEqual(error as? MailVoiceAdapterValidationError, .missingConfig)
        }

        let badType = root.appendingPathComponent("bad-type")
        try makeAdapterDir(at: badType, config: [
            "fine_tune_type": "dora",
            "num_layers": 8,
            "lora_parameters": ["rank": 8],
        ])
        XCTAssertThrowsError(try MailVoiceAdapterStore.validateAdapterDirectory(badType)) { error in
            XCTAssertEqual(error as? MailVoiceAdapterValidationError, .invalidConfig)
        }

        let boolLayers = root.appendingPathComponent("bool-layers")
        try makeAdapterDir(at: boolLayers, config: [
            "fine_tune_type": "lora",
            "num_layers": true,
            "lora_parameters": ["rank": 8],
        ])
        XCTAssertThrowsError(try MailVoiceAdapterStore.validateAdapterDirectory(boolLayers)) { error in
            XCTAssertEqual(error as? MailVoiceAdapterValidationError, .invalidConfig)
        }

        let zeroRank = root.appendingPathComponent("zero-rank")
        try makeAdapterDir(at: zeroRank, config: [
            "fine_tune_type": "lora",
            "num_layers": 8,
            "lora_parameters": ["rank": 0],
        ])
        XCTAssertThrowsError(try MailVoiceAdapterStore.validateAdapterDirectory(zeroRank)) { error in
            XCTAssertEqual(error as? MailVoiceAdapterValidationError, .invalidConfig)
        }

        let valid = root.appendingPathComponent("valid")
        try makeAdapterDir(at: valid)
        let digest = try MailVoiceAdapterStore.validateAdapterDirectory(valid)
        XCTAssertEqual(digest.count, 64)
    }

    func testPromoteSelectionGuardsFailureFallbackAndReset() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-adapter-store-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MailVoiceAdapterStore(baseDirectory: root)
        let account = "noor@plan.example"

        XCTAssertFalse(MailVoiceAdapterStore.sftTrainingEnabled)
        XCTAssertFalse(MailVoiceAdapterState().enabled)

        let stage1 = store.stagingDirectory.appendingPathComponent("run-1", isDirectory: true)
        try makeAdapterDir(at: stage1, weights: Data(repeating: 0x11, count: 128))
        let rec1 = try store.promoteVerifiedAdapter(
            from: stage1,
            record: MailVoiceAdapterRecord(
                id: "adapter-1",
                relativePath: "",
                baseModelID: "gemma-4-26b-a4b-it-4bit",
                baseRevision: "rev-a",
                trainedAtMillis: 1_000,
                sampleCount: 180,
                sftExamples: 180,
                adapterDigest: "",
                validated: true,
                validationSummary: "passed",
                account: account
            )
        )
        let dirName = MailVoiceAdapterStore.accountDirectoryName(for: account)
        XCTAssertEqual(rec1.relativePath, "adapters/\(dirName)/adapter-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.accountAdaptersDirectory(for: account).appendingPathComponent("adapter-1").path))

        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account))
        try store.setEnabled(true)

        let selected = store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account)
        XCTAssertEqual(selected?.digest, rec1.adapterDigest)
        XCTAssertNil(store.activeSelection(forModelID: "other-model", revision: "rev-a", account: account))
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-b", account: account))
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "other@plan.example"))

        let stage2 = store.stagingDirectory.appendingPathComponent("run-2", isDirectory: true)
        try makeAdapterDir(at: stage2, weights: Data(repeating: 0x22, count: 128))
        let rec2 = try store.promoteVerifiedAdapter(
            from: stage2,
            record: MailVoiceAdapterRecord(
                id: "adapter-2",
                relativePath: "",
                baseModelID: "gemma-4-26b-a4b-it-4bit",
                baseRevision: "rev-a",
                trainedAtMillis: 2_000,
                sampleCount: 195,
                sftExamples: 195,
                adapterDigest: "",
                validated: true,
                validationSummary: "passed",
                account: account
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.accountAdaptersDirectory(for: account).appendingPathComponent("adapter-1").path))
        XCTAssertEqual(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account)?.digest, rec2.adapterDigest)

        XCTAssertNil(store.resolveSafeDirectory(relativePath: "../escape"))
        XCTAssertNil(store.resolveSafeDirectory(relativePath: "/abs/path"))
        XCTAssertNil(store.resolveSafeDirectory(relativePath: "adapters/../escape"))
        XCTAssertNotNil(store.resolveSafeDirectory(relativePath: "adapters/\(dirName)/adapter-2"))

        var tamperedState = store.loadState()
        tamperedState.adaptersByAccount[account] = MailVoiceAdapterRecord(
            id: rec2.id,
            relativePath: "../outside",
            baseModelID: rec2.baseModelID,
            baseRevision: rec2.baseRevision,
            trainedAtMillis: rec2.trainedAtMillis,
            sampleCount: rec2.sampleCount,
            sftExamples: rec2.sftExamples,
            adapterDigest: rec2.adapterDigest,
            validated: true,
            validationSummary: rec2.validationSummary,
            account: account
        )
        try store.saveState(tamperedState)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account))
        tamperedState.adaptersByAccount[account] = rec2
        try store.saveState(tamperedState)

        try store.setEnabled(false)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account))
        try store.setEnabled(true)
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account))

        let activeDir = try XCTUnwrap(store.resolveSafeDirectory(relativePath: rec2.relativePath))
        let backupWeights = try Data(contentsOf: activeDir.appendingPathComponent("adapters.safetensors"))
        try Data(repeating: 0x7F, count: 128).write(to: activeDir.appendingPathComponent("adapters.safetensors"), options: .atomic)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account))
        try backupWeights.write(to: activeDir.appendingPathComponent("adapters.safetensors"), options: .atomic)
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account))

        try store.recordLoadFailure(account: account, digest: rec2.adapterDigest, reason: "lora_shape_mismatch")
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: account))
        XCTAssertEqual(store.loadState().lastErrorByAccount[account], "lora_shape_mismatch")

        try store.resetAll()
        let resetState = store.loadState()
        XCTAssertFalse(resetState.enabled)
        XCTAssertTrue(resetState.adaptersByAccount.isEmpty)
        XCTAssertTrue(resetState.lastErrorByAccount.isEmpty)
        XCTAssertTrue(resetState.failedDigestByAccount.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.adaptersDirectory.path))
    }

    func testPerAccountIsolationAndLegacyMigration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-adapter-iso-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MailVoiceAdapterStore(baseDirectory: root)
        try store.setEnabled(true)

        let noorStage = store.stagingDirectory.appendingPathComponent("noor-1", isDirectory: true)
        try makeAdapterDir(at: noorStage, weights: Data(repeating: 0x11, count: 64))
        let noorRec = try store.promoteVerifiedAdapter(
            from: noorStage,
            record: MailVoiceAdapterRecord(
                id: "noor-v1",
                relativePath: "",
                baseModelID: "gemma-4-26b-a4b-it-4bit",
                baseRevision: "rev-a",
                trainedAtMillis: 1_000,
                sampleCount: 160,
                sftExamples: 160,
                adapterDigest: "",
                validated: true,
                validationSummary: "passed",
                account: "  Noor@Plan.Example "
            )
        )

        let workStage = store.stagingDirectory.appendingPathComponent("work-1", isDirectory: true)
        try makeAdapterDir(at: workStage, weights: Data(repeating: 0x33, count: 64))
        let workRec = try store.promoteVerifiedAdapter(
            from: workStage,
            record: MailVoiceAdapterRecord(
                id: "work-v1",
                relativePath: "",
                baseModelID: "gemma-4-26b-a4b-it-4bit",
                baseRevision: "rev-a",
                trainedAtMillis: 1_100,
                sampleCount: 200,
                sftExamples: 200,
                adapterDigest: "",
                validated: true,
                validationSummary: "passed",
                account: "work@acme.example"
            )
        )

        let noorSel = store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "noor@plan.example")
        let workSel = store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "work@acme.example")
        XCTAssertEqual(noorSel?.digest, noorRec.adapterDigest)
        XCTAssertEqual(workSel?.digest, workRec.adapterDigest)
        XCTAssertNotEqual(noorSel?.directory, workSel?.directory)

        let noorStage2 = store.stagingDirectory.appendingPathComponent("noor-2", isDirectory: true)
        try makeAdapterDir(at: noorStage2, weights: Data(repeating: 0x44, count: 64))
        let noorRec2 = try store.promoteVerifiedAdapter(
            from: noorStage2,
            record: MailVoiceAdapterRecord(
                id: "noor-v2",
                relativePath: "",
                baseModelID: "gemma-4-26b-a4b-it-4bit",
                baseRevision: "rev-a",
                trainedAtMillis: 2_000,
                sampleCount: 190,
                sftExamples: 190,
                adapterDigest: "",
                validated: true,
                validationSummary: "passed",
                account: "noor@plan.example"
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.accountAdaptersDirectory(for: "noor@plan.example").appendingPathComponent("noor-v1").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.accountAdaptersDirectory(for: "work@acme.example").appendingPathComponent("work-v1").path))
        XCTAssertEqual(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "noor@plan.example")?.digest, noorRec2.adapterDigest)
        XCTAssertEqual(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "work@acme.example")?.digest, workRec.adapterDigest)

        try store.purgeAccount("noor@plan.example")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.accountAdaptersDirectory(for: "noor@plan.example").path))
        XCTAssertNil(store.loadState().adaptersByAccount["noor@plan.example"])
        XCTAssertEqual(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "work@acme.example")?.digest, workRec.adapterDigest)

        let multiLegacyJSON: [String: Any] = [
            "enabled": true,
            "active": [
                "id": "merged-1",
                "relativePath": "adapters/merged-1",
                "baseModelID": "gemma-4-26b-a4b-it-4bit",
                "baseRevision": "rev-a",
                "trainedAtMillis": 1_000,
                "sampleCount": 180,
                "sftExamples": 180,
                "adapterDigest": String(repeating: "a", count: 64),
                "validated": true,
                "accounts": ["noor@plan.example", "work@acme.example"],
            ],
        ]
        try JSONSerialization.data(withJSONObject: multiLegacyJSON).write(to: store.metadataURL, options: .atomic)
        let migratedMulti = store.loadState()
        XCTAssertFalse(migratedMulti.hasAdapters)

        let singleLegacyJSON: [String: Any] = [
            "enabled": true,
            "active": [
                "id": "single-1",
                "relativePath": "adapters/single-1",
                "baseModelID": "gemma-4-26b-a4b-it-4bit",
                "baseRevision": "rev-a",
                "trainedAtMillis": 1_000,
                "sampleCount": 180,
                "sftExamples": 180,
                "adapterDigest": String(repeating: "b", count: 64),
                "validated": true,
                "accounts": ["Noor@Plan.Example"],
            ],
        ]
        try JSONSerialization.data(withJSONObject: singleLegacyJSON).write(to: store.metadataURL, options: .atomic)
        let migratedSingle = store.loadState()
        XCTAssertEqual(migratedSingle.activeAdapter(for: "noor@plan.example")?.id, "single-1")
    }

    func testDeferred24HourPurgeReconnectAndImmediatePurge() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-retention-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MailVoiceAdapterStore(baseDirectory: root.appendingPathComponent("adapters-root", isDirectory: true))
        let feedback = MailVoiceFeedbackStore(baseDirectory: root.appendingPathComponent("feedback-root", isDirectory: true))
        let retention = MailVoiceDataRetention(adapterStore: store, feedbackStore: feedback)
        let hour: Int64 = 3_600_000
        let t0: Int64 = 1_765_000_000_000

        func seedAccount(_ acct: String, stamp: Int64) throws {
            let stage = store.stagingDirectory.appendingPathComponent("stage-\(acct)", isDirectory: true)
            try makeAdapterDir(at: stage, weights: Data(repeating: 0x55, count: 64))
            _ = try store.promoteVerifiedAdapter(
                from: stage,
                record: MailVoiceAdapterRecord(
                    id: "adapter-\(stamp)",
                    relativePath: "",
                    baseModelID: "gemma-4-26b-a4b-it-4bit",
                    baseRevision: "rev-a",
                    trainedAtMillis: stamp,
                    sampleCount: 170,
                    sftExamples: 170,
                    adapterDigest: "",
                    validated: true,
                    validationSummary: "passed",
                    account: acct
                )
            )
            try feedback.append(MailVoiceDraftEvent(
                id: "ev-\(acct)",
                account: acct,
                register: "external",
                inboundPrompt: "Ping?",
                generatedDraft: "Sounds good.",
                finalSentBody: "Sounds good.",
                outcome: .sentUnchanged,
                editRatio: 0.0,
                createdAtMillis: stamp
            ))
        }

        try store.setEnabled(true)
        try seedAccount("noor@plan.example", stamp: t0)
        try seedAccount("work@acme.example", stamp: t0)

        try retention.schedulePurge(account: "noor@plan.example", nowMillis: t0)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "noor@plan.example"))
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "work@acme.example"))

        try retention.schedulePurge(account: "noor@plan.example", nowMillis: t0 + 20 * hour)
        let beforeDeadline = try retention.purgeExpired(nowMillis: t0 + 23 * hour)
        XCTAssertTrue(beforeDeadline.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: feedback.fileURL(for: "noor@plan.example").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.accountAdaptersDirectory(for: "noor@plan.example").path))

        try retention.cancelPendingPurge(accounts: ["Noor@Plan.Example"])
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "noor@plan.example"))
        let afterReconnect = try retention.purgeExpired(nowMillis: t0 + 48 * hour)
        XCTAssertTrue(afterReconnect.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: feedback.fileURL(for: "noor@plan.example").path))

        let t1 = t0 + 50 * hour
        try retention.schedulePurge(account: "noor@plan.example", nowMillis: t1)
        let expired = try retention.purgeExpired(nowMillis: t1 + 24 * hour)
        XCTAssertEqual(expired, ["noor@plan.example"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: feedback.fileURL(for: "noor@plan.example").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.accountAdaptersDirectory(for: "noor@plan.example").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: feedback.fileURL(for: "work@acme.example").path))
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "work@acme.example"))

        let t2 = t1 + 30 * hour
        try seedAccount("noor@plan.example", stamp: t2)
        try retention.schedulePurgeAll(accounts: [], nowMillis: t2)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "noor@plan.example"))
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "work@acme.example"))

        try retention.cancelPendingPurge(accounts: ["noor@plan.example"])
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "noor@plan.example"))
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a", account: "work@acme.example"))
        let partialExpired = try retention.purgeExpired(nowMillis: t2 + 24 * hour)
        XCTAssertEqual(partialExpired, ["work@acme.example"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: feedback.fileURL(for: "work@acme.example").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: feedback.fileURL(for: "noor@plan.example").path))

        let t3 = t2 + 30 * hour
        try retention.schedulePurgeAll(accounts: [], nowMillis: t3)
        _ = try retention.purgeExpired(nowMillis: t3 + 24 * hour)
        XCTAssertTrue(feedback.storedAccounts().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.adaptersDirectory.path))
        XCTAssertFalse(store.loadState().hasAdapters)

        try seedAccount("noor@plan.example", stamp: t3 + hour)
        try retention.purgeAllImmediately()
        XCTAssertTrue(feedback.storedAccounts().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.adaptersDirectory.path))
    }

    func testErrorSanitizationAndStructuredCodeExtraction() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("voice-error-san-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MailVoiceAdapterStore(baseDirectory: root)

        XCTAssertEqual(MailVoiceAdapterStore.sanitizeErrorCode("validation_failed:invalid_tool_call"), "validation_failed:invalid_tool_call")
        XCTAssertEqual(MailVoiceAdapterStore.sanitizeErrorCode("trainer_exit_1"), "trainer_exit_1")
        XCTAssertEqual(MailVoiceAdapterStore.sanitizeErrorCode("JSONDecodeError: Hi Noor from secret@plan.example"), "unknown_error")
        XCTAssertEqual(MailVoiceAdapterStore.sanitizeErrorCode("line1\nline2"), "unknown_error")
        XCTAssertEqual(MailVoiceAdapterStore.sanitizeErrorCode(String(repeating: "a", count: 81)), "unknown_error")

        XCTAssertEqual(
            MailVoiceAdapterStore.extractStructuredErrorCode(from: "[train] step 1/2\n[error] error_code=invalid_sft_jsonl\n"),
            "invalid_sft_jsonl"
        )
        XCTAssertNil(MailVoiceAdapterStore.extractStructuredErrorCode(from: "[error] error_code=secret@plan.example"))
        XCTAssertNil(MailVoiceAdapterStore.extractStructuredErrorCode(from: "Traceback (most recent call last):"))

        try store.recordAttemptFailure(
            account: "noor@plan.example",
            nowMillis: 1_765_000_000_000,
            reason: "Traceback: private email secret@plan.example"
        )
        XCTAssertEqual(store.loadState().lastErrorByAccount["noor@plan.example"], "unknown_error")
        let persisted = try String(contentsOf: store.metadataURL, encoding: .utf8)
        XCTAssertFalse(persisted.contains("secret@plan.example"))
        XCTAssertFalse(persisted.contains("Traceback"))
    }
}
#endif
