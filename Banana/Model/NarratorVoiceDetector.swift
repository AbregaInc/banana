#if BANANA_MODULE_PODCASTS
#if os(iOS) || os(macOS)
import Foundation
import AVFoundation
import Accelerate
import os

@MainActor
enum NarratorVoiceDetector {
    private static let log = Logger(subsystem: "com.boris.banana", category: "voice")

    struct Reading: Codable, Sendable {
        var gender: VoiceGender
        var confidence: Double
        var windowsUsed: Int
    }

    static func read(fileURL: URL) async -> Reading? {
        var verdicts: [(VoiceGender, Double)] = []
        for offset in VoiceGenderClassifier.sampleOffsets {
            guard let samples = await pcm(from: fileURL, at: offset) else { continue }
            guard containsSpeech(samples) else {
                log.debug("[voice] \(offset, privacy: .public)s: no speech, skipped")
                continue
            }
            guard let verdict = try? VoiceGenderClassifier.shared.classify(samples: samples) else { continue }
            verdicts.append((verdict.gender, verdict.confidence))
        }
        guard let first = verdicts.first else { return nil }
        guard verdicts.allSatisfy({ $0.0 == first.0 }) else {
            log.notice("[voice] windows disagreed; leaving this episode alone")
            return nil
        }
        return Reading(gender: first.0,
                       confidence: verdicts.map(\.1).min() ?? first.1,
                       windowsUsed: verdicts.count)
    }

    static let minimumEnergyVariation: Float = 0.70

    static func containsSpeech(_ samples: [Float]) -> Bool {
        guard samples.count > 16_000 else { return false }
        return energyVariation(samples) >= minimumEnergyVariation
    }

    static func energyVariation(_ samples: [Float], frame: Int = 800) -> Float {
        let frames = samples.count / frame
        guard frames > 4 else { return 0 }
        var energies = [Float](repeating: 0, count: frames)
        for index in 0..<frames {
            var sum: Float = 0
            samples.withUnsafeBufferPointer { buffer in
                vDSP_measqv(buffer.baseAddress! + index * frame, 1, &sum, vDSP_Length(frame))
            }
            energies[index] = sqrt(sum) + 1e-9
        }
        var mean: Float = 0, deviation: Float = 0
        vDSP_normalize(energies, 1, nil, 1, &mean, &deviation, vDSP_Length(frames))
        return mean > 0 ? deviation / mean : 0
    }

    static func spectralFlatness(_ samples: [Float]) -> Float {
        let count = 4096
        guard samples.count >= count else { return 0 }
        let start = (samples.count - count) / 2
        var windowed = [Float](repeating: 0, count: count)
        var window = [Float](repeating: 0, count: count)
        vDSP_hann_window(&window, vDSP_Length(count), Int32(vDSP_HANN_NORM))
        vDSP_vmul(Array(samples[start..<(start + count)]), 1, window, 1, &windowed, 1, vDSP_Length(count))
        let log2n = vDSP_Length(log2(Float(count)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 0 }
        defer { vDSP_destroy_fftsetup(setup) }
        var real = windowed, imaginary = [Float](repeating: 0, count: count)
        var magnitudes = [Float](repeating: 0, count: count / 2)
        real.withUnsafeMutableBufferPointer { realPtr in
            imaginary.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(count / 2))
            }
        }
        var count32 = Int32(magnitudes.count)
        var rooted = [Float](repeating: 0, count: magnitudes.count)
        vvsqrtf(&rooted, &magnitudes, &count32)
        var floored = rooted.map { $0 + 1e-12 }
        var arithmetic: Float = 0
        vDSP_meanv(floored, 1, &arithmetic, vDSP_Length(floored.count))
        guard arithmetic > 0 else { return 0 }
        var logs = [Float](repeating: 0, count: floored.count)
        var n = Int32(floored.count)
        vvlogf(&logs, &floored, &n)
        var meanLog: Float = 0
        vDSP_meanv(logs, 1, &meanLog, vDSP_Length(logs.count))
        return exp(meanLog) / arithmetic
    }

    static func pcm(from url: URL, at offset: TimeInterval) async -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let source = file.processingFormat
        let startFrame = AVAudioFramePosition(offset * source.sampleRate)
        let wanted = AVAudioFrameCount(20 * source.sampleRate)
        guard file.length > startFrame + AVAudioFramePosition(wanted) else { return nil }
        file.framePosition = startFrame
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: wanted),
              (try? file.read(into: buffer, frameCount: wanted)) != nil else { return nil }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: VoiceGenderClassifier.sampleRate,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target),
              let out = AVAudioPCMBuffer(pcmFormat: target,
                                         frameCapacity: AVAudioFrameCount(VoiceGenderClassifier.windowSamples))
        else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let channel = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength)))
    }
}
#endif
#endif
