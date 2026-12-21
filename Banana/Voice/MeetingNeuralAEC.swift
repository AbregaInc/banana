#if BANANA_FEATURE_VOICE
import Accelerate
import Foundation

struct MeetingEchoDelayEstimate: Equatable, Sendable {
    let lagSamples: Int
    let confidence: Double
}

enum MeetingEchoAlignment {
    static let frameLength = 1024
    static let minimumSignalRMS: Float = 1e-4
    static let minimumConfidence: Double = 8.0
    static let maximumWindowSeconds: Double = 20.0
    static let defaultMaxLagSeconds: Double = 0.5
    private static let phatFloor: Float = 1e-12

    static func estimateLag(
        mic: [Float],
        farEnd: [Float],
        sampleRate: Double = 16_000,
        maxLagSeconds: Double = defaultMaxLagSeconds
    ) -> MeetingEchoDelayEstimate? {
        let commonCount = min(mic.count, farEnd.count)
        guard commonCount >= frameLength, sampleRate > 0, maxLagSeconds > 0 else {
            return nil
        }

        let maxWindowSamples = max(frameLength, Int(maximumWindowSeconds * sampleRate))
        let windowCount = min(commonCount, maxWindowSamples)
        let start = max(0, (commonCount - windowCount) / 2)
        let micSlice = Array(mic[start..<(start + windowCount)])
        let refSlice = Array(farEnd[start..<(start + windowCount)])

        guard rms(micSlice) >= minimumSignalRMS, rms(refSlice) >= minimumSignalRMS else {
            return nil
        }

        let fftSize = nextPowerOfTwo(max(frameLength, 2 * windowCount))
        let half = fftSize / 2
        let log2n = vDSP_Length(log2(Double(fftSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return nil
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var micPadded = [Float](repeating: 0, count: fftSize)
        micPadded.replaceSubrange(0..<micSlice.count, with: micSlice)
        var refPadded = [Float](repeating: 0, count: fftSize)
        refPadded.replaceSubrange(0..<refSlice.count, with: refSlice)

        var micReal = [Float](repeating: 0, count: half)
        var micImag = [Float](repeating: 0, count: half)
        var refReal = [Float](repeating: 0, count: half)
        var refImag = [Float](repeating: 0, count: half)

        micReal.withUnsafeMutableBufferPointer { rBuf in
            micImag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                micPadded.withUnsafeBufferPointer { src in
                    src.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexSrc in
                        vDSP_ctoz(complexSrc, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }

        refReal.withUnsafeMutableBufferPointer { rBuf in
            refImag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                refPadded.withUnsafeBufferPointer { src in
                    src.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexSrc in
                        vDSP_ctoz(complexSrc, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }

        var prodReal = [Float](repeating: 0, count: half)
        var prodImag = [Float](repeating: 0, count: half)

        let dcProd = micReal[0] * refReal[0]
        let dcMag = max(abs(dcProd), phatFloor)
        prodReal[0] = dcMag > phatFloor ? dcProd / dcMag : 0

        let nyquistProd = micImag[0] * refImag[0]
        let nyquistMag = max(abs(nyquistProd), phatFloor)
        prodImag[0] = nyquistMag > phatFloor ? nyquistProd / nyquistMag : 0

        for k in 1..<half {
            let mr = micReal[k]
            let mi = micImag[k]
            let rr = refReal[k]
            let ri = refImag[k]
            let real = mr * rr + mi * ri
            let imag = mi * rr - mr * ri
            let mag = hypot(real, imag)
            if mag > phatFloor {
                prodReal[k] = real / mag
                prodImag[k] = imag / mag
            }
        }

        var corr = [Float](repeating: 0, count: fftSize)
        prodReal.withUnsafeMutableBufferPointer { rBuf in
            prodImag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                corr.withUnsafeMutableBufferPointer { out in
                    out.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexOut in
                        vDSP_ztoc(&split, 1, complexOut, 2, vDSP_Length(half))
                    }
                }
            }
        }

        let maxLag = min(half - 1, max(1, Int((maxLagSeconds * sampleRate).rounded())))
        var bestLag = 0
        var bestPeak: Float = 0
        var magnitudes: [Float] = []
        magnitudes.reserveCapacity(2 * maxLag + 1)

        for lag in (-maxLag)...maxLag {
            let idx = lag < 0 ? fftSize + lag : lag
            let mag = abs(corr[idx])
            magnitudes.append(mag)
            if mag > bestPeak {
                bestPeak = mag
                bestLag = lag
            }
        }

        guard !magnitudes.isEmpty else { return nil }
        magnitudes.sort()
        let median = magnitudes[magnitudes.count / 2]
        let confidence = Double(bestPeak) / max(Double(median), 1e-9)
        guard confidence >= minimumConfidence else {
            return nil
        }
        return MeetingEchoDelayEstimate(lagSamples: bestLag, confidence: confidence)
    }

    static func alignedFarEnd(farEnd: [Float], count: Int, lagSamples: Int) -> [Float] {
        guard count > 0 else { return [] }
        var aligned = [Float](repeating: 0, count: count)
        let dstStart = max(0, lagSamples)
        let srcStart = max(0, -lagSamples)
        let copyCount = min(count - dstStart, farEnd.count - srcStart)
        if copyCount > 0 {
            aligned.withUnsafeMutableBufferPointer { dst in
                farEnd.withUnsafeBufferPointer { src in
                    guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
                    dstBase.advanced(by: dstStart).update(from: srcBase.advanced(by: srcStart), count: copyCount)
                }
            }
        }
        return aligned
    }

    private static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var meanSquare: Float = 0
        vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(samples.count))
        return sqrt(meanSquare)
    }

    private static func nextPowerOfTwo(_ value: Int) -> Int {
        var power = 1
        while power < value {
            power <<= 1
        }
        return power
    }
}

#if os(macOS) && BANANA_MODULE_NOTES
@preconcurrency import AVFoundation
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
            let alignedReference: [Float]
            if let delay = MeetingEchoAlignment.estimateLag(mic: mic, farEnd: farEnd, sampleRate: targetSampleRate) {
                alignedReference = MeetingEchoAlignment.alignedFarEnd(
                    farEnd: farEnd,
                    count: mic.count,
                    lagSamples: delay.lagSamples
                )
            } else {
                alignedReference = farEnd
            }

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
                if offset < alignedReference.count {
                    let refEnd = min(alignedReference.count, offset + micChunk.count)
                    var slice = Array(alignedReference[offset..<refEnd])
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
        outputM4AURL: URL,
        skipAEC: Bool = false
    ) async throws {
        let micSamples = try readMonoFloatSamples(at: micURL)
        let sysSamples = try readMonoFloatSamples(at: systemURL)
        let cleaned = skipAEC ? micSamples : try await processBuffers(mic: micSamples, farEnd: sysSamples)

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
        let tmp = url.deletingLastPathComponent().appending(path: "tmp-\(UUID().uuidString).m4a")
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
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: tmp, to: url)
    }
}
#endif
#endif
