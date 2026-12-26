import XCTest

final class PerformanceTelemetryTests: XCTestCase {
    func testChipReportingUsesOnlyBoundedFamiliesAndClasses() {
        XCTAssertEqual(PerformanceSummary.chip("Apple A17 Pro").0, "A17")
        XCTAssertEqual(PerformanceSummary.chip("Apple A17 Pro").1, "pro")
        XCTAssertEqual(PerformanceSummary.chip("Apple M1 Max").1, "max")
        XCTAssertEqual(PerformanceSummary.chip("Apple M10").0, "other")
        XCTAssertEqual(PerformanceSummary.chip("Private label").0, "other")
        XCTAssertEqual(PerformanceSummary.chip("").1, "other")
    }

    func testBucketBoundariesAndUnknownAreDistinct() {
        XCTAssertEqual([nil, -1, 0, 1, 256, 257, 1024, 1025, 4096, 4097, 16384, 16385, 65536, 65537].map(PerformanceSummary.size),
            ["unknown", "unknown", "0", "1-256", "1-256", "257-1024", "257-1024", "1025-4096", "1025-4096", "4097-16384", "4097-16384", "16385-65536", "16385-65536", "65537+"])
        XCTAssertEqual(PerformanceSummary.milliseconds(.nan), "unknown")
        XCTAssertEqual(PerformanceSummary.milliseconds(0), "lt10")
        XCTAssertEqual(PerformanceSummary.milliseconds(10), "10-49")
        XCTAssertEqual(PerformanceSummary.milliseconds(60000), "60000+")
    }

    @MainActor func testFeatureOutcomesAreBoundedAndRemovedWhenSharingStops() throws {
        let name = "outcome-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let collector = PerformanceTelemetry(defaults: defaults)
        defer { collector.stop(); defaults.removePersistentDomain(forName: name); Telemetry.shared.enabled = false }
        Telemetry.shared.enabled = false
        collector.feature(.overnightDraft, outcome: "skipped")
        XCTAssertTrue(collector.waiting().isEmpty)
        Telemetry.shared.enabled = true
        collector.feature(.overnightDraft, outcome: "arbitrary mail content")
        collector.feature(.dictationStop, outcome: "success", durationMs: -1)
        XCTAssertTrue(collector.waiting().isEmpty)
        collector.feature(.overnightDraft, outcome: "abstained")
        collector.feature(.dictationStop, outcome: "empty", durationMs: 670)
        collector.feature(.dictationLoad, outcome: "failure", durationMs: 2000)
        let interval = collector.begin("load")
        collector.finish(interval, outcome: "failure", memoryDenied: true)
        let fields = try XCTUnwrap(collector.waiting().first).summaries.map(\.fields)
        XCTAssertEqual(fields.count, 4)
        XCTAssertEqual(fields[1]["duration"], "500-999")
        XCTAssertEqual(fields[2]["duration"], "1000-4999")
        XCTAssertEqual(fields[3]["recovery"], "memoryStop")
        Telemetry.shared.enabled = false
        collector.removeUsageSummaries()
        XCTAssertEqual(collector.waiting().first?.summaries.map(\.fields), [fields[3]])
    }

    func testInsertionAcceptsOnlyBoundedInAppOutcomesAndDurations() {
        for kind in [PerformanceTelemetry.Feature.dictationInsert, .dictationRetryInsert, .dictationPlace] {
            for outcome in ["success", "failure", "empty", "cancelled", "reviewRequired", "unavailable"] {
                let measured = PerformanceTelemetry.Measurement(kind, outcome: outcome, durationMs: 337, source: .inApp)
                XCTAssertEqual(measured.fields, ["operation": kind.rawValue, "name": "inApp", "outcome": outcome, "duration": "100-499"])
            }
            XCTAssertNil(PerformanceTelemetry.Measurement(kind, outcome: "success", source: .inApp).fields)
            XCTAssertNil(PerformanceTelemetry.Measurement(kind, outcome: "success", durationMs: 0, source: .system).fields)
            XCTAssertNil(PerformanceTelemetry.Measurement(kind, outcome: "PRIVATE_MARKER", durationMs: 35, source: .inApp).fields)
        }
    }

    func testFirstTokenAndDecodeRequireActualMeasurements() {
        XCTAssertEqual(PerformanceSummary.firstToken(85, streaming: true), "50-99")
        XCTAssertEqual(PerformanceSummary.firstToken(nil, streaming: true), "unknown")
        XCTAssertEqual(PerformanceSummary.firstToken(85, streaming: false), "buffered")
        XCTAssertNil(PerformanceSummary.decodeRate(reported: nil, completionTokens: 11, totalMs: 650, firstTokenMs: nil))
        XCTAssertNil(PerformanceSummary.decodeRate(reported: .nan, completionTokens: 1, totalMs: 650, firstTokenMs: 150))
        XCTAssertEqual(PerformanceSummary.decodeRate(reported: nil, completionTokens: 11, totalMs: 650, firstTokenMs: 150), 20)
        XCTAssertEqual(PerformanceSummary.decodeRate(reported: 33, completionTokens: nil, totalMs: 650, firstTokenMs: nil), 33)
    }

    @MainActor func testFeatureMeasurementPreservesResultsErrorsAndCancellation() async throws {
        struct FixtureError: Error {}
        let name = "timed-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let collector = PerformanceTelemetry(defaults: defaults)
        Telemetry.shared.enabled = true
        defer { collector.stop(); defaults.removePersistentDomain(forName: name); Telemetry.shared.enabled = false }
        let value = await collector.measure(.mailReply, success: { _ in "drafted" }) { "private answer" }
        XCTAssertEqual(value, "private answer")
        do {
            try await collector.measure(.meetingSummary) { throw FixtureError() }
            XCTFail()
        } catch is FixtureError {}
        do {
            try await collector.measure(.dictationRecovery) { throw CancellationError() }
            XCTFail()
        } catch is CancellationError {}
        collector.features([.init(.dictationSlot, outcome: "success", durationMs: 7234, source: .reused),
                            .init(.dictationSlot, outcome: "success", durationMs: 7265, source: .reused)])
        collector.feature(.dictationLoad, outcome: "drafted", durationMs: 12)
        collector.feature(.mailComposer, outcome: "private answer")
        let summaries = try XCTUnwrap(collector.waiting().first).summaries
        XCTAssertEqual(summaries.compactMap { $0.fields["outcome"] }, ["drafted", "failure", "cancelled", "success"])
        XCTAssertEqual(summaries.last?.count, 2)
        XCTAssertEqual(summaries.last?.fields["duration"], "5000-14999")
        XCTAssertEqual(summaries.last?.fields["name"], "reused")
        XCTAssertFalse(String(describing: summaries).contains("private answer"))
    }

    @MainActor func testFeatureCountersCannotBypassConsentViaRawRecordOrLaterSend() async throws {
        let name = "sharing-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let collector = PerformanceTelemetry(defaults: defaults, post: { _ in XCTFail(); return 500 })
        defer { collector.stop(); defaults.removePersistentDomain(forName: name); Telemetry.shared.enabled = false }
        Telemetry.shared.enabled = false
        for op in PerformanceTelemetry.Feature.allCases {
            collector.record(["operation": op.rawValue, "outcome": "success"])
            collector.feature(op, outcome: "success", durationMs: 5)
        }
        XCTAssertTrue(collector.waiting().isEmpty)
        Telemetry.shared.enabled = true
        for when in ["overnight", "manual"] {
            for kind in ["Draft", "Questions", "Note", "NoReply"] {
                XCTAssertNotNil(PerformanceTelemetry.Measurement(.mailComposer, outcome: when + kind + "Shown").fields)
            }
        }
        XCTAssertNil(PerformanceTelemetry.Measurement(.mailComposer, outcome: "overnightPresented").fields)
        collector.feature(.mailComposer, outcome: "overnightDraftShown")
        collector.feature(.dictationLoad, outcome: "success", durationMs: 5040, source: .prewarm)
        XCTAssertEqual(collector.waiting().first?.summaries.count, 2)
        Telemetry.shared.enabled = false
        collector.send()
        await collector.settled()
        XCTAssertTrue(collector.waiting().isEmpty)
    }

    func testContentCannotBecomeAToolOrModelName() {
        XCTAssertEqual(PerformanceSummary.tool(#"{"name":"read_note","arguments":{"text":"private"}}"#), "read_note")
        for name in ["check_reply", "read_thread", "read_attachments", "check_time"] {
            XCTAssertEqual(PerformanceSummary.tool(#"{"name":"\#(name)","arguments":{"body":"private"}}"#), name)
        }
        XCTAssertEqual(PerformanceSummary.tool(#"{"name":"private","arguments":{}}"#), "other")
        XCTAssertEqual(PerformanceSummary.model("/Users/private/custom-model"), "other")
    }

    func testQueueMergesMatchingCountersAndBoundsCardinality() {
        let first = PerformanceSummary(fields: ["operation": "tool"])
        XCTAssertEqual(PerformanceSummary.merged([first], first).summaries.first?.count, 2)
        let full = (0..<128).map { PerformanceSummary(fields: ["test": String($0)]) }
        XCTAssertEqual(PerformanceSummary.merged(full, first).summaries.count, 128)
        XCTAssertEqual(PerformanceSummary.merged([PerformanceSummary(fields: first.fields, count: 10000)], first).summaries.first?.count, 10000)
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
        let collector = PerformanceTelemetry(defaults: defaults, post: PerformanceTelemetry.servicePost(session: URLSession(configuration: config)))
        let fields = ["operation": "tool", "name": "read_note", "outcome": "success", "duration": "lt10"]
        collector.record(fields)
        collector.record(fields)
        collector.send()
        await fulfillment(of: [uploaded], timeout: 3)
        for _ in 0..<100 {
            if defaults.data(forKey: "anonymousPerformanceSummariesV2") == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(defaults.data(forKey: "anonymousPerformanceSummariesV2"))
        collector.stop()
    }

    @MainActor func testRateLimitsRetainCountsAndPreventRepeatedPosts() async throws {
        actor Sink {
            var calls = 0
            func post() -> Int {
                calls += 1
                return calls == 1 ? 429 : 204
            }
        }
        let name = "performance-backoff-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        let sink = Sink()
        var instant = ContinuousClock.now
        let collector = PerformanceTelemetry(defaults: defaults, post: { _ in await sink.post() }, available: { true }, now: { instant })
        Telemetry.shared.enabled = true
        defer { collector.stop(); defaults.removePersistentDomain(forName: name); Telemetry.shared.enabled = false }
        for op in [PerformanceTelemetry.Feature.dictationReady, .dictationInstall, .dictationSetup, .dictationLoad,
                   .dictationStop, .dictationSlot, .dictationCapture, .dictationFinalWait, .dictationRecognize,
                   .dictationRefine, .dictationFallback] {
            collector.feature(op, outcome: "success", durationMs: 125)
        }
        await collector.settled()
        let initial = await sink.calls
        XCTAssertEqual(initial, 0)
        for _ in 0..<20 {
            collector.send()
            await collector.settled()
            collector.feature(.dictationReady, outcome: "success", durationMs: 125)
            instant = instant.advanced(by: .seconds(5))
        }
        let throttled = await sink.calls
        XCTAssertEqual(throttled, 1)
        XCTAssertEqual(collector.waiting().flatMap(\.summaries).reduce(0) { $0 + $1.count }, 31)
        instant = instant.advanced(by: .seconds(3600))
        collector.send()
        await collector.settled()
        let total = await sink.calls
        XCTAssertEqual(total, 3)
        XCTAssertTrue(collector.waiting().isEmpty)
    }

    @MainActor func testVerificationRunsDoNotUploadPreviouslyQueuedData() throws {
        let name = "performance-verification-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let collector = PerformanceTelemetry(defaults: defaults)
        collector.record(["operation": "tool", "name": "read_note", "outcome": "success", "duration": "lt10"])
        XCTAssertNotNil(defaults.data(forKey: "anonymousPerformanceSummariesV2"))
        AppSupport.isPiVerification = true
        defer { AppSupport.isPiVerification = false; collector.stop() }
        XCTAssertNil(collector.begin("tool"))
        collector.send()
        XCTAssertNotNil(defaults.data(forKey: "anonymousPerformanceSummariesV2"))
    }

    @MainActor func testStoppedCollectorDiscardsAnAlreadyRunningInterval() throws {
        let name = "performance-test-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let collector = PerformanceTelemetry(defaults: defaults)
        let interval = collector.begin("tool")
        collector.record(["operation": "tool", "name": "read_note", "outcome": "success", "duration": "lt10"])
        XCTAssertNotNil(defaults.data(forKey: "anonymousPerformanceSummariesV2"))
        collector.stop()
        XCTAssertNil(defaults.data(forKey: "anonymousPerformanceSummariesV2"))
        collector.finish(interval, name: "read_note", outcome: "success", inputBytes: 42)
        XCTAssertNil(defaults.data(forKey: "anonymousPerformanceSummariesV2"))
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
