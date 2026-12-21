import Foundation

struct DiagnosticReport: Codable, Equatable, Sendable {
    var kind: String
    var signature: String?
    var payload: Data
}

final class DiagnosticOutbox: @unchecked Sendable {
    typealias Journal = @Sendable (String) -> Void
    typealias Post = @Sendable (Data) async -> Int?
    typealias Body = @Sendable ([DiagnosticReport]) -> Data?

    static let mostWaiting = 50
    static let mostPayload = 60_000
    static let serviceBody = 262_144
    static let mostBody = serviceBody - 16_384
    static let mostPerBatch = 10
    static let trimmedKey = "bananaTrimmedFromBytes"

    let file: URL
    private let journal: Journal
    private let lock = NSLock()

    init(file: URL, journal: @escaping Journal = { _ in }) {
        self.file = file
        self.journal = journal
    }

    func waiting() -> [DiagnosticReport] {
        lock.withLock { read() }
    }

    @discardableResult
    func add(_ incoming: [DiagnosticReport]) -> Bool {
        guard !incoming.isEmpty else { return true }
        let fitted = incoming.compactMap { report -> DiagnosticReport? in
            let result = Self.fit(report)
            switch result {
            case .kept(let kept): return kept
            case .trimmed(let trimmed, let from, let to):
                journal("trimmed \(report.kind) from \(from) B to \(to) B to fit the service")
                return trimmed
            case .unreadable:
                journal("dropped \(report.kind) (\(report.payload.count) B): its payload is not a JSON object")
                return nil
            }
        }
        guard !fitted.isEmpty else { return true }
        return lock.withLock {
            var all = read() + fitted
            if all.count > Self.mostWaiting {
                let dropped = Array(all.prefix(all.count - Self.mostWaiting))
                journal("dropped \(dropped.count) oldest (\(Self.kinds(dropped))): more than \(Self.mostWaiting) waiting")
                all.removeFirst(dropped.count)
            }
            guard write(all) else {
                journal("lost \(fitted.count) (\(Self.kinds(fitted))): the outbox could not be written")
                return false
            }
            journal("saved \(fitted.count) (\(Self.kinds(fitted))), \(all.count) waiting")
            return true
        }
    }

    func clear(reason: String) {
        lock.withLock {
            let all = read()
            guard !all.isEmpty else { return }
            _ = write([])
            journal("dropped \(all.count) (\(Self.kinds(all))): \(reason)")
        }
    }

    func drain(post: Post, body: Body) async -> Bool {
        while true {
            let pending = waiting()
            guard !pending.isEmpty else { return true }
            switch nextBatch(pending, body: body) {
            case .batch(let reports, let data):
                guard await deliver(reports, data: data, post: post, body: body) else { return false }
            case .changed:
                continue
            case .stuck:
                return false
            }
        }
    }

    private enum Next {
        case batch([DiagnosticReport], Data)
        case changed
        case stuck
    }

    private func nextBatch(_ pending: [DiagnosticReport], body: Body) -> Next {
        var batch: [DiagnosticReport] = []
        var data: Data?
        for report in pending.prefix(Self.mostPerBatch) {
            guard (try? JSONSerialization.jsonObject(with: report.payload)) is [String: Any],
                  let candidate = body(batch + [report]), candidate.count <= Self.mostBody else { break }
            batch.append(report)
            data = candidate
        }
        if let data, !batch.isEmpty { return .batch(batch, data) }
        let first = pending[0]
        guard let alone = body([first]) else {
            journal("dropped \(first.kind) (\(first.payload.count) B): its payload is not a JSON object")
            return remove([first]) ? .changed : .stuck
        }
        if let smaller = Self.smaller(first, than: alone.count) {
            journal("trimmed \(first.kind) to \(smaller.payload.count) B: alone it was over the service's body limit")
            return replace(first, with: smaller) ? .changed : .stuck
        }
        journal("dropped \(first.kind) (\(first.payload.count) B): it cannot be made to fit the service")
        return remove([first]) ? .changed : .stuck
    }

    private func deliver(_ batch: [DiagnosticReport], data: Data?, post: Post, body: Body) async -> Bool {
        guard let data = data ?? body(batch) else {
            _ = remove(batch)
            journal("dropped \(batch.count) (\(Self.kinds(batch))): no payload is a JSON object")
            return true
        }
        let status = await post(data)
        switch status {
        case let code? where (200..<300).contains(code):
            guard remove(batch) else { return false }
            journal("sent \(batch.count) (\(Self.kinds(batch))) in \(data.count) B, \(waiting().count) waiting")
            return true
        case let code? where code == 400 || code == 413:
            if batch.count > 1 {
                journal("the service answered \(code) to \(batch.count) in \(data.count) B: sending them in halves")
                let half = batch.count / 2
                guard await deliver(Array(batch[..<half]), data: nil, post: post, body: body) else { return false }
                return await deliver(Array(batch[half...]), data: nil, post: post, body: body)
            }
            let report = batch[0]
            if code == 413, let smaller = Self.smaller(report, than: data.count), replace(report, with: smaller) {
                journal("the service answered 413 to \(report.kind) in \(data.count) B: trimmed to \(smaller.payload.count) B")
                return await deliver([smaller], data: nil, post: post, body: body)
            }
            _ = remove(batch)
            journal("dropped \(report.kind) (\(data.count) B): the service answered \(code)")
            return true
        default:
            journal("failed (\(status.map { "answered \($0)" } ?? "no answer")), keeping \(waiting().count)")
            return false
        }
    }

    @discardableResult
    func remove(_ sent: [DiagnosticReport]) -> Bool {
        lock.withLock {
            var left = read()
            for report in sent { if let index = left.firstIndex(of: report) { left.remove(at: index) } }
            return write(left)
        }
    }

    private func replace(_ old: DiagnosticReport, with new: DiagnosticReport) -> Bool {
        lock.withLock {
            var all = read()
            guard let index = all.firstIndex(of: old) else { return false }
            all[index] = new
            return write(all)
        }
    }

    private func read() -> [DiagnosticReport] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        guard let reports = try? JSONDecoder().decode([DiagnosticReport].self, from: data) else {
            journal("the outbox (\(data.count) B) could not be read and will be replaced")
            return []
        }
        return reports
    }

    private func write(_ reports: [DiagnosticReport]) -> Bool {
        let manager = FileManager.default
        if reports.isEmpty {
            try? manager.removeItem(at: file)
            return !manager.fileExists(atPath: file.path(percentEncoded: false))
        }
        do {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(reports).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func kinds(_ reports: some Collection<DiagnosticReport>) -> String {
        var counts: [String: Int] = [:]
        for report in reports { counts[report.kind, default: 0] += 1 }
        return counts.keys.sorted().map { counts[$0] == 1 ? $0 : "\(counts[$0]!) \($0)" }.joined(separator: ", ")
    }

    static func body(_ reports: [DiagnosticReport], platform: String, channel: String, version: String, os: String) -> Data? {
        let items: [[String: Any]] = reports.compactMap { report in
            guard let payload = try? JSONSerialization.jsonObject(with: report.payload) as? [String: Any] else { return nil }
            var item: [String: Any] = ["kind": report.kind, "payload": payload]
            if let signature = report.signature { item["signature"] = signature }
            return item
        }
        guard !items.isEmpty else { return nil }
        let batch: [String: Any] = ["platform": platform, "channel": channel, "version": version, "os": os, "reports": items]
        return try? JSONSerialization.data(withJSONObject: batch, options: [.sortedKeys])
    }

    enum Fit: Equatable {
        case kept(DiagnosticReport)
        case trimmed(DiagnosticReport, from: Int, to: Int)
        case unreadable
    }

    static func fit(_ report: DiagnosticReport, limit: Int = mostPayload) -> Fit {
        guard let object = try? JSONSerialization.jsonObject(with: report.payload) as? [String: Any],
              let bytes = Self.size(object) else { return .unreadable }
        guard bytes > limit else { return .kept(report) }
        let original = (object[trimmedKey] as? Int) ?? bytes
        guard let kept = Self.trimmed(object, limit: limit, original: original),
              let data = try? JSONSerialization.data(withJSONObject: kept) else { return .unreadable }
        var out = report
        out.payload = data
        return .trimmed(out, from: bytes, to: data.count)
    }

    private static func smaller(_ report: DiagnosticReport, than bytes: Int) -> DiagnosticReport? {
        guard case .trimmed(let trimmed, _, let to) = fit(report, limit: max(1, min(mostPayload, bytes) / 2)),
              to < report.payload.count else { return nil }
        return trimmed
    }

    static func size(_ object: [String: Any]) -> Int? {
        (try? JSONSerialization.data(withJSONObject: object))?.count
    }

    private static func fits(_ object: [String: Any], _ limit: Int) -> Bool {
        (size(object) ?? .max) <= limit
    }

    static func trimmed(_ object: [String: Any], limit: Int, original: Int) -> [String: Any]? {
        var out = object
        out[trimmedKey] = original
        if fits(out, limit) { return out }
        if var tree = object["callStackTree"] as? [String: Any], let stacks = tree["callStacks"] as? [[String: Any]], !stacks.isEmpty {
            let ordered = stacks.enumerated()
                .sorted { (attributed($0.element) ? 0 : 1, $0.offset) < (attributed($1.element) ? 0 : 1, $1.offset) }
                .map(\.element)
            var count = ordered.count
            while count > 1 {
                count = max(1, count / 2)
                tree["callStacks"] = Array(ordered.prefix(count))
                out["callStackTree"] = tree
                if fits(out, limit) { return out }
            }
            for (depth, breadth) in [(64, 8), (32, 4), (16, 2), (12, 1), (8, 1), (4, 1), (2, 1), (1, 1)] {
                tree["callStacks"] = [head(ordered[0], depth: depth, breadth: breadth)]
                out["callStackTree"] = tree
                if fits(out, limit) { return out }
            }
        }
        let keep: Set<String> = ["diagnosticMetaData", trimmedKey]
        while !fits(out, limit) {
            let sizes = out.filter { !keep.contains($0.key) }.map { ($0.key, size([$0.key: $0.value]) ?? .max) }
            guard let largest = sizes.max(by: { $0.1 == $1.1 ? $0.0 > $1.0 : $0.1 < $1.1 }) else { break }
            out[largest.0] = nil
        }
        if fits(out, limit) { return out }
        let minimal: [String: Any] = [trimmedKey: original]
        return fits(minimal, limit) ? minimal : nil
    }

    private static func attributed(_ stack: [String: Any]) -> Bool {
        stack["threadAttributed"] as? Bool ?? false
    }

    static func head(_ node: Any, depth: Int, breadth: Int) -> Any {
        guard var dictionary = node as? [String: Any] else { return node }
        if let roots = dictionary["callStackRootFrames"] as? [Any] {
            dictionary["callStackRootFrames"] = roots.prefix(breadth).map { head($0, depth: depth, breadth: breadth) }
        }
        if let subFrames = dictionary["subFrames"] as? [Any] {
            dictionary["subFrames"] = depth > 1
                ? subFrames.prefix(breadth).map { head($0, depth: depth - 1, breadth: breadth) }
                : nil
        }
        return dictionary
    }
}
