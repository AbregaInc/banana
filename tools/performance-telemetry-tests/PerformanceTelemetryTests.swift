import XCTest

final class PerformanceTelemetryTests: XCTestCase {
    func testBucketBoundariesAndUnknownAreDistinct() {
        XCTAssertEqual([nil, -1, 0, 1, 256, 257, 1024, 1025, 4096, 4097, 16384, 16385, 65536, 65537].map(PerformanceSummary.size),
            ["unknown", "unknown", "0", "1-256", "1-256", "257-1024", "257-1024", "1025-4096", "1025-4096", "4097-16384", "4097-16384", "16385-65536", "16385-65536", "65537+"])
        XCTAssertEqual(PerformanceSummary.milliseconds(.nan), "unknown")
        XCTAssertEqual(PerformanceSummary.milliseconds(0), "lt10")
        XCTAssertEqual(PerformanceSummary.milliseconds(10), "10-49")
        XCTAssertEqual(PerformanceSummary.milliseconds(60000), "60000+")
    }

    func testContentCannotBecomeAToolOrModelName() {
        XCTAssertEqual(PerformanceSummary.tool(#"{"name":"read_note","arguments":{"text":"private"}}"#), "read_note")
        XCTAssertEqual(PerformanceSummary.tool(#"{"name":"private","arguments":{}}"#), "other")
        XCTAssertEqual(PerformanceSummary.model("/Users/private/custom-model"), "other")
    }

    func testQueueMergesMatchingCountersAndBoundsCardinality() {
        let first = PerformanceSummary(fields: ["operation": "tool"])
        XCTAssertEqual(PerformanceSummary.merged([first], first).first?.count, 2)
        let full = (0..<128).map { PerformanceSummary(fields: ["test": String($0)]) }
        XCTAssertEqual(PerformanceSummary.merged(full, first).count, 128)
        XCTAssertEqual(PerformanceSummary.merged([PerformanceSummary(fields: first.fields, count: 10000)], first).first?.count, 10000)
    }

    @MainActor func testUploadsAutomaticallyWhenUsageSharingIsOffAndRemovesAcknowledgedCounts() async throws {
        let name = "performance-upload-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PerformanceProtocol.self]
        let uploaded = expectation(description: "anonymous summary uploaded")
        PerformanceProtocol.handler = { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
            }
            let body = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            let reports = body["reports"] as! [[String: Any]]
            let payload = reports[0]["payload"] as! [String: Any]
            XCTAssertEqual(payload["count"] as? Int, 2)
            XCTAssertEqual(payload["name"] as? String, "read_note")
            XCTAssertNil(payload["arguments"])
            XCTAssertEqual(body["os"] as? String, String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion))
            uploaded.fulfill()
        }
        defer { PerformanceProtocol.handler = nil }
        Telemetry.shared.enabled = false
        let collector = PerformanceTelemetry(defaults: defaults, session: URLSession(configuration: config))
        let fields = ["operation": "tool", "name": "read_note", "outcome": "success", "duration": "lt10"]
        collector.record(fields)
        collector.record(fields)
        collector.send()
        await fulfillment(of: [uploaded], timeout: 3)
        for _ in 0..<100 {
            if defaults.data(forKey: "anonymousPerformanceSummariesV1") == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(defaults.data(forKey: "anonymousPerformanceSummariesV1"))
        collector.stop()
    }

    @MainActor func testVerificationRunsDoNotUploadPreviouslyQueuedData() throws {
        let name = "performance-verification-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let collector = PerformanceTelemetry(defaults: defaults)
        collector.record(["operation": "tool", "name": "read_note", "outcome": "success", "duration": "lt10"])
        XCTAssertNotNil(defaults.data(forKey: "anonymousPerformanceSummariesV1"))
        AppSupport.isPiVerification = true
        defer { AppSupport.isPiVerification = false; collector.stop() }
        XCTAssertNil(collector.begin("tool"))
        collector.send()
        XCTAssertNotNil(defaults.data(forKey: "anonymousPerformanceSummariesV1"))
    }

    @MainActor func testStoppedCollectorDiscardsAnAlreadyRunningInterval() throws {
        let name = "performance-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let collector = PerformanceTelemetry(defaults: defaults)
        let interval = collector.begin("tool")
        collector.record(["operation": "tool", "name": "read_note", "outcome": "success", "duration": "lt10"])
        XCTAssertNotNil(defaults.data(forKey: "anonymousPerformanceSummariesV1"))
        collector.stop()
        XCTAssertNil(defaults.data(forKey: "anonymousPerformanceSummariesV1"))
        collector.finish(interval, name: "read_note", outcome: "success", inputBytes: 42)
        XCTAssertNil(defaults.data(forKey: "anonymousPerformanceSummariesV1"))
        collector.stop()
    }
}

final class PerformanceProtocol: URLProtocol {
    static var handler: ((URLRequest) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.handler?(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
