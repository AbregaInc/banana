import Foundation

struct AlertClear: Codable, Equatable, Sendable {
    enum Target: Codable, Equatable, Hashable, Sendable {
        case event(id: String)
        case mail(account: String, thread: String?, message: String?)
    }

    var target: Target
    var at: Date
}

final class AlertClearOutbox: @unchecked Sendable {
    enum Answer: Equatable, Sendable {
        case done
        case later
        case refused(Int)
    }

    typealias Journal = @Sendable (String) -> Void
    typealias Send = @Sendable (AlertClear.Target) async -> Answer

    static let mostWaiting = 100
    static let longest: TimeInterval = 7 * 86_400

    let file: URL
    private let journal: Journal
    private let lock = NSLock()

    init(file: URL, journal: @escaping Journal = { _ in }) {
        self.file = file
        self.journal = journal
    }

    func waiting() -> [AlertClear] {
        lock.withLock { read() }
    }

    @discardableResult
    func add(_ target: AlertClear.Target, at now: Date = Date()) -> Bool {
        lock.withLock {
            var all = read().filter { $0.target != target }
            all.append(AlertClear(target: target, at: now))
            if all.count > Self.mostWaiting {
                let dropped = all.count - Self.mostWaiting
                journal("dropped \(dropped) oldest: more than \(Self.mostWaiting) waiting")
                all.removeFirst(dropped)
            }
            guard write(all) else {
                journal("lost \(Self.name(target)): the queue could not be written")
                return false
            }
            journal("saved \(Self.name(target)), \(all.count) waiting")
            return true
        }
    }

    func flush(now: Date = Date(), send: Send) async -> Bool {
        for clear in waiting() {
            if now.timeIntervalSince(clear.at) > Self.longest {
                remove(clear)
                journal("dropped \(Self.name(clear.target)): unsent for over a week")
                continue
            }
            switch await send(clear.target) {
            case .done:
                remove(clear)
                journal("sent \(Self.name(clear.target))")
            case .refused(let status):
                remove(clear)
                journal("dropped \(Self.name(clear.target)): the service answered \(status)")
            case .later:
                journal("failed \(Self.name(clear.target)), keeping \(waiting().count)")
                return false
            }
        }
        return true
    }

    private func remove(_ clear: AlertClear) {
        lock.withLock {
            var all = read()
            if let index = all.firstIndex(of: clear) { all.remove(at: index) }
            _ = write(all)
        }
    }

    private func read() -> [AlertClear] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        guard let all = try? JSONDecoder().decode([AlertClear].self, from: data) else {
            journal("the queue (\(data.count) B) could not be read and will be replaced")
            return []
        }
        return all
    }

    private func write(_ all: [AlertClear]) -> Bool {
        let manager = FileManager.default
        if all.isEmpty {
            try? manager.removeItem(at: file)
            return !manager.fileExists(atPath: file.path(percentEncoded: false))
        }
        do {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(all).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func name(_ target: AlertClear.Target) -> String {
        switch target {
        case .event: "event alert"
        case .mail(_, let thread, let message): message != nil ? "mail alert (message)" : thread != nil ? "mail alert (thread)" : "mail alert"
        }
    }

    static func answer(status: Int?) -> Answer {
        guard let status else { return .later }
        switch status {
        case 200..<300: return .done
        case 401, 403, 408, 409, 425, 429, 500...: return .later
        default: return .refused(status)
        }
    }
}
