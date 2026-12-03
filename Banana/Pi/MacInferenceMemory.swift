#if os(macOS)
import Darwin
import Foundation

/// macOS-native reclaimable headroom from Darwin VM statistics and `kern.memorystatus_level`:
/// free non-speculative pages, volatile purgeable memory, and reclaimable file-backed cache
/// (`external_page_count`), or the kernel's headroom above its ~25% pressure warning threshold
/// when VM page counts underreport reclaimable caches on large-memory Macs.
struct MacInferenceMemory {
    let pressure: Int32
    let headroom: UInt64
    let physicalBytes: UInt64
    var swapoutBytes: UInt64 = 0

    static let gib: UInt64 = 1 << 30
    // Admission keeps its conservative allocation allowance even for smaller qualified worker caches.
    static let coldCacheAllowance = 2 * gib
    // Separate the backend envelope from memory left available to foreground applications.
    // For the bundled 4B, 3.03 GB weights + cache + scratch exceeds the observed 5.8 GB
    // peak GPU allocation (tools/pi-evaluation/RESULTS-SWIFT-MLX-2026-11-01.md).
    static let runtimeScratch = gib
    var reserve: UInt64 { min(8 * Self.gib, max(2 * Self.gib, physicalBytes / 16)) }

    /// Conservative headroom above macOS's ~25% warning pressure threshold from
    /// `kern.memorystatus_level` (0...100, sandbox-readable via container.sb).
    static func kernelHeadroomBytes(memorystatusLevel: Int32?, physicalBytes: UInt64) -> UInt64 {
        guard let level = memorystatusLevel, level > 25 else { return 0 }
        let usablePercent = UInt64(min(level, 100) - 25)
        return (physicalBytes / 100) * usablePercent
    }

    /// Reclaimable bytes from a `vm_statistics64` snapshot without double-counting
    /// speculative pages (present in both `free_count` and `external_page_count` on Darwin),
    /// taking the greater of direct reclaimable pages and kernel `kern.memorystatus_level` headroom.
    static func headroomBytes(
        from vm: vm_statistics64,
        pageSize: UInt64,
        physicalBytes: UInt64,
        memorystatusLevel: Int32? = nil
    ) -> UInt64 {
        let free = UInt64(vm.free_count)
        let speculative = UInt64(vm.speculative_count)
        let freeNonSpeculative = free > speculative ? free - speculative : 0
        let pages = freeNonSpeculative + UInt64(vm.purgeable_count) + UInt64(vm.external_page_count)
        let (bytes, overflow) = pages.multipliedReportingOverflow(by: pageSize)
        let direct = overflow ? physicalBytes : min(bytes, physicalBytes)
        let kernel = kernelHeadroomBytes(memorystatusLevel: memorystatusLevel, physicalBytes: physicalBytes)
        return min(physicalBytes, max(direct, kernel))
    }

    static func current() -> Self? {
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        var statusLevelValue: Int32 = 0
        var statusLevelSize = MemoryLayout.size(ofValue: statusLevelValue)
        let statusLevel: Int32? = sysctlbyname("kern.memorystatus_level", &statusLevelValue, &statusLevelSize, nil, 0) == 0
            ? statusLevelValue : nil
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let pageSize = UInt64(vm_kernel_page_size)
        let physicalBytes = ProcessInfo.processInfo.physicalMemory
        let headroom = headroomBytes(from: vm, pageSize: pageSize, physicalBytes: physicalBytes, memorystatusLevel: statusLevel)
        let (swapoutBytes, swapOverflow) = vm.swapouts.multipliedReportingOverflow(by: pageSize)
        return Self(pressure: level, headroom: headroom, physicalBytes: physicalBytes,
                    swapoutBytes: swapOverflow ? .max : swapoutBytes)
    }

    /// Detect a burst in the machine-wide swap counter. It does not identify the
    /// responsible process. A worker doing inference yields to the foreground apps.
    struct SwapWindow {
        static let limit: UInt64 = 128 << 20
        private var samples: [(time: ContinuousClock.Instant, bytes: UInt64)] = []

        mutating func clear() { samples.removeAll(keepingCapacity: true) }

        mutating func exceedsLimit(_ bytes: UInt64, at time: ContinuousClock.Instant) -> Bool {
            if let last = samples.last, bytes < last.bytes || time < last.time { clear() }
            samples.removeAll { $0.time.duration(to: time) > .seconds(10) }
            if let first = samples.first, bytes - first.bytes >= Self.limit { return true }
            // Readiness and completion may check repeatedly within one second.
            if samples.last.map({ $0.time.duration(to: time) >= .milliseconds(250) }) ?? true {
                samples.append((time, bytes))
            }
            return false
        }
    }

    func requiredColdHeadroom(weightBytes: UInt64) -> UInt64? {
        guard weightBytes > 0 else { return nil }
        let base = reserve + Self.coldCacheAllowance + Self.runtimeScratch
        let (total, overflow) = base.addingReportingOverflow(weightBytes)
        return overflow ? nil : total
    }

    func denialReason(weightBytes: UInt64, resident: Bool) -> String? {
        guard pressure == Int32(DispatchSource.MemoryPressureEvent.normal.rawValue) else {
            return "macOS memory pressure is elevated"
        }
        // Once the weights are loaded, macOS pressure and active swapout govern yielding.
        // Keep the foreground reserve for cold allocation so reclaimed file cache can serve the app.
        if resident { return nil }
        guard weightBytes > 0 else { return "model files could not be sized" }
        guard let required = requiredColdHeadroom(weightBytes: weightBytes) else {
            return "insufficient headroom"
        }
        guard headroom >= required else {
            return "\(Self.formatGiB(headroom)) available, \(Self.formatGiB(required)) needed"
        }
        return nil
    }

    func admits(weightBytes: UInt64, resident: Bool) -> Bool {
        denialReason(weightBytes: weightBytes, resident: resident) == nil
    }

    private static func formatGiB(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / Double(gib))
    }
}
#endif
