import CryptoKit
import XCTest

/// Banana Pi's Mac model files: the pin the app ships, and the checks that decide whether the
/// files on disk can be run or must be fetched again.
final class PinnedModelFilesTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pinned-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func manifest(_ files: [String: Data], revision: String = "0123456789abcdef") throws -> PinnedModelFiles.Manifest {
        let entries = files.mapValues { data in
            ["bytes": data.count, "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()] as [String: Any]
        }
        let json: [String: Any] = [
            "repo": "org/Tiny-Model", "revision": revision, "files": entries,
            "profile": ["modelId": "tiny", "serverModel": "locals/tiny", "name": "Tiny", "port": 41789,
                        "contextWindow": 4096, "maxTokens": 256, "thinkingLevel": "off"],
        ]
        return try JSONDecoder().decode(PinnedModelFiles.Manifest.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testTheShippedPinDecodesWithEveryFileHashedAndAServingProfile() throws {
        let url = SourceTree.root.appendingPathComponent("Banana/Pi/Resources/pi-local-model.json")
        let pin = try JSONDecoder().decode(PinnedModelFiles.Manifest.self, from: Data(contentsOf: url))
        XCTAssertEqual(pin.revision.count, 40, "a full commit, never a branch")
        XCTAssertNotNil(pin.files["model.safetensors"])
        XCTAssertTrue(pin.files.values.allSatisfy { $0.bytes > 0 && $0.sha256.count == 64 })
        XCTAssertEqual(pin.profile.serverModel.split(separator: "/").first, "locals")
        // Locals names a local-path model from that folder's lowercased basename, including
        // the revision suffix. A developer alias is not advertised by the bundled worker.
        XCTAssertEqual(pin.profile.serverModel, "locals/" + PinnedModelFiles.folder(for: pin).lastPathComponent.lowercased())
        XCTAssertLessThan(pin.profile.maxTokens, pin.profile.contextWindow)
        XCTAssertNil(pin.profile.directToolUse)
    }

    func testLargeAndMediumMlxServePinsEnableDirectToolUseWhileCompactUsesRouting() throws {
        let decode = { (filename: String) throws -> PinnedModelFiles.Manifest in
            let url = SourceTree.root.appendingPathComponent("Banana/Pi/Resources/\(filename)")
            return try JSONDecoder().decode(PinnedModelFiles.Manifest.self, from: Data(contentsOf: url))
        }
        let gemma = try decode("pi-local-model-gemma.json")
        let nemotron = try decode("pi-local-model-nemotron.json")
        let qwen = try decode("pi-local-model.json")
        XCTAssertEqual(gemma.profile.directToolUse, true)
        XCTAssertEqual(gemma.profile.promptCacheGiB, 2)
        XCTAssertEqual(nemotron.profile.directToolUse, true)
        XCTAssertNil(qwen.profile.directToolUse)
    }

    func testTheFolderIsNamedByRevisionSoANewPinNeverOverwritesTheOld() throws {
        let base = URL(fileURLWithPath: "/tmp/base")
        let a = PinnedModelFiles.folder(for: try manifest([:], revision: "aaaaaaaaaaaaaaaa"), base: base)
        let b = PinnedModelFiles.folder(for: try manifest([:], revision: "bbbbbbbbbbbbbbbb"), base: base)
        XCTAssertEqual(a.path, "/tmp/base/Banana Pi/Models/Tiny-Model@aaaaaaaaaaaa")
        XCTAssertNotEqual(a, b)
    }

    func testFilesAreReadyOnlyOnceVerifiedAndStamped() async throws {
        let files = ["config.json": Data("{}".utf8), "weights.bin": Data(repeating: 7, count: 1000)]
        let pin = try manifest(files)
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        XCTAssertFalse(PinnedModelFiles.isChecked(pin, in: folder), "present but never checked")
        try await PinnedModelFiles.verify(pin, in: folder)
        try PinnedModelFiles.stamp(pin, in: folder)
        XCTAssertTrue(PinnedModelFiles.isChecked(pin, in: folder))
        // A stamp from another revision doesn't count.
        XCTAssertFalse(PinnedModelFiles.isChecked(try manifest(files, revision: "fedcba9876543210"), in: folder))
    }

    func testAFileWhoseSizeChangedIsNoLongerReady() async throws {
        let files = ["weights.bin": Data(repeating: 1, count: 64)]
        let pin = try manifest(files)
        try files["weights.bin"]!.write(to: folder.appendingPathComponent("weights.bin"))
        try await PinnedModelFiles.verify(pin, in: folder)
        try PinnedModelFiles.stamp(pin, in: folder)
        try Data(repeating: 1, count: 10).write(to: folder.appendingPathComponent("weights.bin"))
        XCTAssertFalse(PinnedModelFiles.isChecked(pin, in: folder))
    }

    func testATamperedFileIsRejectedAndDeletedSoItIsFetchedAgain() async throws {
        let pin = try manifest(["weights.bin": Data(repeating: 1, count: 64)])
        let url = folder.appendingPathComponent("weights.bin")
        try Data(repeating: 2, count: 64).write(to: url)
        do {
            try await PinnedModelFiles.verify(pin, in: folder)
            XCTFail("a checksum mismatch must fail")
        } catch let failure as PinnedModelFailure {
            XCTAssertEqual(failure.message, "weights.bin didn’t match its checksum")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testAMissingFileIsIncomplete() async throws {
        let pin = try manifest(["weights.bin": Data(repeating: 1, count: 64)])
        do {
            try await PinnedModelFiles.verify(pin, in: folder)
            XCTFail("a missing file must fail")
        } catch let failure as PinnedModelFailure {
            XCTAssertEqual(failure.message, "weights.bin is incomplete")
        }
    }

    func testVerifyStopsPromptlyWhenCancelledWithoutDeletingFiles() async throws {
        let payload = Data(repeating: 9, count: 16 << 20)
        let pin = try manifest(["weights.bin": payload])
        let url = folder.appendingPathComponent("weights.bin")
        try payload.write(to: url)
        let task = Task { try await PinnedModelFiles.verify(pin, in: self.folder) }
        task.cancel()
        do {
            try await task.value
            XCTFail("cancelled verification should throw")
        } catch is CancellationError {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "cancelling must keep already downloaded files")
        }
    }

    func testDownloadPolicyTracksPartialCompletionAndHeadroom() throws {
        let partA = Data(repeating: 1, count: 400)
        let partB = Data(repeating: 2, count: 600)
        let pin = try manifest(["a.bin": partA, "b.bin": partB])
        try partA.write(to: folder.appendingPathComponent("a.bin"))

        XCTAssertEqual(LocalModelDownloadPolicy.completedBytes(pin, in: folder), 400)
        XCTAssertEqual(LocalModelDownloadPolicy.remainingBytes(pin, in: folder), 600)
        XCTAssertEqual(
            LocalModelDownloadPolicy.requiredFreeBytes(remainingBytes: 600),
            600 + LocalModelDownloadPolicy.requiredHeadroomBytes
        )
        XCTAssertTrue(LocalModelDownloadPolicy.hasSufficientDiskSpace(availableBytes: nil, remainingBytes: 600))
        XCTAssertFalse(LocalModelDownloadPolicy.hasSufficientDiskSpace(
            availableBytes: LocalModelDownloadPolicy.requiredHeadroomBytes + 599,
            remainingBytes: 600
        ))
        XCTAssertTrue(LocalModelDownloadPolicy.hasSufficientDiskSpace(
            availableBytes: LocalModelDownloadPolicy.requiredHeadroomBytes + 600,
            remainingBytes: 600
        ))
    }

    func testDownloadPolicyDeferralAndInlineOfferVisibility() {
        XCTAssertTrue(LocalModelDownloadPolicy.isDeferred(revision: "rev1", storedDeferredRevision: "rev1"))
        XCTAssertFalse(LocalModelDownloadPolicy.isDeferred(revision: "rev2", storedDeferredRevision: "rev1"))
        XCTAssertTrue(LocalModelDownloadPolicy.shouldShowInlineOffer(isReady: false, isActive: false, isFailed: false, isDeferred: false))
        XCTAssertFalse(LocalModelDownloadPolicy.shouldShowInlineOffer(isReady: false, isActive: false, isFailed: false, isDeferred: true))
        XCTAssertTrue(LocalModelDownloadPolicy.shouldShowInlineOffer(isReady: false, isActive: true, isFailed: false, isDeferred: true))
        XCTAssertTrue(LocalModelDownloadPolicy.shouldShowInlineOffer(isReady: false, isActive: false, isFailed: true, isDeferred: true))
        XCTAssertFalse(LocalModelDownloadPolicy.shouldShowInlineOffer(isReady: true, isActive: false, isFailed: false, isDeferred: false))
    }

    func testProgressThrottleSuppressesBurstAndEmitsIntervalAndCompletion() {
        var throttle = LocalModelDownloadPolicy.ProgressThrottle(minInterval: .milliseconds(250))
        let t0 = ContinuousClock.now
        XCTAssertTrue(throttle.shouldEmit(bytesWritten: 100, totalExpected: 1000, at: t0))
        XCTAssertFalse(throttle.shouldEmit(bytesWritten: 100, totalExpected: 1000, at: t0 + .seconds(1)), "duplicate count suppressed")
        XCTAssertFalse(throttle.shouldEmit(bytesWritten: 200, totalExpected: 1000, at: t0 + .milliseconds(100)))
        XCTAssertTrue(throttle.shouldEmit(bytesWritten: 300, totalExpected: 1000, at: t0 + .milliseconds(250)))
        XCTAssertTrue(throttle.shouldEmit(bytesWritten: 1000, totalExpected: 1000, at: t0 + .milliseconds(260)), "completion bypasses interval")
    }

    func testEligibleTiersAndSelectionPolicyRespectHardwareRAM() {
        let gib: UInt64 = 1 << 30
        XCTAssertEqual(MacInferenceTier.eligibleTiers(physicalBytes: 64 * gib, supportsLargeEngine: true), [.large, .medium, .compact])
        XCTAssertEqual(MacInferenceTier.eligibleTiers(physicalBytes: 24 * gib, supportsLargeEngine: true), [.medium, .compact])
        XCTAssertEqual(MacInferenceTier.eligibleTiers(physicalBytes: 16 * gib, supportsLargeEngine: true), [.compact])
        XCTAssertEqual(MacInferenceTier.eligibleTiers(physicalBytes: 64 * gib, supportsLargeEngine: false), [.compact])

        XCTAssertEqual(LocalModelSelectionPolicy.resolve(choiceID: nil, physicalBytes: 64 * gib, supportsLargeEngine: true), .large)
        XCTAssertEqual(LocalModelSelectionPolicy.resolve(choiceID: "auto", physicalBytes: 64 * gib, supportsLargeEngine: true), .large)
        XCTAssertEqual(LocalModelSelectionPolicy.resolve(choiceID: "medium", physicalBytes: 64 * gib, supportsLargeEngine: true), .medium)
        XCTAssertEqual(LocalModelSelectionPolicy.resolve(choiceID: "compact", physicalBytes: 24 * gib, supportsLargeEngine: true), .compact)
        XCTAssertNil(LocalModelSelectionPolicy.resolve(choiceID: "apple", physicalBytes: 64 * gib, supportsLargeEngine: true))
        XCTAssertEqual(LocalModelSelectionPolicy.resolve(choiceID: "large", physicalBytes: 16 * gib, supportsLargeEngine: true), .compact)
        XCTAssertEqual(LocalModelSelectionPolicy.resolve(choiceID: "unknown", physicalBytes: 24 * gib, supportsLargeEngine: true), .medium)
    }
}
