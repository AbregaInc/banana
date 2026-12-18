import Foundation

enum PowerTrace {
    struct Token {
        fileprivate let id: UUID
        fileprivate let name: String
        fileprivate let started: Date
    }

    struct Work: Equatable {
        let name: String
        let count: Int
    }

    nonisolated(unsafe) private static var active: [UUID: (name: String, started: Date)] = [:]
    nonisolated(unsafe) private static var completed: [String: (count: Int, seconds: Double)] = [:]
    nonisolated(unsafe) private static var finishedInWindow: [String: Int] = [:]
    private static let lock = NSLock()

    static func begin(_ name: String) -> Token {
        let token = Token(id: UUID(), name: name, started: Date())
        lock.lock()
        active[token.id] = (name, token.started)
        lock.unlock()
        return token
    }

    static func end(_ token: Token) {
        let elapsed = max(0, Date().timeIntervalSince(token.started))
        lock.lock()
        active[token.id] = nil
        var total = completed[token.name] ?? (0, 0)
        total.count += 1
        total.seconds += elapsed
        completed[token.name] = total
        finishedInWindow[token.name, default: 0] += 1
        lock.unlock()
    }

    static func drainWindow() -> [Work] {
        lock.lock()
        var counts = finishedInWindow
        for span in active.values { counts[span.name, default: 0] += 1 }
        finishedInWindow.removeAll(keepingCapacity: true)
        lock.unlock()
        return counts.map { Work(name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    static func drainSummary() -> String {
        lock.lock()
        let now = Date()
        let activeSnapshot = Dictionary(grouping: active.values, by: \.name)
            .map { name, values in
                let longest = values.map { now.timeIntervalSince($0.started) }.max() ?? 0
                return "\(name)×\(values.count)@\(Int(longest))s"
            }
            .sorted()
        let completedSnapshot = completed
            .map { name, value in "\(name)×\(value.count)/\(Int(value.seconds * 1000))ms" }
            .sorted()
        completed.removeAll(keepingCapacity: true)
        lock.unlock()
        let running = activeSnapshot.isEmpty ? "none" : activeSnapshot.joined(separator: ",")
        let done = completedSnapshot.isEmpty ? "none" : completedSnapshot.joined(separator: ",")
        return "active=[\(running)] done=[\(done)]"
    }
}

struct HighCPUReport {
    let windowSeconds: Double
    let mainPercent: Double?
    let work: [PowerTrace.Work]
    let counters: [(view: String, count: Int)]
    let stormRate: Double
    var busiest: String? = nil

    static func percent(from earlier: TimeInterval?, to later: TimeInterval?, over seconds: Double) -> Double? {
        guard let earlier, let later, seconds > 0 else { return nil }
        return max(0, later - earlier) / seconds * 100
    }

    static func busiestText(name: String, percent: Double, signature: String?) -> String {
        let who = name.isEmpty ? "unnamed" : name
        return "\(who) \(Int(percent))%" + (signature.map { " in \($0)" } ?? "")
    }

    var workText: String {
        work.map { "\($0.name)×\($0.count)" }.joined(separator: ", ")
    }

    var stormText: String {
        let window = max(windowSeconds, 0.001)
        return counters
            .filter { Double($0.count) / window >= stormRate }
            .map { "\($0.view)×\($0.count)" }
            .joined(separator: " ")
    }

    var detail: String {
        var line = "over \(Int(windowSeconds))s"
        if let mainPercent { line += ", main \(Int(mainPercent))%" }
        line += " — work: " + (work.isEmpty ? "none recorded" : workText)
        let storm = stormText
        if !storm.isEmpty { line += " — redraws: " + storm }
        if let busiest { line += " — busiest thread: " + busiest }
        return line
    }
}

enum PowerSampling {
    static func interval(perfTrace: Bool, visible: Bool, playing: Bool, suspendable: Bool) -> TimeInterval {
        if perfTrace { return 5 }
        guard suspendable else { return 20 }
        if visible { return 15 }
        return playing ? 30 : 5
    }

    static func tolerance(for interval: TimeInterval) -> TimeInterval {
        min(5, interval * 0.2)
    }
}

struct PowerWindow: Equatable {
    private(set) var cpuSeconds = 0.0
    private(set) var wallSeconds = 0.0
    private(set) var maxPercent = 0.0

    var averagePercent: Double { wallSeconds > 0 ? cpuSeconds / wallSeconds * 100 : 0 }

    mutating func add(cpuSeconds used: Double, over elapsed: Double) {
        guard elapsed > 0 else { return }
        cpuSeconds += max(0, used)
        wallSeconds += elapsed
        maxPercent = max(maxPercent, max(0, used) / elapsed * 100)
    }
}
