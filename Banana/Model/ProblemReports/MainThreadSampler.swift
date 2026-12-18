import Foundation
import Darwin
import MachO

enum MainThreadSampler {
    nonisolated(unsafe) private static var mainThread: thread_act_t = 0

    static func remember() {
        guard pthread_main_np() != 0, mainThread == 0 else { return }
        mainThread = mach_thread_self()
    }

    static func cpuSeconds() -> TimeInterval? {
        let thread = mainThread
        guard thread != 0 else { return nil }
        return cpuSeconds(of: thread)
    }

    private static func cpuSeconds(of thread: thread_act_t) -> TimeInterval? {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return TimeInterval(info.user_time.seconds) + TimeInterval(info.user_time.microseconds) / 1_000_000
            + TimeInterval(info.system_time.seconds) + TimeInterval(info.system_time.microseconds) / 1_000_000
    }

    static func addresses(most: Int = 64) -> [UInt] {
        let thread = mainThread
        guard thread != 0, pthread_main_np() == 0 else { return [] }
        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: most)
        defer { buffer.deallocate() }
        guard thread_suspend(thread) == KERN_SUCCESS else { return [] }
        let count = walk(thread, into: buffer, most: most)
        thread_resume(thread)
        return Array(UnsafeBufferPointer(start: buffer, count: count))
    }

    static func sample(most: Int = 64) -> String? {
        symbolicated(addresses(most: most))
    }

    static func currentThreadID() -> UInt64 {
        var id: UInt64 = 0
        pthread_threadid_np(nil, &id)
        return id
    }

    static func threadTimes() -> [ThreadCPU] {
        eachThread { port in
            guard let id = threadID(port), let seconds = cpuSeconds(of: port) else { return nil }
            return ThreadCPU(id: id, name: name(of: port), seconds: seconds)
        }
    }

    static func busiest(since earlier: [UInt64: TimeInterval], now: [ThreadCPU]) -> (thread: ThreadCPU, used: TimeInterval)? {
        now.map { ($0, max(0, $0.seconds - (earlier[$0.id] ?? 0))) }
            .filter { $0.1 > 0 }
            .max { $0.1 < $1.1 }
            .map { (thread: $0.0, used: $0.1) }
    }

    static func sample(threadID wanted: UInt64, most: Int = 64) -> String? {
        let me = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, me) }
        let buffer = UnsafeMutablePointer<UInt>.allocate(capacity: most)
        defer { buffer.deallocate() }
        let counts = eachThread { port -> Int? in
            guard port != me, threadID(port) == wanted, thread_suspend(port) == KERN_SUCCESS else { return nil }
            let count = walk(port, into: buffer, most: most)
            thread_resume(port)
            return count
        }
        guard let count = counts.first else { return nil }
        return symbolicated(Array(UnsafeBufferPointer(start: buffer, count: count)))
    }

    private static func eachThread<T>(_ body: (thread_act_t) -> T?) -> [T] {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return [] }
        defer {
            for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[index]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)),
                          vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))
        }
        return (0..<Int(count)).compactMap { body(list[$0]) }
    }

    private static func threadID(_ thread: thread_act_t) -> UInt64? {
        var info = thread_identifier_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.thread_id : nil
    }

    private static func name(of thread: thread_act_t) -> String {
        var info = thread_extended_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_extended_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "" }
        return withUnsafeBytes(of: info.pth_name) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func symbolicated(_ frames: [UInt]) -> String? {
        guard !frames.isEmpty else { return nil }
        var lines: [String] = []
        var images: [String: String] = [:]
        for (index, address) in frames.enumerated() {
            var info = Dl_info()
            guard dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0, let base = info.dli_fbase else {
                lines.append("\(index)\t???\t0x\(String(address, radix: 16))")
                continue
            }
            let path = info.dli_fname.map { String(cString: $0) } ?? "?"
            let name = (path as NSString).lastPathComponent
            let offset = address &- UInt(bitPattern: base)
            let symbol = info.dli_sname.map { String(cString: $0) }.map { " " + $0 } ?? ""
            lines.append("\(index)\t\(name)\t0x\(String(address, radix: 16)) + 0x\(String(offset, radix: 16))\(symbol)")
            if images[name] == nil { images[name] = "\(name)\t\(uuid(of: base) ?? "?")\t0x\(String(UInt(bitPattern: base), radix: 16))" }
        }
        return (lines + ["", "Binary images:"] + images.values.sorted()).joined(separator: "\n")
    }

    static func signature(of sample: String) -> String? {
        let system = ["libsystem", "libdispatch", "libobjc", "libswift", "CoreFoundation", "UIKitCore", "AppKit",
                      "SwiftUI", "SwiftUICore", "Foundation", "QuartzCore", "GraphicsServices", "dyld", "???"]
        for line in sample.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count >= 3 else { continue }
            let image = String(parts[1])
            if system.contains(where: image.hasPrefix) { continue }
            return "\(image) \(parts[2].split(separator: "+").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "")"
        }
        return nil
    }

    private static func walk(_ thread: thread_act_t, into buffer: UnsafeMutablePointer<UInt>, most: Int) -> Int {
        var pc: UInt = 0, fp: UInt = 0, lr: UInt = 0
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(thread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        pc = UInt(state.__pc); fp = UInt(state.__fp); lr = UInt(state.__lr)
        #elseif arch(x86_64)
        var state = x86_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(thread, thread_state_flavor_t(x86_THREAD_STATE64), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        pc = UInt(state.__rip); fp = UInt(state.__rbp)
        #else
        return 0
        #endif
        let mask: UInt = 0x0000_000F_FFFF_FFFF
        var n = 0
        buffer[n] = pc & mask; n += 1
        if lr != 0, n < most { buffer[n] = lr & mask; n += 1 }
        var frame = (previous: UInt(0), returnAddress: UInt(0))
        while fp != 0, n < most {
            var read: vm_size_t = 0
            let size = vm_size_t(MemoryLayout.size(ofValue: frame))
            let ok = withUnsafeMutablePointer(to: &frame) {
                vm_read_overwrite(mach_task_self_, vm_address_t(fp), size, vm_address_t(UInt(bitPattern: $0)), &read)
            }
            guard ok == KERN_SUCCESS, read == size, frame.returnAddress != 0 else { break }
            buffer[n] = frame.returnAddress & mask; n += 1
            guard frame.previous > fp else { break }
            fp = frame.previous
        }
        return n
    }

    private static func uuid(of base: UnsafeMutableRawPointer) -> String? {
        let header = base.assumingMemoryBound(to: mach_header_64.self)
        guard header.pointee.magic == UInt32(MH_MAGIC_64) else { return nil }
        var command = UnsafeRawPointer(base).advanced(by: MemoryLayout<mach_header_64>.size)
        for _ in 0..<header.pointee.ncmds {
            let load = command.assumingMemoryBound(to: load_command.self).pointee
            if load.cmd == UInt32(LC_UUID) {
                let uuid = command.assumingMemoryBound(to: uuid_command.self).pointee.uuid
                return UUID(uuid: uuid).uuidString
            }
            command = command.advanced(by: Int(load.cmdsize))
        }
        return nil
    }
}

struct ThreadCPU: Equatable {
    let id: UInt64
    let name: String
    let seconds: TimeInterval
}
