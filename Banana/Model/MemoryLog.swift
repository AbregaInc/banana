import Foundation
#if os(iOS)
import os
#endif

enum MemoryLog {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1024 / 1024
    }

    static func availableMB() -> Double? {
        #if os(iOS)
        let bytes = os_proc_available_memory()
        return bytes > 0 ? Double(bytes) / 1_048_576 : nil
        #else
        return nil
        #endif
    }

    #if DEBUG
    private static var timer: Timer?
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    static var extraInfo: (() -> String)?

    static func startPeriodicLogging(interval: TimeInterval = 20) {
        timer?.invalidate()
        let log: () -> Void = {
            let extra = extraInfo?() ?? ""
            print(String(format: "[mem] %@  %.1f MB  %@", clock.string(from: Date()), footprintMB(), extra))
        }
        log()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in log() }
    }
    #endif
}
