#if BANANA_FEATURE_VOICE
import Foundation
import FluidAudio

struct SmoothedVadState: Sendable {
    private struct BufferedFrame: Sendable {
        let samples: [Float]
        var emitted: Bool
        var voiced: Bool
    }

    static let defaultSampleRate = 16_000
    static let defaultOnsetMs = 60
    static let defaultPrefillMs = 450
    static let defaultOfflineHangoverMs = 450
    static let defaultStreamingHangoverMs = 1_650

    let frameSamples: Int
    let sampleRate: Int
    let prefillFrames: Int
    let hangoverFrames: Int
    let tailFrames: Int
    let onsetFrames: Int
    let emptyTimeout: TimeInterval

    private var buffer: [BufferedFrame] = []
    private var pendingGap: [Float] = []
    private var silentRun = 0
    private var hangoverCounter = 0
    private var onsetCounter = 0
    private(set) var inSpeech = false
    private(set) var heardSpeech = false
    private(set) var totalFrames = 0
    private(set) var lastSpeechFrame = 0
    private(set) var speechFramesEmitted = 0
    private var speechSamples: [Float] = []

    init(
        frameSamples: Int = VadManager.chunkSize,
        sampleRate: Int = defaultSampleRate,
        prefillMs: Int = defaultPrefillMs,
        hangoverMs: Int = defaultOfflineHangoverMs,
        tailMs: Int = defaultOfflineHangoverMs,
        onsetMs: Int = defaultOnsetMs,
        emptyTimeout: TimeInterval = 12
    ) {
        let safeFrame = max(1, frameSamples)
        self.frameSamples = safeFrame
        self.sampleRate = max(1, sampleRate)
        self.prefillFrames = Self.frames(forDurationMs: prefillMs, frameSamples: safeFrame, sampleRate: self.sampleRate)
        self.hangoverFrames = Self.frames(forDurationMs: hangoverMs, frameSamples: safeFrame, sampleRate: self.sampleRate)
        self.tailFrames = min(
            self.hangoverFrames,
            Self.frames(forDurationMs: tailMs, frameSamples: safeFrame, sampleRate: self.sampleRate)
        )
        self.onsetFrames = max(1, Self.frames(forDurationMs: onsetMs, frameSamples: safeFrame, sampleRate: self.sampleRate))
        self.emptyTimeout = emptyTimeout
    }

    static func frames(forDurationMs durationMs: Int, frameSamples: Int, sampleRate: Int = defaultSampleRate) -> Int {
        guard durationMs > 0, frameSamples > 0, sampleRate > 0 else { return 0 }
        let numerator = durationMs * sampleRate
        let denominator = frameSamples * 1_000
        return (numerator + denominator - 1) / denominator
    }

    mutating func push(frame: [Float], probability: Float, threshold: Float = 0.5) -> [Float]? {
        totalFrames += 1
        let isVoice = probability >= threshold
        buffer.append(BufferedFrame(samples: frame, emitted: false, voiced: isVoice))
        while buffer.count > prefillFrames + 1 {
            buffer.removeFirst()
        }

        var emitted: [Float] = []
        switch (inSpeech, isVoice) {
        case (false, true):
            onsetCounter += 1
            if onsetCounter >= onsetFrames {
                inSpeech = true
                heardSpeech = true
                hangoverCounter = hangoverFrames
                onsetCounter = 0
                silentRun = 0
                lastSpeechFrame = totalFrames
                for index in buffer.indices where !buffer[index].emitted {
                    emitted.append(contentsOf: buffer[index].samples)
                    buffer[index].emitted = true
                }
            }
        case (false, false):
            onsetCounter = 0
        case (true, true):
            hangoverCounter = hangoverFrames
            lastSpeechFrame = totalFrames
            silentRun = 0
            emitted.append(contentsOf: pendingGap)
            pendingGap.removeAll(keepingCapacity: true)
            if !buffer.isEmpty {
                emitted.append(contentsOf: buffer[buffer.count - 1].samples)
                buffer[buffer.count - 1].emitted = true
            }
        case (true, false):
            if hangoverCounter > 0 {
                hangoverCounter -= 1
                silentRun += 1
                if !buffer.isEmpty {
                    if silentRun <= tailFrames {
                        emitted.append(contentsOf: buffer[buffer.count - 1].samples)
                    } else {
                        pendingGap.append(contentsOf: buffer[buffer.count - 1].samples)
                    }
                    buffer[buffer.count - 1].emitted = true
                }
            } else {
                inSpeech = false
                pendingGap.removeAll(keepingCapacity: false)
            }
        }

        if !emitted.isEmpty {
            speechFramesEmitted += 1
            speechSamples.append(contentsOf: emitted)
            return emitted
        }
        return nil
    }

    var trimmedAudio: [Float] {
        speechSamples
    }

    var settled: Bool {
        heardSpeech && (!inSpeech || silentRun >= tailFrames)
    }

    var pausing: Bool {
        heardSpeech && (!inSpeech || silentRun > 0)
    }

    mutating func pushFinalTail(_ tail: [Float], probability: Float?, threshold: Float = 0.5) {
        guard !tail.isEmpty else { return }
        if let probability {
            _ = push(frame: tail, probability: probability, threshold: threshold)
        } else if inSpeech {
            _ = push(frame: tail, probability: 1.0, threshold: threshold)
        }
    }

    func decision(elapsedSeconds: TimeInterval) -> TurnDetector.Decision {
        if heardSpeech && !inSpeech && lastSpeechFrame > 0 {
            let silenceFrames = totalFrames - lastSpeechFrame
            let silenceDuration = Double(silenceFrames * frameSamples) / Double(sampleRate)
            let requiredSilence = Double(hangoverFrames * frameSamples) / Double(sampleRate)
            if silenceDuration >= requiredSilence {
                return .finish
            }
        }
        if !heardSpeech && elapsedSeconds >= emptyTimeout {
            return .empty
        }
        return .listen
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
        pendingGap.removeAll(keepingCapacity: false)
        silentRun = 0
        hangoverCounter = 0
        onsetCounter = 0
        inSpeech = false
        heardSpeech = false
        totalFrames = 0
        lastSpeechFrame = 0
        speechFramesEmitted = 0
        speechSamples.removeAll(keepingCapacity: false)
    }
}

struct VadChunkPlanner: Sendable {
    let sampleRate: Int
    let frameSamples: Int
    let targetChunkSamples: Int
    let maxChunkSamples: Int
    let minChunkSamples: Int
    let lookaheadSamples: Int
    let silenceThreshold: Float

    private var frameProbabilities: [Float] = []
    private(set) var emittedEndSample = 0

    init(
        sampleRate: Int = SmoothedVadState.defaultSampleRate,
        frameSamples: Int = VadManager.chunkSize,
        targetSeconds: TimeInterval = 20,
        maxChunkSeconds: TimeInterval = 30,
        minChunkSeconds: TimeInterval = 5,
        lookaheadSeconds: TimeInterval = 5,
        silenceThreshold: Float = 0.35
    ) {
        self.sampleRate = max(1, sampleRate)
        self.frameSamples = max(1, frameSamples)
        self.targetChunkSamples = max(self.sampleRate, Int(targetSeconds * Double(self.sampleRate)))
        self.maxChunkSamples = max(self.targetChunkSamples, Int(maxChunkSeconds * Double(self.sampleRate)))
        self.minChunkSamples = max(self.frameSamples, Int(minChunkSeconds * Double(self.sampleRate)))
        self.lookaheadSamples = max(self.frameSamples, Int(lookaheadSeconds * Double(self.sampleRate)))
        self.silenceThreshold = silenceThreshold
    }

    mutating func append(frameProbability: Float, totalSamples: Int) -> [Range<Int>] {
        frameProbabilities.append(frameProbability)
        var cuts: [Range<Int>] = []

        while totalSamples - emittedEndSample >= maxChunkSamples + lookaheadSamples
            || (totalSamples - emittedEndSample >= targetChunkSamples + lookaheadSamples
                && hasSilenceValley(in: (emittedEndSample + targetChunkSamples - frameSamples * 4)..<min(totalSamples, emittedEndSample + maxChunkSamples))) {
            let searchStart = emittedEndSample + minChunkSamples
            let searchEnd = min(totalSamples - lookaheadSamples, emittedEndSample + maxChunkSamples)
            guard searchEnd > searchStart else { break }
            let cutSample = bestCutSample(in: searchStart..<searchEnd)
            guard cutSample > emittedEndSample else { break }
            cuts.append(emittedEndSample..<cutSample)
            emittedEndSample = cutSample
        }

        return cuts
    }

    mutating func finalize(totalSamples: Int) -> [Range<Int>] {
        guard totalSamples > emittedEndSample else { return [] }
        let range = emittedEndSample..<totalSamples
        emittedEndSample = totalSamples
        return [range]
    }

    private func hasSilenceValley(in range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return false }
        let startFrame = max(0, range.lowerBound / frameSamples)
        let endFrame = min(frameProbabilities.count, (range.upperBound + frameSamples - 1) / frameSamples)
        guard startFrame < endFrame else { return false }
        return frameProbabilities[startFrame..<endFrame].contains { $0 < silenceThreshold }
    }

    private func bestCutSample(in range: Range<Int>) -> Int {
        let startFrame = max(0, range.lowerBound / frameSamples)
        let endFrame = min(frameProbabilities.count, range.upperBound / frameSamples)
        guard startFrame < endFrame else { return range.upperBound }

        var bestFrame = endFrame - 1
        var bestScore = Float.greatestFiniteMagnitude
        let targetFrame = (emittedEndSample + targetChunkSamples) / frameSamples
        for index in startFrame..<endFrame {
            let probability = frameProbabilities[index]
            let isQuiet = probability < silenceThreshold
            let distancePenalty = Float(abs(index - targetFrame)) * 0.002
            let score = (isQuiet ? probability * 0.1 : probability) + distancePenalty
            if score < bestScore {
                bestScore = score
                bestFrame = index
            }
        }
        let midpoint = bestFrame * frameSamples + frameSamples / 2
        return min(max(range.lowerBound, midpoint), range.upperBound)
    }
}

enum CohereChunkJoiner {
    static func join(_ chunks: [String]) -> String {
        var combined = ""
        for raw in chunks {
            let part = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            guard let prev = combined.unicodeScalars.last, let next = part.unicodeScalars.first else {
                combined = part
                continue
            }
            if isUnspacedScript(prev) && isUnspacedScript(next) {
                combined += part
            } else {
                combined += " " + part
            }
        }
        return combined
    }

    private static func isUnspacedScript(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F,
             0x3040...0x309F,
             0x30A0...0x30FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0xFF00...0xFFEF:
            return true
        default:
            return false
        }
    }
}

actor SpeechVadEngine {
    static let shared = SpeechVadEngine()

    private let baseDirectory: URL
    private let allowDownload: Bool
    private var manager: VadManager?
    private var loadTask: Task<VadManager?, Never>?
    private var lastFailure: ContinuousClock.Instant?
    private var eviction: Task<Void, Never>?
    private static let retryBackoff: Duration = .seconds(600)

    init(baseDirectory: URL? = nil, allowDownload: Bool = true) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.baseDirectory = appSupport.appending(path: "FluidAudio", directoryHint: .isDirectory)
        }
        self.allowDownload = allowDownload
    }

    nonisolated static func isCachedLocally(in baseDirectory: URL? = nil) -> Bool {
        let base = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
            .appending(path: "FluidAudio", directoryHint: .isDirectory)
        let modelFolder = base
            .appending(path: "Models", directoryHint: .isDirectory)
            .appending(path: Repo.vad.folderName, directoryHint: .isDirectory)
            .appending(path: ModelNames.VAD.sileroVadFile, directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: modelFolder.path(percentEncoded: false))
    }

    func unload() {
        eviction?.cancel()
        eviction = nil
        manager = nil
    }

    func managerIfReady() -> VadManager? {
        if let manager {
            scheduleEviction()
            return manager
        }
        return nil
    }

    func prefetchInBackground() {
        guard allowDownload,
              manager == nil,
              loadTask == nil else {
            return
        }
        if let lastFailure, lastFailure.duration(to: .now) < Self.retryBackoff {
            return
        }
        Task(priority: .utility) {
            _ = await self.ensureAvailable()
        }
    }

    func ensureAvailable(forceRetry: Bool = false) async -> VadManager? {
        if let manager {
            scheduleEviction()
            return manager
        }
        if let loadTask {
            let loaded = await loadTask.value
            if let loaded {
                manager = loaded
                lastFailure = nil
                scheduleEviction()
            }
            return loaded
        }

        let cached = Self.isCachedLocally(in: baseDirectory)
        guard cached || allowDownload else { return nil }
        if !cached && !forceRetry,
           let lastFailure,
           lastFailure.duration(to: .now) < Self.retryBackoff {
            return nil
        }

        let dir = baseDirectory
        let task = Task<VadManager?, Never> {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let config = VadConfig(defaultThreshold: 0.5, computeUnits: .cpuAndNeuralEngine)
            guard let loaded = try? await VadManager(config: config, modelDirectory: dir) else {
                return nil
            }
            Self.excludeFromBackup(dir.appending(path: "Models", directoryHint: .isDirectory)
                .appending(path: Repo.vad.folderName, directoryHint: .isDirectory))
            return loaded
        }
        loadTask = task
        let loaded = await task.value
        loadTask = nil
        if let loaded {
            manager = loaded
            lastFailure = nil
            scheduleEviction()
            return loaded
        }
        lastFailure = .now
        return nil
    }

    private func scheduleEviction() {
        eviction?.cancel()
        eviction = Task { [weak self] in
            try? await Task.sleep(for: DictationResidency.idleUnload)
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    func prepareIfCached() async {
        guard Self.isCachedLocally(in: baseDirectory) else { return }
        _ = await ensureAvailable()
    }

    private nonisolated static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }
}
#endif
