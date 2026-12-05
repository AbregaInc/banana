#if os(macOS)
import Darwin
import Foundation

struct MacInferenceMemory {
    let pressure: Int32
    let headroom: UInt64
    let physicalBytes: UInt64
    var memorystatusLevel: Int32? = nil
    var swapoutBytes: UInt64 = 0
    var swapinBytes: UInt64 = 0

    static let gib: UInt64 = 1 << 30
    static let coldCacheAllowance = 2 * gib
    static let runtimeScratch = gib
    static let coldKernelFloorPercent: Int32 = 20
    static let residentWarningFloorPercent: Int32 = 15
    static let swapWarningFloorPercent: Int32 = 25

    static func foregroundReserve(for physicalBytes: UInt64) -> UInt64 {
        min(8 * Self.gib, max(2 * Self.gib, physicalBytes / 16))
    }

    var reserve: UInt64 { Self.foregroundReserve(for: physicalBytes) }

    var isNormalPressure: Bool {
        pressure == Int32(DispatchSource.MemoryPressureEvent.normal.rawValue)
    }

    var isWarningPressure: Bool {
        pressure == Int32(DispatchSource.MemoryPressureEvent.warning.rawValue)
    }

    var isCriticalOrUnknownPressure: Bool {
        !isNormalPressure && !isWarningPressure
    }

    static func kernelHeadroomBytes(memorystatusLevel: Int32?, physicalBytes: UInt64) -> UInt64 {
        guard let level = memorystatusLevel, level > coldKernelFloorPercent else { return 0 }
        let clamped = UInt64(min(level, 100))
        let kernelAvailable = (physicalBytes / 100) * clamped
        let reserveBytes = foregroundReserve(for: physicalBytes)
        let kernelFloor = max(reserveBytes, (physicalBytes / 100) * UInt64(coldKernelFloorPercent))
        let extraFloor = kernelFloor > reserveBytes ? kernelFloor - reserveBytes : 0
        return kernelAvailable > extraFloor ? kernelAvailable - extraFloor : 0
    }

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
        let (swapoutBytes, swapOutOverflow) = vm.swapouts.multipliedReportingOverflow(by: pageSize)
        let (swapinBytes, swapInOverflow) = vm.swapins.multipliedReportingOverflow(by: pageSize)
        return Self(
            pressure: level,
            headroom: headroom,
            physicalBytes: physicalBytes,
            memorystatusLevel: statusLevel,
            swapoutBytes: swapOutOverflow ? .max : swapoutBytes,
            swapinBytes: swapInOverflow ? .max : swapinBytes
        )
    }

    struct SwapWindow {
        private var samples: [(time: ContinuousClock.Instant, swapouts: UInt64, swapins: UInt64)] = []

        static func swapoutLimit(for physicalBytes: UInt64) -> UInt64 {
            min(1 << 30, max(256 << 20, physicalBytes / 128))
        }

        static func swapinLimit(for physicalBytes: UInt64) -> UInt64 {
            swapoutLimit(for: physicalBytes) / 4
        }

        mutating func clear() { samples.removeAll(keepingCapacity: true) }

        mutating func denialReason(for state: MacInferenceMemory, at time: ContinuousClock.Instant) -> String? {
            let swapouts = state.swapoutBytes
            let swapins = state.swapinBytes
            if let last = samples.last, swapouts < last.swapouts || swapins < last.swapins || time < last.time {
                clear()
            }
            samples.removeAll { $0.time.duration(to: time) > .seconds(10) }
            if let first = samples.first {
                let outDelta = swapouts - first.swapouts
                let inDelta = swapins - first.swapins
                let outLimit = Self.swapoutLimit(for: state.physicalBytes)
                let inLimit = Self.swapinLimit(for: state.physicalBytes)
                if outDelta >= outLimit && inDelta >= inLimit {
                    return "system swap thrashing while running"
                }
                let lowKernelFree = state.memorystatusLevel.map { $0 <= MacInferenceMemory.swapWarningFloorPercent }
                    ?? (state.headroom < state.reserve)
                if outDelta >= outLimit && !state.isNormalPressure && lowKernelFree {
                    return "system swap spike under memory pressure"
                }
            }
            if samples.last.map({ $0.time.duration(to: time) >= .milliseconds(250) }) ?? true {
                samples.append((time, swapouts, swapins))
            }
            return nil
        }
    }

    func requiredColdHeadroom(weightBytes: UInt64) -> UInt64? {
        guard weightBytes > 0 else { return nil }
        let base = reserve + Self.coldCacheAllowance + Self.runtimeScratch
        let (total, overflow) = base.addingReportingOverflow(weightBytes)
        return overflow ? nil : total
    }

    func denialReason(weightBytes: UInt64, resident: Bool) -> String? {
        if isCriticalOrUnknownPressure {
            return "macOS memory pressure is critical"
        }
        if resident {
            if isWarningPressure {
                if let level = memorystatusLevel {
                    if level <= Self.residentWarningFloorPercent {
                        return "macOS memory pressure warning (\(level)% free)"
                    }
                } else if headroom < reserve {
                    return "macOS memory pressure warning (\(Self.formatGiB(headroom)) available)"
                }
            }
            return nil
        }
        guard weightBytes > 0 else { return "model files could not be sized" }
        guard let required = requiredColdHeadroom(weightBytes: weightBytes) else {
            return "insufficient headroom"
        }
        if isWarningPressure, let level = memorystatusLevel, level <= Self.coldKernelFloorPercent {
            return "macOS memory pressure warning (\(level)% free)"
        }
        guard headroom >= required else {
            let detail = "\(Self.formatGiB(headroom)) available, \(Self.formatGiB(required)) needed"
            return isWarningPressure ? "macOS memory pressure warning (\(detail))" : detail
        }
        return nil
    }

    func admits(weightBytes: UInt64, resident: Bool) -> Bool {
        denialReason(weightBytes: weightBytes, resident: resident) == nil
    }

    var diagnosticSummary: String {
        let level = memorystatusLevel.map { "\($0)%" } ?? "nil"
        return "pressure=\(pressure) level=\(level) headroom=\(Self.formatGiB(headroom)) phys=\(Self.formatGiB(physicalBytes)) swapOut=\(swapoutBytes >> 20)MiB swapIn=\(swapinBytes >> 20)MiB"
    }

    static func formatGiB(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / Double(gib))
    }
}
#endif
