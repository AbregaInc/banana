#if BANANA_FEATURE_VOICE
import Foundation

struct TapRebuildPolicy: Equatable, Sendable {
    let delays: [TimeInterval]
    let routeSettlingWindow: TimeInterval

    static let `default` = TapRebuildPolicy(delays: [2.0, 5.0], routeSettlingWindow: 1.5)

    init(delays: [TimeInterval] = [2.0, 5.0], routeSettlingWindow: TimeInterval = 1.5) {
        self.delays = delays
        self.routeSettlingWindow = routeSettlingWindow
    }

    func nextDelay(afterFailures failures: Int) -> TimeInterval? {
        guard failures >= 0, failures < delays.count else { return nil }
        return delays[failures]
    }

    func shouldDelayRecovery(lastRouteChange: Date?, now: Date) -> Bool {
        guard let lastRouteChange else { return false }
        return now.timeIntervalSince(lastRouteChange) < routeSettlingWindow
    }
}

#if os(macOS) && BANANA_MODULE_NOTES
@preconcurrency import AVFoundation
import CoreAudio

final class CoreAudioSystemAudioRecorder: @unchecked Sendable {
    static let targetSampleRate: Double = 16_000
    private static let primaryAggregateUID = "com.boris.banana.system-audio-tap"
    private static let fallbackAggregateUID = "com.boris.banana.system-audio-tap-fallback"

    private let processingQueue = DispatchQueue(label: "com.boris.banana.systemtap.processing")
    private let ioQueue = DispatchQueue(label: "com.boris.banana.systemtap.io", qos: .userInteractive)
    private let stateLock = NSLock()

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private var tapFormatListenerBlock: AudioObjectPropertyListenerBlock?
    private var listenedTapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)

    private var outputFile: AVAudioFile?
    private var outputURL: URL?
    private var startedAt: Date?
    private var writtenFrames: Int64 = 0
    private var lastRouteChange: Date?
    private var rebuildFailures = 0
    private var rebuildTask: DispatchWorkItem?
    private var sourceFormat = AudioStreamBasicDescription()
    private var resampler: AVAudioConverter?
    private var resamplerInputFormat: AVAudioFormat?
    private var resamplerOutputFormat: AVAudioFormat?
    private let rebuildPolicy: TapRebuildPolicy

    private var activeRecording = false
    private(set) var captureIsDead = false
    private(set) var hasWrittenAudio = false

    init(rebuildPolicy: TapRebuildPolicy = .default) {
        self.rebuildPolicy = rebuildPolicy
    }

    deinit {
        stopSynchronously()
    }

    func start(writingTo url: URL) -> Bool {
        var didStart = false
        processingQueue.sync {
            guard !activeRecording else { return }
            captureIsDead = false
            hasWrittenAudio = false
            rebuildFailures = 0
            writtenFrames = 0
            lastRouteChange = nil

            do {
                try? FileManager.default.removeItem(at: url)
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
                outputFile = file
                outputURL = url
                startedAt = Date()
                activeRecording = true
                try createTapAndAggregateDevice()
                try startIOProc()
                installDefaultOutputListener()
                didStart = true
            } catch {
                activeRecording = false
                teardownDevices()
                outputFile = nil
                outputURL = nil
                startedAt = nil
                try? FileManager.default.removeItem(at: url)
                didStart = false
            }
        }
        return didStart
    }

    @discardableResult
    func stop() -> URL? {
        stopSynchronously()
    }

    @discardableResult
    private func stopSynchronously() -> URL? {
        var resultURL: URL?
        processingQueue.sync {
            let wasActive = activeRecording || outputFile != nil || aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) || tapID != AudioObjectID(kAudioObjectUnknown)
            guard wasActive else { return }
            activeRecording = false
            rebuildTask?.cancel()
            rebuildTask = nil
            removeDefaultOutputListener()
            teardownDevices()
            outputFile = nil
            resultURL = hasWrittenAudio ? outputURL : nil
            if !hasWrittenAudio, let url = outputURL {
                try? FileManager.default.removeItem(at: url)
            }
            outputURL = nil
            startedAt = nil
        }
        return resultURL
    }

    private func createTapAndAggregateDevice() throws {
        guard let ownProcessID = Self.currentProcessAudioObjectID() else {
            throw NSError(domain: "CoreAudioSystemAudioRecorder", code: 1)
        }
        let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: [ownProcessID])
        tapDesc.name = "Banana System Audio Tap"
        tapDesc.isPrivate = true
        tapDesc.muteBehavior = .unmuted

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &createdTapID)
        guard tapStatus == noErr, createdTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(tapStatus))
        }
        tapID = createdTapID

        let tapUID = tapDesc.uuid.uuidString
        var createdAggID = AudioObjectID(kAudioObjectUnknown)
        var aggStatus = AudioHardwareCreateAggregateDevice(Self.aggregateDescription(tapUID: tapUID, aggregateUID: Self.primaryAggregateUID), &createdAggID)
        if aggStatus != noErr || createdAggID == AudioObjectID(kAudioObjectUnknown) {
            createdAggID = AudioObjectID(kAudioObjectUnknown)
            aggStatus = AudioHardwareCreateAggregateDevice(Self.aggregateDescription(tapUID: tapUID, aggregateUID: Self.fallbackAggregateUID), &createdAggID)
        }
        guard aggStatus == noErr, createdAggID != AudioObjectID(kAudioObjectUnknown) else {
            AudioHardwareDestroyProcessTap(createdTapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(aggStatus))
        }
        aggregateDeviceID = createdAggID
        sourceFormat = try Self.tapStreamFormat(for: createdTapID)
        configureResampler(for: sourceFormat)
    }

    private func startIOProc() throws {
        var createdProcID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&createdProcID, aggregateDeviceID, ioQueue) { [weak self] _, inputData, _, _, _ in
            guard let self else { return }
            self.stateLock.lock()
            let isActive = self.activeRecording
            let currentFormat = self.sourceFormat
            self.stateLock.unlock()
            guard isActive else { return }

            let copied = Self.copyBuffers(from: inputData)
            guard !copied.isEmpty else { return }
            self.processingQueue.async { [weak self] in
                self?.process(buffers: copied, expectedFormat: currentFormat)
            }
        }
        guard status == noErr, let createdProcID else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        ioProcID = createdProcID
        let startStatus = AudioDeviceStart(aggregateDeviceID, createdProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggregateDeviceID, createdProcID)
            ioProcID = nil
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(startStatus))
        }
        installTapFormatListener()
    }

    private func teardownDevices() {
        removeTapFormatListener()
        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            if let ioProcID {
                AudioDeviceStop(aggregateDeviceID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
                self.ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private struct RawAudioSlice: @unchecked Sendable {
        let channels: UInt32
        let data: Data
    }

    private static func copyBuffers(from inputData: UnsafePointer<AudioBufferList>) -> [RawAudioSlice] {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        var result: [RawAudioSlice] = []
        result.reserveCapacity(list.count)
        for buffer in list {
            guard let ptr = buffer.mData, buffer.mDataByteSize > 0 else { continue }
            result.append(RawAudioSlice(channels: buffer.mNumberChannels, data: Data(bytes: ptr, count: Int(buffer.mDataByteSize))))
        }
        return result
    }

    private func process(buffers: [RawAudioSlice], expectedFormat: AudioStreamBasicDescription) {
        guard activeRecording, let outputFile else { return }
        var effective = expectedFormat
        if !buffersMatch(buffers, format: effective) {
            if let latest = try? Self.tapStreamFormat(for: tapID),
               updateFormatIfChanged(latest),
               buffersMatch(buffers, format: latest) {
                effective = latest
            } else {
                return
            }
        }
        guard let mono = mixToMonoFloat(buffers: buffers, format: effective), !mono.isEmpty else { return }
        guard let converted = resampleTo16k(mono, sourceSampleRate: effective.mSampleRate), !converted.isEmpty else { return }

        if let startedAt {
            let elapsed = max(0, Date().timeIntervalSince(startedAt))
            let expectedFrames = Int64(elapsed * Self.targetSampleRate)
            let gap = expectedFrames - writtenFrames - Int64(converted.count)
            if gap > 8_000 {
                writeSilence(frames: Int(gap), to: outputFile)
            }
        }

        writeSamples(converted, to: outputFile)
        if converted.contains(where: { abs($0) > 1e-5 }) {
            hasWrittenAudio = true
        }
    }

    private func writeSilence(frames: Int, to file: AVAudioFile) {
        guard frames > 0, let format = resamplerOutputFormat ?? AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else { return }
        let chunkLimit = 16_000
        var remaining = frames
        while remaining > 0 {
            let count = min(remaining, chunkLimit)
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { break }
            buf.frameLength = AVAudioFrameCount(count)
            if let ptr = buf.floatChannelData?[0] {
                ptr.initialize(repeating: 0, count: count)
            }
            try? file.write(from: buf)
            writtenFrames += Int64(count)
            remaining -= count
        }
    }

    private func writeSamples(_ samples: [Float], to file: AVAudioFile) {
        guard !samples.isEmpty, let format = resamplerOutputFormat ?? AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let ptr = buffer.floatChannelData?[0] else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        ptr.update(from: samples, count: samples.count)
        try? file.write(from: buffer)
        writtenFrames += Int64(samples.count)
    }

    private func buffersMatch(_ buffers: [RawAudioSlice], format: AudioStreamBasicDescription) -> Bool {
        guard !buffers.isEmpty, format.mChannelsPerFrame > 0 else { return false }
        let nonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let total = buffers.reduce(UInt32(0)) { $0 + $1.channels }
        guard total == format.mChannelsPerFrame else { return false }
        if nonInterleaved {
            return buffers.allSatisfy { $0.channels == 1 }
        }
        return buffers.count == 1 && buffers[0].channels == format.mChannelsPerFrame
    }

    private func mixToMonoFloat(buffers: [RawAudioSlice], format: AudioStreamBasicDescription) -> [Float]? {
        guard format.mFormatID == kAudioFormatLinearPCM else { return nil }
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let nonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bits = Int(format.mBitsPerChannel)
        let declaredChannels = max(1, Int(format.mChannelsPerFrame))

        var mono: [Float] = []
        var mixedChannels = 0
        for slice in buffers {
            let channels = nonInterleaved ? max(1, Int(slice.channels)) : max(declaredChannels, Int(slice.channels))
            let values: [Float]
            if isFloat && bits == 32 {
                values = slice.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            } else if !isFloat && bits == 16 {
                values = slice.data.withUnsafeBytes { raw in
                    raw.bindMemory(to: Int16.self).map { Float($0) / 32_768.0 }
                }
            } else {
                return nil
            }
            let frames = values.count / channels
            guard frames > 0 else { continue }
            if mono.isEmpty { mono = [Float](repeating: 0, count: frames) }
            let count = min(mono.count, frames)
            for f in 0..<count {
                for ch in 0..<channels {
                    mono[f] += values[f * channels + ch]
                }
            }
            mixedChannels += channels
        }
        guard mixedChannels > 0, !mono.isEmpty else { return nil }
        let inv = 1.0 / Float(mixedChannels)
        for i in mono.indices { mono[i] *= inv }
        return mono
    }

    private func resampleTo16k(_ samples: [Float], sourceSampleRate: Double) -> [Float]? {
        guard sourceSampleRate > 0 else { return nil }
        if abs(sourceSampleRate - Self.targetSampleRate) < 1.0 { return samples }
        guard let converter = resampler,
              let inputFormat = resamplerInputFormat,
              let outputFormat = resamplerOutputFormat else { return nil }
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let inPtr = inBuf.floatChannelData?[0] else { return nil }
        inBuf.frameLength = AVAudioFrameCount(samples.count)
        inPtr.update(from: samples, count: samples.count)

        let capacity = AVAudioFrameCount(max(1, Int(ceil(Double(samples.count) * (Self.targetSampleRate / sourceSampleRate))) + 32))
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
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
        guard err == nil, outBuf.frameLength > 0, let ptr = outBuf.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
    }

    @discardableResult
    private func updateFormatIfChanged(_ newFormat: AudioStreamBasicDescription) -> Bool {
        let changed = abs(newFormat.mSampleRate - sourceFormat.mSampleRate) >= 1.0
            || newFormat.mChannelsPerFrame != sourceFormat.mChannelsPerFrame
            || newFormat.mFormatFlags != sourceFormat.mFormatFlags
            || newFormat.mBitsPerChannel != sourceFormat.mBitsPerChannel
        guard changed else { return false }
        stateLock.lock()
        sourceFormat = newFormat
        stateLock.unlock()
        configureResampler(for: newFormat)
        return true
    }

    private func configureResampler(for format: AudioStreamBasicDescription) {
        resampler = nil
        resamplerInputFormat = nil
        resamplerOutputFormat = nil
        guard abs(format.mSampleRate - Self.targetSampleRate) >= 1.0 else { return }
        guard let inFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.mSampleRate, channels: 1, interleaved: false),
              let outFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.targetSampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFmt, to: outFmt) else { return }
        resampler = converter
        resamplerInputFormat = inFmt
        resamplerOutputFormat = outFmt
    }

    private func installDefaultOutputListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.processingQueue.async {
                guard let self, self.activeRecording else { return }
                self.lastRouteChange = Date()
            }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, processingQueue, block) == noErr {
            defaultOutputListenerBlock = block
        }
    }

    private func removeDefaultOutputListener() {
        guard let block = defaultOutputListenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, processingQueue, block)
        defaultOutputListenerBlock = nil
    }

    private func installTapFormatListener() {
        guard tapID != AudioObjectID(kAudioObjectUnknown) else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let currentTap = tapID
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.activeRecording,
                  let latest = try? Self.tapStreamFormat(for: currentTap) else { return }
            self.updateFormatIfChanged(latest)
        }
        if AudioObjectAddPropertyListenerBlock(currentTap, &address, processingQueue, block) == noErr {
            tapFormatListenerBlock = block
            listenedTapID = currentTap
        }
    }

    private func removeTapFormatListener() {
        guard let block = tapFormatListenerBlock, listenedTapID != AudioObjectID(kAudioObjectUnknown) else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(listenedTapID, &address, processingQueue, block)
        tapFormatListenerBlock = nil
        listenedTapID = AudioObjectID(kAudioObjectUnknown)
    }

    private static func aggregateDescription(tapUID: String, aggregateUID: String) -> CFDictionary {
        [
            kAudioAggregateDeviceNameKey: "Banana System Audio Tap",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
            kAudioAggregateDeviceTapAutoStartKey: false,
        ] as CFDictionary
    }

    private static func currentProcessAudioObjectID() -> AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &objectID
        )
        return status == noErr && objectID != AudioObjectID(kAudioObjectUnknown) ? objectID : nil
    }

    private static func tapStreamFormat(for tapID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return format
    }
}
#endif
#endif
