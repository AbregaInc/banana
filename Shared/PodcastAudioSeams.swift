#if BANANA_MODULE_PODCASTS
import Foundation

enum PodcastAudioSeams {

    struct FrameHeader: Sendable, Equatable {
        enum ChannelMode: UInt8, Sendable, Equatable {
            case stereo = 0
            case jointStereo = 1
            case dualChannel = 2
            case mono = 3
        }

        var bitrateKilobitsPerSecond: Int
        var sampleRate: Int
        var channelMode: ChannelMode
        var isPadded: Bool

        static let bitrateTable = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]

        static let sampleRateTable = [44100, 48000, 32000, 0]

        static func parse(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> FrameHeader? {
            guard b0 == 0xFF, (b1 & 0xE0) == 0xE0 else { return nil }
            guard (b1 >> 3) & 0x3 == 0x3 else { return nil }
            guard (b1 >> 1) & 0x3 == 0x1 else { return nil }

            let bitrate = bitrateTable[Int((b2 >> 4) & 0xF)]
            let sampleRate = sampleRateTable[Int((b2 >> 2) & 0x3)]
            guard bitrate > 0, sampleRate > 0 else { return nil }
            guard let mode = ChannelMode(rawValue: (b3 >> 6) & 0x3) else { return nil }

            return FrameHeader(bitrateKilobitsPerSecond: bitrate,
                               sampleRate: sampleRate,
                               channelMode: mode,
                               isPadded: (b2 >> 1) & 0x1 == 1)
        }

        var byteLength: Int {
            (144 * bitrateKilobitsPerSecond * 1000) / sampleRate + (isPadded ? 1 : 0)
        }

        var duration: Double { 1152.0 / Double(sampleRate) }
    }

    struct EncoderSettings: Sendable, Equatable {
        var bitrateKilobitsPerSecond: Int
        var sampleRate: Int
        var channelMode: FrameHeader.ChannelMode
    }

    struct EncoderRun: Sendable, Equatable {
        var settings: EncoderSettings
        var startByteOffset: Int
        var startTime: Double
        var frameCount: Int
        var duration: Double
        var resyncByteCountAtStart: Int

        var endTime: Double { startTime + duration }
    }

    struct FrameScan: Sendable, Equatable {

        enum TimingPath: String, Sendable {
            case constantBitrate
            case accumulatedFrameDurations
        }

        struct ByteTime: Sendable, Equatable {
            var byteOffset: Int
            var time: Double
        }

        var audioStartOffset: Int
        var byteCount: Int
        var scannedByteCount: Int
        var frameCount: Int
        var duration: Double
        var firstFrame: FrameHeader?
        var runs: [EncoderRun]
        var resyncByteCount: Int
        var endedOnIncompleteFrame: Bool
        var timingPath: TimingPath
        var byteTimeAnchors: [ByteTime]

        var isConstantBitrate: Bool { timingPath == .constantBitrate }

        func seconds(atByteOffset offset: Int) -> Double? {
            guard offset >= audioStartOffset, let first = firstFrame else { return nil }
            let uniformBytesPerSecond = Double(first.bitrateKilobitsPerSecond * 1000) / 8.0
            guard uniformBytesPerSecond > 0 else { return nil }

            switch timingPath {
            case .constantBitrate:
                return Double(offset - audioStartOffset) / uniformBytesPerSecond

            case .accumulatedFrameDurations:
                guard let firstAnchor = byteTimeAnchors.first else { return nil }
                if offset < firstAnchor.byteOffset {
                    return Double(offset - audioStartOffset) / uniformBytesPerSecond
                }
                guard offset < scannedByteCount else { return nil }
                var low = 0
                var high = byteTimeAnchors.count - 1
                var best = 0
                while low <= high {
                    let mid = (low + high) / 2
                    if byteTimeAnchors[mid].byteOffset <= offset {
                        best = mid
                        low = mid + 1
                    } else {
                        high = mid - 1
                    }
                }
                return byteTimeAnchors[best].time
            }
        }
    }

    static func scan(_ data: Data) -> FrameScan {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in scan(raw) }
    }

    private static func scan(_ bytes: UnsafeRawBufferPointer) -> FrameScan {
        let count = bytes.count
        let audioStart = audioStartOffset(bytes)

        var position = audioStart
        var time = 0.0
        var frameCount = 0
        var resyncByteCount = 0
        var runs: [EncoderRun] = []
        var firstFrame: FrameHeader?
        var isUniform = true
        var anchors: [FrameScan.ByteTime] = []
        var endedOnIncompleteFrame = false

        while position + 4 <= count {
            guard let header = FrameHeader.parse(bytes[position],
                                                 bytes[position + 1],
                                                 bytes[position + 2],
                                                 bytes[position + 3]) else {
                position += 1
                resyncByteCount += 1
                continue
            }
            let length = header.byteLength
            guard length > 4 else {
                position += 1
                resyncByteCount += 1
                continue
            }
            if position + length > count {
                endedOnIncompleteFrame = true
                break
            }

            if let first = firstFrame {
                if header.bitrateKilobitsPerSecond != first.bitrateKilobitsPerSecond
                    || header.sampleRate != first.sampleRate {
                    isUniform = false
                }
            } else {
                firstFrame = header
            }
            if !isUniform {
                anchors.append(FrameScan.ByteTime(byteOffset: position, time: time))
            }

            let settings = EncoderSettings(bitrateKilobitsPerSecond: header.bitrateKilobitsPerSecond,
                                           sampleRate: header.sampleRate,
                                           channelMode: header.channelMode)
            if var current = runs.last, current.settings == settings {
                current.frameCount += 1
                current.duration += header.duration
                runs[runs.count - 1] = current
            } else {
                runs.append(EncoderRun(settings: settings,
                                       startByteOffset: position,
                                       startTime: time,
                                       frameCount: 1,
                                       duration: header.duration,
                                       resyncByteCountAtStart: resyncByteCount))
            }

            frameCount += 1
            time += header.duration
            position += length
        }

        return FrameScan(audioStartOffset: audioStart,
                         byteCount: count,
                         scannedByteCount: position,
                         frameCount: frameCount,
                         duration: time,
                         firstFrame: firstFrame,
                         runs: runs,
                         resyncByteCount: resyncByteCount,
                         endedOnIncompleteFrame: endedOnIncompleteFrame,
                         timingPath: isUniform ? .constantBitrate : .accumulatedFrameDurations,
                         byteTimeAnchors: isUniform ? [] : anchors)
    }

    private static func audioStartOffset(_ bytes: UnsafeRawBufferPointer) -> Int {
        let count = bytes.count
        guard count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return 0 }
        var size = 0
        for index in 6..<10 { size = (size << 7) | Int(bytes[index] & 0x7F) }
        let footer = (bytes[5] & 0x10) != 0 ? 10 : 0
        return min(10 + size + footer, count)
    }

    static let standardSpotSeconds = 30.09

    static let spotToleranceSeconds = 0.03

    static let maximumSeamMarkerFrames = 2

    static let seamSearchSeconds = 90.0

    static func minimumPrefixByteCount(bitsPerSecond: Int,
                                       audioStartByte: Int,
                                       seconds: Double = PodcastAudioSeams.seamSearchSeconds) -> Int {
        guard bitsPerSecond > 0, seconds > 0 else { return max(0, audioStartByte) }
        let bytesPerSecond = Double(bitsPerSecond) / 8.0
        let slack = bytesPerSecond * standardSpotSeconds
        return max(0, audioStartByte) + Int((bytesPerSecond * seconds + slack).rounded(.up))
    }

    static func minimumPrefixByteCount(for scan: FrameScan,
                                       seconds: Double = PodcastAudioSeams.seamSearchSeconds) -> Int? {
        guard let first = scan.firstFrame else { return nil }
        return minimumPrefixByteCount(bitsPerSecond: first.bitrateKilobitsPerSecond * 1000,
                                      audioStartByte: scan.audioStartOffset,
                                      seconds: seconds)
    }

    struct SeamMarker: Sendable, Equatable {
        var byteOffset: Int
        var time: Double
        var frameCount: Int
        var settings: EncoderSettings
        var surroundingSettings: EncoderSettings
        var resyncByteCountAtStart: Int
    }

    static func seamMarkers(in scan: FrameScan) -> [SeamMarker] {
        guard scan.runs.count >= 3 else { return [] }
        var markers: [SeamMarker] = []
        for index in 1..<(scan.runs.count - 1) {
            let run = scan.runs[index]
            let before = scan.runs[index - 1]
            let after = scan.runs[index + 1]
            guard run.frameCount <= maximumSeamMarkerFrames else { continue }
            guard before.settings == after.settings else { continue }
            guard run.settings.channelMode != before.settings.channelMode else { continue }
            markers.append(SeamMarker(byteOffset: run.startByteOffset,
                                      time: run.startTime,
                                      frameCount: run.frameCount,
                                      settings: run.settings,
                                      surroundingSettings: before.settings,
                                      resyncByteCountAtStart: run.resyncByteCountAtStart))
        }
        return markers
    }

    static func spans(in scan: FrameScan) -> [SkipSpan] {
        let markers = seamMarkers(in: scan)
        guard markers.count >= 2 else { return [] }
        var spans: [SkipSpan] = []
        for index in 0..<(markers.count - 1) {
            let start = markers[index]
            let end = markers[index + 1]
            guard start.resyncByteCountAtStart == end.resyncByteCountAtStart else { continue }
            let length = end.time - start.time
            guard abs(length - standardSpotSeconds) <= spotToleranceSeconds else { continue }
            spans.append(SkipSpan(start: start.time,
                                  end: end.time,
                                  kind: .adPod,
                                  source: .encoderSeam,
                                  confidence: .automatic,
                                  sponsor: nil))
        }
        return spans
    }

    static func spans(in data: Data) -> [SkipSpan] {
        spans(in: scan(data))
    }
}
#endif
