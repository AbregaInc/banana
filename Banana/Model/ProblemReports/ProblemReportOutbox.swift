import Foundation

actor ProblemReportOutbox {
    typealias Transport = @Sendable (URLRequest) async -> Int?

    static let mostWaiting = 30
    static let mostBytes = 40 * 1024 * 1024

    nonisolated static func isAutomatedTestProcess(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil {
            return true
        }
        let testFlags: Set<String> = ["--ui-audit", "--ui-preview", "--no-problem-reports"]
        return arguments.contains { testFlags.contains($0) }
    }

    let folder: URL
    private let allowanceURL: URL
    private var allowance: ProblemReportAllowance
    private var sending = false
    private var retryAfter: Date = .distantPast
    private var failures = 0

    init(folder: URL) {
        self.folder = folder
        allowanceURL = folder.appendingPathComponent("allowance.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        allowance = (try? Data(contentsOf: allowanceURL)).flatMap { try? JSONDecoder().decode(ProblemReportAllowance.self, from: $0) } ?? ProblemReportAllowance()
    }

    func allow(_ key: String, now: Date = Date(), limit: Int = ProblemReportAllowance.perDay) -> Bool {
        let allowed = allowance.take(key, now: now, limit: limit)
        if allowed, let data = try? JSONEncoder().encode(allowance) { try? data.write(to: allowanceURL, options: .atomic) }
        return allowed
    }

    private struct Waiting: Codable {
        var report: ProblemReport
        var device: ProblemReport.Device
        var privacyVersion: Int?
    }

    private func file(_ id: String) -> URL { folder.appendingPathComponent("report-\(id).json") }

    private func files() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
        return names.filter { $0.lastPathComponent.hasPrefix("report-") && $0.pathExtension == "json" }
            .sorted { (created($0), $0.lastPathComponent) < (created($1), $1.lastPathComponent) }
    }

    private func created(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    private func load(_ url: URL) -> Waiting? {
        guard var waiting = (try? Data(contentsOf: url)).flatMap({ try? JSONDecoder().decode(Waiting.self, from: $0) }) else { return nil }
        if waiting.privacyVersion == nil {
            waiting.report.attachments.removeAll { $0.name == .log || $0.name == .ai }
        }
        return waiting
    }

    func waiting() -> [String] {
        files().compactMap { load($0)?.report.id }
    }

    func add(_ report: ProblemReport, device: ProblemReport.Device) {
        guard let data = try? JSONEncoder().encode(Waiting(report: report, device: device, privacyVersion: 2)) else { return }
        try? data.write(to: file(report.id), options: .atomic)
        trim()
        retryAfter = .distantPast
    }

    private func trim() {
        var all = files().compactMap { url -> (URL, ProblemReport.Kind, Int)? in
            guard let waiting = load(url) else { try? FileManager.default.removeItem(at: url); return nil }
            return (url, waiting.report.kind, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        func over() -> Bool { all.count > Self.mostWaiting || all.reduce(0) { $0 + $1.2 } > Self.mostBytes }
        while over(), !all.isEmpty {
            let index = all.firstIndex { $0.1 != .problem } ?? 0
            try? FileManager.default.removeItem(at: all[index].0)
            all.remove(at: index)
        }
    }

    func discard(automaticOnly: Bool) {
        for url in files() {
            if automaticOnly, load(url)?.report.kind == .problem { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    @discardableResult
    func send(host: String, transport: @escaping Transport, now: Date = Date(), automatic: Bool) -> Task<Int, Never>? {
        guard !sending, now >= retryAfter else { return nil }
        sending = true
        return Task { await drain(host: host, transport: transport, now: now, automatic: automatic) }
    }

    private func nextEntry(automatic: Bool) -> (url: URL, waiting: Waiting)? {
        var firstAutomatic: (url: URL, waiting: Waiting)?
        for url in files() {
            guard let waiting = load(url) else { try? FileManager.default.removeItem(at: url); continue }
            if waiting.report.kind == .problem { return (url, waiting) }
            if automatic, firstAutomatic == nil { firstAutomatic = (url, waiting) }
        }
        return firstAutomatic
    }

    private func drain(host: String, transport: Transport, now: Date, automatic: Bool) async -> Int {
        defer { sending = false }
        var sent = 0
        var automaticBlocked = false
        while let next = nextEntry(automatic: automatic && !automaticBlocked) {
            guard let body = next.waiting.report.body(device: next.waiting.device) else {
                try? FileManager.default.removeItem(at: next.url)
                continue
            }
            let status = await transport(Self.request(body: body, host: host))
            switch status {
            case 204?, 200?, 400?, 413?:
                try? FileManager.default.removeItem(at: next.url)
                sent += 1
                failures = 0
            case 429? where next.waiting.report.kind != .problem:
                automaticBlocked = true
                failures += 1
                retryAfter = now.addingTimeInterval(min(3600, 60 * pow(2, Double(failures - 1))))
            default:
                failures += 1
                retryAfter = now.addingTimeInterval(min(3600, 60 * pow(2, Double(failures - 1))))
                return sent
            }
        }
        return sent
    }

    static func request(body: Data, host: String) -> URLRequest {
        var request = BananaService.request(.problemReport(body), host: host, session: nil)
        request.timeoutInterval = 60
        return request
    }
}
