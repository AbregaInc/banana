import CryptoKit
import Foundation
import SwiftUI
import os

@main
struct ColdDictationBench: App {
    @State private var status = "Ready"
    var body: some Scene {
        WindowGroup {
            Text(status).task {
                guard status == "Ready" else { return }
                status = "Running"
                UIApplication.shared.isIdleTimerDisabled = true
                defer { UIApplication.shared.isIdleTimerDisabled = false }
                status = await Task.detached { await Experiment.run() }.value
            }
        }
    }
}

enum Experiment {
    static let directory = URL.documentsDirectory
    static let args = ProcessInfo.processInfo.arguments
    static func argument(_ key: String) -> String? {
        guard let index = args.firstIndex(of: key), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let delta = start.duration(to: .now).components
        return Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15
    }

    static func memoryMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    static func run() async -> String {
        guard let run = argument("--run-id"), UUID(uuidString: run) != nil,
              let mode = argument("--mode"), Bundle.main.bundleIdentifier?.hasSuffix(".pi-model-bench") == true else { return "Idle" }
        let pid = ProcessInfo.processInfo
        var report: [String: Any] = ["run": run, "mode": mode, "operatingSystem": pid.operatingSystemVersionString,
                                     "physicalBytes": pid.physicalMemory, "thermalStart": pid.thermalState.rawValue,
                                     "lowPowerMode": pid.isLowPowerModeEnabled, "footprintBeforeMB": memoryMB()]
        let start = ContinuousClock.now
        do {
            let assets = try DictationAssets.load()
            let folder = PinnedModelFiles.folder(for: assets)
            let marker = directory.appending(path: "cold-bench-owner")
            report["revision"] = assets.revision
            report["bytes"] = assets.totalBytes
            let owns = (try? String(contentsOf: marker, encoding: .utf8)) == assets.revision
            if mode == "install" {
                guard owns || !FileManager.default.fileExists(atPath: folder.path) else {
                    throw PinnedModelFailure("Existing model outside this experiment")
                }
                try assets.revision.write(to: marker, atomically: true, encoding: .utf8)
                let setup = argument("--setup") ?? "bare"
                let marks = OSAllocatedUnfairLock(initialState: [String: Double]())
                let peak = OSAllocatedUnfairLock(initialState: 0.0)
                let sampler = Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        let value = memoryMB()
                        peak.withLock { $0 = max($0, value) }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
                defer { sampler.cancel() }
                report["setup"] = setup
                report["ctcCachedBefore"] = ParakeetVocabularyBooster.isCachedLocally()
                report["vadCachedBefore"] = SpeechVadEngine.isCachedLocally()
                report["headroomMB"] = Double(os_proc_available_memory()) / 1_048_576
                if setup == "bare" {
                    try await assets.install(in: folder) { _ in }
                    let installed = elapsed(start)
                    report["weightsMs"] = installed
                    _ = await ParakeetVocabularyBooster.shared.ensureAvailable(forceRetry: true)
                    report["ctcMs"] = elapsed(start) - installed
                } else {
                    guard ["serial", "transfer"].contains(setup) else { throw PinnedModelFailure("Bad setup") }
                    let model = DictationModel(reportLoad: { _, millis, source, engine in
                        marks.withLock {
                            $0["loadStartMs"] = elapsed(start) - Double(millis)
                            $0["loadStageMs"] = Double(millis)
                            $0["engineMs"] = Double(engine)
                            $0["warmedDuringDownload"] = source == .prewarm ? 1 : 0
                        }
                    })
                    report["parallelEligible"] = DictationResidency.parallelDownloads
                    try await model.install(allowParallelDownloads: setup == "transfer") { completed in
                        marks.withLock {
                            if completed > 0 && $0["firstProgressMs"] == nil { $0["firstProgressMs"] = elapsed(start) }
                            if completed >= assets.totalBytes + ParakeetVocabularyBooster.estimatedBytes {
                                $0["downloadsCompleteMs"] = elapsed(start)
                            }
                        }
                    }
                    report["installationMs"] = elapsed(start)
                    await ParakeetVocabularyBooster.shared.prefetchInBackground()
                    await SpeechVadEngine.shared.prefetchInBackground()
                    try await model.prepare(hints: ["Noor Haddad", "Plan Studio"])
                    report["readyMs"] = elapsed(start)
                    report["loads"] = await model.loadCount
                    report.merge(marks.withLock { $0 }) { _, new in new }
                }
                let vadStart = ContinuousClock.now
                let vad = await SpeechVadEngine.shared.ensureAvailable(forceRetry: true)
                report["vadMs"] = elapsed(vadStart)
                report["sampledPeakMB"] = peak.withLock { $0 }
                try await PinnedModelFiles.verify(assets, in: folder)
                guard vad != nil, ParakeetVocabularyBooster.isCachedLocally(), SpeechVadEngine.isCachedLocally() else {
                    throw PinnedModelFailure("Companions unavailable")
                }
            } else if mode == "cleanup" {
                guard owns else { throw PinnedModelFailure("No owned model") }
                if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
                try FileManager.default.removeItem(at: marker)
                report["removed"] = !FileManager.default.fileExists(atPath: folder.path)
            } else {
                guard ParakeetVocabularyBooster.isCachedLocally(), SpeechVadEngine.isCachedLocally() else {
                    throw PinnedModelFailure("Uncached companion")
                }
                guard owns, PinnedModelFiles.isChecked(assets, in: folder) else { throw PinnedModelFailure("Not installed") }
                try await measure(mode, &report)
            }
            report["success"] = true
        } catch {
            report["success"] = false
            report["failure"] = (error as? PinnedModelFailure)?.message ?? String(describing: type(of: error))
            report["code"] = (error as NSError).code
        }
        report["elapsedMs"] = elapsed(start)
        report["thermalEnd"] = pid.thermalState.rawValue
        report["footprintAfterMB"] = memoryMB()
        do {
            try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
                .write(to: directory.appending(path: "cold-result.json"), options: .atomic)
            return report["success"] as? Bool == true ? "Finished" : "Failed"
        } catch { return "Write failed" }
    }

    static func measure(_ mode: String, _ report: inout [String: Any]) async throws {
        guard ["baseline", "ready", "loadOnly"].contains(mode),
              let index = Int(argument("--fixture") ?? ""), (0..<100).contains(index) else { throw PinnedModelFailure("Bad arguments") }
        let data = try Data(contentsOf: directory.appending(path: "fixture-\(index).pcm"))
        let samples = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
        let clipMs = Double(samples.count) / 16
        let lead = min(15_000, max(0, Int(argument("--lead") ?? "") ?? 0))
        report["sha256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        report["clipMs"] = clipMs
        report["leadMs"] = lead
        let hints = ["Banana", "Noor Haddad", "Plan Studio", "River Park", "Grocery"]
        let peaks = OSAllocatedUnfairLock(initialState: 0.0)
        let sampler = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                let mb = memoryMB()
                peaks.withLock { $0 = max($0, mb) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { sampler.cancel() }
        let load = OSAllocatedUnfairLock(initialState: [String: Int]())
        let engine = DictationEngine {
            let actual = try await DictationEngine.cohereNano.load()
            return DictationRecognizer { audio, skipSilent in
                if mode == "loadOnly", !skipSilent, audio == DictationModel.warmUpSamples {
                    return DictationRecognition(text: "", cappedWindows: 0)
                }
                return try await actual.recognize(audio, skipSilent)
            }
        }
        let model = DictationModel(engine: engine, reportLoad: { _, millis, _, engine in
            load.withLock { $0 = ["loadStageMs": millis, "engineMs": engine] }
        })
        let decoder = DictationDecoder(
            final: { try await model.transcribeDetailed($0, hints: $1) },
            partial: { try await model.transcribePartial($0, hints: $1) }
        )
        let live = await LiveDictation(hints: hints, decoder: decoder, onPartial: { _ in })
        let started = ContinuousClock.now
        if mode == "ready" { try await model.prepare(hints: hints) }
        report["preparationBeforeClipMs"] = elapsed(started)
        let mic = ContinuousClock.now
        let prep = Task(priority: .userInitiated) {
            await ParakeetVocabularyBooster.shared.prefetchInBackground()
            await SpeechVadEngine.shared.prefetchInBackground()
            try await model.prepare(hints: hints)
            return elapsed(mic)
        }
        try await Task.sleep(until: mic.advanced(by: .milliseconds(clipMs)), clock: .continuous)
        if lead > 0 {
            await live.observe(seconds: Int(clipMs / 1000), chunks: [], speechPaused: true,
                               settledSpeech: samples, liveSamples: { nil })
            try await Task.sleep(for: .milliseconds(lead))
        }
        let stop = ContinuousClock.now
        report["stopDriftMs"] = elapsed(mic) - clipMs - Double(lead)
        guard let result = try await live.finalText(samples: samples, chunkedRemaining: nil, stoppedAt: stop) else {
            throw PinnedModelFailure("Missing final result")
        }
        report["stopToTextMs"] = elapsed(stop)
        report["preparationFromMicMs"] = try await prep.value
        report["source"] = result.report.source.rawValue
        report["recognizeMs"] = result.report.stages.recognizeMs
        report["refineMs"] = result.report.stages.refineMs
        report["decoderWaitMs"] = result.report.stages.slotWaitMs
        report["text"] = result.text
        report["loads"] = await model.loadCount
        report["footprintLoadedMB"] = memoryMB()
        report.merge(load.withLock { $0 }) { _, new in new }
        let second = ContinuousClock.now
        let repeatOutcome = try await model.transcribeDetailed(samples, hints: hints)
        report["warmMs"] = elapsed(second)
        report["warmText"] = repeatOutcome.text
        report["sampledPeakMB"] = peaks.withLock { $0 }
    }
}
