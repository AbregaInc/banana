#if !BANANA_PUBLIC
import Foundation

// The app-only half of MailPiReply: the model choice and the dedicated Pi runtime. The pure half
// (tools, outcome) is in MailPiReply.swift, which the unit tests also compile.
#if BANANA_AI
extension MailAIModel {
    /// The local Mac model when it is configured and memory admits it, else Apple's on-device model.
    @available(iOS 26.0, macOS 26.0, *)
    @MainActor
    static func current() -> MailAIModel {
        #if os(macOS)
        LocalModel.shared.refreshStatus()
        if let config = MacLocalInference.shared.resolvedConfiguration(), MacLocalInference.shared.memoryAllows(config) {
            return MailAIModel(provider: "mac-local", modelId: config.modelId, contextWindow: config.contextWindow,
                         maxTokens: config.maxTokens, generate: { try await MacLocalInference.shared.generate($0) })
        }
        #endif
        return MailAIModel(provider: "apple-foundation", generate: { try await AppleFoundationModel.generate($0) })
    }
}

@available(iOS 26.0, macOS 26.0, *)
extension MailPiReply {
    private final class Pending {
        var continuation: CheckedContinuation<String, Error>?
        func resume(_ result: Result<String, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(with: result)
        }
    }

    /// The owner's included Google calendars, as the assistant reads them.
    @MainActor
    static func ownerCalendar(_ name: String, _ arguments: [String: Any]) async throws -> String {
        switch name {
        case "check_time": try await AssistantCapabilities.checkTime(arguments)
        case "find_free_time": try await AssistantCapabilities.freeTime(arguments)
        case "list_calendar_events": try await AssistantCapabilities.listCalendarEvents(arguments)
        default: throw AssistantFailure(message: "Banana couldn’t read the calendar.")
        }
    }

    /// Run one reply on a dedicated Pi runtime (own JavaScriptCore context, temporary database path).
    @MainActor
    static func run(task: String, email: Email, tools: Tools, model: MailAIModel, thinking: MailAIThinking = .off,
                    reasoningBudget: Int? = nil, picker: Bool = true, checkAccess: @escaping () throws -> Void = {}) async throws -> MailAIOutcome {
        guard let bootstrap = Bundle.main.url(forResource: "pi-bootstrap", withExtension: "js"),
              let script = Bundle.main.url(forResource: "pi-mail", withExtension: "js") else {
            throw Failure(message: "The mail assistant is unavailable.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pi-mail-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pending = Pending()
        let host = try AppleRuntimeHost(databasePath: directory.appendingPathComponent("pi.sqlite").path) { text, _ in
            pending.resume(.failure(Failure(message: text)))
        }
        defer { host.stop() }
        let passages = Passages()
        var tools = tools
        if tools.calendar == nil { tools.calendar = { name, arguments in try await ownerCalendar(name, arguments) } }
        let configured = tools
        host.toolHandler = { raw in
            let result = try await handle(raw, tools: configured, passages: passages, provider: model.provider)
            return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
        }
        // An access failure ends the reply with that error, not a model failure.
        var denied: Error?
        host.modelHandler = { raw in
            do { try checkAccess() } catch { denied = error; throw error }
            let answer = try await model.generate(raw)
            do { try checkAccess() } catch { denied = error; throw error }
            return answer
        }
        try host.load(bootstrap: bootstrap, script: script)
        let emailLimit = model.provider == "apple-foundation" ? 1200 : 2400
        var request: [String: Any] = [
            "task": task, "provider": model.provider, "thinking": thinking.rawValue, "toolChoice": "required",
            "temperature": 0.4, "picker": picker,
            "email": ["subject": String(email.subject.prefix(300)), "from": email.from, "fromName": email.fromName as Any,
                      "account": email.account, "to": email.to, "cc": email.cc,
                      "mode": email.mode.rawValue, "email": String(email.text.prefix(emailLimit))],
        ]
        if let id = model.modelId { request["modelId"] = id }
        if let window = model.contextWindow { request["contextWindow"] = window }
        if let tokens = model.maxTokens { request["maxTokens"] = tokens }
        if let reasoningBudget, thinking != .off { request["reasoningBudget"] = reasoningBudget }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        guard let function = host.context.objectForKeyedSubscript("bananaMailReply"), !function.isUndefined else {
            throw Failure(message: "The mail assistant is unavailable.")
        }
        let raw: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.continuation = continuation
                let done: @convention(block) (String) -> Void = { pending.resume(.success($0)) }
                function.call(withArguments: [json, done])
            }
        } onCancel: {
            Task { @MainActor in host.stop(); pending.resume(.failure(CancellationError())) }
        }
        try Task.checkCancellation()
        if let denied { throw denied }
        guard let object = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            throw Failure(message: "Banana couldn’t write that")
        }
        return try decode(object)
    }
}
#endif
#endif
