#if os(iOS)
import Foundation
import MetricKit

final class Metrics: NSObject, MXMetricManagerSubscriber {
    static let shared = Metrics()

    static func start() {
        MXMetricManager.shared.add(shared)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            var parts: [String] = []
            if let cpu = payload.cpuMetrics {
                parts.append("cpu=\(Int(cpu.cumulativeCPUTime.converted(to: .seconds).value))s")
            }
            if let exits = payload.applicationExitMetrics {
                let bg = exits.backgroundExitData
                if bg.cumulativeCPUResourceLimitExitCount > 0 {
                    parts.append("⚠️ CPU-LIMIT KILLS=\(bg.cumulativeCPUResourceLimitExitCount)")
                    DiagnosticJournal.shared.record(
                        operation: "process.diagnostic",
                        name: "background_cpu_limit_exit",
                        attributes: [
                            "count": String(bg.cumulativeCPUResourceLimitExitCount),
                            "payload_end": payload.timeStampEnd.ISO8601Format(),
                        ])
                }
                if bg.cumulativeMemoryResourceLimitExitCount > 0 {
                    parts.append("mem-limit kills=\(bg.cumulativeMemoryResourceLimitExitCount)")
                    DiagnosticJournal.shared.record(
                        operation: "process.diagnostic",
                        name: "background_memory_limit_exit",
                        attributes: [
                            "count": String(bg.cumulativeMemoryResourceLimitExitCount),
                            "payload_end": payload.timeStampEnd.ISO8601Format(),
                        ])
                }
                if bg.cumulativeSuspendedWithLockedFileExitCount > 0 {
                    parts.append("locked-file exits=\(bg.cumulativeSuspendedWithLockedFileExitCount)")
                }
            }
            let day = payload.timeStampEnd.formatted(.dateTime.month().day())
            PlaybackDiagnostics.shared.log("📊 MetricKit \(day)",
                                           parts.isEmpty ? "no notable metrics" : parts.joined(separator: " "))
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for d in payload.cpuExceptionDiagnostics ?? [] {
                PlaybackDiagnostics.shared.log(
                    "📊 CPU EXCEPTION (the background-kill class)",
                    "cpuTime=\(Int(d.totalCPUTime.converted(to: .seconds).value))s over \(Int(d.totalSampledTime.converted(to: .seconds).value))s sampled")
                DiagnosticJournal.shared.record(
                    operation: "process.diagnostic",
                    name: "cpu_exception",
                    attributes: [
                        "cpu_seconds": String(Int(d.totalCPUTime.converted(to: .seconds).value)),
                        "sampled_seconds": String(Int(d.totalSampledTime.converted(to: .seconds).value)),
                    ])
            }
            for d in payload.hangDiagnostics ?? [] {
                PlaybackDiagnostics.shared.log(
                    "📊 HANG diagnostic",
                    "mainThread blocked \(Int(d.hangDuration.converted(to: .milliseconds).value))ms")
                DiagnosticJournal.shared.record(
                    operation: "process.diagnostic",
                    name: "main_thread_hang",
                    attributes: [
                        "duration_ms": String(Int(d.hangDuration.converted(to: .milliseconds).value)),
                    ])
            }
            for d in payload.crashDiagnostics ?? [] {
                var parts: [String] = []
                if let r = d.terminationReason { parts.append(r) }
                if let e = d.exceptionType { parts.append("exceptionType=\(e)") }
                if let s = d.signal { parts.append("signal=\(s)") }
                if let c = d.exceptionCode { parts.append("code=\(c)") }
                if let tree = d.callStackTree.jsonRepresentation() as Data? {
                    let name = "crash-\(Int(Date().timeIntervalSince1970)).json"
                    let url = AppSupport.directory.appendingPathComponent(name)
                    try? tree.write(to: url, options: .atomic)
                    parts.append("stack=\(name)")
                    Self.pruneCrashStacks()
                }
                PlaybackDiagnostics.shared.log(
                    "📊 CRASH diagnostic",
                    parts.isEmpty ? "reason unknown" : parts.joined(separator: " "))
                DiagnosticJournal.shared.record(
                    operation: "process.diagnostic",
                    name: "crash",
                    attributes: [
                        "termination_reason": d.terminationReason ?? "unknown",
                        "exception_type": d.exceptionType
                            .map { String(describing: $0) } ?? "unknown",
                        "signal": d.signal
                            .map { String(describing: $0) } ?? "unknown",
                        "exception_code": d.exceptionCode
                            .map { String(describing: $0) } ?? "unknown",
                    ])
            }
        }
    }

    private static func pruneCrashStacks(keeping limit: Int = 5) {
        let fm = FileManager.default
        guard let all = try? fm.contentsOfDirectory(at: AppSupport.directory,
                                                    includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let stacks = all.filter { $0.lastPathComponent.hasPrefix("crash-") && $0.pathExtension == "json" }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return l > r
            }
        for stale in stacks.dropFirst(limit) { try? fm.removeItem(at: stale) }
    }
}
#endif
