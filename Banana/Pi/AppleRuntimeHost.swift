#if BANANA_AI
import Foundation
import JavaScriptCore
import os
import Security
import SQLite3
import FoundationModels

private struct DatabaseFailure: LocalizedError {
    let code: Int32
    let message: String
    var errorDescription: String? { message }
}

private final class HostDatabase {
    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws {
        let status = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot allocate SQLite handle"
            if let handle { sqlite3_close(handle) }
            handle = nil
            throw DatabaseFailure(code: status, message: message)
        }
        do {
            try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=5000")
        } catch {
            if let handle { sqlite3_close(handle) }
            handle = nil
            throw error
        }
    }

    deinit { if let handle { sqlite3_close_v2(handle) } }

    func close() throws {
        guard let handle else { return }
        let status = sqlite3_close(handle)
        guard status == SQLITE_OK else { throw failure(status) }
        self.handle = nil
    }

    private func failure(_ code: Int32) -> DatabaseFailure {
        DatabaseFailure(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite database is closed")
    }

    private func execute(_ sql: String) throws {
        guard let handle else { throw failure(SQLITE_MISUSE) }
        let status = sqlite3_exec(handle, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw failure(status) }
    }

    func query(_ sql: String, parameters: String, mode: String) throws -> [[String: Any]] {
        guard let handle else { throw failure(SQLITE_MISUSE) }
        if mode == "exec" { try execute(sql); return [] }
        guard let values = try JSONSerialization.jsonObject(with: Data(parameters.utf8)) as? [[String: Any]] else {
            throw DatabaseFailure(code: SQLITE_MISMATCH, message: "Invalid SQLite parameters")
        }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw failure(prepared) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == values.count else {
            throw DatabaseFailure(code: SQLITE_RANGE, message: "Incorrect SQLite parameter count")
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch value["type"] as? String {
            case "null": status = sqlite3_bind_null(statement, index)
            case "integer":
                guard let text = value["value"] as? String, let integer = Int64(text) else {
                    throw DatabaseFailure(code: SQLITE_RANGE, message: "SQLite integer outside signed 64-bit range")
                }
                status = sqlite3_bind_int64(statement, index, integer)
            case "real":
                guard let real = value["value"] as? Double, real.isFinite else {
                    throw DatabaseFailure(code: SQLITE_MISMATCH, message: "Invalid SQLite number")
                }
                status = sqlite3_bind_double(statement, index, real)
            case "text":
                guard let text = value["value"] as? String else { throw failure(SQLITE_MISMATCH) }
                status = text.withCString { pointer in
                    sqlite3_bind_text(statement, index, pointer, Int32(text.utf8.count), transient)
                }
            case "blob":
                guard let bytes = value["value"] as? [UInt8] else { throw failure(SQLITE_MISMATCH) }
                if bytes.isEmpty { status = sqlite3_bind_zeroblob(statement, index, 0) }
                else { status = bytes.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), transient) } }
            default: throw DatabaseFailure(code: SQLITE_MISMATCH, message: "Unsupported SQLite binding")
            }
            guard status == SQLITE_OK else { throw failure(status) }
        }
        var rows: [[String: Any]] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            var row: [String: Any] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let key = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_NULL: row[key] = ["type": "null"]
                case SQLITE_INTEGER: row[key] = ["type": "integer", "value": String(sqlite3_column_int64(statement, index))]
                case SQLITE_FLOAT: row[key] = ["type": "real", "value": sqlite3_column_double(statement, index)]
                case SQLITE_TEXT:
                    let count = Int(sqlite3_column_bytes(statement, index))
                    let text = String(decoding: UnsafeBufferPointer(start: sqlite3_column_text(statement, index), count: count), as: UTF8.self)
                    row[key] = ["type": "text", "value": text]
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, index))
                    let bytes = count == 0 ? [] : Array(UnsafeBufferPointer(start: sqlite3_column_blob(statement, index)?.assumingMemoryBound(to: UInt8.self), count: count))
                    row[key] = ["type": "blob", "value": bytes]
                default: throw failure(SQLITE_MISMATCH)
                }
            }
            rows.append(row)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw failure(status) }
        return rows
    }
}

@MainActor
private final class HostPerformanceTracker {
    private var turn: PerformanceTelemetry.Interval?

    nonisolated init() {}

    func beginTurn() {
        guard turn == nil else { return }
        turn = PerformanceTelemetry.shared.begin("turn")
    }

    func finishTurn(outcome: String, modelCalls: Int, toolCalls: Int) {
        guard let current = turn else { return }
        PerformanceTelemetry.shared.finish(current, outcome: outcome, counts: ["modelCalls": modelCalls, "toolCalls": toolCalls])
        turn = nil
    }
}

actor AppleRuntimeHost {
    final class PreviewOrigin: Decodable, Sendable {
        let conversation: String
        let input: String

        func matches(conversation: String?, input: String?) -> Bool {
            !self.conversation.isEmpty && !self.input.isEmpty && self.conversation == conversation && self.input == input
        }
    }

    typealias AsyncHandler = @Sendable (String) async throws -> String
    typealias ModelHandler = @Sendable (String, PreviewOrigin?) async throws -> String
    typealias ModelStatusHandler = @Sendable () -> [String: Any]
    typealias EventHandler = @Sendable (String) -> Void
    typealias CompletionHandler = @Sendable (String, Bool) -> Void

    private let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let databasePath: String
    private var context: JSContext?
    var resources: [String: Int] { ["databases": databases.count, "timers": timers.count, "modelRequests": modelRequests.count] }
    private let toolHandler: AsyncHandler?
    private let modelHandler: ModelHandler?
    private let modelStatusHandler: ModelStatusHandler?
    private let eventHandler: EventHandler?
    private let performanceTracker = HostPerformanceTracker()
    private var performanceTurnActive = false
    private var performanceModelCalls = 0
    private var performanceToolCalls = 0

    private var toolRequests: [Int: Task<Void, Never>] = [:]
    private var toolCallbacks: [Int: JSValue] = [:]
    private var commandReplies: [Int: (Result<String, Error>) -> Void] = [:]
    private var commandID = 0
    private var databases: [Int: HostDatabase] = [:]
    private var databaseID = 0
    private var timers: [Int: DispatchSourceTimer] = [:]
    private var timerID = 0
    private var reportedErrors: [String] = []
    private var modelRequests: [Int: Task<Void, Never>] = [:]
    private var modelCallbacks: [Int: JSValue] = [:]
    private var modelRequestID = 0
    private let started = DispatchTime.now().uptimeNanoseconds
    private var ended = false
    var isStopped: Bool { ended }
    var hasPendingRequests: Bool { !commandReplies.isEmpty || !modelRequests.isEmpty || !toolRequests.isEmpty }
    private let completion: CompletionHandler

    init(
        databasePath: String,
        toolHandler: AsyncHandler? = nil,
        modelHandler: ModelHandler? = nil,
        modelStatusHandler: ModelStatusHandler? = nil,
        eventHandler: EventHandler? = nil,
        completion: @escaping CompletionHandler
    ) {
        self.queue = DispatchSerialQueue(label: "com.banana.pi.runtime-host", qos: .userInitiated)
        self.databasePath = databasePath
        self.toolHandler = toolHandler
        self.modelHandler = modelHandler
        self.modelStatusHandler = modelStatusHandler
        self.eventHandler = eventHandler
        self.completion = completion
    }

    deinit {
        for timer in timers.values { timer.cancel() }
    }

    func installGlobal(_ name: String, value: Any) throws {
        try ensureContext().setObject(value, forKeyedSubscript: name as NSString)
    }

    nonisolated static func errorMessage(_ error: Error) -> String {
        AssistantFailure.message(for: error)
    }

    private nonisolated static func encodeEnvelope(_ result: [String: Any]) -> String {
        do { return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self) }
        catch { return "{\"ok\":false,\"error\":{\"code\":0,\"message\":\"Host JSON encoding failed\"}}" }
    }

    private nonisolated static func encodeError(_ error: Error) -> String {
        if let failure = error as? DatabaseFailure {
            return encodeEnvelope(["ok": false, "error": ["code": failure.code, "message": failure.message]])
        }
        return encodeEnvelope(["ok": false, "error": ["code": 0, "message": errorMessage(error)]])
    }

    private func envelope(_ operation: () throws -> Any) -> String {
        do { return Self.encodeEnvelope(["ok": true, "value": try operation()]) }
        catch { return Self.encodeError(error) }
    }

    private func performanceState(_ raw: String) {
        guard let state = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
              let busy = state["busy"] as? Bool else { return }
        if busy, !performanceTurnActive {
            performanceTurnActive = true
            performanceModelCalls = 0
            performanceToolCalls = 0
            let tracker = performanceTracker
            Task { @MainActor in tracker.beginTurn() }
        } else if !busy, performanceTurnActive {
            performanceTurnActive = false
            let outcome = state["error"] is String ? "failure" : "success"
            let modelCalls = performanceModelCalls
            let toolCalls = performanceToolCalls
            let tracker = performanceTracker
            Task { @MainActor in tracker.finishTurn(outcome: outcome, modelCalls: modelCalls, toolCalls: toolCalls) }
        }
    }

    private func ensureContext() throws -> JSContext {
        if let context { return context }
        if !databasePath.isEmpty && databasePath != ":memory:" {
            let parent = URL(filePath: databasePath).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        guard let created = JSContext() else {
            throw DatabaseFailure(code: 0, message: "Cannot create JavaScriptCore context")
        }
        self.context = created
        install(on: created, databasePath: databasePath)
        return created
    }

    private func scheduleTimer(callback: JSValue, milliseconds: Double) -> Int {
        guard !ended else { return 0 }
        timerID += 1
        let id = timerID
        let clampedMilliseconds = milliseconds.isFinite ? min(max(milliseconds, 0.1), 86_400_000) : 0.1
        let delayNanoseconds = Int(clampedMilliseconds * 1_000_000)
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + .nanoseconds(delayNanoseconds))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.assumeIsolated { host in
                guard let active = host.timers.removeValue(forKey: id) else { return }
                active.cancel()
                guard !host.ended else { return }
                callback.call(withArguments: [])
            }
        }
        timers[id] = source
        source.resume()
        return id
    }

    private func startModelRequest(_ request: String, callback: JSValue, origin: PreviewOrigin?) -> Int {
        guard !ended else { return 0 }
        modelRequestID += 1
        let id = modelRequestID
        performanceModelCalls += 1
        let handler = modelHandler
        modelCallbacks[id] = callback
        modelRequests[id] = Task.detached { [weak self] in
            let interval = await MainActor.run { PerformanceTelemetry.shared.begin("model") }
            var outcome = "failure"
            var outputBytes: Int?
            let result: String
            do {
                let generated: String
                if let handler { generated = try await handler(request, origin) }
                else { generated = try await AppleFoundationModel.generate(request) }
                result = "{\"ok\":true,\"value\":" + generated + "}"
                outcome = "success"
                outputBytes = generated.utf8.count
            } catch {
                let errorObject: [String: Any] = ["ok": false, "error": ["code": "native-model", "message": Self.errorMessage(error)]]
                result = String(decoding: (try? JSONSerialization.data(withJSONObject: errorObject)) ?? Data("{}".utf8), as: UTF8.self)
            }
            let cancelled = Task.isCancelled
            await MainActor.run { [outcome, outputBytes] in
                PerformanceTelemetry.shared.finish(interval, name: PerformanceSummary.providerModel(request), outcome: cancelled ? "cancelled" : outcome,
                    inputBytes: request.utf8.count, outputBytes: outputBytes)
            }
            await self?.deliverModelResult(id: id, result: result, cancelled: cancelled)
        }
        return id
    }

    private func deliverModelResult(id: Int, result: String, cancelled: Bool) {
        modelRequests.removeValue(forKey: id)
        let callback = modelCallbacks.removeValue(forKey: id)
        guard !ended, !cancelled, let callback else { return }
        callback.call(withArguments: [result])
    }

    private func startToolRequest(_ request: String, callback: JSValue) -> Int {
        guard !ended else { return 0 }
        modelRequestID += 1
        let id = modelRequestID
        performanceToolCalls += 1
        let handler = toolHandler
        toolCallbacks[id] = callback
        toolRequests[id] = Task.detached { [weak self] in
            let interval = await MainActor.run { PerformanceTelemetry.shared.begin("tool") }
            var outcome = "failure"
            var outputBytes: Int?
            let result: String
            do {
                try Task.checkCancellation()
                guard let handler else { throw DatabaseFailure(code: 0, message: "Banana tools are unavailable") }
                let output = try await handler(request)
                result = "{\"ok\":true,\"value\":" + output + "}"
                let value = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any]
                outcome = value?["isError"] as? Bool == true ? "failure" : "success"
                outputBytes = output.utf8.count
            } catch {
                result = Self.encodeError(error)
            }
            let cancelled = Task.isCancelled
            await MainActor.run { [outcome, outputBytes] in
                PerformanceTelemetry.shared.finish(interval, name: PerformanceSummary.tool(request),
                    outcome: cancelled ? "cancelled" : outcome, inputBytes: request.utf8.count, outputBytes: outputBytes)
            }
            await self?.deliverToolResult(id: id, result: result, cancelled: cancelled)
        }
        return id
    }

    private func deliverToolResult(id: Int, result: String, cancelled: Bool) {
        toolRequests.removeValue(forKey: id)
        let callback = toolCallbacks.removeValue(forKey: id)
        guard !ended, !cancelled, let callback else { return }
        callback.call(withArguments: [result])
    }

    private func install(on context: JSContext, databasePath: String) {
        let log: @convention(block) (String) -> Void = { print($0) }
        let report: @convention(block) (String) -> Void = { [weak self] error in
            self?.assumeIsolated { host in
                host.reportedErrors.append(error)
                print("Pi host error: \(error)")
            }
        }
        let errors: @convention(block) () -> String = { [weak self] in
            guard let self else { return "[]" }
            return self.assumeIsolated { host in
                String(decoding: (try? JSONEncoder().encode(host.reportedErrors)) ?? Data("[]".utf8), as: UTF8.self)
            }
        }
        let monotonic: @convention(block) () -> Double = { [weak self] in
            guard let self else { return 0 }
            return Double(DispatchTime.now().uptimeNanoseconds - self.started) / 1_000_000
        }
        let random: @convention(block) (Int) -> String = { count in
            guard count >= 0, count <= 65536 else { return "{\"error\":\"Invalid random byte count\"}" }
            var bytes = [UInt8](repeating: 0, count: count)
            guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return "{\"error\":\"Secure random failed\"}" }
            return String(decoding: (try? JSONEncoder().encode(bytes)) ?? Data("[]".utf8), as: UTF8.self)
        }
        let open: @convention(block) (String) -> String = { [weak self] path in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                host.envelope {
                    host.databaseID += 1
                    host.databases[host.databaseID] = try HostDatabase(path: path)
                    return host.databaseID
                }
            }
        }
        let query: @convention(block) (Int, String, String, String) -> String = { [weak self] id, sql, parameters, mode in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                host.envelope {
                    guard let database = host.databases[id] else { throw DatabaseFailure(code: SQLITE_MISUSE, message: "SQLite database is closed") }
                    return try database.query(sql, parameters: parameters, mode: mode)
                }
            }
        }
        let close: @convention(block) (Int) -> String = { [weak self] id in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                host.envelope {
                    try host.databases[id]?.close()
                    host.databases.removeValue(forKey: id)
                    return NSNull()
                }
            }
        }
        let timer: @convention(block) (JSValue, Double) -> Int = { [weak self] callback, milliseconds in
            guard let self else { return 0 }
            return self.assumeIsolated { host in
                host.scheduleTimer(callback: callback, milliseconds: milliseconds)
            }
        }
        let clear: @convention(block) (Int) -> Void = { [weak self] id in
            self?.assumeIsolated { host in
                host.timers.removeValue(forKey: id)?.cancel()
            }
        }
        let done: @convention(block) (String, Bool) -> Void = { [weak self] text, passed in
            self?.assumeIsolated { host in
                host.finish(text, passed: passed)
            }
        }
        let publishWake: @convention(block) (String) -> String = { [weak self] json in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                host.envelope {
                    let data = Data(json.utf8)
                    guard let wake = try JSONSerialization.jsonObject(with: data) as? [String: Any], wake["active"] is Bool else {
                        throw DatabaseFailure(code: 0, message: "Invalid Pi wake hint")
                    }
                    try data.write(to: URL(filePath: databasePath + ".wake.json"), options: .atomic)
                    return true
                }
            }
        }
        let readWake: @convention(block) () -> String = { [weak self] in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                host.envelope {
                    try JSONSerialization.jsonObject(with: Data(contentsOf: URL(filePath: databasePath + ".wake.json")))
                }
            }
        }
        let hostResources: @convention(block) () -> String = { [weak self] in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                host.envelope { ["databases": host.databases.count, "timers": host.timers.count, "modelRequests": host.modelRequests.count] }
            }
        }
        let modelStatus: @convention(block) () -> String = { [weak self] in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                String(decoding: (try? JSONSerialization.data(withJSONObject: host.modelStatusHandler?() ?? AppleFoundationModel.availability())) ?? Data("{}".utf8), as: UTF8.self)
            }
        }
        let modelSchema: @convention(block) (String) -> String = { [weak self] json in
            guard let self else { return "{}" }
            return self.assumeIsolated { host in
                host.envelope {
                    guard let schema = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
                        throw DatabaseFailure(code: 0, message: "Invalid schema object")
                    }
                    _ = try GenerationSchema(root: AppleFoundationModel.schema(schema, name: "contract"), dependencies: [])
                    return true
                }
            }
        }
        let modelStart: @convention(block) (String, JSValue, JSValue) -> Int = { [weak self] request, callback, preview in
            guard let self else { return 0 }
            return self.assumeIsolated { host in
                let metadata = preview.isString ? preview.toString() ?? "" : ""
                let origin = metadata.isEmpty ? nil : try? JSONDecoder().decode(PreviewOrigin.self, from: Data(metadata.utf8))
                return host.startModelRequest(request, callback: callback, origin: origin)
            }
        }
        let modelCancel: @convention(block) (Int) -> Void = { [weak self] id in
            self?.assumeIsolated { host in
                host.modelCallbacks.removeValue(forKey: id)
                host.modelRequests.removeValue(forKey: id)?.cancel()
            }
        }
        let toolStart: @convention(block) (String, JSValue) -> Int = { [weak self] request, callback in
            guard let self else { return 0 }
            return self.assumeIsolated { host in
                host.startToolRequest(request, callback: callback)
            }
        }
        let toolCancel: @convention(block) (Int) -> Void = { [weak self] id in
            self?.assumeIsolated { host in
                host.toolCallbacks.removeValue(forKey: id)
                host.toolRequests.removeValue(forKey: id)?.cancel()
            }
        }
        let currentClock: @convention(block) () -> String = {
            let now = Date()
            let zone = TimeZone.autoupdatingCurrent
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = zone
            formatter.dateFormat = "yyyy-MM-dd"
            let value: [String: Any] = ["date": formatter.string(from: now),
                "instant": now.ISO8601Format(), "timeZone": zone.identifier,
                "utcOffsetSeconds": zone.secondsFromGMT(for: now)]
            return String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
        }
        let agentEvent: @convention(block) (String) -> Void = { [weak self] event in
            self?.assumeIsolated { host in
                host.performanceState(event)
                host.eventHandler?(event)
            }
        }
        for (name, value) in ["nativeLog": log as Any, "nativeReportError": report, "nativeReportedErrors": errors,
                              "nativeMonotonicMilliseconds": monotonic, "nativeRandom": random,
                              "nativeDatabaseOpen": open, "nativeDatabaseQuery": query, "nativeDatabaseClose": close,
                              "nativeSetTimeout": timer, "nativeClearTimeout": clear, "nativeDone": done,
                              "nativeModelStatus": modelStatus, "nativeModelStart": modelStart, "nativeModelCancel": modelCancel,
                              "nativeModelValidateSchema": modelSchema, "nativePublishWake": publishWake,
                              "nativeReadWake": readWake, "nativeHostResources": hostResources,
                              "nativeCurrentClock": currentClock, "nativeToolStart": toolStart, "nativeToolCancel": toolCancel, "nativeAgentEvent": agentEvent] {
            context.setObject(value, forKeyedSubscript: name as NSString)
        }
        context.setObject(databasePath, forKeyedSubscript: "nativeDatabasePath" as NSString)
        context.exceptionHandler = { [weak self] _, error in
            self?.assumeIsolated { host in
                host.finish("JavaScript exception: \(error?.toString() ?? "unknown")\n\(error?.forProperty("stack")?.toString() ?? "")", passed: false)
            }
        }
    }

    func start(sourceDirectory: URL, bundleURL: URL, runProof: Bool = true) throws {
        let context = try ensureContext()
        context.evaluateScript(try String(contentsOf: sourceDirectory.appending(path: "bootstrap.js"), encoding: .utf8))
        if !ended { context.evaluateScript(try String(contentsOf: bundleURL, encoding: .utf8)) }
        if !ended && runProof { context.evaluateScript("runPiSmoke().then(r => nativeDone(JSON.stringify(r), r.passed), e => nativeDone(String(e) + '\\n' + e.stack, false))") }
    }

    func load(bootstrap: URL, script: URL, nativeAgentConfiguration: String? = nil) throws {
        let context = try ensureContext()
        if let nativeAgentConfiguration {
            context.setObject(nativeAgentConfiguration, forKeyedSubscript: "nativeAgentConfiguration" as NSString)
        }
        context.evaluateScript(try String(contentsOf: bootstrap, encoding: .utf8))
        if !ended { context.evaluateScript(try String(contentsOf: script, encoding: .utf8)) }
        if ended { throw DatabaseFailure(code: 0, message: "The assistant could not start.") }
    }

    func setForeground(_ active: Bool, completion: @escaping CompletionHandler) {
        guard !ended, let context else { completion("Pi runtime is stopped", false); return }
        guard let function = context.objectForKeyedSubscript("piSetForeground"), !function.isUndefined else {
            completion("", true)
            return
        }
        let done: @convention(block) (String, Bool) -> Void = { result, passed in
            completion(result, passed)
        }
        function.call(withArguments: [active, done])
    }

    func request(_ operation: String, payload: String = "{}") async throws -> String {
        guard operation == "send" else { return try await invokeCommand(operation, payload: payload) }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await invokeCommand(operation, payload: payload, cancelled: { cancelled.withLock { $0 } })
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private func invokeCommand(_ operation: String, payload: String, cancelled: (@convention(block) () -> Bool)? = nil) async throws -> String {
        guard !ended, let context, let function = context.objectForKeyedSubscript("bananaAgentCommand"), !function.isUndefined else {
            throw DatabaseFailure(code: 0, message: "The assistant runtime is unavailable")
        }
        commandID += 1
        let id = commandID
        return try await withCheckedThrowingContinuation { continuation in
            commandReplies[id] = { result in
                continuation.resume(with: result)
            }
            let reply: @convention(block) (String, Bool) -> Void = { [weak self] result, passed in
                self?.assumeIsolated { host in
                    let outcome: Result<String, Error> = passed ? .success(result) : .failure(DatabaseFailure(code: 0, message: result))
                    host.commandReplies.removeValue(forKey: id)?(outcome)
                }
            }
            if let cancelled {
                function.call(withArguments: [operation, payload, reply, cancelled])
            } else {
                function.call(withArguments: [operation, payload, reply])
            }
        }
    }

    func callCallbackFunction(_ name: String, payload: String, missingMessage: String = "The assistant runtime is unavailable") async throws -> String {
        try Task.checkCancellation()
        guard !ended, let context, let function = context.objectForKeyedSubscript(name), !function.isUndefined else {
            throw DatabaseFailure(code: 0, message: missingMessage)
        }
        commandID += 1
        let id = commandID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if ended || Task.isCancelled {
                    continuation.resume(throwing: Task.isCancelled ? CancellationError() : DatabaseFailure(code: 0, message: "The assistant runtime stopped"))
                    return
                }
                commandReplies[id] = { result in
                    continuation.resume(with: result)
                }
                let done: @convention(block) (String) -> Void = { [weak self] result in
                    self?.assumeIsolated { host in
                        host.commandReplies.removeValue(forKey: id)?(.success(result))
                    }
                }
                function.call(withArguments: [payload, done])
            }
        } onCancel: {
            Task { await self.cancelCallback(id: id) }
        }
    }

    private func cancelCallback(id: Int) {
        if let reply = commandReplies.removeValue(forKey: id) {
            reply(.failure(CancellationError()))
        }
        stop()
    }

    private func cancelNativeWork(reason: String) {
        if performanceTurnActive {
            performanceTurnActive = false
            let modelCalls = performanceModelCalls
            let toolCalls = performanceToolCalls
            let tracker = performanceTracker
            Task { @MainActor in tracker.finishTurn(outcome: "cancelled", modelCalls: modelCalls, toolCalls: toolCalls) }
        }
        for request in modelRequests.values { request.cancel() }
        modelRequests.removeAll()
        modelCallbacks.removeAll()
        for request in toolRequests.values { request.cancel() }
        toolRequests.removeAll()
        toolCallbacks.removeAll()
        let replies = Array(commandReplies.values)
        commandReplies.removeAll()
        for reply in replies { reply(.failure(DatabaseFailure(code: 0, message: reason))) }
    }

    private func finish(_ text: String, passed: Bool) {
        guard !ended else { return }
        ended = true
        cancelNativeWork(reason: passed ? "The assistant runtime stopped" : text)
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        completion(text, passed)
    }

    func stop() {
        ended = true
        cancelNativeWork(reason: "The assistant runtime stopped")
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        for database in databases.values { try? database.close() }
        databases.removeAll()
        context = nil
    }
}

#endif
