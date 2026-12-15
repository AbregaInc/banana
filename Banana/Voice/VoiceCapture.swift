@preconcurrency import AVFoundation
import Accelerate
import FluidAudio
#if os(macOS)
import AudioToolbox
import CoreAudio
#endif

enum VoiceFailure: LocalizedError {
    case permission, recording, empty, interrupted, busy, changed, answer

    var errorDescription: String? {
        switch self {
        case .permission:
            #if os(macOS)
            "Allow microphone access in System Settings."
            #else
            "Allow microphone access in Settings."
            #endif
        case .recording: "Couldn’t record audio."
        case .empty: "No speech detected."
        case .interrupted: "Recording interrupted."
        case .busy: "The microphone is in use."
        case .changed: "The text or selection changed."
        case .answer: "No spoken reply."
        }
    }
}

struct TurnDetector: Sendable {
    private(set) var noiseFloor: Float = -55
    private var firstSound: TimeInterval?
    private var lastSound: TimeInterval?
    private var heardSpeech = false
    private var activeSpeech = false
    private let silenceDuration: TimeInterval
    private let minSpeechDuration: TimeInterval
    private let emptyTimeout: TimeInterval

    enum Decision: Equatable, Sendable { case listen, finish, empty }

    init(silenceDuration: TimeInterval = 1.1, minSpeechDuration: TimeInterval = 0.15, emptyTimeout: TimeInterval = 12) {
        self.silenceDuration = silenceDuration
        self.minSpeechDuration = minSpeechDuration
        self.emptyTimeout = emptyTimeout
    }

    mutating func update(seconds: TimeInterval, power: Float) -> Decision {
        let clamped = power.isFinite ? max(-90, min(0, power)) : -90
        let enterThreshold = max(-38, noiseFloor + 10)
        let exitThreshold = enterThreshold - 4
        let isSpeech = activeSpeech ? clamped >= exitThreshold : clamped >= enterThreshold

        if isSpeech {
            activeSpeech = true
            if firstSound == nil { firstSound = seconds }
            if let firstSound, seconds - firstSound >= minSpeechDuration { heardSpeech = true }
            lastSound = seconds
        } else {
            activeSpeech = false
            if !heardSpeech {
                noiseFloor = noiseFloor * 0.92 + clamped * 0.08
            }
            if let lastSound, seconds - lastSound > 0.2 {
                firstSound = nil
            }
        }
        if heardSpeech, let lastSound, seconds - lastSound >= silenceDuration { return .finish }
        return !heardSpeech && seconds >= emptyTimeout ? .empty : .listen
    }
}

private final class CaptureBufferBox: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var lastPowerDB: Float = -90
    private var bufferCount = 0

    func append(_ block: [Float], powerDB: Float) {
        lock.lock()
        samples.append(contentsOf: block)
        lastPowerDB = powerDB
        bufferCount += 1
        lock.unlock()
    }

    func snapshot(from offset: Int) -> (allCount: Int, slice: [Float], powerDB: Float, bufferCount: Int) {
        lock.lock()
        let count = samples.count
        let slice = offset < count ? Array(samples[offset..<count]) : []
        let power = lastPowerDB
        let buffers = bufferCount
        lock.unlock()
        return (count, slice, power, buffers)
    }

    func range(_ range: Range<Int>) -> [Float] {
        lock.lock()
        let lo = max(0, min(range.lowerBound, samples.count))
        let hi = max(lo, min(range.upperBound, samples.count))
        let result = lo < hi ? Array(samples[lo..<hi]) : []
        lock.unlock()
        return result
    }

    func allSamples() -> [Float] {
        lock.lock()
        let copy = samples
        lock.unlock()
        return copy
    }

    func stats() -> (powerDB: Float, bufferCount: Int) {
        lock.lock()
        let power = lastPowerDB
        let count = bufferCount
        lock.unlock()
        return (power, count)
    }
}

struct VoiceCaptureFinish: Sendable {
    let wavURL: URL
    let durationSeconds: TimeInterval
    let samples: [Float]?
    let chunkedRemainingSamples: [Float]?
}

actor VoiceCapture {
    static let targetSampleRate: Double = 16_000
    static let maxCaptureSeconds: TimeInterval = 300
    static let noAudioWarningSeconds: TimeInterval = 3.0

    private var engine: AVAudioEngine?
    private var recordingURL: URL?
    private var audioFile: AVAudioFile?
    private var bufferBox = CaptureBufferBox()
    private var writerQueue = DispatchQueue(label: "com.boris.banana.voicecapture.writer")
    private var startedAt: Date?
    private var isCapturing = false

    #if os(iOS)
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    #endif

    private var detector = TurnDetector()
    private var vadManager: VadManager?
    private var vadStreamState: VadStreamState?
    private var smoothedVad = SmoothedVadState()
    private var chunkPlanner = VadChunkPlanner()
    private var vadProcessedOffset = 0
    private var vadUsed = false
    private var settledChunks: [[Float]] = []
    private var didEmitChunk = false

    func start(conversation: Bool = false, preferredInputDeviceID: UInt32? = nil) async throws {
        try Task.checkCancellation()
        let url = FileManager.default.temporaryDirectory.appending(path: "dictation-\(UUID()).wav")
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        previous = (session.category, session.mode, session.categoryOptions)
        #endif

        do {
            #if os(iOS)
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .defaultToSpeaker])
            try session.setActive(true)
            #endif
            try Task.checkCancellation()

            let captureEngine = AVAudioEngine()
            let inputNode = captureEngine.inputNode

            #if os(macOS)
            if let preferredInputDeviceID,
               preferredInputDeviceID != AudioDeviceID(kAudioObjectUnknown),
               let audioUnit = inputNode.audioUnit {
                var deviceID = AudioDeviceID(preferredInputDeviceID)
                AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    0,
                    &deviceID,
                    UInt32(MemoryLayout<AudioDeviceID>.size)
                )
            }
            #endif

            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
                throw VoiceFailure.recording
            }
            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Self.targetSampleRate,
                channels: 1,
                interleaved: false
            ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                throw VoiceFailure.recording
            }

            let wavFile = try AVAudioFile(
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

            let box = CaptureBufferBox()
            let queue = DispatchQueue(label: "com.boris.banana.voicecapture.writer")
            nonisolated(unsafe) let tapConverter = converter
            nonisolated(unsafe) let tapFile = wavFile

            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { buffer, _ in
                let ratio = Self.targetSampleRate / buffer.format.sampleRate
                let estimatedFrames = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 64))
                guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimatedFrames) else {
                    return
                }
                var error: NSError?
                final class SupplyState: @unchecked Sendable { var supplied = false }
                let state = SupplyState()
                tapConverter.convert(to: outputBuffer, error: &error) { _, outStatus in
                    if state.supplied {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    state.supplied = true
                    outStatus.pointee = .haveData
                    return buffer
                }
                guard error == nil, outputBuffer.frameLength > 0,
                      let channelData = outputBuffer.floatChannelData?[0] else {
                    return
                }
                let frameCount = Int(outputBuffer.frameLength)
                var rms: Float = 0
                vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(frameCount))
                let db = rms > 1e-7 ? 20 * log10f(rms) : -90
                let samples = Array(UnsafeBufferPointer(start: channelData, count: frameCount))
                box.append(samples, powerDB: db)

                queue.async {
                    try? tapFile.write(from: outputBuffer)
                }
            }

            captureEngine.prepare()
            try captureEngine.start()

            self.engine = captureEngine
            self.recordingURL = url
            self.audioFile = wavFile
            self.bufferBox = box
            self.writerQueue = queue
            self.startedAt = Date()
            self.isCapturing = true
            self.detector = TurnDetector()
            self.smoothedVad = SmoothedVadState(
                hangoverMs: conversation ? SmoothedVadState.defaultStreamingHangoverMs : SmoothedVadState.defaultOfflineHangoverMs
            )
            self.chunkPlanner = VadChunkPlanner()
            self.vadProcessedOffset = 0
            self.settledChunks.removeAll(keepingCapacity: false)
            self.didEmitChunk = false

            let readyVad = await SpeechVadEngine.shared.managerIfReady()
            self.vadManager = readyVad
            if let readyVad {
                self.vadStreamState = await readyVad.makeStreamState()
                self.vadUsed = true
            } else {
                self.vadStreamState = nil
                self.vadUsed = false
            }
        } catch {
            cancel()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func reading(conversation: Bool) async throws -> (seconds: Int, decision: TurnDetector.Decision, healthWarning: String?) {
        guard isCapturing, let engine, engine.isRunning, let startedAt else {
            throw VoiceFailure.interrupted
        }
        let elapsed = Date().timeIntervalSince(startedAt)

        if vadManager == nil, let readyVad = await SpeechVadEngine.shared.managerIfReady() {
            vadManager = readyVad
            vadStreamState = await readyVad.makeStreamState()
            vadUsed = true
        }

        if let vadManager {
            await processPendingVadFrames(using: vadManager)
        }

        let (powerDB, bufferCount) = bufferBox.stats()
        let healthWarning: String? = (elapsed >= Self.noAudioWarningSeconds && bufferCount == 0)
            ? "Microphone isn't delivering audio."
            : nil

        let decision: TurnDetector.Decision
        if conversation {
            if vadUsed {
                decision = smoothedVad.decision(elapsedSeconds: elapsed)
            } else {
                decision = detector.update(seconds: elapsed, power: powerDB)
            }
        } else {
            decision = .listen
        }

        return (Int(elapsed), elapsed >= Self.maxCaptureSeconds ? .finish : decision, healthWarning)
    }

    func drainSettledChunks() -> [[Float]] {
        guard !settledChunks.isEmpty else { return [] }
        let drained = settledChunks
        settledChunks.removeAll(keepingCapacity: true)
        didEmitChunk = true
        return drained
    }

    func snapshotWAV() throws -> URL? {
        guard isCapturing, let sourceURL = recordingURL else { return nil }
        writerQueue.sync {}
        guard var data = try? Data(contentsOf: sourceURL), data.count > 44 else { return nil }
        patchWAVHeaderSizes(&data)
        let copyURL = FileManager.default.temporaryDirectory.appending(path: "partial-\(UUID()).wav")
        try data.write(to: copyURL, options: .atomic)
        return copyURL
    }

    func finish() async throws -> URL {
        try await finishDetailed().wavURL
    }

    func finishDetailed() async throws -> VoiceCaptureFinish {
        guard isCapturing, let engine, let url = recordingURL else {
            throw VoiceFailure.interrupted
        }
        isCapturing = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writerQueue.sync {}
        self.audioFile = nil
        self.engine = nil
        self.recordingURL = nil

        let duration = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        self.startedAt = nil

        if let vadManager {
            await processPendingVadFrames(using: vadManager)
        }

        let allSamples = bufferBox.allSamples()
        if vadUsed && vadProcessedOffset < allSamples.count {
            let tail = Array(allSamples[vadProcessedOffset..<allSamples.count])
            if let vadManager {
                await processFinalTail(tail, using: vadManager)
            }
        }

        let chunkedRemaining: [Float]?
        if didEmitChunk {
            let finalRanges = chunkPlanner.finalize(totalSamples: allSamples.count)
            var merged: [Float] = []
            for leftover in settledChunks {
                merged.append(contentsOf: leftover)
            }
            for range in finalRanges {
                merged.append(contentsOf: bufferBox.range(range))
            }
            settledChunks.removeAll(keepingCapacity: false)
            chunkedRemaining = merged
        } else {
            chunkedRemaining = nil
        }

        let trimmed: [Float]?
        if vadUsed && smoothedVad.heardSpeech && smoothedVad.trimmedAudio.count >= 1_600 {
            trimmed = smoothedVad.trimmedAudio
        } else {
            trimmed = allSamples.isEmpty ? nil : allSamples
        }

        restore()
        return VoiceCaptureFinish(
            wavURL: url,
            durationSeconds: duration,
            samples: trimmed,
            chunkedRemainingSamples: chunkedRemaining
        )
    }

    func cancel() {
        isCapturing = false
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        writerQueue.sync {}
        audioFile = nil
        if let recordingURL {
            try? FileManager.default.removeItem(at: recordingURL)
            self.recordingURL = nil
        }
        startedAt = nil
        vadStreamState = nil
        vadManager = nil
        settledChunks.removeAll(keepingCapacity: false)
        restore()
    }

    private func processPendingVadFrames(using manager: VadManager) async {
        let frameSize = VadManager.chunkSize
        let snapshot = bufferBox.snapshot(from: vadProcessedOffset)
        let available = snapshot.slice
        guard available.count >= frameSize else { return }

        var localOffset = 0
        while localOffset + frameSize <= available.count {
            let frame = Array(available[localOffset..<(localOffset + frameSize)])
            localOffset += frameSize
            vadProcessedOffset += frameSize
            guard var state = vadStreamState else { break }
            if let result = try? await manager.processStreamingChunk(frame, state: state) {
                state = result.state
                vadStreamState = state
                _ = smoothedVad.push(frame: frame, probability: result.probability, threshold: 0.5)
                let newCuts = chunkPlanner.append(frameProbability: result.probability, totalSamples: vadProcessedOffset)
                for range in newCuts {
                    let slice = bufferBox.range(range)
                    if !slice.isEmpty { settledChunks.append(slice) }
                }
            }
        }
    }

    private func processFinalTail(_ tail: [Float], using manager: VadManager) async {
        guard !tail.isEmpty else { return }
        if tail.count >= 400, var state = vadStreamState {
            if let result = try? await manager.processStreamingChunk(tail, state: state) {
                state = result.state
                vadStreamState = state
                _ = smoothedVad.push(frame: tail, probability: result.probability, threshold: 0.5)
                return
            }
        }
        if smoothedVad.inSpeech || smoothedVad.heardSpeech {
            _ = smoothedVad.push(frame: tail, probability: 1.0, threshold: 0.5)
        }
    }

    private func patchWAVHeaderSizes(_ data: inout Data) {
        guard data.count >= 44, String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF" else { return }
        let riffSize = UInt32(clamping: data.count - 8).littleEndian
        withUnsafeBytes(of: riffSize) { data.replaceSubrange(4..<8, with: $0) }
        var offset = 12
        let scanLimit = min(data.count - 8, 512)
        while offset <= scanLimit {
            let chunkID = String(data: data.subdata(in: offset..<(offset + 4)), encoding: .ascii)
            if chunkID == "data" {
                let payloadSize = UInt32(clamping: data.count - (offset + 8)).littleEndian
                withUnsafeBytes(of: payloadSize) { data.replaceSubrange((offset + 4)..<(offset + 8), with: $0) }
                return
            }
            let chunkSize = Int(data.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes {
                UInt32(littleEndian: $0.load(as: UInt32.self))
            })
            offset += 8 + max(0, chunkSize)
        }
    }

    private func restore() {
        #if os(iOS)
        guard let (category, mode, options) = previous else { return }
        previous = nil
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(category, mode: mode, options: options)
        #endif
    }
}
