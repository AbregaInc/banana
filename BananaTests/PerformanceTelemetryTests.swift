import XCTest

@MainActor
final class PerformanceTelemetryTests: XCTestCase {
    private final class Service: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [(version: String, reports: [[String: Any]], status: Int?)] = []
        let answer: @Sendable ([[String: Any]]) -> Int?
        init(answer: @escaping @Sendable ([[String: Any]]) -> Int? = { _ in 204 }) { self.answer = answer }
        var posts: [(version: String, reports: [[String: Any]], status: Int?)] { lock.withLock { stored } }
        func post(_ body: Data) -> Int? {
            let batch = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let reports = batch["reports"] as? [[String: Any]] ?? []
            let status = answer(reports)
            lock.withLock { stored.append((batch["version"] as? String ?? "", reports, status)) }
            return status
        }
        func accepted(_ version: String) -> [String: Int] {
            var counts: [String: Int] = [:]
            for post in posts where post.version == version && post.status == 204 {
                for report in post.reports {
                    let payload = report["payload"] as? [String: Any] ?? [:]
                    counts[payload["operation"] as? String ?? "", default: 0] += payload["count"] as? Int ?? 0
                }
            }
            return counts
        }
    }

    private var suites: [String] = []

    override func tearDown() {
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
        suites = []
    }

    private func telemetry(_ service: Service, version: @escaping @MainActor () -> String, lines: @escaping @MainActor (String) -> Void,
                           defaults: UserDefaults? = nil) -> (PerformanceTelemetry, UserDefaults) {
        let store: UserDefaults
        if let defaults {
            store = defaults
        } else {
            let name = "performance-\(UUID().uuidString)"
            suites.append(name)
            store = UserDefaults(suiteName: name)!
        }
        let telemetry = PerformanceTelemetry(defaults: store, post: { service.post($0) }, available: { true }, version: version)
        telemetry.journal = lines
        return (telemetry, store)
    }

    func testSummariesFromAnOlderVersionAreSentUnderThatVersionAfterAnUpdate() async {
        let service = Service()
        var version = "1.0 (60)"
        var lines: [String] = []
        let (telemetry, _) = telemetry(service, version: { version }, lines: { lines.append($0) })
        telemetry.record(["operation": "model", "name": "none", "outcome": "ok"])
        telemetry.record(["operation": "model", "name": "none", "outcome": "ok"])
        version = "1.0 (61)"
        telemetry.record(["operation": "tool", "name": "none", "outcome": "ok"])
        XCTAssertEqual(telemetry.waiting().map(\.version), ["1.0 (60)", "1.0 (61)"])
        telemetry.send()
        await telemetry.settled()
        XCTAssertEqual(service.posts.map(\.version), ["1.0 (60)", "1.0 (61)"], "the old build's summaries go first, under its own version")
        XCTAssertEqual(service.accepted("1.0 (60)"), ["model": 2])
        XCTAssertEqual(service.accepted("1.0 (61)"), ["tool": 1])
        XCTAssertTrue(telemetry.waiting().isEmpty)
    }

    func testARefusedSummaryIsDroppedWithAJournalLineAndTheRestAreSent() async {
        let service = Service { reports in
            reports.contains { ($0["payload"] as? [String: Any])?["operation"] as? String == "queue" } ? 400 : 204
        }
        var lines: [String] = []
        let (telemetry, _) = telemetry(service, version: { "1.0 (61)" }, lines: { lines.append($0) })
        for operation in ["model", "tool", "queue", "load", "turn"] {
            telemetry.record(["operation": operation, "name": "none", "outcome": "ok"])
        }
        telemetry.send()
        await telemetry.settled()
        XCTAssertEqual(service.accepted("1.0 (61)"), ["model": 1, "tool": 1, "load": 1, "turn": 1])
        XCTAssertTrue(telemetry.waiting().isEmpty)
        XCTAssertTrue(lines.contains { $0.hasPrefix("dropped 1 count(s) of queue for 1.0 (61): the service answered 400") }, "\(lines)")
    }

    func testAFailedSendKeepsEverySummary() async {
        for answer: Int? in [nil, 429, 503] {
            let service = Service { _ in answer }
            var lines: [String] = []
            let (telemetry, _) = telemetry(service, version: { "1.0 (61)" }, lines: { lines.append($0) })
            telemetry.record(["operation": "model", "name": "none", "outcome": "ok"])
            telemetry.send()
            await telemetry.settled()
            XCTAssertEqual(telemetry.waiting().first?.summaries.first?.count, 1)
            XCTAssertTrue(lines.contains { $0.hasPrefix("failed") }, "\(lines)")
        }
    }

    func testSummariesKeptByAnOlderBuildAreSentUnderItsVersion() async {
        let name = "performance-legacy-\(UUID().uuidString)"
        suites.append(name)
        let defaults = UserDefaults(suiteName: name)!
        let legacy = [PerformanceSummary(fields: ["operation": "model", "schema": "1"], count: 4)]
        defaults.set(try! JSONEncoder().encode(legacy), forKey: "anonymousPerformanceSummariesV1")
        defaults.set("1.0 (59)", forKey: "anonymousPerformanceSummariesV1Version")
        let service = Service()
        let (telemetry, _) = telemetry(service, version: { "1.0 (61)" }, lines: { _ in }, defaults: defaults)
        telemetry.send()
        await telemetry.settled()
        XCTAssertEqual(service.accepted("1.0 (59)"), ["model": 4])
    }

    func testWhatTheLimitsLeaveOutIsJournaled() {
        var lines: [String] = []
        let (telemetry, _) = telemetry(Service(), version: { "1.0 (61)" }, lines: { lines.append($0) })
        for index in 0...PerformanceSummary.mostKinds {
            telemetry.record(["operation": "tool", "name": "kind-\(index)", "outcome": "ok"])
        }
        XCTAssertEqual(telemetry.waiting().first?.summaries.count, PerformanceSummary.mostKinds)
        XCTAssertTrue(lines.contains { $0.hasPrefix("dropped 1 count(s) of tool") }, "\(lines)")
        let merged = PerformanceSummary.merged([PerformanceSummary(fields: ["a": "1"], count: PerformanceSummary.mostCount - 1)],
                                               PerformanceSummary(fields: ["a": "1"], count: 3))
        XCTAssertEqual(merged.summaries.first?.count, PerformanceSummary.mostCount)
        XCTAssertEqual(merged.lost, 2)
    }
}
