#if !BANANA_PUBLIC
import Foundation

#if BANANA_AI
extension MailAIModel {
    @available(iOS 26.0, macOS 26.0, *)
    @MainActor
    static func current() -> MailAIModel {
        #if os(macOS)
        LocalModel.shared.refreshStatus()
        if let config = MacLocalInference.shared.resolvedConfiguration(), MacLocalInference.shared.memoryAllows(config) {
            return MailAIModel(provider: "mac-local", modelId: config.modelId, contextWindow: config.contextWindow,
                         maxTokens: config.maxTokens, includeVoiceExemplars: LocalModel.shared.tier != .compact && config.loraAdapterDirectory == nil,
                         generate: { try await MacLocalInference.shared.generate($0) })
        }
        #endif
        return MailAIModel(provider: "apple-foundation", includeVoiceExemplars: false,
                           generate: { try await AppleFoundationModel.generate($0) })
    }
}

@available(iOS 26.0, macOS 26.0, *)
extension MailPiReply {
    @MainActor
    private final class AccessGate {
        private(set) var denied: Error?
        private let check: @MainActor () throws -> Void

        init(_ check: @escaping @MainActor () throws -> Void) {
            self.check = check
        }

        func verify() throws {
            do {
                try check()
            } catch {
                denied = error
                throw error
            }
        }
    }

    @MainActor
    static func ownerCalendar(_ name: String, _ arguments: [String: Any]) async throws -> String {
        switch name {
        case "check_time": try await AssistantCapabilities.checkTime(arguments)
        case "find_free_time": try await AssistantCapabilities.freeTime(arguments)
        case "list_calendar_events": try await AssistantCapabilities.listCalendarEvents(arguments)
        default: throw AssistantFailure(message: "Banana couldn’t read the calendar.")
        }
    }

    @MainActor
    static func run(task: String, email: Email, tools: Tools, model: MailAIModel, thinking: MailAIThinking = .off,
                    reasoningBudget: Int? = nil, picker: Bool = true, checkAccess: @escaping @MainActor () throws -> Void = {}) async throws -> MailAIOutcome {
        guard let bootstrap = Bundle.main.url(forResource: "pi-bootstrap", withExtension: "js"),
              let script = Bundle.main.url(forResource: "pi-mail", withExtension: "js") else {
            throw Failure(message: "The mail assistant is unavailable.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pi-mail-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let passages = Passages()
        var tools = tools
        if tools.calendar == nil { tools.calendar = { name, arguments in try await ownerCalendar(name, arguments) } }
        let configured = tools
        let access = AccessGate(checkAccess)
        let host = AppleRuntimeHost(
            databasePath: directory.appendingPathComponent("pi.sqlite").path,
            toolHandler: { raw in
                let result = try await handle(raw, tools: configured, passages: passages, provider: model.provider)
                return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
            },
            modelHandler: { raw in
                try await access.verify()
                let answer = try await model.generate(raw)
                try await access.verify()
                return answer
            },
            completion: { _, _ in }
        )
        let emailLimit = model.provider == "apple-foundation" ? 1200 : 2400
        var request: [String: Any] = [
            "task": task, "provider": model.provider, "thinking": thinking.rawValue, "toolChoice": "required",
            "temperature": 0.4, "picker": picker,
            "email": ["subject": String(email.subject.prefix(300)), "from": email.from, "fromName": MailPiReply.normalizedSenderName(email.fromName) as Any,
                      "account": email.account, "to": email.to, "cc": email.cc,
                      "mode": email.mode.rawValue, "email": String(email.text.prefix(emailLimit))],
        ]
        if let id = model.modelId { request["modelId"] = id }
        if let window = model.contextWindow { request["contextWindow"] = window }
        if let tokens = model.maxTokens { request["maxTokens"] = tokens }
        if let reasoningBudget, thinking != .off { request["reasoningBudget"] = reasoningBudget }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        do {
            try await host.load(bootstrap: bootstrap, script: script)
            let raw = try await host.callCallbackFunction(
                "bananaMailReply",
                payload: json,
                missingMessage: "The mail assistant is unavailable."
            )
            await host.stop()
            try Task.checkCancellation()
            if let denied = access.denied { throw denied }
            guard let object = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                throw Failure(message: "Banana couldn’t write that")
            }
            return try decode(object)
        } catch let error as CancellationError {
            await host.stop()
            throw error
        } catch {
            await host.stop()
            if let denied = access.denied { throw denied }
            if error is Failure { throw error }
            throw Failure(message: AppleRuntimeHost.errorMessage(error))
        }
    }
}
#endif
#endif
