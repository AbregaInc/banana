import XCTest

final class DiagnosticReportsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("diagnostics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var all: [String] { lock.withLock { stored } }
        func add(_ line: String) { lock.withLock { stored.append(line) } }
    }

    private final class Service: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Data] = []
        private let answer: @Sendable (Data) -> Int?
        init(answer: @escaping @Sendable (Data) -> Int?) { self.answer = answer }
        var bodies: [Data] { lock.withLock { stored } }
        func post(_ body: Data) -> Int? {
            lock.withLock { stored.append(body) }
            return answer(body)
        }
        var accepted: [[String: Any]] {
            bodies.filter { (answer($0) ?? 0) == 204 }.flatMap(DiagnosticReportsTests.reports(in:))
        }
    }

    private func outbox(_ lines: Lines = Lines()) -> DiagnosticOutbox {
        DiagnosticOutbox(file: folder.appendingPathComponent("outbox.json"), journal: { lines.add($0) })
    }

    private func report(_ kind: String, _ json: String, signature: String? = nil) -> DiagnosticReport {
        .init(kind: kind, signature: signature, payload: Data(json.utf8))
    }

    private func sized(_ kind: String, _ index: Int, bytes: Int) -> DiagnosticReport {
        report(kind, #"{"n":\#(index),"pad":"\#(String(repeating: "a", count: bytes))"}"#)
    }

    private static let body: DiagnosticOutbox.Body = {
        DiagnosticOutbox.body($0, platform: "iphone", channel: "testflight", version: "1.0 (61)", os: "27.0.1")
    }

    static func reports(in body: Data) -> [[String: Any]] {
        ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["reports"] as? [[String: Any]] ?? []
    }

    private func crash(threads: Int, depth: Int) -> DiagnosticReport {
        func frame(_ level: Int, thread: Int) -> [String: Any] {
            var node: [String: Any] = ["binaryName": "Banana", "address": 4_294_967_296 + level, "offsetIntoBinaryTextSegment": level,
                                       "binaryUUID": "00000000-0000-4000-8000-00000000000\(thread % 10)", "sampleCount": 1]
            if level < depth { node["subFrames"] = [frame(level + 1, thread: thread)] }
            return node
        }
        let stacks: [[String: Any]] = (0..<threads).map { thread in
            ["threadAttributed": thread == 3, "callStackRootFrames": [frame(0, thread: thread)]]
        }
        let payload: [String: Any] = [
            "version": "1.0.0",
            "diagnosticMetaData": ["exceptionType": 1, "signal": 11, "appBuildVersion": "61"],
            "callStackTree": ["callStackPerThread": true, "callStacks": stacks],
        ]
        return DiagnosticReport(kind: "crash", signature: "type 1 · signal 11",
                                payload: try! JSONSerialization.data(withJSONObject: payload))
    }

    func testTheBatchCarriesTheBuildAndEachReportsOwnJSON() throws {
        let body = try XCTUnwrap(DiagnosticOutbox.body(
            [report("crash", #"{"callStackTree":{"callStacks":[]}}"#, signature: "signal 11"), report("hang", "not json")],
            platform: "iphone", channel: "appstore", version: "1.0 (61)", os: "27.0.1"))
        let batch = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(Set(batch.keys), ["platform", "channel", "version", "os", "reports"])
        let reports = try XCTUnwrap(batch["reports"] as? [[String: Any]])
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0]["kind"] as? String, "crash")
        XCTAssertEqual(reports[0]["signature"] as? String, "signal 11")
        XCTAssertNotNil((reports[0]["payload"] as? [String: Any])?["callStackTree"])
        XCTAssertNil(DiagnosticOutbox.body([report("hang", "x")], platform: "mac", channel: "dev", version: "1 (1)", os: "27.0.0"))
    }

    func testTheClientStaysWithinWhatTheServiceAccepts() throws {
        let diagnostics = try String(contentsOf: SourceTree.root.appendingPathComponent("Service/src/diagnostics.js"), encoding: .utf8)
        let app = try String(contentsOf: SourceTree.root.appendingPathComponent("Service/src/app.js"), encoding: .utf8)
        func number(_ pattern: String, in text: String) throws -> Int {
            let expression = try NSRegularExpression(pattern: pattern)
            let match = try XCTUnwrap(expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), pattern)
            let digits = try XCTUnwrap(Range(match.range(at: 1), in: text))
            return try XCTUnwrap(Int(text[digits].filter(\.isNumber)))
        }
        XCTAssertLessThanOrEqual(DiagnosticOutbox.mostPerBatch, try number(#"MOST_PER_BATCH = ([0-9_]+)"#, in: diagnostics))
        XCTAssertLessThan(DiagnosticOutbox.mostPayload, try number(#"MOST_PAYLOAD = ([0-9_]+)"#, in: diagnostics))
        let serviceBody = try number(#"receiveDiagnostics\(c, performance = false\) \{[^}]*?readJson\(c, ([0-9_]+)\)"#, in: app)
        XCTAssertEqual(DiagnosticOutbox.serviceBody, serviceBody)
        XCTAssertLessThan(DiagnosticOutbox.mostBody, DiagnosticOutbox.serviceBody)
    }

    func testAReportIsOnDiskTheMomentItIsAdded() {
        let lines = Lines()
        outbox(lines).add([report("hang", #"{"n":1}"#)])
        XCTAssertEqual(outbox().waiting(), [report("hang", #"{"n":1}"#)], "another reader sees it without any hop")
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("saved 1 (hang)") }, "\(lines.all)")
    }

    func testBatchesStayUnderTheServiceBodyLimitAndEveryReportIsSentOnce() async {
        let lines = Lines()
        let outbox = outbox(lines)
        let reports = (0..<25).map { sized("hang", $0, bytes: 55_000) }
        XCTAssertTrue(outbox.add(reports))
        let service = Service { _ in 204 }
        let done = await outbox.drain(post: { service.post($0) }, body: Self.body)
        XCTAssertTrue(done)
        XCTAssertTrue(outbox.waiting().isEmpty)
        for body in service.bodies {
            XCTAssertLessThanOrEqual(body.count, DiagnosticOutbox.mostBody)
            XCTAssertLessThanOrEqual(Self.reports(in: body).count, DiagnosticOutbox.mostPerBatch)
        }
        let sent = service.accepted.compactMap { ($0["payload"] as? [String: Any])?["n"] as? Int }
        XCTAssertEqual(sent, Array(0..<25))
        XCTAssertGreaterThan(service.bodies.count, 3, "55 KB reports go four to a body, not ten")
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("sent") }.count, service.bodies.count)
    }

    func testA413SplitsTheBatchAndResendsEveryReport() async {
        let lines = Lines()
        let outbox = outbox(lines)
        outbox.add((0..<8).map { sized("hang", $0, bytes: 20_000) })
        let service = Service { $0.count > 50_000 ? 413 : 204 }
        let done = await outbox.drain(post: { service.post($0) }, body: Self.body)
        XCTAssertTrue(done)
        XCTAssertTrue(outbox.waiting().isEmpty)
        let sent = service.accepted.compactMap { ($0["payload"] as? [String: Any])?["n"] as? Int }
        XCTAssertEqual(sent, Array(0..<8))
        XCTAssertTrue(lines.all.contains { $0.contains("answered 413") && $0.contains("halves") }, "\(lines.all)")
        XCTAssertFalse(lines.all.contains { $0.hasPrefix("dropped") })
    }

    func testAnOversizedPayloadIsTrimmedToItsHeadNotDropped() throws {
        let lines = Lines()
        let outbox = outbox(lines)
        let big = crash(threads: 40, depth: 80)
        XCTAssertGreaterThan(big.payload.count, DiagnosticOutbox.mostPayload)
        outbox.add([big])
        let kept = try XCTUnwrap(outbox.waiting().first)
        XCTAssertEqual(kept.kind, "crash")
        XCTAssertEqual(kept.signature, "type 1 · signal 11")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: kept.payload) as? [String: Any])
        XCTAssertLessThanOrEqual(try JSONSerialization.data(withJSONObject: payload).count, DiagnosticOutbox.mostPayload)
        XCTAssertEqual((payload["diagnosticMetaData"] as? [String: Any])?["signal"] as? Int, 11)
        XCTAssertEqual(payload[DiagnosticOutbox.trimmedKey] as? Int, try JSONSerialization.data(withJSONObject:
            JSONSerialization.jsonObject(with: big.payload)).count)
        let stacks = try XCTUnwrap((payload["callStackTree"] as? [String: Any])?["callStacks"] as? [[String: Any]])
        XCTAssertEqual(stacks.first?["threadAttributed"] as? Bool, true, "the crashed thread comes first")
        let root = try XCTUnwrap((stacks.first?["callStackRootFrames"] as? [[String: Any]])?.first)
        XCTAssertEqual(root["offsetIntoBinaryTextSegment"] as? Int, 0, "the head of the stack is kept")
        XCTAssertNotNil(root["subFrames"])
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("trimmed crash from") }, "\(lines.all)")
        XCTAssertNotNil(DiagnosticOutbox.body([kept], platform: "iphone", channel: "dev", version: "1 (1)", os: "27.0.0"))
    }

    func testAPayloadWithoutCallStacksIsTrimmedByItsLargestParts() throws {
        let metrics = report("metrics", #"{"diagnosticMetaData":{"a":1},"big":"\#(String(repeating: "x", count: 70_000))","small":1}"#)
        guard case .trimmed(let kept, _, let to) = DiagnosticOutbox.fit(metrics) else { return XCTFail("not trimmed") }
        XCTAssertLessThanOrEqual(to, DiagnosticOutbox.mostPayload)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: kept.payload) as? [String: Any])
        XCTAssertNil(payload["big"])
        XCTAssertEqual(payload["small"] as? Int, 1)
        XCTAssertNotNil(payload["diagnosticMetaData"])
    }

    func testARefusedSingleReportIsDroppedWithAJournalLineAndTheOthersAreSent() async {
        let lines = Lines()
        let outbox = outbox(lines)
        outbox.add([report("hang", #"{"n":0}"#), report("cpu", #"{"n":1,"bad":true}"#), report("disk", #"{"n":2}"#)])
        let service = Service { body in
            String(decoding: body, as: UTF8.self).contains("\"bad\"") ? 400 : 204
        }
        let done = await outbox.drain(post: { service.post($0) }, body: Self.body)
        XCTAssertTrue(done)
        XCTAssertTrue(outbox.waiting().isEmpty)
        XCTAssertEqual(service.accepted.compactMap { ($0["payload"] as? [String: Any])?["n"] as? Int }.sorted(), [0, 2])
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("dropped cpu") && $0.contains("answered 400") }, "\(lines.all)")
    }

    func testAFailedSendKeepsEveryReportAndSaysSo() async {
        let lines = Lines()
        let outbox = outbox(lines)
        let reports = [report("hang", #"{"n":0}"#), report("crash", #"{"n":1}"#)]
        outbox.add(reports)
        for answer: Int? in [nil, 429, 503] {
            let done = await outbox.drain(post: { _ in answer }, body: Self.body)
            XCTAssertFalse(done)
            XCTAssertEqual(outbox.waiting(), reports)
        }
        XCTAssertEqual(lines.all.filter { $0.hasPrefix("failed") }.count, 3)
    }

    func testTheOldestBeyondTheLimitAreDroppedWithAJournalLine() {
        let lines = Lines()
        let outbox = outbox(lines)
        let many = (0..<(DiagnosticOutbox.mostWaiting + 3)).map { report("hang", #"{"n":\#($0)}"#) }
        outbox.add(many)
        XCTAssertEqual(outbox.waiting(), Array(many.suffix(DiagnosticOutbox.mostWaiting)))
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("dropped 3 oldest (3 hang)") }, "\(lines.all)")
    }

    func testAPayloadThatIsNotJSONIsDroppedWithAJournalLine() {
        let lines = Lines()
        let outbox = outbox(lines)
        outbox.add([report("hang", "not json")])
        XCTAssertTrue(outbox.waiting().isEmpty)
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("dropped hang") }, "\(lines.all)")
    }

    func testTurningSharingOffSaysWhatWasDropped() {
        let lines = Lines()
        let outbox = outbox(lines)
        outbox.add([report("hang", #"{"n":0}"#), report("hang", #"{"n":1}"#)])
        outbox.clear(reason: "sharing turned off")
        XCTAssertTrue(outbox.waiting().isEmpty)
        XCTAssertTrue(lines.all.contains("dropped 2 (2 hang): sharing turned off"), "\(lines.all)")
    }
}
