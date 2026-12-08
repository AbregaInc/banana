import XCTest

final class PodcastSkipDetectionTests: XCTestCase {

    private static let frameSeconds = 1152.0 / 44100.0

    private enum Mode: UInt8 {
        case stereo = 0
        case jointStereo = 1
        case mono = 3
    }

    private func frame(mode: Mode, bitrateKilobits: Int = 128, sampleRate: Int = 44100) -> Data {
        let bitrateIndex = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]
            .firstIndex(of: bitrateKilobits)!
        let sampleRateIndex = [44100, 48000, 32000].firstIndex(of: sampleRate)!
        var bytes: [UInt8] = [
            0xFF,
            0xFB,
            UInt8(bitrateIndex << 4 | sampleRateIndex << 2),
            mode.rawValue << 6
        ]
        let length = (144 * bitrateKilobits * 1000) / sampleRate
        bytes.append(contentsOf: [UInt8](repeating: 0, count: length - 4))
        return Data(bytes)
    }

    private func frames(_ count: Int, mode: Mode, bitrateKilobits: Int = 128) -> Data {
        var data = Data()
        let one = frame(mode: mode, bitrateKilobits: bitrateKilobits)
        for _ in 0..<count { data.append(one) }
        return data
    }

    private func id3Tag(payloadSize: Int) -> Data {
        var bytes: [UInt8] = [0x49, 0x44, 0x33, 0x04, 0x00, 0x00]
        for shift in stride(from: 21, through: 0, by: -7) {
            bytes.append(UInt8((payloadSize >> shift) & 0x7F))
        }
        bytes.append(contentsOf: [UInt8](repeating: 0, count: payloadSize))
        return Data(bytes)
    }

    private func streamWithSeams(framesBetween: Int,
                                 markerFrames: Int = 1,
                                 lead: Int = 100,
                                 trail: Int = 100) -> Data {
        var data = frames(lead, mode: .jointStereo)
        data.append(frames(markerFrames, mode: .stereo))
        data.append(frames(framesBetween - markerFrames, mode: .jointStereo))
        data.append(frames(markerFrames, mode: .stereo))
        data.append(frames(trail, mode: .jointStereo))
        return data
    }

    func testWalksFramesAndReportsConstantBitrate() {
        let scan = PodcastAudioSeams.scan(frames(500, mode: .jointStereo))
        XCTAssertEqual(scan.audioStartOffset, 0)
        XCTAssertEqual(scan.frameCount, 500)
        XCTAssertEqual(scan.duration, 500 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertTrue(scan.isConstantBitrate)
        XCTAssertEqual(scan.timingPath, .constantBitrate)
        XCTAssertEqual(scan.resyncByteCount, 0)
        XCTAssertFalse(scan.endedOnIncompleteFrame)
        XCTAssertEqual(scan.runs.count, 1)
        XCTAssertEqual(scan.firstFrame?.bitrateKilobitsPerSecond, 128)
        XCTAssertEqual(scan.firstFrame?.sampleRate, 44100)
        XCTAssertEqual(scan.firstFrame?.byteLength, 417)
    }

    func testSkipsID3TagToFindWhereAudioBegins() {
        var data = id3Tag(payloadSize: 5000)
        data.append(frames(20, mode: .jointStereo))
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(scan.audioStartOffset, 5010)
        XCTAssertEqual(scan.frameCount, 20)
        XCTAssertEqual(scan.resyncByteCount, 0, "the walk should start exactly at the tag end")
    }

    func testID3TagLongerThanTheBytesInHandYieldsNothingRatherThanReadingOn() {
        var data = id3Tag(payloadSize: 300_000)
        data = data.prefix(4096)
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(scan.audioStartOffset, 4096)
        XCTAssertEqual(scan.frameCount, 0)
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty)
    }

    func testTruncatedFinalFrameIsIgnoredAndNothingIsReadPastTheBuffer() {
        var data = frames(300, mode: .jointStereo)
        data.append(frame(mode: .jointStereo).prefix(200))
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(scan.frameCount, 300, "a partial frame is not a frame")
        XCTAssertTrue(scan.endedOnIncompleteFrame)
        XCTAssertEqual(scan.scannedByteCount, 300 * 417)
        XCTAssertLessThan(scan.scannedByteCount, scan.byteCount)
        XCTAssertEqual(scan.duration, 300 * Self.frameSeconds, accuracy: 1e-9)
    }

    func testAFrameHeaderInTheLastThreeBytesCannotBeRead() {
        var data = frames(10, mode: .jointStereo)
        data.append(contentsOf: [0xFF, 0xFB, 0x90])
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(scan.frameCount, 10)
    }

    func testNonMP3BlobProducesNoFramesAndNoSpans() {
        let text = Data("this is not an mp3, it is a paragraph of text repeated many times. ".utf8)
        var data = Data()
        for _ in 0..<200 { data.append(text) }
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(scan.frameCount, 0)
        XCTAssertNil(scan.firstFrame)
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty)
        XCTAssertNil(scan.seconds(atByteOffset: 100))
    }

    func testBytesThatSyncButDeclareAnUnsupportedLayoutAreRejected() {
        let data = Data([UInt8](repeating: 0xFF, count: 10_000))
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(scan.frameCount, 0)
        XCTAssertEqual(scan.resyncByteCount, 10_000 - 3)
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty)
    }

    func testEmptyInputIsSafe() {
        let scan = PodcastAudioSeams.scan(Data())
        XCTAssertEqual(scan.frameCount, 0)
        XCTAssertEqual(scan.audioStartOffset, 0)
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty)
    }

    func testDataSliceWithANonZeroStartIndexIsScannedCorrectly() {
        var data = Data([0xAA, 0xBB, 0xCC])
        data.append(frames(50, mode: .jointStereo))
        let slice = data.dropFirst(3)
        XCTAssertNotEqual(slice.startIndex, 0, "the slice must actually be offset for this to test anything")
        let scan = PodcastAudioSeams.scan(slice)
        XCTAssertEqual(scan.frameCount, 50)
        XCTAssertEqual(scan.resyncByteCount, 0)
    }

    func testConstantBitrateConvertsOffsetsArithmetically() {
        var data = id3Tag(payloadSize: 1000)
        data.append(frames(400, mode: .jointStereo))
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(scan.timingPath, .constantBitrate)
        XCTAssertEqual(scan.seconds(atByteOffset: 1010 + 16_000)!, 1.0, accuracy: 1e-9)
        XCTAssertEqual(scan.seconds(atByteOffset: 1010)!, 0.0, accuracy: 1e-9)
        XCTAssertNil(scan.seconds(atByteOffset: 1009), "before audio starts there is no time")
        XCTAssertEqual(scan.seconds(atByteOffset: 1010 + 16_000_000)!, 1000.0, accuracy: 1e-6)
    }

    func testVariableBitrateAccumulatesRealFrameDurationsInsteadOfAssuming() {
        var data = frames(10, mode: .jointStereo, bitrateKilobits: 128)
        data.append(frames(10, mode: .jointStereo, bitrateKilobits: 192))
        let scan = PodcastAudioSeams.scan(data)

        XCTAssertFalse(scan.isConstantBitrate)
        XCTAssertEqual(scan.timingPath, .accumulatedFrameDurations)
        XCTAssertEqual(scan.frameCount, 20)
        XCTAssertEqual(scan.duration, 20 * Self.frameSeconds, accuracy: 1e-9)

        XCTAssertEqual(scan.byteTimeAnchors.count, 10)
        XCTAssertEqual(scan.byteTimeAnchors.first?.byteOffset, 10 * 417)

        let changeOffset = 10 * 417
        let accumulated = scan.seconds(atByteOffset: changeOffset)!
        XCTAssertEqual(accumulated, 10 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertNotEqual(accumulated, Double(changeOffset) / 16_000.0, accuracy: 1e-6)

        XCTAssertEqual(scan.seconds(atByteOffset: changeOffset + 626)!,
                       11 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertEqual(scan.seconds(atByteOffset: changeOffset + 300)!,
                       10 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertNil(scan.seconds(atByteOffset: scan.scannedByteCount + 1))
    }

    func testSeamAtTheMeasuredSpotLengthProducesAnAdPodSpan() throws {
        let spans = PodcastAudioSeams.spans(in: streamWithSeams(framesBetween: 1152))
        XCTAssertEqual(spans.count, 1)
        let span = try XCTUnwrap(spans.first)
        XCTAssertEqual(span.kind, .adPod)
        XCTAssertEqual(span.source, .encoderSeam)
        XCTAssertEqual(span.confidence, .automatic)
        XCTAssertNil(span.sponsor)
        XCTAssertEqual(span.start, 100 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertEqual(span.duration, 1152 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertEqual(span.duration, 30.0931, accuracy: 0.0001)
    }

    func testTheMeasuredSpotLengthsAllFireAndTheNextFrameEitherSideDoesNot() {
        for framesBetween in [1151, 1152, 1153] {
            let spans = PodcastAudioSeams.spans(in: streamWithSeams(framesBetween: framesBetween))
            XCTAssertEqual(spans.count, 1, "\(framesBetween) frames is a measured spot length")
        }
        for framesBetween in [1150, 1154] {
            let spans = PodcastAudioSeams.spans(in: streamWithSeams(framesBetween: framesBetween))
            XCTAssertTrue(spans.isEmpty, "\(framesBetween) frames is outside the measured band")
        }
    }

    func testSeamThatRevertsButIsTheWrongDurationProducesNoSpan() {
        let spans = PodcastAudioSeams.spans(in: streamWithSeams(framesBetween: 1100))
        XCTAssertTrue(spans.isEmpty)

        let scan = PodcastAudioSeams.scan(streamWithSeams(framesBetween: 1100))
        XCTAssertEqual(PodcastAudioSeams.seamMarkers(in: scan).count, 2)
    }

    func testStandardSpotLengthWithoutASeamProducesNoSpan() {
        let scan = PodcastAudioSeams.scan(frames(3000, mode: .jointStereo))
        XCTAssertTrue(PodcastAudioSeams.seamMarkers(in: scan).isEmpty)
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty)
    }

    func testModeChangeThatNeverRevertsIsNotASeam() {
        var data = frames(100, mode: .jointStereo)
        data.append(frames(1152, mode: .stereo))
        data.append(frames(100, mode: .mono))
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertTrue(PodcastAudioSeams.seamMarkers(in: scan).isEmpty)
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty)
    }

    func testModeRunLongerThanAFrameOrTwoIsNotASeamMarker() {
        XCTAssertEqual(PodcastAudioSeams.maximumSeamMarkerFrames, 2)
        let twoFrames = streamWithSeams(framesBetween: 1152, markerFrames: 2)
        XCTAssertEqual(PodcastAudioSeams.spans(in: twoFrames).count, 1)
        let threeFrames = streamWithSeams(framesBetween: 1152, markerFrames: 3)
        XCTAssertTrue(PodcastAudioSeams.spans(in: threeFrames).isEmpty)
    }

    func testLoneOpeningFrameInADifferentModeIsNotASeamMarker() {
        var data = frames(1, mode: .stereo)
        data.append(frames(1152, mode: .jointStereo))
        data.append(frames(1, mode: .stereo))
        data.append(frames(100, mode: .jointStereo))
        let scan = PodcastAudioSeams.scan(data)
        XCTAssertEqual(PodcastAudioSeams.seamMarkers(in: scan).count, 1)
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty)
    }

    func testThreeSeamsProduceTwoAdjacentSpansAsTheAdServerLaidThemOut() {
        var data = frames(812, mode: .jointStereo)
        data.append(frames(1, mode: .stereo))
        data.append(frames(1150, mode: .jointStereo))
        data.append(frames(1, mode: .stereo))
        data.append(frames(1152, mode: .jointStereo))
        data.append(frames(1, mode: .stereo))
        data.append(frames(500, mode: .jointStereo))
        let spans = PodcastAudioSeams.spans(in: data)

        XCTAssertEqual(spans.count, 2)
        XCTAssertEqual(spans[0].start, 812 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertEqual(spans[0].end, spans[1].start, accuracy: 1e-9, "declared slots are contiguous")
        XCTAssertEqual(spans[0].duration, 1151 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertEqual(spans[1].duration, 1153 * Self.frameSeconds, accuracy: 1e-9)
        XCTAssertEqual(spans[0].start, 21.2114, accuracy: 0.001)
    }

    func testSpanIsStillFoundWhenTheStreamIsCutOffMidFrameAfterTheSecondSeam() {
        let full = streamWithSeams(framesBetween: 1152)
        let truncated = full.prefix(1254 * 417 + 200)
        let scan = PodcastAudioSeams.scan(truncated)
        XCTAssertTrue(scan.endedOnIncompleteFrame)
        XCTAssertEqual(PodcastAudioSeams.spans(in: scan).count, 1)
    }

    func testSeamWhoseRevertHasNotArrivedYetIsNotYetASeam() {
        let full = streamWithSeams(framesBetween: 1152)
        let truncated = full.prefix(1253 * 417)
        XCTAssertTrue(PodcastAudioSeams.spans(in: truncated).isEmpty,
                      "a mode change with nothing after it has not been shown to revert")
    }

    func testTruncationBeforeTheSecondSeamProducesNoSpan() {
        let full = streamWithSeams(framesBetween: 1152)
        XCTAssertTrue(PodcastAudioSeams.spans(in: full.prefix(600 * 417)).isEmpty)
    }

    func testCorruptGapBetweenTwoSeamsDisqualifiesTheBlock() {
        let full = streamWithSeams(framesBetween: 1152)
        let markerEnd = 101 * 417
        var corrupted = Data(full.prefix(markerEnd))
        corrupted.append(contentsOf: [UInt8](repeating: 0x11, count: 5))
        corrupted.append(full.suffix(from: full.startIndex + markerEnd))

        let scan = PodcastAudioSeams.scan(corrupted)
        XCTAssertEqual(scan.resyncByteCount, 5)
        XCTAssertEqual(PodcastAudioSeams.seamMarkers(in: scan).count, 2, "both markers survive")
        XCTAssertTrue(PodcastAudioSeams.spans(in: scan).isEmpty, "but the block between them does not")
    }

    func testMinimumPrefixScalesWithBitrateAndCoversTheMeasuredSeamWindow() {
        let low = PodcastAudioSeams.minimumPrefixByteCount(bitsPerSecond: 128_000,
                                                          audioStartByte: 317_628)
        let high = PodcastAudioSeams.minimumPrefixByteCount(bitsPerSecond: 320_000,
                                                            audioStartByte: 319_350)
        XCTAssertGreaterThanOrEqual(Double(low - 317_628) / 16_000.0, 90.0)
        XCTAssertGreaterThanOrEqual(Double(high - 319_350) / 40_000.0, 90.0)
        XCTAssertEqual(Double(high - 319_350) / Double(low - 317_628), 2.5, accuracy: 0.001)
        XCTAssertGreaterThan(low, 1_700_000)
    }

    func testMinimumPrefixCanBeSizedFromAFirstSmallReadAlone() throws {
        var data = id3Tag(payloadSize: 1000)
        data.append(frames(20, mode: .jointStereo, bitrateKilobits: 320))
        let scan = PodcastAudioSeams.scan(data)
        let sized = try XCTUnwrap(PodcastAudioSeams.minimumPrefixByteCount(for: scan))
        XCTAssertEqual(sized,
                       PodcastAudioSeams.minimumPrefixByteCount(bitsPerSecond: 320_000,
                                                                audioStartByte: 1010))
        XCTAssertNil(PodcastAudioSeams.minimumPrefixByteCount(for: PodcastAudioSeams.scan(Data())))
    }

    private let headSleepy = "#657008#pre#1#317628##false#true,6fdb70c0-806f-11f1-b898-77fed515a894#1138078#pre#2#657009#2816ce1c-a6fb-11f1-b30a-1fee2391db35#true#true,7dcf1252-809e-11f1-a510-e3c0878e9f16#1619984#pre#3#1138079#8af725b4-81e3-11f1-bc66-9f8bbaae1417#true#true@eb20bace-a144-11f1-b3db-db5934dce09d#128000#317628"

    private let dupeC = "#658142#pre#1#318762##false#true,6fdb70c0-806f-11f1-b898-77fed515a894#1139212#pre#2#658143#2816ce1c-a6fb-11f1-b30a-1fee2391db35#true#true,#1621118#pre#3#1139213##true#true@3c232d8c-a143-11f1-b354-5379f7ac2c6e#128000#318762"

    private let dupeEp2 = "#1167805#pre#1#319350##false#true,#2372571#pre#2#1167806##true#true,372a772e-9859-11f1-b87a-63beb922b866#3575247#pre#3#2372572#1bc247a0-9bec-11f1-a9b6-9f16758f1c48#true#true@32742e24-9fce-11f1-b7d7-635450354b27#320000#319350"

    private let dupeEp3 = "#658500#pre#1#319120##false#true,6fdb70c0-806f-11f1-b898-77fed515a894#1139570#pre#2#658501#2816ce1c-a6fb-11f1-b30a-1fee2391db35#true#true,#1410406#pre#3#1139571##true#true@b2885948-9fcc-11f1-b03d-478821a1d293#128000#319120"

    func testParsesARealPayloadIntoAPromoAndTwoAds() throws {
        let layout = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: headSleepy))
        XCTAssertEqual(layout.bitsPerSecond, 128_000)
        XCTAssertEqual(layout.audioStartByte, 317_628)
        XCTAssertEqual(layout.episodeGUID, "eb20bace-a144-11f1-b3db-db5934dce09d")
        XCTAssertEqual(layout.slots.count, 3)
        XCTAssertEqual(layout.slots.map(\.position), ["pre", "pre", "pre"])
        XCTAssertEqual(layout.slots.map(\.index), [1, 2, 3])

        let spans = layout.spans
        XCTAssertEqual(spans.count, 3)
        XCTAssertEqual(spans.map(\.kind), [.networkPromo, .adPod, .adPod])
        XCTAssertEqual(Set(spans.map(\.source)), [.declaredByHost])
        XCTAssertEqual(Set(spans.map(\.confidence)), [.automatic])

        XCTAssertEqual(spans[0].start, 0.0, accuracy: 1e-6)
        XCTAssertEqual(spans[0].end, 21.2113125, accuracy: 1e-6)
        XCTAssertEqual(spans[1].start, 21.2113125, accuracy: 1e-6)
        XCTAssertEqual(spans[1].end, 51.2781875, accuracy: 1e-6)
        XCTAssertEqual(spans[2].start, 51.2781875, accuracy: 1e-6)
        XCTAssertEqual(spans[2].end, 81.3973125, accuracy: 1e-6)
        XCTAssertEqual(layout.adSpans.count, 2)
    }

    func testDeclaredAdBoundariesReproduceTheAcousticSeamTimes() throws {
        let layout = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: headSleepy))
        let spans = layout.spans
        XCTAssertEqual(spans[1].start, 21.211, accuracy: 0.001)
        XCTAssertEqual(spans[2].start, 51.278, accuracy: 0.001)
        XCTAssertEqual(spans[2].end, 81.398, accuracy: 0.001)
        for span in spans {
            let frames = span.duration / Self.frameSeconds
            XCTAssertEqual(frames, frames.rounded(), accuracy: 0.01,
                           "a declared slot should be a whole number of MP3 frames")
        }
        XCTAssertEqual(spans[1].duration / Self.frameSeconds, 1151, accuracy: 0.01)
        XCTAssertEqual(spans[2].duration / Self.frameSeconds, 1153, accuracy: 0.01)
    }

    func testAnAdWithNoCreativeGUIDIsStillAnAd() throws {
        let layout = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: dupeC))
        XCTAssertNil(layout.slots[2].creativeGUID)
        XCTAssertTrue(layout.slots[2].isInserted)
        XCTAssertEqual(layout.spans.map(\.kind), [.networkPromo, .adPod, .adPod])
        XCTAssertEqual(layout.spans[2].duration, 30.119125, accuracy: 1e-6)

        let ep2 = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: dupeEp2))
        XCTAssertNil(ep2.slots[1].creativeGUID)
        XCTAssertEqual(ep2.spans.map(\.kind), [.networkPromo, .adPod, .adPod])
    }

    func testTimingUsesTheDeclaredBitrateRatherThanAnyCarriedOverConstant() throws {
        let layout = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: dupeEp2))
        XCTAssertEqual(layout.bitsPerSecond, 320_000)
        XCTAssertEqual(layout.bytesPerSecond, 40_000)
        let spans = layout.spans
        XCTAssertEqual(spans[0].end, 21.21140, accuracy: 1e-5)
        XCTAssertEqual(spans[1].end, 51.33055, accuracy: 1e-5)
        XCTAssertEqual(spans[2].end, 81.39745, accuracy: 1e-5)
        XCTAssertEqual(spans[1].duration / Self.frameSeconds, 1153, accuracy: 0.01)
        XCTAssertEqual(spans[2].duration / Self.frameSeconds, 1151, accuracy: 0.01)
    }

    func testAudioStartIsReadPerEpisodeAndNotAssumed() throws {
        let a = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: headSleepy))
        let b = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: dupeC))
        XCTAssertEqual(a.audioStartByte, 317_628)
        XCTAssertEqual(b.audioStartByte, 318_762)
        XCTAssertNotEqual(a.audioStartByte, b.audioStartByte)
        XCTAssertEqual(a.spans[0].start, 0.0, accuracy: 1e-9)
        XCTAssertEqual(b.spans[0].start, 0.0, accuracy: 1e-9)
    }

    func testAShortDeclaredSlotIsHonouredRatherThanRoundedToASpot() throws {
        let layout = try XCTUnwrap(PodcastAdServerHeaders.layout(fromHeaderValue: dupeEp3))
        XCTAssertEqual(layout.spans.count, 3)
        XCTAssertEqual(layout.spans[2].duration, 16.92725, accuracy: 1e-6)
        XCTAssertEqual(layout.spans[2].kind, .adPod)
    }

    func testDeclaredLayoutAndTheFileItselfCorroborateEachOther() throws {
        var data = id3Tag(payloadSize: 1000)
        data.append(frames(50, mode: .jointStereo, bitrateKilobits: 128))
        let scan = PodcastAudioSeams.scan(data)
        let matching = try XCTUnwrap(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#2009#pre#1#1010##false#true@guid-a#128000#1010"))
        XCTAssertEqual(matching.agrees(with: scan), true)

        let stale = try XCTUnwrap(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#3009#pre#1#2010##false#true@guid-a#128000#2010"))
        XCTAssertEqual(stale.agrees(with: scan), false)

        XCTAssertNil(matching.agrees(with: PodcastAudioSeams.scan(Data())))
    }

    func testUnexpectedFieldCountYieldsNoSpans() {
        let extra = "#657008#pre#1#317628##false#true,6fdb70c0#1138078#pre#2#657009#flight#extra#true#true,7dcf1252#1619984#pre#3#1138079#flight#true#true@guid#128000#317628"
        XCTAssertNil(PodcastAdServerHeaders.layout(fromHeaderValue: extra))
        XCTAssertTrue(PodcastAdServerHeaders.spans(fromHeaders: ["x-megaphone-payload-2": extra]).isEmpty)

        let missing = "#657008#pre#1#317628##false@guid#128000#317628"
        XCTAssertNil(PodcastAdServerHeaders.layout(fromHeaderValue: missing))
    }

    func testMissingOrDuplicatedTrailerYieldsNoSpans() {
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#317628##false#true"))
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#317628##false#true@guid#128000"))
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#317628##false#true@guid#128000#317628@guid#128000#317628"))
    }

    func testHeaderThatDoesNotParseAtAllYieldsNoSpans() {
        for value in ["", "   ", "not a payload at all", "@", "@#!#", ",,,@guid#128000#0"] {
            XCTAssertNil(PodcastAdServerHeaders.layout(fromHeaderValue: value), "\(value)")
        }
    }

    func testNonNumericOrNegativeFieldsYieldNoSpans() {
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#abc#pre#1#317628##false#true@guid#128000#317628"))
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#-5##false#true@guid#128000#317628"),
                     "a negative offset would run a span backwards out of the episode")
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#317628##false#true@guid#0#317628"),
                     "a zero bitrate has no time in it")
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#317628##yes#true@guid#128000#317628"),
                     "a boolean field we cannot read is a field whose meaning we have lost")
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008##1#317628##false#true@guid#128000#317628"),
                     "an empty position token says nothing about where the slot sits")
    }

    func testIncoherentByteRangesYieldNoSpans() {
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#317628#pre#1#657008##false#true@guid#128000#317628"))
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#1000##false#true@guid#128000#317628"))
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#1#317628##false#true,#900000#pre#2#500000##true#true@guid#128000#317628"))
        XCTAssertNil(PodcastAdServerHeaders.layout(
            fromHeaderValue: "#657008#pre#2#317628##false#true,#900000#pre#1#657009##true#true@guid#128000#317628"))
    }

    func testHeaderLookupIgnoresCaseAndAbsenceYieldsNoSpans() {
        XCTAssertEqual(PodcastAdServerHeaders.spans(fromHeaders: ["X-Megaphone-Payload-2": headSleepy]).count, 3)
        XCTAssertTrue(PodcastAdServerHeaders.spans(fromHeaders: [:]).isEmpty)
        XCTAssertTrue(PodcastAdServerHeaders.spans(fromHeaders: [
            "x-megaphone-payload": "7dcf1252#1619985,6fdb70c0#1138079@eb20bace"
        ]).isEmpty)
    }

    func testReadsTheHeaderOffARealResponse() {
        let response = HTTPURLResponse(
            url: URL(string: "https://dcs-spotify.megaphone.fm/SGP5592287278.mp3")!,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: ["content-type": "audio/mpeg", "x-megaphone-payload-2": headSleepy]
        )!
        XCTAssertEqual(PodcastAdServerHeaders.spans(from: response).count, 3)
        XCTAssertEqual(PodcastAdServerHeaders.layout(from: response)?.bitsPerSecond, 128_000)
    }
}
