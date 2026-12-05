import XCTest

@MainActor
final class SkipPlaybackTests: XCTestCase {

    private let show = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func span(_ start: Double, _ end: Double,
                      source: SkipSource = .encoderSeam,
                      kind: SkipKind = .adPod,
                      confidence: SkipConfidence = .automatic,
                      sponsor: String? = nil) -> SkipSpan {
        SkipSpan(start: start, end: end, kind: kind, source: source,
                 confidence: confidence, sponsor: sponsor)
    }

    private func plan(_ spans: [SkipSpan], bytes: Int64? = nil) -> EpisodeSkipPlan {
        EpisodeSkipPlan(episodeID: "ep-1", podcastID: show, spans: spans,
                        engineVersion: EpisodeSkipPlan.currentEngineVersion,
                        builtAt: Date(), audioByteCount: bytes)
    }

    private func makeTempDirectory(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testSkipCausedSeekDoesNotRegisterACorrection() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        let now = Date()
        let performed = engine.jump(from: 0, now: now)
        XCTAssertEqual(performed?.to, 30)

        XCTAssertNil(engine.userSeeked(to: performed!.to, now: now.addingTimeInterval(0.05)))
    }

    func testUserRewindIntoAJustSkippedSpanRegistersACorrection() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        let now = Date()
        XCTAssertNotNil(engine.jump(from: 0, now: now))

        let corrected = engine.userSeeked(to: 12, now: now.addingTimeInterval(4))
        XCTAssertEqual(corrected?.source, .encoderSeam)
        XCTAssertEqual(corrected?.start, 0)
    }

    func testRewindLongAfterTheSkipIsNotACorrection() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        let now = Date()
        XCTAssertNotNil(engine.jump(from: 0, now: now))

        XCTAssertNil(engine.userSeeked(to: 12, now: now.addingTimeInterval(120)))
    }

    func testSeekPastTheSkippedStretchIsNotACorrection() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(60, 90)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        let now = Date()
        XCTAssertNotNil(engine.jump(from: 60, now: now))
        XCTAssertNil(engine.userSeeked(to: 95, now: now.addingTimeInterval(2)))
    }

    func testASpanRewoundIntoStopsSkippingForTheRestOfTheEpisode() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        let now = Date()
        XCTAssertNotNil(engine.jump(from: 0, now: now))
        let corrected = engine.userSeeked(to: 12, now: now.addingTimeInterval(3))
        engine.demoteForSession(engine.collapsedRun(containing: corrected!))

        XCTAssertNil(engine.jump(from: 12, now: now.addingTimeInterval(4)))
    }

    func testAdjacentSpansCollapseIntoOneJump() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30, source: .declaredByHost),
                          span(30, 45, source: .encoderSeam, kind: .networkPromo)]),
                    corrections: SkipCorrectionBook(), audioByteCount: nil)

        let performed = engine.jump(from: 0)
        XCTAssertEqual(performed?.to, 45)
        XCTAssertEqual(performed?.spans.count, 2)
        XCTAssertEqual(performed?.label, "Ad + Promo")
    }

    func testSeparatedSpansAreTwoJumpsAndDemoteIndependently() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30), span(600, 640, source: .sponsorRead, kind: .hostReadAd)]),
                    corrections: SkipCorrectionBook(), audioByteCount: nil)

        XCTAssertEqual(engine.jump(from: 0)?.to, 30)
        XCTAssertEqual(engine.collapsedRun(containing: span(0, 30)).count, 1)

        engine.demoteForSession([span(0, 30)])
        XCTAssertEqual(engine.jump(from: 600)?.to, 640, "the later sponsor read is untouched")
    }

    func testRewindIntoOneSpanOfACollapsedJumpStopsTheWholeRun() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30, source: .declaredByHost),
                          span(30, 45, source: .encoderSeam)]),
                    corrections: SkipCorrectionBook(), audioByteCount: nil)

        let now = Date()
        XCTAssertNotNil(engine.jump(from: 0, now: now))
        let corrected = engine.userSeeked(to: 35, now: now.addingTimeInterval(2))
        XCTAssertEqual(corrected?.source, .encoderSeam, "the span actually landed in")

        let run = engine.collapsedRun(containing: corrected!)
        XCTAssertEqual(run.count, 2)
        engine.demoteForSession(run)
        XCTAssertNil(engine.jump(from: 0), "the move they rejected does not happen again")
    }

    func testPlanBuiltAgainstDifferentBytesIsRejected() {
        var engine = SkipPlaybackEngine()
        XCTAssertFalse(engine.load(plan([span(0, 30)], bytes: 48_000_000),
                                   corrections: SkipCorrectionBook(),
                                   audioByteCount: 51_500_000))
        XCTAssertNil(engine.plan)
        XCTAssertNil(engine.jump(from: 0))
    }

    func testPlanMatchingTheBytesInHandIsAccepted() {
        var engine = SkipPlaybackEngine()
        XCTAssertTrue(engine.load(plan([span(0, 30)], bytes: 48_000_000),
                                  corrections: SkipCorrectionBook(),
                                  audioByteCount: 48_000_000))
        XCTAssertEqual(engine.jump(from: 0)?.to, 30)
    }

    func testUnknownByteCountLeavesAPlanUsable() {
        var engine = SkipPlaybackEngine()
        XCTAssertTrue(engine.load(plan([span(0, 30)], bytes: 48_000_000),
                                  corrections: SkipCorrectionBook(), audioByteCount: nil))
    }

    func testStoreDropsAPlanWhoseBytesNoLongerMatch() throws {
        let dir = try makeTempDirectory("AdSkip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SkipPlanStore(directory: dir)
        store.store(StoredSkipPlan(plan: plan([span(0, 30)], bytes: 48_000_000),
                                   usedDeclaredSlots: true))

        XCTAssertNotNil(store.plan(for: "ep-1", audioByteCount: 48_000_000))
        XCTAssertNil(store.plan(for: "ep-1", audioByteCount: 12_345))
        XCTAssertNil(store.record(for: "ep-1"), "a rejected plan is dropped, not left to be found again")
    }

    func testPlanCoveringTheOpeningSupersedesTheFixedPreRoll() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 82)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        XCTAssertTrue(engine.supersedesFixedPreRoll(ofSeconds: 30))
        XCTAssertEqual(engine.jump(from: 0)?.to, 82)
    }

    func testPlanWithNothingInTheOpeningLeavesTheFixedPreRollAlone() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(600, 640, source: .sponsorRead, kind: .hostReadAd)]),
                    corrections: SkipCorrectionBook(), audioByteCount: nil)

        XCTAssertFalse(engine.supersedesFixedPreRoll(ofSeconds: 30))
    }

    func testARejectedPlanNeverSupersedesTheFixedPreRoll() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 82)], bytes: 1), corrections: SkipCorrectionBook(), audioByteCount: 2)

        XCTAssertFalse(engine.supersedesFixedPreRoll(ofSeconds: 30),
                       "a plan that does not describe these bytes cannot own this show's opening")
    }

    func testADetectorRetiredOnThisShowStopsSkippingSilently() {
        var book = SkipCorrectionBook()
        let sponsorSpan = span(600, 640, source: .sponsorRead, kind: .hostReadAd, sponsor: "Vanta")
        book.recordCorrection(for: sponsorSpan, podcastID: show)

        var engine = SkipPlaybackEngine()
        engine.load(plan([sponsorSpan]), corrections: book, audioByteCount: nil)

        XCTAssertNil(engine.jump(from: 600))
        XCTAssertEqual(engine.plan?.spans.first?.confidence, .offered, "still visible, just not silent")
    }

    func testTheMasterSwitchStopsEverythingWithoutDiscardingThePlan() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(0, 30)]), corrections: SkipCorrectionBook(), audioByteCount: nil)
        engine.isEnabled = false

        XCTAssertNil(engine.jump(from: 0))
        XCTAssertFalse(engine.supersedesFixedPreRoll(ofSeconds: 30))
        XCTAssertNotNil(engine.plan, "the episode screen still has something honest to show")
    }

    func testCorrectionsSurviveAReload() throws {
        let dir = try makeTempDirectory("AdSkip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sponsorSpan = span(600, 640, source: .sponsorRead, kind: .hostReadAd, sponsor: "Vanta")

        SkipPlanStore(directory: dir).recordCorrection(for: sponsorSpan, podcastID: show)

        let reloaded = SkipPlanStore(directory: dir)
        XCTAssertEqual(reloaded.retiredDetectors(forShow: show), [.sponsorRead])
        XCTAssertFalse(reloaded.corrections.allowsAutomatic(sponsorSpan, podcastID: show))
    }

    func testUnreadableCorrectionsAreQuarantinedRatherThanOverwritten() throws {
        let dir = try makeTempDirectory("AdSkip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("skip-corrections.json")
        try Data("definitely not { valid json [".utf8).write(to: url)

        _ = SkipPlanStore(directory: dir)

        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("skip-corrections.corrupt-") },
                      "the original is copied aside before any save can reach it")
        XCTAssertEqual(try Data(contentsOf: url).count, "definitely not { valid json [".count,
                       "and the original itself is left exactly where it was")
    }

    func testOneCorruptPlanDoesNotTakeTheOthersWithIt() throws {
        let dir = try makeTempDirectory("AdSkip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("skip-plans.json")
        let json = """
        {
          "good": {"plan": {"episodeID":"good","podcastID":"\(show.uuidString)","spans":[],"engineVersion":\(EpisodeSkipPlan.currentEngineVersion)}},
          "bad": {"plan": {"episodeID":"bad"}}
        }
        """
        try Data(json.utf8).write(to: url)

        let store = SkipPlanStore(directory: dir)
        XCTAssertNotNil(store.record(for: "good"))
        XCTAssertNil(store.record(for: "bad"))
    }

    func testNewDeclaredSlotsForDifferentBytesDropTheOldPlan() throws {
        let dir = try makeTempDirectory("AdSkip")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SkipPlanStore(directory: dir)
        store.store(DeclaredAdSlots(episodeID: "ep-1",
                                    headers: ["x-megaphone-payload": "first"],
                                    byteCount: 48_000_000))
        store.store(StoredSkipPlan(plan: plan([span(0, 30)]), usedDeclaredSlots: true))

        store.store(DeclaredAdSlots(episodeID: "ep-1",
                                    headers: ["x-megaphone-payload": "second"],
                                    byteCount: 51_500_000))
        XCTAssertNil(store.record(for: "ep-1"))
    }

    func testHeaderCaptureKeepsAdHeadersAndDiscardsTransportNoise() {
        let slots = DeclaredAdSlots.capture(
            episodeID: "ep-1",
            headers: [
                "X-Megaphone-Payload": "slot=0-1200000",
                "Set-Cookie": "session=secret",
                "Content-Type": "audio/mpeg",
                "x-podtrac-id": "abc",
            ],
            byteCount: 48_000_000)

        XCTAssertEqual(Set(slots.headers.keys), ["x-megaphone-payload", "x-podtrac-id"])
        XCTAssertEqual(slots.byteCount, 48_000_000)
    }

    func testRebuildIsOnlyWorthItWhenTheInputsImproved() {
        let headersOnly = StoredSkipPlan(plan: plan([span(0, 30)]), usedDeclaredSlots: true)
        XCTAssertTrue(headersOnly.improvedBy(transcript: true, declaredSlots: true, localAudio: false))
        XCTAssertFalse(headersOnly.improvedBy(transcript: false, declaredSlots: true, localAudio: false))

        let complete = StoredSkipPlan(plan: plan([span(0, 30)]), usedTranscript: true,
                                      usedDeclaredSlots: true, usedLocalAudio: true)
        XCTAssertFalse(complete.improvedBy(transcript: true, declaredSlots: true, localAudio: true))
    }

    func testSeekingIntoASpanStopsItBeingSkipped() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(10, 40)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        engine.noteDeliberateVisit(to: 25)

        XCTAssertNil(engine.jump(from: 25), "playback must stay where the listener put it")
        XCTAssertNil(engine.jump(from: 11), "and must not be bounced out on the way through either")
    }

    func testSeekingJustBeforeASpanAlsoStopsIt() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(10, 40)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        engine.noteDeliberateVisit(to: 8)

        XCTAssertNil(engine.jump(from: 10), "the span aimed at must not skip once reached")
    }

    func testSeekingElsewhereLeavesSkippingArmed() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(10, 40)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        engine.noteDeliberateVisit(to: 300)

        XCTAssertEqual(engine.jump(from: 10)?.to, 40, "an untouched span should still skip")
    }

    func testDeliberateVisitIsNotACorrection() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(10, 40)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        engine.noteDeliberateVisit(to: 25)

        XCTAssertNil(engine.userSeeked(to: 25), "no skip happened, so there is nothing to object to")
    }

    func testDeliberateVisitSuppressesTheWholeCollapsedRun() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(10, 40), span(40, 70)]), corrections: SkipCorrectionBook(), audioByteCount: nil)

        engine.noteDeliberateVisit(to: 25)

        XCTAssertNil(engine.jump(from: 45), "the second half of the same move must stay reachable")
    }

    func testAJumpThatBarelyMovesIsRefusedRatherThanLooping() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(76.0, 76.1)]), corrections: SkipCorrectionBook(), audioByteCount: nil)
        XCTAssertNil(engine.jump(from: 76.0),
                     "a 0.1s advance is not worth a seek, and re-arming after one is how it spins")
    }

    func testARealAdIsStillSkippedNormally() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(76, 136)]), corrections: SkipCorrectionBook(), audioByteCount: nil)
        XCTAssertEqual(engine.jump(from: 76)?.to, 136, "a real ad must still skip")
    }

    func testTheMinimumAdvanceBoundaryIsExact() {
        let floor = SkipPlaybackEngine.minimumAdvance
        var justUnder = SkipPlaybackEngine()
        justUnder.load(plan([span(10, 10 + floor - 0.01)]), corrections: SkipCorrectionBook(), audioByteCount: nil)
        XCTAssertNil(justUnder.jump(from: 10))

        var exactly = SkipPlaybackEngine()
        exactly.load(plan([span(10, 10 + floor)]), corrections: SkipCorrectionBook(), audioByteCount: nil)
        XCTAssertEqual(exactly.jump(from: 10)?.to, 10 + floor)
    }

    func testRecheckingFromEachDestinationTerminates() {
        var engine = SkipPlaybackEngine()
        engine.load(plan([span(76, 90), span(90.2, 95), span(95.1, 95.2)]),
                    corrections: SkipCorrectionBook(), audioByteCount: nil)
        var position = 76.0
        var hops = 0
        while let performed = engine.jump(from: position), hops < 50 {
            XCTAssertGreaterThan(performed.to, position, "every hop must advance")
            position = performed.to
            hops += 1
        }
        XCTAssertLessThan(hops, 50, "re-checking from each destination must reach a fixed point")
    }

    func testAVPlayerCallbacksHopToMainQueueBeforeAssumingMainActor() throws {
        let source = try String(
            contentsOf: SourceTree.root.appendingPathComponent("Banana/Model/PlayerController.swift"),
            encoding: .utf8
        )
        let seekStart = try XCTUnwrap(source.range(of: "private func performSeek("))
        let seekEnd = try XCTUnwrap(source.range(of: "func adoptRemotePosition(", range: seekStart.upperBound..<source.endIndex))
        let seekSlice = source[seekStart.lowerBound..<seekEnd.lowerBound]
        XCTAssertTrue(seekSlice.contains("Self.runOnMain"), "performSeek completion must hop via Self.runOnMain")
        XCTAssertFalse(seekSlice.contains("MainActor.assumeIsolated"), "performSeek must not assume MainActor inside AVPlayer.seek completion")

        let observeStart = try XCTUnwrap(source.range(of: "private func observeTimeControl()"))
        let observeEnd = try XCTUnwrap(source.range(of: "private func handleTimeControlStatus(", range: observeStart.upperBound..<source.endIndex))
        let observeSlice = source[observeStart.lowerBound..<observeEnd.lowerBound]
        XCTAssertTrue(observeSlice.contains("Self.runOnMain"), "timeControlStatus KVO observer must hop via Self.runOnMain")
        XCTAssertFalse(observeSlice.contains("MainActor.assumeIsolated"), "observeTimeControl must not assume MainActor inside AVPlayer KVO callback")

        let helperStart = try XCTUnwrap(source.range(of: "nonisolated static func runOnMain("))
        let helperSlice = source[helperStart.lowerBound..<source.index(helperStart.lowerBound, offsetBy: min(400, source.distance(from: helperStart.lowerBound, to: source.endIndex)))]
        XCTAssertTrue(helperSlice.contains("Thread.isMainThread") && helperSlice.contains("DispatchQueue.main.async"))
    }
}
