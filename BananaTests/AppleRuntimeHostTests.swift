#if BANANA_AI
import Foundation
import os
import XCTest

@available(iOS 26.0, macOS 26.0, *)
final class AppleRuntimeHostTests: XCTestCase {
    private var directory: URL!
    private var databasePath: String { directory.appending(path: "runtime.sqlite").path }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "AppleRuntimeHostTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeScript(_ name: String, body: String) throws -> URL {
        let url = directory.appending(path: name)
        try Data(body.utf8).write(to: url)
        return url
    }

    @MainActor
    func testLoadDatabaseTimerWakeAndRequestExecuteOffMainThread() async throws {
        let offMainFlags = OSAllocatedUnfairLock(initialState: [String: Bool]())
        let bootstrap = try writeScript("bootstrap.js", body: """
            globalThis.checkMain = () => probeOffMain("script");
        """)
        let script = try writeScript("agent.js", body: """
            probeOffMain("load");
            const config = JSON.parse(nativeAgentConfiguration);
            globalThis.bananaAgentCommand = (operation, raw, done) => {
                probeOffMain("command:" + operation);
                if (operation === "fullCheck") {
                    const opened = JSON.parse(nativeDatabaseOpen(nativeDatabasePath));
                    if (!opened.ok) { done("open failed", false); return; }
                    const db = opened.value;
                    const created = JSON.parse(nativeDatabaseQuery(db, "CREATE TABLE items(id INTEGER PRIMARY KEY, label TEXT)", "[]", "exec"));
                    if (!created.ok) { done("create failed", false); return; }
                    const inserted = JSON.parse(nativeDatabaseQuery(db, "INSERT INTO items(label) VALUES (?)", JSON.stringify([{type: "text", value: config.tag}]), "run"));
                    if (!inserted.ok) { done("insert failed", false); return; }
                    const selected = JSON.parse(nativeDatabaseQuery(db, "SELECT label FROM items", "[]", "all"));
                    nativeDatabaseClose(db);
                    const published = JSON.parse(nativePublishWake(JSON.stringify({active: true, tag: config.tag})));
                    const wake = JSON.parse(nativeReadWake());
                    const cancelled = nativeSetTimeout(() => { probeOffMain("cancelledTimer"); }, 50);
                    nativeClearTimeout(cancelled);
                    nativeSetTimeout(() => {
                        probeOffMain("timer");
                        done(JSON.stringify({
                            label: selected.value[0].label.value,
                            wakeActive: wake.value.active,
                            published: published.ok
                        }), true);
                    }, 10);
                    return;
                }
                done("unknown", false);
            };
        """)
        let probe: @convention(block) (String) -> Bool = { label in
            let offMain = !Thread.isMainThread
            offMainFlags.withLock { $0[label] = offMain }
            return offMain
        }
        let host = AppleRuntimeHost(databasePath: databasePath) { _, _ in }
        try await host.installGlobal("probeOffMain", value: probe)
        try await host.load(bootstrap: bootstrap, script: script, nativeAgentConfiguration: "{\"tag\":\"off-main-ok\"}")
        let raw = try await host.request("fullCheck")
        await host.stop()

        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(decoded["label"] as? String, "off-main-ok")
        XCTAssertEqual(decoded["wakeActive"] as? Bool, true)
        XCTAssertEqual(decoded["published"] as? Bool, true)

        let flags = offMainFlags.withLock { $0 }
        XCTAssertEqual(flags["load"], true)
        XCTAssertEqual(flags["command:fullCheck"], true)
        XCTAssertEqual(flags["timer"], true)
        XCTAssertNil(flags["cancelledTimer"])

        let resources = await host.resources
        XCTAssertEqual(resources["databases"], 0)
        XCTAssertEqual(resources["timers"], 0)
        XCTAssertEqual(resources["modelRequests"], 0)
    }

    @MainActor
    func testConcurrentIdenticalPromptsKeepTheirOwnPreviewOriginWhenRepliesArriveInReverse() async throws {
        let bootstrap = try writeScript("bootstrap.js", body: "")
        let script = try writeScript("agent.js", body: """
            globalThis.bananaAgentCommand = (operation, raw, done) => {
                const ordered = [];
                const prompt = JSON.stringify({prompt: "Same question"});
                for (const [conversation, input] of [["first", "1:0"], ["second", "2:0"]]) {
                    nativeModelStart(prompt, (rawResult) => {
                        const result = JSON.parse(rawResult);
                        ordered.push(result.value?.text ?? "missing");
                        nativeAgentEvent(conversation);
                        if (ordered.length === 2) done(JSON.stringify(ordered), true);
                    }, JSON.stringify({conversation, input}));
                }
            };
        """)
        let (resume, signal) = AsyncStream<Void>.makeStream()
        defer { signal.finish() }
        let host = AppleRuntimeHost(
            databasePath: databasePath,
            modelHandler: { raw, origin in
                XCTAssertEqual(raw, #"{"prompt":"Same question"}"#)
                let source = try XCTUnwrap(origin)
                if source.matches(conversation: "first", input: "1:0") {
                    for await _ in resume { break }
                } else {
                    XCTAssertTrue(source.matches(conversation: "second", input: "2:0"))
                }
                return #"{"text":"\#(source.input)"}"#
            },
            eventHandler: { event in
                if event == "second" { signal.yield() }
            },
            completion: { _, _ in }
        )
        try await host.load(bootstrap: bootstrap, script: script, nativeAgentConfiguration: "{}")
        let result = try await host.request("run")
        await host.stop()
        XCTAssertEqual(result, #"["2:0","1:0"]"#)
    }

    @MainActor
    func testAsyncHandlersBridgeAcrossActorBoundary() async throws {
        let receivedEvents = OSAllocatedUnfairLock(initialState: [String]())
        let statusOffMain = OSAllocatedUnfairLock(initialState: false)
        let bootstrap = try writeScript("bootstrap.js", body: "")
        let script = try writeScript("agent.js", body: """
            globalThis.bananaAgentCommand = (operation, raw, done) => {
                const status = JSON.parse(nativeModelStatus());
                nativeAgentEvent(JSON.stringify({busy: true, status: status.reason}));
                nativeToolStart(JSON.stringify({name: "ping"}), (toolRaw) => {
                    const tool = JSON.parse(toolRaw);
                    nativeModelStart(JSON.stringify({prompt: tool.value.reply}), (modelRaw) => {
                        const model = JSON.parse(modelRaw);
                        nativeAgentEvent(JSON.stringify({busy: false}));
                        done(JSON.stringify({status: status.reason, answer: model.value.text}), true);
                    });
                });
            };
        """)
        let host = AppleRuntimeHost(
            databasePath: databasePath,
            toolHandler: { _ in "{\"reply\":\"pong\"}" },
            modelHandler: { raw, origin in
                XCTAssertNil(origin)
                let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
                let prompt = parsed?["prompt"] as? String ?? ""
                return "{\"text\":\"echo:\(prompt)\"}"
            },
            modelStatusHandler: {
                statusOffMain.withLock { $0 = !Thread.isMainThread }
                return ["available": true, "reason": "ready-off-main", "contextWindow": 8192]
            },
            eventHandler: { event in
                receivedEvents.withLock { $0.append(event) }
            },
            completion: { _, _ in }
        )
        try await host.load(bootstrap: bootstrap, script: script, nativeAgentConfiguration: "{}")
        let raw = try await host.request("run")
        await host.stop()

        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(decoded["status"] as? String, "ready-off-main")
        XCTAssertEqual(decoded["answer"] as? String, "echo:pong")
        XCTAssertEqual(statusOffMain.withLock { $0 }, true)
        XCTAssertEqual(receivedEvents.withLock { $0.count }, 2)
    }

    @MainActor
    func testSendCanCheckCancellationBeforeSubmissionWithoutEndingTheHost() async throws {
        let started = OSAllocatedUnfairLock(initialState: false)
        let bootstrap = try writeScript("bootstrap.js", body: "")
        let script = try writeScript("agent.js", body: """
            globalThis.bananaAgentCommand = (operation, raw, done, cancelled) => {
                if (operation !== "send") { done("active", true); return; }
                if (cancelled()) { done("initially cancelled", true); return; }
                started();
                let attempts = 0;
                const resume = () => {
                    if (cancelled()) { done("cancelled before submission", true); return; }
                    if (++attempts > 200) { done("timed out", true); return; }
                    nativeSetTimeout(resume, 10);
                };
                resume();
            };
        """)
        let notify: @convention(block) () -> Void = { started.withLock { $0 = true } }
        let host = AppleRuntimeHost(databasePath: databasePath) { _, _ in }
        try await host.installGlobal("started", value: notify)
        try await host.load(bootstrap: bootstrap, script: script)
        let request = Task { try await host.request("send") }
        for _ in 0..<100 {
            if started.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(started.withLock { $0 })
        request.cancel()
        let result = try await request.value
        XCTAssertEqual(result, "cancelled before submission")
        let status = try await host.request("refresh")
        XCTAssertEqual(status, "active")
        await host.stop()
    }

    @MainActor
    func testCallbackFunctionExecutesOffMainAndSupportsCancellation() async throws {
        let callbackOffMain = OSAllocatedUnfairLock(initialState: false)
        let bootstrap = try writeScript("bootstrap.js", body: "")
        let script = try writeScript("mail.js", body: """
            globalThis.bananaMailReply = (raw, done) => {
                probeOffMain();
                const request = JSON.parse(raw);
                if (request.hang) {
                    nativeSetTimeout(() => done("{}"), 60000);
                    return;
                }
                done(JSON.stringify({ok: true, echo: request.task}));
            };
        """)
        let probe: @convention(block) () -> Void = {
            callbackOffMain.withLock { $0 = !Thread.isMainThread }
        }
        let host = AppleRuntimeHost(databasePath: databasePath) { _, _ in }
        try await host.installGlobal("probeOffMain", value: probe)
        try await host.load(bootstrap: bootstrap, script: script)

        let immediate = try await host.callCallbackFunction("bananaMailReply", payload: "{\"task\":\"draft\"}")
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(immediate.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["echo"] as? String, "draft")
        XCTAssertEqual(callbackOffMain.withLock { $0 }, true)

        let hangingTask = Task {
            try await host.callCallbackFunction("bananaMailReply", payload: "{\"hang\":true}")
        }
        try await Task.sleep(for: .milliseconds(25))
        hangingTask.cancel()
        do {
            _ = try await hangingTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        }
        let stopped = await host.isStopped
        XCTAssertTrue(stopped)
    }
}
#endif
