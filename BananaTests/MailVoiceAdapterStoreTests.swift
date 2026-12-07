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
                accounts: ["noor@plan.example"]
            )
        )
        XCTAssertEqual(rec1.relativePath, "adapters/adapter-1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.adaptersDirectory.appendingPathComponent("adapter-1").path))

        let selected = store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a")
        XCTAssertEqual(selected?.digest, rec1.adapterDigest)
        XCTAssertNil(store.activeSelection(forModelID: "other-model", revision: "rev-a"))
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-b"))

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
                accounts: ["noor@plan.example"]
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.adaptersDirectory.appendingPathComponent("adapter-1").path))
        XCTAssertEqual(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a")?.digest, rec2.adapterDigest)

        XCTAssertNil(store.resolveSafeDirectory(relativePath: "../escape"))
        XCTAssertNil(store.resolveSafeDirectory(relativePath: "/abs/path"))
        XCTAssertNil(store.resolveSafeDirectory(relativePath: "adapters/../escape"))
        XCTAssertNotNil(store.resolveSafeDirectory(relativePath: "adapters/adapter-2"))

        var tamperedState = store.loadState()
        tamperedState.active = MailVoiceAdapterRecord(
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
            accounts: rec2.accounts
        )
        try store.saveState(tamperedState)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a"))
        tamperedState.active = rec2
        try store.saveState(tamperedState)

        try store.setEnabled(false)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a"))
        try store.setEnabled(true)
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a"))

        let activeDir = try XCTUnwrap(store.resolveSafeDirectory(relativePath: rec2.relativePath))
        let backupWeights = try Data(contentsOf: activeDir.appendingPathComponent("adapters.safetensors"))
        try Data(repeating: 0x7F, count: 128).write(to: activeDir.appendingPathComponent("adapters.safetensors"), options: .atomic)
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a"))
        try backupWeights.write(to: activeDir.appendingPathComponent("adapters.safetensors"), options: .atomic)
        XCTAssertNotNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a"))

        try store.recordLoadFailure(digest: rec2.adapterDigest, reason: "LoraShape mismatch")
        XCTAssertNil(store.activeSelection(forModelID: "gemma-4-26b-a4b-it-4bit", revision: "rev-a"))
        XCTAssertEqual(store.loadState().lastError, "LoraShape mismatch")

        try store.resetAll()
        let resetState = store.loadState()
        XCTAssertTrue(resetState.enabled)
        XCTAssertNil(resetState.active)
        XCTAssertNil(resetState.lastError)
        XCTAssertNil(resetState.failedAdapterDigest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.adaptersDirectory.path))
    }
}
#endif
