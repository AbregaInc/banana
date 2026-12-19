import Foundation
import os

actor ProblemReportOutbox {
    typealias Transport = @Sendable (URLRequest) async -> Int?
    typealias Journal = @Sendable (_ event: String, _ detail: String) -> Void

    enum Delivery: Equatable, Sendable { case sent, queued, refused }

    static let mostWaiting = 30
    static let mostBytes = 40 * 1024 * 1024
    static let longestPersonsWait: TimeInterval = 60
    static let partial = "partial"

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
    private let journal: Journal
    private let allowanceURL: URL
    private var allowance: ProblemReportAllowance
    private let finishing = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private var kinds: [String: ProblemReport.Kind] = [:]
    private var unreadable: Set<String> = []
    private var refused: Set<String> = []
    private var draining: Task<Int, Never>?
    private var retryAfter: Date = .distantPast
    private var personsRetryAfter: Date = .distantPast
    private var failures = 0

    init(folder: URL, journal: @escaping Journal = { _, _ in }) {
        self.folder = folder
        self.journal = journal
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

    private nonisolated func file(_ id: String) -> URL { folder.appendingPathComponent("report-\(id).json") }

    private nonisolated static func short(_ id: String) -> String { String(id.prefix(8)) }

    private nonisolated static func milliseconds(since began: UInt64) -> String {
        String(format: "%.1f", Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000)
    }

    private nonisolated static func names(_ attachments: [ProblemReport.Attachment]) -> String {
        attachments.isEmpty ? "none" : attachments.map(\.name.rawValue).joined(separator: ",")
    }

    private func files() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
        return names.filter { $0.lastPathComponent.hasPrefix("report-") && $0.pathExtension == "json" }
            .sorted { (created($0), $0.lastPathComponent) < (created($1), $1.lastPathComponent) }
    }

    private func created(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
    }

    private func load(_ url: URL) -> Waiting? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard var waiting = try? JSONDecoder().decode(Waiting.self, from: data) else {
            if unreadable.insert(url.lastPathComponent).inserted {
                journal("📝 report failed", "file=\(url.lastPathComponent) status=none retry=none reason=unreadable")
            }
            return nil
        }
        if waiting.privacyVersion == nil {
            waiting.report.attachments.removeAll { $0.name == .log || $0.name == .ai }
        }
        kinds[url.lastPathComponent] = waiting.report.kind
        return waiting
    }

    private func kind(_ url: URL) -> ProblemReport.Kind? {
        guard !unreadable.contains(url.lastPathComponent) else { return nil }
        return kinds[url.lastPathComponent] ?? load(url)?.report.kind
    }

    private func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        kinds[url.lastPathComponent] = nil
    }

    private nonisolated func write(_ waiting: Waiting) -> Bool {
        let began = DispatchTime.now().uptimeNanoseconds
        guard let data = try? JSONEncoder().encode(waiting),
              (try? data.write(to: file(waiting.report.id), options: .atomic)) != nil else {
            if waiting.report.kind == .problem {
                journal("📝 report failed", "id=\(Self.short(waiting.report.id)) status=none retry=none reason=unsaved")
            }
            return false
        }
        if waiting.report.kind == .problem {
            journal("📝 report saved", "id=\(Self.short(waiting.report.id)) ms=\(Self.milliseconds(since: began)) bytes=\(data.count) with=\(Self.names(waiting.report.attachments))")
        }
        return true
    }

    func waiting() -> [String] {
        files().compactMap { load($0)?.report.id }
    }

    func isEmpty() -> Bool {
        files().allSatisfy { unreadable.contains($0.lastPathComponent) || refused.contains(Self.id(of: $0)) }
    }

    private nonisolated static func id(of url: URL) -> String {
        String(url.deletingPathExtension().lastPathComponent.dropFirst("report-".count))
    }

    @discardableResult
    func add(_ report: ProblemReport, device: ProblemReport.Device) -> Bool {
        guard write(Waiting(report: report, device: device, privacyVersion: 2)) else { return false }
        kinds[file(report.id).lastPathComponent] = report.kind
        trim()
        retryAfter = .distantPast
        personsRetryAfter = .distantPast
        return true
    }

    nonisolated func submit(_ report: ProblemReport, device: ProblemReport.Device, preparing parts: ProblemReportPreparation,
                          waitingAtMost: Duration = .milliseconds(300), host: String?,
                          transport: @escaping Transport) -> Task<Delivery, Never>? {
        var bare = report
        bare.attachments = parts.readyLog.map { [$0] } ?? []
        bare.context[Self.partial] = .flag(true)
        finishing.withLock { _ = $0.insert(report.id) }
        guard write(Waiting(report: bare, device: device, privacyVersion: 2)) else {
            finishing.withLock { _ = $0.remove(report.id) }
            return nil
        }
        return Task.detached(priority: .userInitiated) {
            var full = report
            full.attachments += await parts.attachments(before: .now + waitingAtMost)
            return await self.deliver(full, device: device, host: host, transport: transport)
        }
    }

    func deliver(_ report: ProblemReport, device: ProblemReport.Device, host: String?,
                 transport: @escaping Transport, now: Date = Date()) async -> Delivery {
        defer { finishing.withLock { _ = $0.remove(report.id) } }
        let url = file(report.id)
        let waiting = Waiting(report: report, device: device, privacyVersion: 2)
        if write(waiting) {
            kinds[url.lastPathComponent] = report.kind
            trim()
        }
        guard let host else {
            journal("📝 report failed", "id=\(Self.short(report.id)) status=none retry=none reason=no service")
            return .queued
        }
        switch await upload(url, waiting, host: host, transport: transport, now: now) {
        case .sent: return .sent
        case .refused: return .refused
        case .failed, .rateLimited: return .queued
        }
    }

    private func trim() {
        var all = files().compactMap { url -> (URL, ProblemReport.Kind, Int)? in
            guard let kind = kind(url) else { return nil }
            return (url, kind, (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        func over() -> Bool { all.count > Self.mostWaiting || all.reduce(0) { $0 + $1.2 } > Self.mostBytes }
        while over(), let index = all.firstIndex(where: { $0.1 != .problem }) {
            journal("📝 report dropped", "file=\(all[index].0.lastPathComponent) kind=\(all[index].1.rawValue) reason=outbox full")
            remove(all[index].0)
            all.remove(at: index)
        }
    }

    func discard(automaticOnly: Bool) {
        for url in files() {
            if automaticOnly, kind(url) ?? .problem == .problem { continue }
            remove(url)
        }
    }

    @discardableResult
    func send(host: String, transport: @escaping Transport, now: Date = Date(), automatic: Bool,
              promptly: Bool = false) -> Task<Int, Never>? {
        if let draining { return draining }
        if promptly { personsRetryAfter = .distantPast }
        let persons = now >= personsRetryAfter
        let automatic = automatic && now >= retryAfter
        guard next(persons: persons, automatic: automatic) != nil else { return nil }
        let task = Task { await drain(host: host, transport: transport, now: now, persons: persons, automatic: automatic) }
        draining = task
        return task
    }

    private func next(persons: Bool, automatic: Bool) -> URL? {
        let held = finishing.withLock { $0 }
        var firstAutomatic: URL?
        for url in files() {
            let id = Self.id(of: url)
            guard !held.contains(id), !refused.contains(id), let kind = kind(url) else { continue }
            if kind == .problem {
                if persons { return url }
            } else if automatic, firstAutomatic == nil {
                firstAutomatic = url
            }
        }
        return firstAutomatic
    }

    private enum Outcome { case sent, refused, rateLimited, failed }

    private func drain(host: String, transport: Transport, now: Date, persons: Bool, automatic: Bool) async -> Int {
        defer { draining = nil }
        var sent = 0
        var automatic = automatic
        while let url = next(persons: persons, automatic: automatic) {
            guard let waiting = load(url) else { continue }
            switch await upload(url, waiting, host: host, transport: transport, now: now) {
            case .sent: sent += 1
            case .refused: continue
            case .rateLimited: automatic = false
            case .failed: return sent
            }
        }
        return sent
    }

    private func upload(_ url: URL, _ waiting: Waiting, host: String, transport: Transport, now: Date) async -> Outcome {
        var waiting = waiting
        let id = waiting.report.id
        let person = waiting.report.kind == .problem
        while true {
            guard let body = waiting.report.body(device: waiting.device) else {
                return refuse(url, person: person, id: id, status: nil, reason: "body")
            }
            let leftOut = waiting.report.sendable.leftOut
            if person {
                journal("📝 report sending", "id=\(Self.short(id)) bytes=\(body.count)\(leftOut.isEmpty ? "" : " without=\(leftOut.joined(separator: ","))")")
            }
            let status = await transport(Self.request(body: body, host: host))
            switch status {
            case let code? where (200..<300).contains(code):
                remove(url)
                failures = 0
                if person { journal("📝 report sent", "id=\(Self.short(id)) status=\(code)") }
                return .sent
            case let code? where (code == 400 || code == 413) && person && !waiting.report.attachments.isEmpty:
                journal("📝 report failed", "id=\(Self.short(id)) status=\(code) retry=now without=\(Self.names(waiting.report.attachments))")
                waiting.report = waiting.report.withoutAttachments(waiting.report.attachments.map(\.name.rawValue))
                waiting.report.attachments = []
            case let code? where code == 400 && person && waiting.report != waiting.report.wordsAlone:
                journal("📝 report failed", "id=\(Self.short(id)) status=\(code) retry=now without=context")
                waiting.report = waiting.report.wordsAlone
            case let code? where code == 400 || code == 413:
                return refuse(url, person: person, id: id, status: code, reason: "refused")
            case 429? where !person:
                failures += 1
                retryAfter = now.addingTimeInterval(backoff())
                return .rateLimited
            default:
                failures += 1
                let wait = backoff()
                retryAfter = now.addingTimeInterval(wait)
                personsRetryAfter = now.addingTimeInterval(min(Self.longestPersonsWait, wait))
                if person {
                    journal("📝 report failed", "id=\(Self.short(id)) status=\(status.map(String.init) ?? "none") retry=\(Int(min(Self.longestPersonsWait, wait)))s")
                }
                return .failed
            }
        }
    }

    private func backoff() -> TimeInterval { min(3600, 60 * pow(2, Double(failures - 1))) }

    private func refuse(_ url: URL, person: Bool, id: String, status: Int?, reason: String) -> Outcome {
        if person {
            refused.insert(id)
            journal("📝 report failed", "id=\(Self.short(id)) status=\(status.map(String.init) ?? "none") retry=next launch reason=\(reason)")
        } else {
            journal("📝 report dropped", "id=\(Self.short(id)) reason=\(reason)\(status.map { " status=\($0)" } ?? "")")
            remove(url)
        }
        return .refused
    }

    static func request(body: Data, host: String) -> URLRequest {
        var request = BananaService.request(.problemReport(body), host: host, session: nil)
        request.timeoutInterval = 60
        return request
    }
}
