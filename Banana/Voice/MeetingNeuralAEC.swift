#if os(macOS) && BANANA_MODULE_NOTES
@preconcurrency import AVFoundation
import Foundation
#if canImport(DTLNAecCoreML) && canImport(DTLNAec256)
import DTLNAecCoreML
import DTLNAec256
#endif

enum MeetingNeuralAEC {
    static let blockSize = 512
    static let targetSampleRate: Double = 16_000
    static let mixSampleRate: Double = 44_100

    static func processBuffers(mic: [Float], farEnd: [Float]) async throws -> [Float] {
        #if canImport(DTLNAecCoreML) && canImport(DTLNAec256)
        guard !mic.isEmpty else { return [] }
        return try await Task.detached(priority: .utility) {
            let config = DTLNAecConfig(
                modelSize: .medium,
                computeUnits: .cpuAndNeuralEngine,
                validateNumerics: true,
                clipOutput: true,
                enableLinkedGainControl: true
            )
            let processor = DTLNAecEchoProcessor(config: config)
            try processor.loadModels(from: DTLNAec256.bundle)

            var out: [Float] = []
            out.reserveCapacity(mic.count)
            var offset = 0
            while offset < mic.count {
                let end = min(mic.count, offset + Self.blockSize)
                let micChunk = Array(mic[offset..<end])
                let refChunk: [Float]
                if offset < farEnd.count {
                    let refEnd = min(farEnd.count, offset + micChunk.count)
                    var slice = Array(farEnd[offset..<refEnd])
                    if slice.count < micChunk.count {
                        slice.append(contentsOf: [Float](repeating: 0, count: micChunk.count - slice.count))
                    }
                    refChunk = slice
                } else {
                    refChunk = [Float](repeating: 0, count: micChunk.count)
                }
                processor.feedFarEnd(refChunk)
                out.append(contentsOf: processor.processNearEnd(micChunk))
                offset = end
            }
            out.append(contentsOf: processor.flush())
            if out.count > mic.count {
                return Array(out.prefix(mic.count))
            }
            return out
        }.value
        #else
        return mic
        #endif
    }

    static func processAndMix(
        micURL: URL,
        systemURL: URL,
        cleanedMicURL: URL,
        outputM4AURL: URL
    ) async throws {
        let micSamples = try readMonoFloatSamples(at: micURL)
        let sysSamples = try readMonoFloatSamples(at: systemURL)
        let cleaned = try await processBuffers(mic: micSamples, farEnd: sysSamples)

        try await Task.detached(priority: .utility) {
            try writeCAF(samples: cleaned, to: cleanedMicURL)
            let count = max(cleaned.count, sysSamples.count)
            var mixed = [Float](repeating: 0, count: count)
            for idx in 0..<count {
                let m = idx < cleaned.count ? cleaned[idx] : 0
                let s = idx < sysSamples.count ? sysSamples[idx] : 0
                let sum = m + s
                mixed[idx] = max(-0.98, min(0.98, tanhf(sum)))
            }
            try writeMixedM4A(samples16k: mixed, to: outputM4AURL)
        }.value
    }

    static func writeMixedM4A(fromMonoCAF cafURL: URL, to m4aURL: URL) throws {
        let samples = try readMonoFloatSamples(at: cafURL)
        try writeMixedM4A(samples16k: samples, to: m4aURL)
    }

    private static func readMonoFloatSamples(at url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0 else { return [] }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            return []
        }
        guard let readBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            return []
        }
        try file.read(into: readBuf)
        if abs(file.processingFormat.sampleRate - Self.targetSampleRate) < 1.0,
           file.processingFormat.channelCount == 1,
           let ptr = readBuf.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: ptr, count: Int(readBuf.frameLength)))
        }
        guard let converter = AVAudioConverter(from: file.processingFormat, to: format) else { return [] }
        let ratio = Self.targetSampleRate / max(1, file.processingFormat.sampleRate)
        let outCap = AVAudioFrameCount(max(64, Int(ceil(Double(readBuf.frameLength) * ratio)) + 64))
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: outCap) else { return [] }
        var supplied = false
        var err: NSError?
        converter.convert(to: outBuf, error: &err) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return readBuf
        }
        guard err == nil, outBuf.frameLength > 0, let ptr = outBuf.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
    }

    private static func writeCAF(samples: [Float], to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            return
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM),
                AVSampleRateKey: Int(Self.targetSampleRate),
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        guard !samples.isEmpty,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let ptr = buf.floatChannelData?[0] else {
            return
        }
        buf.frameLength = AVAudioFrameCount(samples.count)
        ptr.update(from: samples, count: samples.count)
        try file.write(from: buf)
    }

    private static func writeMixedM4A(samples16k: [Float], to url: URL) throws {
        let tmp = url.deletingLastPathComponent().appendingPathComponent("tmp-\(UUID().uuidString).m4a")
        try? FileManager.default.removeItem(at: tmp)
        guard let inFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ), let outPcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.mixSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            return
        }

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: Int(Self.mixSampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]

        do {
            let outFile = try AVAudioFile(
                forWriting: tmp,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            if !samples16k.isEmpty,
               let converter = AVAudioConverter(from: inFormat, to: outPcmFormat) {
                let blockSamples = 160_000
                var offset = 0
                while offset < samples16k.count {
                    let count = min(blockSamples, samples16k.count - offset)
                    guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(count)),
                          let inPtr = inBuf.floatChannelData?[0] else { break }
                    inBuf.frameLength = AVAudioFrameCount(count)
                    samples16k.withUnsafeBufferPointer { src in
                        guard let base = src.baseAddress else { return }
                        inPtr.update(from: base.advanced(by: offset), count: count)
                    }
                    let outCap = AVAudioFrameCount(Double(count) * (Self.mixSampleRate / Self.targetSampleRate) + 128)
                    if let outBuf = AVAudioPCMBuffer(pcmFormat: outPcmFormat, frameCapacity: outCap) {
                        var supplied = false
                        var err: NSError?
                        converter.convert(to: outBuf, error: &err) { _, status in
                            if supplied {
                                status.pointee = .noDataNow
                                return nil
                            }
                            supplied = true
                            status.pointee = .haveData
                            return inBuf
                        }
                        if err == nil, outBuf.frameLength > 0 {
                            try outFile.write(from: outBuf)
                        }
                    }
                    offset += count
                }
            }
        }
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}
#endif
