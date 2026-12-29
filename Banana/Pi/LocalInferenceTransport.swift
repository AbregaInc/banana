#if BANANA_AI
import Foundation

enum LocalInferenceTransport {
    enum Backend { case worker, mlxServe }

    enum EmptyResponseError: LocalizedError, Equatable {
        case empty
        case reasoningOnly

        var errorDescription: String? {
            switch self {
            case .empty: "The local model returned an empty response."
            case .reasoningOnly: "The local model returned reasoning without an answer."
            }
        }
    }

    enum ToolRecoveryError: LocalizedError, Equatable {
        case leakedToolMarkup(toolName: String?)
        case malformedToolArguments(toolName: String?)
        case missingRequiredToolCall
        case disallowedToolCall(toolName: String)

        var errorDescription: String? {
            switch self {
            case .leakedToolMarkup: "The local model returned unparsed tool call markup."
            case .malformedToolArguments: "The local model returned malformed tool arguments."
            case .missingRequiredToolCall: "The local model did not return a required tool call."
            case .disallowedToolCall(let toolName): "The local model called unavailable tool \(toolName)."
            }
        }
    }

    static func containsRawToolCallMarkup(_ text: String) -> Bool {
        let markers = ["<|tool_call>", "<tool_call>", "<tool_call|>", "</tool_call>", "<|call:"]
        return markers.contains { text.contains($0) }
    }

    static func extractMarkupToolName(from text: String) -> String? {
        guard containsRawToolCallMarkup(text) else { return nil }
        let patterns = [#"call:([A-Za-z0-9_]+)"#, #""name"\s*:\s*"([A-Za-z0-9_]+)""#]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let range = Range(match.range(at: 1), in: text) {
                return String(text[range])
            }
        }
        return nil
    }

    static func mlxServeModelFlags(forModelType modelType: String) -> [String] {
        let normalized = modelType.lowercased()
        if normalized.hasPrefix("gemma4") {
            return ["--kv-quant", "8"]
        }
        if normalized.hasPrefix("qwen3_5") || normalized.hasPrefix("qwen4") {
            return ["--prefill-chunk", "512", "--ssm-checkpoint-stride", "512"]
        }
        if normalized.hasPrefix("inkling2") {
            return ["--kv-quant", "8", "--prefill-chunk", "512", "--ssm-checkpoint-stride", "512"]
        }
        if normalized.hasPrefix("lfm2") {
            return ["--prefill-chunk", "256", "--ssm-checkpoint-stride", "256"]
        }
        return []
    }

    static func permitsLivePreview(_ input: [String: Any]) -> Bool {
        input["withholdPreview"] as? Bool != true
    }

    static func pairedPayload(_ raw: String, recipient: String) throws -> String {
        guard var input = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let granted = input.removeValue(forKey: "pairedRecipient") as? String,
              !granted.isEmpty, granted == recipient else {
            throw AssistantFailure(message: "This conversation can only use its approved recipient.")
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
    }

    static func payload(_ request: [String: Any], serverModel: String, maxTokens: Int,
                        temperature: Double = 0.6, topP: Double = 0.95, topK: Int = 20,
                        backend: Backend = .worker, schemaName: String = "composer_step",
                        stream: Bool = false) throws -> [String: Any] {
        let temperature = request["temperature"] as? Double ?? temperature
        guard temperature.isFinite, temperature >= 0, topP.isFinite, topP > 0, topP <= 1, topK >= 0 else {
            throw AssistantFailure(message: "Invalid local sampling settings.")
        }
        guard let instructions = request["instructions"] as? String,
              let tools = request["tools"] as? [[String: Any]],
              let source = request["messages"] as? [[String: Any]] else {
            throw AssistantFailure(message: "Invalid local inference request.")
        }
        var messages: [[String: Any]] = [["role": "system", "content": instructions]]
        for item in source {
            switch item["role"] as? String {
            case "user":
                guard let text = item["text"] as? String else { throw AssistantFailure(message: "Invalid user message.") }
                messages.append(["role": "user", "content": text])
            case "assistant":
                guard let content = item["content"] as? [[String: Any]] else { throw AssistantFailure(message: "Invalid assistant message.") }
                var texts: [String] = [], thoughts: [String] = [], calls: [[String: Any]] = []
                for part in content {
                    switch part["type"] as? String {
                    case "text": texts.append(try string(part["text"]))
                    case "thinking": thoughts.append(try string(part["thinking"]))
                    case "toolCall":
                        guard let args = part["arguments"] as? [String: Any] else { throw AssistantFailure(message: "Invalid tool arguments.") }
                        let raw = String(decoding: try JSONSerialization.data(withJSONObject: args, options: .sortedKeys), as: UTF8.self)
                        calls.append(["id": try string(part["id"]), "type": "function", "function": ["name": try string(part["name"]), "arguments": raw]])
                    default: throw AssistantFailure(message: "Unsupported local model input block.")
                    }
                }
                var message: [String: Any] = ["role": "assistant", "content": texts.joined(separator: "\n")]
                if !thoughts.isEmpty { message["reasoning_content"] = thoughts.joined(separator: "\n") }
                if !calls.isEmpty { message["tool_calls"] = calls }
                messages.append(message)
            case "toolResult":
                let text = try string(item["text"])
                messages.append(["role": "tool", "tool_call_id": try string(item["toolCallId"]),
                                 "content": (item["isError"] as? Bool == true ? "Tool failed: " : "") + text])
            default: throw AssistantFailure(message: "Unsupported local model message role.")
            }
        }
        let reasoning = request["reasoning"] as? String ?? "off"
        guard ["off", "minimal", "low", "medium", "high", "xhigh"].contains(reasoning) else {
            throw AssistantFailure(message: "Unsupported local reasoning effort.")
        }
        let budget = request["maxTokens"] as? Int ?? maxTokens
        guard budget > 0 else { throw AssistantFailure(message: "Invalid response budget.") }
        let toolChoice = request["toolChoice"] as? String ?? "auto"
        guard ["auto", "required"].contains(toolChoice), toolChoice == "auto" || !tools.isEmpty else {
            throw AssistantFailure(message: "Unsupported local tool choice.")
        }
        var result: [String: Any] = ["model": serverModel, "messages": messages, "stream": stream,
            "max_tokens": min(budget, maxTokens), "temperature": temperature,
            "top_p": topP, "top_k": topK, "reasoning_effort": reasoning == "off" ? "none" : reasoning]
        if stream {
            result["stream_options"] = ["include_usage": true]
        }
        switch backend {
        case .worker:
            result["chat_template_kwargs"] = ["enable_thinking": reasoning != "off", "preserve_thinking": true]
        case .mlxServe:
            result["enable_thinking"] = reasoning != "off"
            if let raw = request["reasoningBudget"] {
                guard let thinkingBudget = raw as? Int, thinkingBudget > 0 else {
                    throw AssistantFailure(message: "Invalid reasoning budget.")
                }
                result["reasoning_budget_tokens"] = thinkingBudget
            }
        }
        if let schema = request["responseSchema"] as? [String: Any] {
            guard tools.isEmpty else { throw AssistantFailure(message: "Structured responses cannot execute tools.") }
            result["response_format"] = ["type": "json_schema", "json_schema": ["name": schemaName, "schema": schema]]
        }
        if !tools.isEmpty {
            result["tools"] = try tools.map { tool -> [String: Any] in
                guard let parameters = tool["parameters"] as? [String: Any] else { throw AssistantFailure(message: "Missing tool parameters.") }
                return ["type": "function", "function": ["name": try string(tool["name"]), "description": try string(tool["description"]), "parameters": parameters]]
            }
            result["tool_choice"] = toolChoice
            result["parallel_tool_calls"] = true
        }
        return result
    }

    static func toolRecoveryPayload(_ request: [String: Any], serverModel: String, maxTokens: Int,
                                    temperature: Double = 0.6, topP: Double = 0.95, topK: Int = 20,
                                    backend: Backend = .worker, preferredToolName: String? = nil) throws -> [String: Any]? {
        if request["responseSchema"] != nil { return nil }
        guard let instructions = request["instructions"] as? String,
              let allTools = request["tools"] as? [[String: Any]] else {
            throw AssistantFailure(message: "Invalid local inference request.")
        }
        guard !allTools.isEmpty else { return nil }
        let matchedTools: [[String: Any]]
        let requirePreferredTool: Bool
        if let preferredToolName,
           let exact = allTools.first(where: { ($0["name"] as? String) == preferredToolName }) {
            matchedTools = [exact]
            requirePreferredTool = true
        } else {
            matchedTools = allTools
            requirePreferredTool = false
        }
        let toolChoice = requirePreferredTool ? "required" : (request["toolChoice"] as? String ?? "auto")
        guard ["auto", "required"].contains(toolChoice) else {
            throw AssistantFailure(message: "Unsupported local tool choice.")
        }
        var variants: [[String: Any]] = []
        var descriptions: [String] = []
        for tool in matchedTools {
            let name = try string(tool["name"])
            let description = try string(tool["description"])
            guard let parameters = tool["parameters"] as? [String: Any] else {
                throw AssistantFailure(message: "Missing tool parameters.")
            }
            variants.append([
                "type": "object",
                "additionalProperties": false,
                "required": ["type", "name", "arguments"],
                "properties": [
                    "type": ["const": "tool_call"],
                    "name": ["const": name],
                    "arguments": parameters,
                ],
            ])
            descriptions.append("- \(name): \(description)")
        }
        if toolChoice == "auto" {
            variants.append([
                "type": "object",
                "additionalProperties": false,
                "required": ["type", "text"],
                "properties": [
                    "type": ["const": "text"],
                    "text": ["type": "string", "minLength": 1],
                ],
            ])
        }
        let schema: [String: Any]
        if backend == .mlxServe, toolChoice == "required", matchedTools.count > 1 {
            let toolNames = try matchedTools.map { try string($0["name"]) }
            schema = [
                "type": "object",
                "additionalProperties": false,
                "required": ["type", "name", "arguments"],
                "properties": [
                    "type": ["const": "tool_call"],
                    "name": ["type": "string", "enum": toolNames],
                    "arguments": ["type": "object"],
                ],
            ]
        } else {
            schema = variants.count == 1 ? variants[0] : ["anyOf": variants]
        }
        let catalog = descriptions.joined(separator: "\n")
        let guidance = toolChoice == "required"
            ? "\n\nAvailable tools:\n\(catalog)\n\nRespond ONLY with a single JSON object calling one of these tools: {\"type\":\"tool_call\",\"name\":\"<tool>\",\"arguments\":{...}}."
            : "\n\nAvailable tools:\n\(catalog)\n\nRespond ONLY with a single JSON object matching the response schema: either {\"type\":\"tool_call\",\"name\":\"<tool>\",\"arguments\":{...}} to call one of these tools, or {\"type\":\"text\",\"text\":\"...\"} to reply directly."
        var recovered = request
        recovered["instructions"] = instructions + guidance
        if var messages = recovered["messages"] as? [[String: Any]],
           (messages.last?["role"] as? String) == "toolResult" {
            messages.append([
                "role": "user",
                "text": "Return the next action as a single JSON object matching the response schema.",
            ])
            recovered["messages"] = messages
        }
        recovered["tools"] = [[String: Any]]()
        recovered.removeValue(forKey: "toolChoice")
        recovered["reasoning"] = "off"
        recovered.removeValue(forKey: "reasoningBudget")
        recovered["responseSchema"] = schema
        let recoveryMaxTokens = min(maxTokens, 768)
        return try payload(recovered, serverModel: serverModel, maxTokens: recoveryMaxTokens,
                           temperature: temperature, topP: topP, topK: topK,
                           backend: backend, schemaName: "tool_recovery")
    }

    static func content(_ response: [String: Any], hasTools: Bool = false, requiresToolCall: Bool = false,
                        allowedTools: Set<String> = []) throws -> String {
        let message = try validatedAssistantMessage(from: response, allowedFinishReasons: ["stop", "tool_calls"])
        if let calls = message["tool_calls"], !(calls is NSNull), !(calls is [[String: Any]]) {
            throw AssistantFailure(message: "The local model returned malformed tool calls.")
        }
        if let text = message["content"], !(text is NSNull), !(text is String) {
            throw AssistantFailure(message: "The local model returned unsupported response content.")
        }
        let rawCalls = message["tool_calls"] as? [[String: Any]] ?? []
        var content: [[String: Any]] = []
        appendReasoning(from: message, to: &content)
        if let text = message["content"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if rawCalls.isEmpty && hasTools && containsRawToolCallMarkup(text) {
                throw ToolRecoveryError.leakedToolMarkup(toolName: extractMarkupToolName(from: text))
            }
            content.append(["type": "text", "text": text])
        }
        for call in rawCalls {
            guard call["type"] as? String == "function", let function = call["function"] as? [String: Any], let raw = function["arguments"] as? String,
                  let args = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                let fnName = (call["function"] as? [String: Any])?["name"] as? String
                if hasTools, let fnName, !allowedTools.isEmpty, !allowedTools.contains(fnName) {
                    throw ToolRecoveryError.disallowedToolCall(toolName: fnName)
                }
                if hasTools {
                    throw ToolRecoveryError.malformedToolArguments(toolName: fnName)
                }
                throw AssistantFailure(message: "The local model returned malformed tool arguments.")
            }
            let name = try string(function["name"])
            if hasTools && !allowedTools.isEmpty && !allowedTools.contains(name) {
                throw ToolRecoveryError.disallowedToolCall(toolName: name)
            }
            content.append(["type": "toolCall", "id": try string(call["id"]), "name": name, "arguments": args])
        }
        guard content.contains(where: { $0["type"] as? String != "thinking" }) else {
            throw content.isEmpty ? EmptyResponseError.empty : EmptyResponseError.reasoningOnly
        }
        if hasTools && requiresToolCall && rawCalls.isEmpty {
            throw ToolRecoveryError.missingRequiredToolCall
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["content": content]), as: UTF8.self)
    }

    static func recoveredContent(_ response: [String: Any], request: [String: Any],
                                 makeID: () -> String = { "call_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24)) }) throws -> String {
        let message = try validatedAssistantMessage(from: response, allowedFinishReasons: ["stop"])
        if let text = message["content"], !(text is NSNull), !(text is String) {
            throw AssistantFailure(message: "The local model returned unsupported response content.")
        }
        guard let tools = request["tools"] as? [[String: Any]] else {
            throw AssistantFailure(message: "Invalid local inference request.")
        }
        let allowedTools = Set(tools.compactMap { $0["name"] as? String })
        let toolChoice = request["toolChoice"] as? String ?? "auto"
        var content: [[String: Any]] = []
        appendReasoning(from: message, to: &content)
        guard let raw = message["content"] as? String else {
            throw AssistantFailure(message: "The local model returned an invalid tool response.")
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw content.isEmpty ? EmptyResponseError.empty : EmptyResponseError.reasoningOnly
        }
        guard let envelope = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
              let kind = envelope["type"] as? String else {
            throw AssistantFailure(message: "The local model returned an invalid tool response.")
        }
        switch kind {
        case "tool_call":
            guard let name = envelope["name"] as? String, allowedTools.contains(name),
                  let arguments = envelope["arguments"] as? [String: Any] else {
                throw AssistantFailure(message: "The local model returned an invalid tool response.")
            }
            content.append(["type": "toolCall", "id": makeID(), "name": name, "arguments": arguments])
        case "text":
            guard toolChoice != "required",
                  let text = envelope["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !containsRawToolCallMarkup(text) else {
                throw AssistantFailure(message: "The local model returned an invalid tool response.")
            }
            content.append(["type": "text", "text": text])
        default:
            throw AssistantFailure(message: "The local model returned an invalid tool response.")
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["content": content]), as: UTF8.self)
    }

    private static func validatedAssistantMessage(from response: [String: Any], allowedFinishReasons: Set<String>) throws -> [String: Any] {
        guard let choices = response["choices"] as? [[String: Any]], choices.count == 1,
              let choice = choices.first, let message = choice["message"] as? [String: Any], message["role"] as? String == "assistant",
              let finish = choice["finish_reason"] as? String, allowedFinishReasons.contains(finish) else {
            throw AssistantFailure(message: "The local model did not finish its answer. No tool intent was accepted.")
        }
        return message
    }

    private static func appendReasoning(from message: [String: Any], to content: inout [[String: Any]]) {
        if let thought = [message["reasoning_content"], message["reasoning"]]
            .compactMap({ $0 as? String })
            .first(where: { !$0.isEmpty }) {
            content.append(["type": "thinking", "thinking": thought])
        }
    }

    private static func string(_ value: Any?) throws -> String {
        guard let text = value as? String else { throw AssistantFailure(message: "Missing local model text field.") }
        return text
    }

    struct StreamAccumulator {
        private struct PartialToolCall {
            var id: String?
            var type: String?
            var name: String?
            var arguments = ""
        }

        private(set) var text = ""
        private var reasoning = ""
        private var toolCalls: [Int: PartialToolCall] = [:]
        private(set) var finishReason: String?
        private(set) var completionTokens: Int?
        private(set) var promptTokens: Int?
        private(set) var cachedTokens: Int?
        private(set) var predictedTokensPerSecond: Double?
        private(set) var promptMs: Double?
        private(set) var predictedMs: Double?
        private var rawUsage: [String: Any]?
        private var rawTimings: [String: Any]?
        private(set) var sawDone = false

        var hasToolCalls: Bool { !toolCalls.isEmpty }
        var hasContentOrTools: Bool { !text.isEmpty || !reasoning.isEmpty || !toolCalls.isEmpty }

        mutating func ingest(sseLine rawLine: String) throws -> String? {
            let line = rawLine.trimmingCharacters(in: CharacterSet.newlines)
            if line.isEmpty || line.hasPrefix(":") || !line.hasPrefix("data:") {
                return nil
            }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload.isEmpty { return nil }
            if payload == "[DONE]" {
                sawDone = true
                return nil
            }
            guard let json = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else {
                throw AssistantFailure(message: "Invalid response from the local inference worker.")
            }
            if let error = json["error"] as? [String: Any] {
                let message = (error["message"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Local inference stream failed."
                throw AssistantFailure(message: message)
            }
            if let usage = json["usage"] as? [String: Any] {
                rawUsage = usage
                if let value = Self.intValue(usage["completion_tokens"]) { completionTokens = value }
                if let value = Self.intValue(usage["prompt_tokens"]) { promptTokens = value }
                if let details = usage["prompt_tokens_details"] as? [String: Any],
                   let cached = Self.intValue(details["cached_tokens"]) {
                    cachedTokens = cached
                }
            }
            if let timings = json["timings"] as? [String: Any] {
                rawTimings = timings
                if let value = Self.doubleValue(timings["predicted_per_second"]) { predictedTokensPerSecond = value }
                if let value = Self.doubleValue(timings["prompt_ms"]) { promptMs = value }
                if let value = Self.doubleValue(timings["predicted_ms"]) { predictedMs = value }
                if cachedTokens == nil, let cached = Self.intValue(timings["cached_n"]) {
                    cachedTokens = cached
                }
            }
            guard let choices = json["choices"] as? [[String: Any]], let choice = choices.first else {
                return nil
            }
            if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                finishReason = reason
            }
            guard let delta = choice["delta"] as? [String: Any] else { return nil }
            if let deltaCalls = delta["tool_calls"] as? [[String: Any]] {
                for call in deltaCalls {
                    let index = call["index"] as? Int ?? 0
                    var entry = toolCalls[index] ?? PartialToolCall()
                    if let id = call["id"] as? String, !id.isEmpty { entry.id = (entry.id ?? "") + id }
                    if let type = call["type"] as? String, !type.isEmpty { entry.type = type }
                    if let fn = call["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty {
                            entry.name = (entry.name ?? "") + name
                        }
                        if let args = fn["arguments"] as? String {
                            entry.arguments += args
                        }
                    }
                    toolCalls[index] = entry
                }
            }
            if let thought = delta["reasoning_content"] as? String ?? delta["reasoning"] as? String, !thought.isEmpty {
                reasoning += thought
            }
            if let chunk = delta["content"] as? String, !chunk.isEmpty {
                text += chunk
                if !hasToolCalls { return chunk }
            }
            return nil
        }

        func buildResponse() -> [String: Any] {
            var message: [String: Any] = ["role": "assistant", "content": text]
            if !reasoning.isEmpty { message["reasoning_content"] = reasoning }
            if !toolCalls.isEmpty {
                let ordered = toolCalls.keys.sorted().compactMap { index -> [String: Any]? in
                    guard let entry = toolCalls[index] else { return nil }
                    var fn: [String: Any] = ["arguments": entry.arguments]
                    if let name = entry.name { fn["name"] = name }
                    var call: [String: Any] = ["type": entry.type ?? "function", "function": fn]
                    if let id = entry.id { call["id"] = id }
                    return call
                }
                message["tool_calls"] = ordered
            }
            var choice: [String: Any] = ["index": 0, "message": message]
            choice["finish_reason"] = finishReason ?? NSNull()
            var response: [String: Any] = ["choices": [choice]]
            if let rawUsage { response["usage"] = rawUsage }
            if let rawTimings { response["timings"] = rawTimings }
            return response
        }

        private static func intValue(_ raw: Any?) -> Int? {
            if let value = raw as? Int { return value }
            if let value = raw as? NSNumber { return value.intValue }
            return nil
        }

        private static func doubleValue(_ raw: Any?) -> Double? {
            if let value = raw as? Double { return value.isFinite ? value : nil }
            if let value = raw as? NSNumber {
                let d = value.doubleValue
                return d.isFinite ? d : nil
            }
            return nil
        }
    }
}

#endif
