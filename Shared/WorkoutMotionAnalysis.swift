#if BANANA_MODULE_WORKOUTS
import Foundation
import Accelerate

enum WorkoutMotionAnalysis {

    enum ActivityHint: Sendable {
        case swim, runOrWalk, other

        var searchBandHz: ClosedRange<Double> {
            switch self {
            case .swim: 0.4...1.2
            case .runOrWalk: 1.2...3.3
            case .other: 0.3...4.0
            }
        }

        var correlationFloor: Float {
            self == .other ? 0.9 : WorkoutMotionAnalysis.minCorrelation
        }

        var spectrogramWindowSamples: Int {
            switch self {
            case .swim: return 512
            case .runOrWalk: return 256
            case .other: return 128
            }
        }

        var spectrogramMaxHz: Float {
            Float(searchBandHz.upperBound) * 1.4
        }
    }

    struct Series: Sendable, Codable {
        var t: [Float]
        var x: [Float]
        var y: [Float]
        var z: [Float]
        var magnitude: [Float]
    }

    struct Cycle: Sendable, Identifiable, Codable {
        let id: Int
        var lap: Int?
        var startT: Float
        var periodSeconds: Float
        var phaseX: [Float]
        var phaseY: [Float]
        var phaseZ: [Float]
        var offBaseline: Bool
    }

    struct SpectrogramFrame: Sendable, Codable { var t: Float; var dominantHz: Float; var bins: [Float] }
    struct Spectrogram: Sendable, Codable { var frames: [SpectrogramFrame]; var binHz: Float; var maxHz: Float }

    struct Result: Sendable, Codable {
        var accel: Series?
        var cycles: [Cycle]
        var spectrogram: Spectrogram?
        var cadenceHzTrace: [WorkoutMetricPoint]
        var warnings: [String]
        var pageConsistency: [Int: Float]
    }

    private static let targetHz: Double = 25
    private static let gapThreshold: TimeInterval = 0.2
    private static let bandLow: Double = 0.3
    private static let bandHigh: Double = 4.0
    private static let windowSeconds: Double = 10
    private static let minCorrelation: Float = 0.25
    private static let minVariance: Float = 1e-6
    private static let outlierFraction: Float = 0.3
    private static let minDominantSearchHz: Float = 0.15

    static func analyze(accelSamples: [FitnessSample], lapBoundaries: [TimeInterval], hint: ActivityHint,
                         cadenceAnchorHz: [WorkoutMetricPoint] = []) -> Result {
        let sorted = accelSamples.filter { $0.kind == .accel }.sorted { $0.t < $1.t }
        guard sorted.count > 1 else {
            return Result(accel: nil, cycles: [], spectrogram: nil, cadenceHzTrace: [], warnings: [], pageConsistency: [:])
        }

        let (chunks, warnings) = resampleIntoChunks(sorted)
        guard !chunks.isEmpty else {
            return Result(accel: nil, cycles: [], spectrogram: nil, cadenceHzTrace: [], warnings: warnings, pageConsistency: [:])
        }

        var cycles: [Cycle] = []
        var nextID = 0
        let searchBand = hint.searchBandHz
        for chunk in chunks {
            let bandpassed = bandpassFilter(chunk.magnitude, hz: targetHz, low: bandLow, high: bandHigh)
            for detected in detectCycles(chunk: chunk, bandpassed: bandpassed, hz: targetHz, searchBand: searchBand,
                                          hint: hint, cadenceAnchorHz: cadenceAnchorHz) {
                cycles.append(Cycle(id: nextID, lap: nil, startT: detected.startT, periodSeconds: detected.periodSeconds,
                                     phaseX: detected.phaseX, phaseY: detected.phaseY, phaseZ: detected.phaseZ,
                                     offBaseline: detected.offBaseline))
                nextID += 1
            }
        }

        flagOutliers(&cycles)

        if !lapBoundaries.isEmpty {
            let bounds = lapBoundaries.map { Float($0) }.sorted()
            for i in cycles.indices {
                cycles[i].lap = lapNumber(for: cycles[i].startT, boundaries: bounds)
            }
        }

        let accel = concatenate(chunks)
        let spectrogram = computeSpectrogram(chunks: chunks, hz: targetHz, hint: hint)
        let cadenceTrace = (spectrogram?.frames ?? []).map {
            WorkoutMetricPoint(t: TimeInterval($0.t), value: Double($0.dominantHz))
        }
        let pageConsistency = computePageConsistency(cycles: cycles)

        return Result(accel: accel, cycles: cycles, spectrogram: spectrogram,
                      cadenceHzTrace: cadenceTrace, warnings: warnings, pageConsistency: pageConsistency)
    }

    private static func pageIndex(for cycle: Cycle) -> Int {
        if let lap = cycle.lap { return lap - 1 }
        return Int(cycle.startT / 60)
    }

    private static func computePageConsistency(cycles: [Cycle]) -> [Int: Float] {
        var byPage: [Int: [Cycle]] = [:]
        for cycle in cycles where !cycle.offBaseline {
            byPage[pageIndex(for: cycle), default: []].append(cycle)
        }
        var result: [Int: Float] = [:]
        for (page, pageCycles) in byPage {
            let loops = pageCycles.map { cycle -> WorkoutMotionConsistency.Loop in
                let count = min(cycle.phaseX.count, cycle.phaseY.count, cycle.phaseZ.count)
                let points = (0..<count).map {
                    WorkoutMotionConsistency.Point3(x: Double(cycle.phaseX[$0]), y: Double(cycle.phaseY[$0]), z: Double(cycle.phaseZ[$0]))
                }
                return WorkoutMotionConsistency.Loop(points: points)
            }
            if let ratio = WorkoutMotionConsistency.consistencyRatio(loops: loops) {
                result[page] = ratio
            }
        }
        return result
    }

    private static func resampleIntoChunks(_ sorted: [FitnessSample]) -> (chunks: [Series], warnings: [String]) {
        var runs: [[FitnessSample]] = [[sorted[0]]]
        var gapCount = 0
        for i in 1..<sorted.count {
            if sorted[i].t - sorted[i - 1].t > gapThreshold {
                gapCount += 1
                runs.append([sorted[i]])
            } else {
                runs[runs.count - 1].append(sorted[i])
            }
        }

        let chunks = runs.compactMap { run -> Series? in
            guard run.count > 1 else { return nil }
            return resampleRun(run)
        }

        var warnings: [String] = []
        if gapCount > 0 {
            warnings.append("\(gapCount) gap\(gapCount == 1 ? "" : "s") > \(Int(gapThreshold * 1_000)) ms skipped")
        }
        return (chunks, warnings)
    }

    private static func resampleRun(_ run: [FitnessSample]) -> Series? {
        let tStart = run.first!.t
        let tEnd = run.last!.t
        guard tEnd > tStart else { return nil }
        let step = 1.0 / targetHz

        var gridT: [Float] = []
        var gridX: [Float] = []
        var gridY: [Float] = []
        var gridZ: [Float] = []
        var gridMag: [Float] = []
        let sampleCount = Int((tEnd - tStart) / step) + 1
        gridT.reserveCapacity(sampleCount); gridX.reserveCapacity(sampleCount)
        gridY.reserveCapacity(sampleCount); gridZ.reserveCapacity(sampleCount)
        gridMag.reserveCapacity(sampleCount)

        var srcIndex = 0
        var t = tStart
        while t <= tEnd {
            while srcIndex < run.count - 2, run[srcIndex + 1].t < t { srcIndex += 1 }
            let a = run[srcIndex]
            let b = run[min(srcIndex + 1, run.count - 1)]
            let span = b.t - a.t
            let frac = span > 0 ? (t - a.t) / span : 0
            let ax = a.v1, ay = a.v2 ?? 0, az = a.v3 ?? 0
            let bx = b.v1, by = b.v2 ?? 0, bz = b.v3 ?? 0
            let x = Float(ax + (bx - ax) * frac)
            let y = Float(ay + (by - ay) * frac)
            let z = Float(az + (bz - az) * frac)
            gridT.append(Float(t)); gridX.append(x); gridY.append(y); gridZ.append(z)
            gridMag.append((x * x + y * y + z * z).squareRoot())
            t += step
        }
        guard gridT.count > 4 else { return nil }
        return Series(t: gridT, x: gridX, y: gridY, z: gridZ, magnitude: gridMag)
    }

    private static func concatenate(_ chunks: [Series]) -> Series? {
        guard !chunks.isEmpty else { return nil }
        var t: [Float] = []; var x: [Float] = []; var y: [Float] = []; var z: [Float] = []; var m: [Float] = []
        for chunk in chunks {
            t += chunk.t; x += chunk.x; y += chunk.y; z += chunk.z; m += chunk.magnitude
        }
        return Series(t: t, x: x, y: y, z: z, magnitude: m)
    }

    static func bandpassFilter(_ input: [Float], hz: Double, low: Double, high: Double) -> [Float] {
        guard input.count > 4 else { return input }
        let coefficients = biquadBandpassCoefficients(low: low, high: high, hz: hz)
        let forward = applyBiquad(input, coefficients: coefficients)
        let backward = applyBiquad(Array(forward.reversed()), coefficients: coefficients)
        return Array(backward.reversed())
    }

    private static func biquadBandpassCoefficients(low: Double, high: Double, hz: Double) -> [Float] {
        let f0 = (low * high).squareRoot()
        let bandwidth = max(high - low, 0.01)
        let q = max(f0 / bandwidth, 0.1)
        let w0 = 2 * Double.pi * f0 / hz
        let alpha = sin(w0) / (2 * q)
        let cosw0 = cos(w0)
        let a0 = 1 + alpha
        return [Float(alpha / a0), 0, Float(-alpha / a0), Float(-2 * cosw0 / a0), Float((1 - alpha) / a0)]
    }

    private static func applyBiquad(_ input: [Float], coefficients: [Float]) -> [Float] {
        let n = input.count
        var a = [Float](repeating: input[0], count: n + 2)
        for i in 0..<n { a[i + 2] = input[i] }
        var c = [Float](repeating: 0, count: n + 2)
        coefficients.withUnsafeBufferPointer { bPtr in
            a.withUnsafeBufferPointer { aPtr in
                c.withUnsafeMutableBufferPointer { cPtr in
                    vDSP_deq22(aPtr.baseAddress!, 1, bPtr.baseAddress!, cPtr.baseAddress!, 1, vDSP_Length(n))
                }
            }
        }
        return Array(c[2...])
    }

    private struct DetectedCycle {
        var startT: Float
        var periodSeconds: Float
        var phaseX: [Float]
        var phaseY: [Float]
        var phaseZ: [Float]
        var offBaseline: Bool
    }

    private static func detectCycles(chunk: Series, bandpassed: [Float], hz: Double,
                                      searchBand: ClosedRange<Double>, hint: ActivityHint,
                                      cadenceAnchorHz: [WorkoutMetricPoint]) -> [DetectedCycle] {
        let n = bandpassed.count
        guard n > 8 else { return [] }
        let windowSamples = max(min(Int(windowSeconds * hz), n), 8)

        var results: [DetectedCycle] = []
        var lastPeakIndex = -1
        var windowStart = 0
        while windowStart < n {
            let windowEnd = min(windowStart + windowSamples, n)
            defer { windowStart = windowEnd }
            let slice = bandpassed[windowStart..<windowEnd]
            guard let periodSamples = dominantPeriodSamples(slice, hz: hz, band: searchBand,
                                                              correlationFloor: hint.correlationFloor) else { continue }
            let effectivePeriodSamples: Float
            if hint == .runOrWalk,
               let refined = refinedPeriodSamples(chunk: chunk, windowStart: windowStart, sliceCount: slice.count,
                                                   slice: slice, hz: hz, band: searchBand,
                                                   cadenceAnchorHz: cadenceAnchorHz) {
                effectivePeriodSamples = refined
            } else {
                effectivePeriodSamples = periodSamples
            }
            let minSpacing = max(Int((0.7 * effectivePeriodSamples).rounded()), 2)

            var i = max(windowStart, 1)
            while i < windowEnd - 1 {
                let isPeak = bandpassed[i] > bandpassed[i - 1] && bandpassed[i] >= bandpassed[i + 1]
                if isPeak, i - lastPeakIndex >= minSpacing {
                    if lastPeakIndex >= 0, let cycle = makeCycle(chunk: chunk, startIdx: lastPeakIndex, endIdx: i) {
                        results.append(cycle)
                    }
                    lastPeakIndex = i
                }
                i += 1
            }
        }
        return results
    }

    private static func refinedPeriodSamples(chunk: Series, windowStart: Int, sliceCount: Int, slice: ArraySlice<Float>,
                                              hz: Double, band: ClosedRange<Double>,
                                              cadenceAnchorHz: [WorkoutMetricPoint]) -> Float? {
        let endIdx = min(windowStart + sliceCount, chunk.t.count) - 1
        guard endIdx >= windowStart, windowStart < chunk.t.count else { return nil }
        let windowStartT = TimeInterval(chunk.t[windowStart])
        let windowEndT = TimeInterval(chunk.t[endIdx])

        if let anchorHz = matchedAnchorHz(cadenceAnchorHz, from: windowStartT, to: windowEndT), anchorHz > 0 {
            let clamped = min(max(anchorHz, band.lowerBound), band.upperBound)
            return Float(hz / clamped)
        }
        if let spectralHz = spectralDominantHz(Array(slice), hz: hz, band: band), spectralHz > 0 {
            return Float(hz / spectralHz)
        }
        return nil
    }

    private static func matchedAnchorHz(_ points: [WorkoutMetricPoint], from start: TimeInterval, to end: TimeInterval,
                                         tolerance: TimeInterval = 6) -> Double? {
        guard !points.isEmpty else { return nil }
        let matches = points.filter { $0.t >= start - tolerance && $0.t <= end + tolerance }
        guard !matches.isEmpty else { return nil }
        return matches.reduce(0.0) { $0 + $1.value } / Double(matches.count)
    }

    static func stepRateAnchorHz(from samples: [FitnessSample]) -> [WorkoutMetricPoint] {
        FitnessSessionSummary.matchedStepRatePoints(from: samples).map {
            WorkoutMetricPoint(t: $0.t, value: $0.value / 60)
        }
    }

    private static func spectralDominantHz(_ x: [Float], hz: Double, band: ClosedRange<Double>) -> Double? {
        guard x.count > 4, band.upperBound > band.lowerBound else { return nil }
        let steps = 80
        let stepHz = (band.upperBound - band.lowerBound) / Double(steps)
        var bestFreq = band.lowerBound
        var bestPower: Float = -1
        var f = band.lowerBound
        while f <= band.upperBound {
            let power = goertzelPower(x, hz: hz, freq: f)
            if power > bestPower { bestPower = power; bestFreq = f }
            f += stepHz
        }
        return bestPower > 0 ? bestFreq : nil
    }

    private static func goertzelPower(_ x: [Float], hz: Double, freq: Double) -> Float {
        let n = x.count
        guard n > 0 else { return 0 }
        let omega = 2 * Double.pi * freq / hz
        let coeff = Float(2 * cos(omega))
        var s0: Float = 0, s1: Float = 0, s2: Float = 0
        for value in x {
            s0 = value + coeff * s1 - s2
            s2 = s1
            s1 = s0
        }
        let real = s1 - s2 * Float(cos(omega))
        let imag = s2 * Float(sin(omega))
        return real * real + imag * imag
    }

    static func dominantPeriodSamples(_ slice: ArraySlice<Float>, hz: Double,
                                       band: ClosedRange<Double>,
                                       correlationFloor: Float = minCorrelation) -> Float? {
        let values = Array(slice)
        guard values.count > 4 else { return nil }
        var mean: Float = 0
        vDSP_meanv(values, 1, &mean, vDSP_Length(values.count))
        var negMean = -mean
        var centered = [Float](repeating: 0, count: values.count)
        vDSP_vsadd(values, 1, &negMean, &centered, 1, vDSP_Length(values.count))

        var variance: Float = 0
        vDSP_measqv(centered, 1, &variance, vDSP_Length(centered.count))
        guard variance > minVariance else { return nil }

        let minLag = max(Int((hz / band.upperBound).rounded(.down)), 1)
        let maxLag = min(Int((hz / band.lowerBound).rounded(.up)), centered.count - 1)
        guard maxLag > minLag else { return nil }

        var bestLag = -1
        var bestCorrelation: Float = -.infinity
        let denominator = variance * Float(centered.count)
        centered.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for lag in minLag...maxLag {
                let count = centered.count - lag
                guard count > 0 else { continue }
                var sum: Float = 0
                vDSP_dotpr(base, 1, base + lag, 1, &sum, vDSP_Length(count))
                let normalized = sum / denominator
                if normalized > bestCorrelation { bestCorrelation = normalized; bestLag = lag }
            }
        }
        guard bestLag > 0, bestCorrelation > correlationFloor else { return nil }
        return Float(bestLag)
    }

    private static func makeCycle(chunk: Series, startIdx: Int, endIdx: Int) -> DetectedCycle? {
        guard startIdx >= 0, endIdx < chunk.t.count, endIdx > startIdx else { return nil }
        let (px, py, pz) = phaseResample(chunk, startIdx: startIdx, endIdx: endIdx)
        let periodSeconds = chunk.t[endIdx] - chunk.t[startIdx]
        return DetectedCycle(startT: chunk.t[startIdx], periodSeconds: periodSeconds,
                              phaseX: px, phaseY: py, phaseZ: pz, offBaseline: false)
    }

    private static func phaseResample(_ chunk: Series, startIdx: Int, endIdx: Int,
                                       count: Int = 100) -> (x: [Float], y: [Float], z: [Float]) {
        let span = Float(endIdx - startIdx)
        var px = [Float](repeating: 0, count: count)
        var py = [Float](repeating: 0, count: count)
        var pz = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let phase = Float(i) / Float(count - 1)
            let pos = Float(startIdx) + phase * span
            let lo = min(Int(pos), endIdx)
            let hi = min(lo + 1, endIdx)
            let frac = pos - Float(lo)
            px[i] = chunk.x[lo] + (chunk.x[hi] - chunk.x[lo]) * frac
            py[i] = chunk.y[lo] + (chunk.y[hi] - chunk.y[lo]) * frac
            pz[i] = chunk.z[lo] + (chunk.z[hi] - chunk.z[lo]) * frac
        }
        return (px, py, pz)
    }

    private static func flagOutliers(_ cycles: inout [Cycle]) {
        guard cycles.count > 2 else { return }
        let sortedPeriods = cycles.map(\.periodSeconds).sorted()
        let median = sortedPeriods[sortedPeriods.count / 2]
        guard median > 0 else { return }
        for i in cycles.indices {
            let deviation = abs(cycles[i].periodSeconds - median) / median
            if deviation > outlierFraction { cycles[i].offBaseline = true }
        }
    }

    private static func lapNumber(for t: Float, boundaries: [Float]) -> Int {
        var lap = 1
        for (index, boundary) in boundaries.enumerated() where boundary <= t {
            lap = index + 1
        }
        return lap
    }

    private static func computeSpectrogram(chunks: [Series], hz: Double, hint: ActivityHint) -> Spectrogram? {
        let fftSize = effectiveSpectrogramWindow(ideal: hint.spectrogramWindowSamples, chunks: chunks)
        guard let setup = vDSP_create_fftsetup(vDSP_Length(log2(Double(fftSize))), FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(0))

        let binHz = Float(hz) / Float(fftSize)
        let maxHz = min(hint.spectrogramMaxHz, Float(hz) / 2)
        let numBins = max(1, min(fftSize / 2, Int(maxHz / binHz) + 1))
        let hop = fftSize / 2
        let log2n = vDSP_Length(log2(Double(fftSize)))

        var frames: [SpectrogramFrame] = []
        for chunk in chunks {
            var start = 0
            let magnitude = chunk.magnitude
            while start + fftSize <= magnitude.count {
                var sumX = 0.0, sumXI = 0.0
                for i in 0..<fftSize { let v = Double(magnitude[start + i]); sumX += v; sumXI += v * Double(i) }
                let n = Double(fftSize)
                let sumI = n * (n - 1) / 2
                let sumI2 = (n - 1) * n * (2 * n - 1) / 6
                let denom = n * sumI2 - sumI * sumI
                let slope = denom > 0 ? (n * sumXI - sumI * sumX) / denom : 0
                let intercept = (sumX - slope * sumI) / n
                var realp = [Float](repeating: 0, count: fftSize)
                for i in 0..<fftSize {
                    let trend = intercept + slope * Double(i)
                    realp[i] = Float(Double(magnitude[start + i]) - trend) * window[i]
                }
                var imagp = [Float](repeating: 0, count: fftSize)
                var bins = [Float](repeating: 0, count: numBins)
                var dominantHz: Float = 0

                realp.withUnsafeMutableBufferPointer { rPtr in
                    imagp.withUnsafeMutableBufferPointer { iPtr in
                        guard let rBase = rPtr.baseAddress, let iBase = iPtr.baseAddress else { return }
                        var split = DSPSplitComplex(realp: rBase, imagp: iBase)
                        vDSP_fft_zip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                        var maxMagnitude: Float = -1
                        var maxBin = 0
                        let minSearchBin = max(Int((minDominantSearchHz / binHz).rounded(.up)), 1)
                        for k in 0..<numBins {
                            let re = rBase[k], im = iBase[k]
                            let m = (re * re + im * im).squareRoot()
                            bins[k] = m
                            if k >= minSearchBin, m > maxMagnitude { maxMagnitude = m; maxBin = k }
                        }
                        dominantHz = maxMagnitude > 0 ? Float(maxBin) * binHz : 0
                    }
                }
                let centerT = chunk.t[start] + Float(fftSize) / Float(2 * hz)
                frames.append(SpectrogramFrame(t: centerT, dominantHz: dominantHz, bins: bins))
                start += hop
            }
        }
        guard !frames.isEmpty else { return nil }
        return Spectrogram(frames: frames, binHz: binHz, maxHz: maxHz)
    }

    private static func effectiveSpectrogramWindow(ideal: Int, chunks: [Series]) -> Int {
        let longestChunk = chunks.map(\.magnitude.count).max() ?? 0
        guard longestChunk > 0, longestChunk < ideal else { return ideal }
        return max(previousPowerOfTwo(longestChunk), 8)
    }

    private static func previousPowerOfTwo(_ n: Int) -> Int {
        guard n >= 1 else { return 1 }
        var p = 1
        while p * 2 <= n { p *= 2 }
        return p
    }
}

extension WorkoutMotionAnalysis.Cycle {
    private enum CodingKeys: String, CodingKey { case id, lap, startT, periodSeconds, phaseX, phaseY, phaseZ, offBaseline }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(lap, forKey: .lap)
        try c.encode(startT, forKey: .startT)
        try c.encode(periodSeconds, forKey: .periodSeconds)
        try c.encode(phaseX.packedData, forKey: .phaseX)
        try c.encode(phaseY.packedData, forKey: .phaseY)
        try c.encode(phaseZ.packedData, forKey: .phaseZ)
        try c.encode(offBaseline, forKey: .offBaseline)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        lap = try c.decodeIfPresent(Int.self, forKey: .lap)
        startT = try c.decode(Float.self, forKey: .startT)
        periodSeconds = try c.decode(Float.self, forKey: .periodSeconds)
        phaseX = [Float](packedData: try c.decode(Data.self, forKey: .phaseX)) ?? []
        phaseY = [Float](packedData: try c.decode(Data.self, forKey: .phaseY)) ?? []
        phaseZ = [Float](packedData: try c.decode(Data.self, forKey: .phaseZ)) ?? []
        offBaseline = try c.decode(Bool.self, forKey: .offBaseline)
    }
}

extension WorkoutMotionAnalysis.SpectrogramFrame {
    private enum CodingKeys: String, CodingKey { case t, dominantHz, bins }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(t, forKey: .t)
        try c.encode(dominantHz, forKey: .dominantHz)
        try c.encode(bins.packedData, forKey: .bins)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(Float.self, forKey: .t)
        dominantHz = try c.decode(Float.self, forKey: .dominantHz)
        bins = [Float](packedData: try c.decode(Data.self, forKey: .bins)) ?? []
    }
}
#endif
