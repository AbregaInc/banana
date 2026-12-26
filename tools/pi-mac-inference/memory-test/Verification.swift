import Darwin
import Foundation

enum AppSupport {
    static let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TEST_DIRECTORY"]!)
    static let isPiVerification = true
}
enum AssistantVerification { static let runIdentifier = "synthetic" }
enum AppleFoundationModel {
    static func generate(_ raw: String) async throws -> String { "Apple selected" }
}
@MainActor final class LocalModel {
    enum State { case missing, ready }
    static let shared = LocalModel()
    let state = State.missing
    let tier: MacInferenceTier = .compact
    let manifest: PinnedModelFiles.Manifest? = nil
}

@MainActor final class PerformanceTelemetry {
    static let shared = PerformanceTelemetry()
    private(set) var events: [[String: String]] = []
    func begin(_ operation: String) -> String? { operation }
    func finish(_ operation: String?, name: String, outcome: String, memoryDenied: Bool = false) {
        guard let operation else { return }
        var fields = ["operation": operation, "name": name, "outcome": outcome]
        if memoryDenied { fields["recovery"] = "memoryStop" }
        record(fields)
    }
    func record(_ fields: [String: String]) { events.append(fields) }
}

@main struct VerifyMemoryGuard {
    @MainActor static func main() async throws {
        let unavailable = MacLocalInference.MemoryUnavailable()
        precondition(String(describing: unavailable) == unavailable.localizedDescription)
        let gib = MacInferenceMemory.gib
        let green = MacInferenceMemory(pressure: 1, headroom: 9 * gib, physicalBytes: 16 * gib)
        precondition(green.admits(weightBytes: 4 * gib, resident: false))
        precondition(!green.admits(weightBytes: 4 * gib + 1, resident: false))
        precondition(!green.admits(weightBytes: .max, resident: false))
        precondition(!green.admits(weightBytes: 0, resident: false))
        let warm = MacInferenceMemory(pressure: 1, headroom: green.reserve, physicalBytes: 16 * gib)
        precondition(warm.admits(weightBytes: 0, resident: true))
        precondition(!warm.admits(weightBytes: 1, resident: false))
        precondition(!MacInferenceMemory(pressure: 4, headroom: 100 * gib, physicalBytes: 16 * gib).admits(weightBytes: 1, resident: true))
        precondition(MacInferenceMemory.current() != nil)
        let pageSize: UInt64 = 16_384
        var snapshot = vm_statistics64()
        snapshot.free_count = 80_370
        snapshot.speculative_count = 10_000
        snapshot.purgeable_count = 21_363
        snapshot.active_count = 1_663_796
        snapshot.inactive_count = 1_649_973
        snapshot.internal_page_count = 1_815_750
        snapshot.external_page_count = 1_511_960
        let reportedHeadroom = MacInferenceMemory.headroomBytes(from: snapshot, pageSize: pageSize, physicalBytes: 64 * gib)
        precondition(reportedHeadroom == (70_370 + 21_363 + 1_511_960) * pageSize)
        let reportedMem = MacInferenceMemory(pressure: 1, headroom: reportedHeadroom, physicalBytes: 64 * gib)
        precondition(reportedMem.admits(weightBytes: 3_100_000_000, resident: false))
        precondition(reportedMem.admits(weightBytes: 14_300_000_000, resident: false))
        precondition(!reportedMem.admits(weightBytes: 18 * gib, resident: false))
        precondition(MacInferenceMemory(pressure: 2, headroom: reportedHeadroom, physicalBytes: 64 * gib).admits(weightBytes: 3_100_000_000, resident: false))
        precondition(!MacInferenceMemory(pressure: 2, headroom: 2 * gib, physicalBytes: 64 * gib).admits(weightBytes: 0, resident: true))

        var dedupVM = vm_statistics64()
        dedupVM.free_count = 1_000
        dedupVM.speculative_count = 400
        dedupVM.purgeable_count = 200
        dedupVM.external_page_count = 500
        precondition(MacInferenceMemory.headroomBytes(from: dedupVM, pageSize: pageSize, physicalBytes: 16 * gib) == (600 + 200 + 500) * pageSize)

        var underflowVM = vm_statistics64()
        underflowVM.free_count = 100
        underflowVM.speculative_count = 500
        underflowVM.purgeable_count = 200
        underflowVM.external_page_count = 500
        precondition(MacInferenceMemory.headroomBytes(from: underflowVM, pageSize: pageSize, physicalBytes: 16 * gib) == (0 + 200 + 500) * pageSize)

        var hugeVM = vm_statistics64()
        hugeVM.free_count = 2_000_000
        hugeVM.external_page_count = 1_000_000
        precondition(MacInferenceMemory.headroomBytes(from: hugeVM, pageSize: pageSize, physicalBytes: 16 * gib) == 16 * gib)
        precondition(MacInferenceMemory.headroomBytes(from: hugeVM, pageSize: .max, physicalBytes: 16 * gib) == 16 * gib)

        var busy16VM = vm_statistics64()
        busy16VM.free_count = 12_800
        busy16VM.speculative_count = 1_000
        busy16VM.purgeable_count = 12_800
        busy16VM.external_page_count = 183_500
        busy16VM.internal_page_count = 589_824
        let busy16Headroom = MacInferenceMemory.headroomBytes(from: busy16VM, pageSize: pageSize, physicalBytes: 16 * gib)
        precondition(!MacInferenceMemory(pressure: 1, headroom: busy16Headroom, physicalBytes: 16 * gib).admits(weightBytes: 3 * gib, resident: false))
        for busyLevel in [Int32(25), Int32(45)] {
            let h = MacInferenceMemory.headroomBytes(from: busy16VM, pageSize: pageSize, physicalBytes: 16 * gib, memorystatusLevel: busyLevel)
            precondition(!MacInferenceMemory(pressure: 1, headroom: h, physicalBytes: 16 * gib, memorystatusLevel: busyLevel).admits(weightBytes: 3 * gib, resident: false))
            precondition(!MacInferenceMemory(pressure: 2, headroom: h, physicalBytes: 16 * gib, memorystatusLevel: busyLevel).admits(weightBytes: 3 * gib, resident: false))
        }

        let gemmaWeights = UInt64(14.29 * Double(gib))
        var reported128VM = vm_statistics64()
        reported128VM.free_count = 19_556
        reported128VM.speculative_count = 2_139
        reported128VM.purgeable_count = 33_619
        reported128VM.external_page_count = 1_332_642
        let reported128Headroom = MacInferenceMemory.headroomBytes(
            from: reported128VM, pageSize: pageSize, physicalBytes: 128 * gib, memorystatusLevel: 43
        )
        let reported128Mem = MacInferenceMemory(
            pressure: 2, headroom: reported128Headroom, physicalBytes: 128 * gib, memorystatusLevel: 43
        )
        precondition(reported128Mem.admits(weightBytes: gemmaWeights, resident: false))
        precondition(reported128Mem.admits(weightBytes: 0, resident: true))

        var mac128HealthyVM = vm_statistics64()
        mac128HealthyVM.external_page_count = UInt32((18 * gib) / pageSize)
        let mac128WithoutKernel = MacInferenceMemory.headroomBytes(from: mac128HealthyVM, pageSize: pageSize, physicalBytes: 128 * gib)
        precondition(!MacInferenceMemory(pressure: 1, headroom: mac128WithoutKernel, physicalBytes: 128 * gib).admits(weightBytes: gemmaWeights, resident: false))
        let mac128WithKernel = MacInferenceMemory.headroomBytes(from: mac128HealthyVM, pageSize: pageSize, physicalBytes: 128 * gib, memorystatusLevel: 55)
        precondition(MacInferenceMemory(pressure: 1, headroom: mac128WithKernel, physicalBytes: 128 * gib, memorystatusLevel: 55).admits(weightBytes: gemmaWeights, resident: false))

        let mac32AdmitHeadroom = MacInferenceMemory.headroomBytes(from: vm_statistics64(), pageSize: pageSize, physicalBytes: 32 * gib, memorystatusLevel: 75)
        precondition(MacInferenceMemory(pressure: 1, headroom: mac32AdmitHeadroom, physicalBytes: 32 * gib, memorystatusLevel: 75).admits(weightBytes: gemmaWeights, resident: false))
        let mac32DenyHeadroom = MacInferenceMemory.headroomBytes(from: vm_statistics64(), pageSize: pageSize, physicalBytes: 32 * gib, memorystatusLevel: 65)
        precondition(!MacInferenceMemory(pressure: 1, headroom: mac32DenyHeadroom, physicalBytes: 32 * gib, memorystatusLevel: 65).admits(weightBytes: gemmaWeights, resident: false))

        var mac128NearWarningVM = vm_statistics64()
        mac128NearWarningVM.external_page_count = UInt32((10 * gib) / pageSize)
        let mac128NearWarningHeadroom = MacInferenceMemory.headroomBytes(from: mac128NearWarningVM, pageSize: pageSize, physicalBytes: 128 * gib, memorystatusLevel: 30)
        let mac128NearWarningMem = MacInferenceMemory(pressure: 1, headroom: mac128NearWarningHeadroom, physicalBytes: 128 * gib, memorystatusLevel: 30)
        precondition(!mac128NearWarningMem.admits(weightBytes: gemmaWeights, resident: false))
        let reason128 = mac128NearWarningMem.denialReason(weightBytes: gemmaWeights, resident: false) ?? ""
        precondition(reason128.contains("available") && reason128.contains("needed"))

        var largeCacheVM = vm_statistics64()
        largeCacheVM.external_page_count = UInt32((30 * gib) / pageSize)
        let lowKernelHeadroom = MacInferenceMemory.headroomBytes(from: largeCacheVM, pageSize: pageSize, physicalBytes: 128 * gib, memorystatusLevel: 20)
        precondition(!MacInferenceMemory(pressure: 2, headroom: lowKernelHeadroom, physicalBytes: 128 * gib, memorystatusLevel: 20).admits(weightBytes: 3 * gib, resident: false))
        precondition(!MacInferenceMemory(pressure: 2, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 15).admits(weightBytes: 0, resident: true))
        precondition(MacInferenceMemory(pressure: 2, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 16).admits(weightBytes: 0, resident: true))

        let criticalHighLevel = MacInferenceMemory.headroomBytes(from: mac128HealthyVM, pageSize: pageSize, physicalBytes: 128 * gib, memorystatusLevel: 80)
        precondition(!MacInferenceMemory(pressure: 4, headroom: criticalHighLevel, physicalBytes: 128 * gib, memorystatusLevel: 80).admits(weightBytes: 3 * gib, resident: false))
        precondition(!MacInferenceMemory(pressure: 4, headroom: criticalHighLevel, physicalBytes: 128 * gib, memorystatusLevel: 80).admits(weightBytes: 0, resident: true))

        let remoteUnavailable = MacLocalInference.MemoryUnavailable(detail: "18.2 GB available, 25.3 GB needed", remote: true)
        precondition(remoteUnavailable.localizedDescription.hasPrefix("Your Mac’s local model is paused"))
        precondition(String(describing: remoteUnavailable) == remoteUnavailable.localizedDescription)
        precondition(remoteUnavailable.localizedDescription.contains("18.2 GB available, 25.3 GB needed"))
        print("Passed vm_statistics64 headroom checks (file cache, speculative dedup, clamp, busy 16 GiB, 32/128 GiB kernel level, warning vs critical)")
        var swap = MacInferenceMemory.SwapWindow()
        let start = ContinuousClock.now
        let outLimit128 = MacInferenceMemory.SwapWindow.swapoutLimit(for: 128 * gib)
        let inLimit128 = MacInferenceMemory.SwapWindow.swapinLimit(for: 128 * gib)
        precondition(outLimit128 == 1 * gib && inLimit128 == 256 << 20)
        let outLimit = MacInferenceMemory.SwapWindow.swapoutLimit(for: 16 * gib)
        let inLimit = MacInferenceMemory.SwapWindow.swapinLimit(for: 16 * gib)
        precondition(outLimit == 256 << 20 && inLimit == 64 << 20)
        precondition(swap.denialReason(for: MacInferenceMemory(pressure: 2, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 43, swapoutBytes: 0, swapinBytes: 0), at: start) == nil)
        precondition(swap.denialReason(for: MacInferenceMemory(pressure: 2, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 43, swapoutBytes: outLimit128, swapinBytes: 0), at: start.advanced(by: .seconds(1))) == nil)
        precondition(swap.denialReason(for: MacInferenceMemory(pressure: 1, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 60, swapoutBytes: outLimit128, swapinBytes: inLimit128), at: start.advanced(by: .seconds(2))) == "system swap thrashing while running")
        precondition(swap.denialReason(for: MacInferenceMemory(pressure: 2, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 25, swapoutBytes: outLimit128 * 2, swapinBytes: inLimit128), at: start.advanced(by: .seconds(13))) == nil)
        precondition(swap.denialReason(for: MacInferenceMemory(pressure: 2, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 25, swapoutBytes: outLimit128 * 3, swapinBytes: inLimit128), at: start.advanced(by: .seconds(14))) == "system swap spike under memory pressure")
        precondition(swap.denialReason(for: MacInferenceMemory(pressure: 1, headroom: 30 * gib, physicalBytes: 128 * gib, memorystatusLevel: 60, swapoutBytes: 0, swapinBytes: 0), at: start.advanced(by: .seconds(15))) == nil)
        print("Passed cold and resident budgets, overflow, windowed swap thrashing vs one-way swapout, pressure and live Darwin sampling")

        var sample: MacInferenceMemory? = nil
        var clock = ContinuousClock.now
        let host = MacLocalInference(currentMemory: { sample }, now: { clock })
        precondition(MacInferenceMemory(pressure: 1, headroom: 9 * gib, physicalBytes: 64 * gib).reserve == 4 * gib)
        precondition(MacInferenceMemory(pressure: 1, headroom: 9 * gib, physicalBytes: 256 * gib).reserve == 8 * gib)
        var memoryStops = 0
        let observer = NotificationCenter.default.addObserver(forName: MacLocalInference.memoryStopped,
                                                              object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { memoryStops += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let config = host.resolvedConfiguration()!
        let configURL = MacLocalInference.verificationConfigurationURL!
        var document = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as! [String: Any]
        for value in [nil, 0.0, -1.0, 4.0] as [Double?] {
            document["promptCacheGiB"] = value
            let legacy = try JSONDecoder().decode(MacLocalInference.Configuration.self,
                from: JSONSerialization.data(withJSONObject: document))
            precondition(legacy.promptCacheArgument == "2")
        }
        let belowColdFloor = MacInferenceMemory(pressure: 1, headroom: green.reserve + 3 * gib, physicalBytes: green.physicalBytes)
        precondition(!belowColdFloor.admits(weightBytes: 1, resident: false))
        precondition(belowColdFloor.admits(weightBytes: 1, resident: true))
        precondition(!host.memoryAllows(config))
        do {
            try await host.startIfConfigured()
            fatalError("Unknown memory state admitted worker")
        } catch is MacLocalInference.MemoryUnavailable {}
        do { try await host.startIfConfigured(); fatalError("Second admission should still fail") }
        catch is MacLocalInference.MemoryUnavailable {}
        precondition(memoryStops == 1)
        let request = #"{"backend":"mac-local","modelId":"test","instructions":"test","messages":[],"tools":[]}"#
        do {
            _ = try await host.generate(request)
            fatalError("Generation should fail without memory")
        } catch is MacLocalInference.MemoryUnavailable {}
        let denial = PerformanceTelemetry.shared.events.last
        precondition(denial?["operation"] == "load" && denial?["outcome"] == "failure" && denial?["recovery"] == "memoryStop")
        let apple = try await host.generate("{}")
        precondition(apple == "Apple selected")
        let directory = URL(fileURLWithPath: config.modelDirectory)
        let pidFile = directory.appendingPathComponent("pid")
        precondition(!FileManager.default.fileExists(atPath: pidFile.path))
        print("Passed cold denial and explicit Apple generation")

        sample = green
        try await host.startIfConfigured()
        precondition(host.status["available"] as? Bool == true)
        sample?.swapoutBytes += outLimit
        try await host.startIfConfigured()
        sample = warm
        precondition(host.memoryAllows(config))
        let expectedCache = ProcessInfo.processInfo.environment["EXPECTED_PROMPT_CACHE"]!
        let usedCache = try String(contentsOf: directory.appendingPathComponent("cache-argument"), encoding: .utf8)
        precondition(usedCache == expectedCache)
        let pid = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        let pending = Task { try await host.generate(request) }
        let marker = directory.appendingPathComponent("request")
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(FileManager.default.fileExists(atPath: marker.path))
        sample = MacInferenceMemory(pressure: 2, headroom: 100 * gib, physicalBytes: 16 * gib,
                                    memorystatusLevel: 43, swapoutBytes: (sample?.swapoutBytes ?? 0) + outLimit, swapinBytes: 0)
        try await Task.sleep(for: .milliseconds(1200))
        precondition(host.isProcessReady)
        sample = MacInferenceMemory(pressure: 2, headroom: 100 * gib, physicalBytes: 16 * gib, memorystatusLevel: 15)
        do {
            _ = try await pending.value
            fatalError("Accepted an interrupted generation")
        } catch is MacLocalInference.MemoryUnavailable {}
        precondition(host.status["available"] as? Bool == false)
        let reap = ContinuousClock.now.advanced(by: .seconds(4))
        while kill(pid, 0) == 0 && ContinuousClock.now < reap { try await Task.sleep(for: .milliseconds(20)) }
        precondition(kill(pid, 0) == -1 && errno == ESRCH)
        do {
            _ = try await host.generate(request)
            fatalError("An explicit Mac request bypassed pressure guard")
        } catch is MacLocalInference.MemoryUnavailable {}
        print("Passed healthy warning tolerance, exhausted warning abort, owned-child exit and no backend replay")

        sample = green
        for _ in 0..<3 {
            precondition(!host.memoryAllows(config))
            precondition(!host.canEnqueueGeneration(config))
            do { try await host.startIfConfigured(); fatalError("Restart during cooldown") }
            catch is MacLocalInference.MemoryUnavailable {}
            clock = clock.advanced(by: .seconds(10))
        }
        try await host.startIfConfigured()
        precondition(memoryStops == 2)
        let recovered = try await host.generate(request)
        precondition(recovered.contains("fixture answer"))
        let nextPID = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        precondition(pid != nextPID)
        sample = warm
        precondition(host.memoryAllows(config))
        let residentAnswer = try await host.generate(request)
        precondition(residentAnswer.contains("fixture answer"))
        let samePID = Int32(try String(contentsOf: pidFile, encoding:.utf8))!
        precondition(samePID == nextPID)
        sample = MacInferenceMemory(pressure: 4, headroom: 0, physicalBytes: 16 * gib)
        let stop = ContinuousClock.now.advanced(by: .seconds(4))
        while host.status["available"] as? Bool == true && ContinuousClock.now < stop {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(host.status["available"] as? Bool == false)
        print("Passed cooldown, recovery, authenticated generation and continued resident low-headroom service, followed by critical pressure stop")
        while kill(nextPID, 0) == 0 && ContinuousClock.now < stop { try await Task.sleep(for: .milliseconds(20)) }
        precondition(kill(nextPID, 0) == -1 && errno == ESRCH)
        clock = clock.advanced(by: .seconds(31))
        sample = green
        try await host.startIfConfigured()
        try FileManager.default.removeItem(at: marker)
        let swapping = Task { try await host.generate(request) }
        let deadline2 = ContinuousClock.now.advanced(by: .seconds(4))
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(FileManager.default.fileExists(atPath: marker.path))
        sample?.swapoutBytes += outLimit
        sample?.swapinBytes += inLimit
        do { _ = try await swapping.value; fatalError("Active swap thrashing was accepted") }
        catch is MacLocalInference.MemoryUnavailable {}
        let swappedPID = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        let reap2 = ContinuousClock.now.advanced(by: .seconds(4))
        while kill(swappedPID, 0) == 0 && ContinuousClock.now < reap2 { try await Task.sleep(for: .milliseconds(20)) }
        precondition(kill(swappedPID, 0) == -1 && errno == ESRCH)
        print("Passed in-flight bidirectional swap thrashing stop under normal pressure and healthy headroom")
        sample = green
        clock = clock.advanced(by: .seconds(31))
        try await host.startIfConfigured()
        let gracefulPID = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        host.stop()
        precondition(host.canEnqueueGeneration(config))
        precondition(!host.memoryAllows(config))
        let restarting = Task { try await host.generate(request) }
        let grace = ContinuousClock.now.advanced(by: .seconds(5))
        while kill(gracefulPID, 0) == 0 && ContinuousClock.now < grace { try await Task.sleep(for: .milliseconds(20)) }
        precondition(kill(gracefulPID, 0) == -1 && errno == ESRCH)
        print("Passed bounded graceful shutdown of an unresponsive child")
        let resumed = try await restarting.value
        precondition(resumed.contains("fixture answer"))
        let resumedPID = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        precondition(resumedPID != gracefulPID)
        host.stop()
        let rechecked = Task { try await host.generate(request) }
        try await Task.sleep(for: .milliseconds(100))
        sample = MacInferenceMemory(pressure: 1, headroom: gib, physicalBytes: 16 * gib)
        do {
            _ = try await rechecked.value
            fatalError("Cold restart ignored lost headroom")
        } catch is MacLocalInference.MemoryUnavailable {}
        let deniedPID = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        precondition(deniedPID == resumedPID)
        print("Passed fresh cold admission after ordinary shutdown")
        sample = green
        clock = clock.advanced(by: .seconds(31))
        try await host.startIfConfigured()
        let retiringPID = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        host.stop()
        let waiting = Task { try await host.generate(request) }
        try await Task.sleep(for: .milliseconds(100))
        waiting.cancel()
        do {
            _ = try await waiting.value
            fatalError("Cancelled request restarted the worker")
        } catch is CancellationError {}
        let draining = Task { try await host.generate(request) }
        try await Task.sleep(for: .milliseconds(100))
        host.setConfigurationForVerification(config)
        do {
            _ = try await draining.value
            fatalError("Worker restarted after the selection changed")
        } catch is CancellationError {}
        let changed = Int32(try String(contentsOf: pidFile, encoding: .utf8))!
        precondition(changed == retiringPID)
        print("Passed restart during ordinary shutdown, cancellation and changed configuration")

        try Data().write(to: directory.appendingPathComponent("hold-load"))
        let loading = Task { try await host.startIfConfigured() }
        let loadDeadline = ContinuousClock.now.advanced(by: .seconds(4))
        var loadingPID = retiringPID
        while loadingPID == retiringPID && ContinuousClock.now < loadDeadline {
            try await Task.sleep(for: .milliseconds(20))
            loadingPID = Int32((try? String(contentsOf: pidFile, encoding: .utf8)) ?? "") ?? retiringPID
        }
        precondition(loadingPID != retiringPID)
        sample?.swapoutBytes += outLimit
        sample?.swapinBytes += inLimit
        do { try await loading.value; fatalError("Swap thrashing during preload was accepted") }
        catch is MacLocalInference.MemoryUnavailable {}
        let reapLoading = ContinuousClock.now.advanced(by: .seconds(4))
        while kill(loadingPID, 0) == 0 && ContinuousClock.now < reapLoading { try await Task.sleep(for: .milliseconds(20)) }
        precondition(kill(loadingPID, 0) == -1 && errno == ESRCH)
        print("Passed pre-readiness swap thrashing stop without triggering inference")
        let memoryLogURL = AppSupport.directory.appendingPathComponent("LocalInference/memory.log")
        let memoryLogContents = try String(contentsOf: memoryLogURL, encoding: .utf8)
        precondition(!memoryLogContents.isEmpty && memoryLogContents.contains("stop-for-memory") && memoryLogContents.contains("ready"))
        print("Passed structured LocalInference/memory.log verification")

        let ssmRoot = directory.appendingPathComponent("ssm-args", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ssmRoot) }
        for (modelType, expectedChunk) in [("gemma4", nil as String?), ("qwen3_5", "512"), ("lfm2", "256")] {
            let mdir = ssmRoot.appendingPathComponent(modelType, isDirectory: true)
            try FileManager.default.createDirectory(at: mdir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["model_type": modelType]).write(to: mdir.appendingPathComponent("config.json"))
            let mcfg = MacLocalInference.Configuration(
                python: "/usr/bin/true", modelDirectory: mdir.path, modelId: modelType,
                serverModel: "mlxserve/\(modelType)", name: modelType, revision: "rev",
                port: config.port, contextWindow: 32768, maxTokens: 2048, thinkingLevel: "off",
                promptCacheGiB: nil, temperature: nil, topP: nil, topK: nil, server: "/usr/bin/true")
            let mlxsArgs = MacLocalInference.mlxServeArguments(for: mcfg)
            precondition(!mlxsArgs.contains("--lora"))
            precondition(mlxsArgs.contains("--prefix-cache-mem") && mlxsArgs.contains("1GB") && mlxsArgs.contains("--no-pld"))
            var loraCfg = mcfg
            loraCfg.loraAdapterDirectory = "/tmp/voice-lora"
            let loraArgs = MacLocalInference.mlxServeArguments(for: loraCfg)
            if let loraIdx = loraArgs.firstIndex(of: "--lora"), loraIdx + 1 < loraArgs.count {
                precondition(loraArgs[loraIdx + 1] == "/tmp/voice-lora")
            } else {
                preconditionFailure("Expected --lora /tmp/voice-lora in mlx-serve args")
            }
            if modelType == "gemma4" {
                if let idx = mlxsArgs.firstIndex(of: "--kv-quant"), idx + 1 < mlxsArgs.count {
                    precondition(mlxsArgs[idx + 1] == "8")
                } else {
                    preconditionFailure("Expected --kv-quant 8 for gemma4")
                }
            } else {
                precondition(!mlxsArgs.contains("--kv-quant"))
            }
            if let expectedChunk {
                precondition(mlxsArgs.contains("--prefill-chunk") && mlxsArgs.contains("--ssm-checkpoint-stride") && mlxsArgs.filter { $0 == expectedChunk }.count >= 2)
            } else {
                precondition(!mlxsArgs.contains("--ssm-checkpoint-stride"))
            }
        }
        let fallbackScript = directory.appendingPathComponent("fake-mlx-serve")
        let fallbackPython = """
#!/usr/bin/env python3
import http.server, json, sys
if "--lora" in sys.argv:
    sys.stderr.write("UnknownAdapterModule: simulated bad adapter\\n")
    sys.stderr.flush()
    sys.exit(1)
port = int(sys.argv[sys.argv.index("--port") + 1])
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/v1/models":
            body = json.dumps({"data": [{"id": "gemma4-base"}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_error(404)
    def log_message(self, *args):
        pass
http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
"""
        try Data(fallbackPython.utf8).write(to: fallbackScript, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fallbackScript.path)
        let fallbackProbe = MacLocalInference(
            currentMemory: { MacInferenceMemory(pressure: 1, headroom: 100 * gib, physicalBytes: 128 * gib) },
            now: { .now }
        )
        var recordedFailures: [(String, String)] = []
        fallbackProbe.onVoiceAdapterLoadFailure = { digest, reason in
            recordedFailures.append((digest, reason))
        }
        let fallbackCfg = MacLocalInference.Configuration(
            python: fallbackScript.path, modelDirectory: directory.path, modelId: "gemma4-base",
            serverModel: "mlxserve/gemma4-base", name: "Gemma 4 26B", revision: "rev",
            port: config.port, contextWindow: 8192, maxTokens: 512, thinkingLevel: "off",
            promptCacheGiB: nil, temperature: nil, topP: nil, topK: nil,
            server: fallbackScript.path, directToolUse: true,
            loraAdapterDirectory: directory.path, loraAdapterDigest: "bad-digest-123"
        )
        fallbackProbe.setConfigurationForVerification(fallbackCfg)
        try await fallbackProbe.startIfConfigured()
        precondition(fallbackProbe.isProcessReady)
        precondition(fallbackProbe.configuration?.loraAdapterDirectory == nil)
        precondition(fallbackProbe.configuration?.loraAdapterDigest == nil)
        precondition(recordedFailures.count == 1 && recordedFailures[0].0 == "bad-digest-123" && recordedFailures[0].1.contains("UnknownAdapterModule"))
        fallbackProbe.clearConfiguration()
        print("Passed LoRA load failure automatic base-model fallback")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("model.safetensors.index.json"))
        precondition(FileManager.default.fileExists(atPath: directory.appendingPathComponent("model.safetensors").path))
        print("Passed mlx-serve argument generation and single-file checkpoint check")
    }
}
