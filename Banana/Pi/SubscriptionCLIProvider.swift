import Foundation

enum SubscriptionEffortLevel: String, CaseIterable, Codable, Identifiable, Sendable {
    case off
    case low
    case medium
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}

struct SubscriptionResolvedModel: Equatable, Sendable {
    let modelId: String?
    let displayName: String
    let supportedEfforts: [String]
}

enum SubscriptionModelCatalog {
    private static let orderedEffortScale = ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
    private static let agyEffortSuffixes = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    static func claudeDefault() -> SubscriptionResolvedModel {
        SubscriptionResolvedModel(
            modelId: "sonnet",
            displayName: "Sonnet",
            supportedEfforts: ["none", "low", "medium", "high", "xhigh", "max"]
        )
    }

    static func codexFallbackDefault() -> SubscriptionResolvedModel {
        SubscriptionResolvedModel(
            modelId: nil,
            displayName: "Default",
            supportedEfforts: ["low", "medium", "high", "xhigh"]
        )
    }

    static func agyFallbackDefault() -> SubscriptionResolvedModel {
        SubscriptionResolvedModel(
            modelId: "gemini-helium",
            displayName: "Gemini Helium",
            supportedEfforts: ["low", "medium", "high", "xhigh"]
        )
    }

    private struct CodexCandidate {
        let slug: String
        let displayName: String
        let description: String
        let priority: Int
        let supportedEfforts: [String]
        let version: [Int]
        let isLegacy: Bool
        let isMidTier: Bool
    }

    static func resolveCodexDefault(from cacheData: Data) -> SubscriptionResolvedModel? {
        guard let root = try? JSONSerialization.jsonObject(with: cacheData) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else {
            return nil
        }
        var listed: [CodexCandidate] = []
        for entry in models {
            guard (entry["visibility"] as? String) == "list",
                  let slug = entry["slug"] as? String, !slug.isEmpty else {
                continue
            }
            let displayName = (entry["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? slug
            let description = entry["description"] as? String ?? ""
            let priority = (entry["priority"] as? Int) ?? (entry["priority"] as? NSNumber)?.intValue ?? Int.max
            let rawLevels = entry["supported_reasoning_levels"] as? [[String: Any]] ?? []
            let efforts = rawLevels.compactMap { $0["effort"] as? String }.filter { !$0.isEmpty }
            let lowerSlug = slug.lowercased()
            let lowerDesc = description.lowercased()
            let isLegacy = lowerDesc.contains("previous generation") || lowerDesc.contains("legacy")
            let isMidTier = lowerSlug.contains("sol")
                || lowerSlug.contains("mini")
                || lowerDesc.contains("everyday")
                || lowerDesc.contains("go-to")
            listed.append(CodexCandidate(
                slug: slug,
                displayName: displayName,
                description: description,
                priority: priority,
                supportedEfforts: efforts.isEmpty ? ["low", "medium", "high"] : efforts,
                version: extractVersion(from: slug),
                isLegacy: isLegacy,
                isMidTier: isMidTier
            ))
        }
        guard !listed.isEmpty else { return nil }

        let current = listed.filter { !$0.isLegacy }
        let pool = current.isEmpty ? listed : current
        let sortedByPriority = pool.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return compareVersionsDescending(lhs.version, rhs.version)
        }
        let midTier = sortedByPriority.filter(\.isMidTier)
        let chosen: CodexCandidate
        if let bestMidTier = midTier.sorted(by: { lhs, rhs in
            let versionCmp = compareVersions(lhs.version, rhs.version)
            if versionCmp != 0 { return versionCmp > 0 }
            return lhs.priority < rhs.priority
        }).first {
            chosen = bestMidTier
        } else if sortedByPriority.count >= 2 {
            chosen = sortedByPriority[1]
        } else {
            chosen = sortedByPriority[0]
        }
        return SubscriptionResolvedModel(
            modelId: chosen.slug,
            displayName: chosen.displayName,
            supportedEfforts: chosen.supportedEfforts
        )
    }

    private struct AgyFamily {
        let id: String
        let displayName: String
        var efforts: [String]
        let version: [Int]
        let isMidTier: Bool
        let firstSeenIndex: Int
    }

    static func resolveAgyDefault(from modelsOutput: String) -> SubscriptionResolvedModel? {
        var familiesById: [String: AgyFamily] = [:]
        var seenIndex = 0
        for rawLine in modelsOutput.split(whereSeparator: \.isNewline) {
            let trimmed = stripANSI(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let splitRange = trimmed.rangeOfCharacter(from: .whitespaces) else {
                continue
            }
            let modelID = String(trimmed[..<splitRange.lowerBound])
            let rawLabel = String(trimmed[splitRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            let lowerID = modelID.lowercased()
            guard lowerID.hasPrefix("gemini-"),
                  !lowerID.contains("orchestrator") else {
                continue
            }
            let (familyID, parsedEffort) = splitAgyFamilyAndEffort(modelID)
            let cleanLabel = stripTrailingEffortParenthetical(rawLabel)
            let lowerFamily = familyID.lowercased()
            let isMidTier = lowerFamily.contains("helium") || lowerFamily.contains("flash")
            if var existing = familiesById[familyID] {
                if let parsedEffort, !existing.efforts.contains(parsedEffort) {
                    existing.efforts.append(parsedEffort)
                }
                familiesById[familyID] = existing
            } else {
                familiesById[familyID] = AgyFamily(
                    id: familyID,
                    displayName: cleanLabel.isEmpty ? familyID : cleanLabel,
                    efforts: parsedEffort.map { [$0] } ?? [],
                    version: extractVersion(from: familyID),
                    isMidTier: isMidTier,
                    firstSeenIndex: seenIndex
                )
                seenIndex += 1
            }
        }
        guard !familiesById.isEmpty else { return nil }
        let families = Array(familiesById.values).sorted { $0.firstSeenIndex < $1.firstSeenIndex }
        let midTier = families.filter(\.isMidTier)
        let chosen: AgyFamily
        if let latestMidTier = midTier.sorted(by: { lhs, rhs in
            let versionCmp = compareVersions(lhs.version, rhs.version)
            if versionCmp != 0 { return versionCmp > 0 }
            let lhsHelium = lhs.id.lowercased().contains("helium")
            let rhsHelium = rhs.id.lowercased().contains("helium")
            if lhsHelium != rhsHelium { return lhsHelium }
            return lhs.firstSeenIndex < rhs.firstSeenIndex
        }).first {
            chosen = latestMidTier
        } else if families.count >= 2 {
            chosen = families[1]
        } else {
            chosen = families[0]
        }
        let orderedEfforts = chosen.efforts.sorted { lhs, rhs in
            effortRank(lhs) < effortRank(rhs)
        }
        return SubscriptionResolvedModel(
            modelId: chosen.id,
            displayName: chosen.displayName,
            supportedEfforts: orderedEfforts.isEmpty ? ["low", "medium", "high"] : orderedEfforts
        )
    }

    static func resolveEffortValue(
        requested: SubscriptionEffortLevel,
        supportedEfforts: [String]
    ) -> String? {
        let normalized = supportedEfforts
            .map { $0.lowercased() }
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty else {
            switch requested {
            case .off: return "low"
            case .low: return "low"
            case .medium: return "medium"
            case .high: return "high"
            }
        }
        let sorted = normalized.sorted { effortRank($0) < effortRank($1) }
        switch requested {
        case .off:
            if sorted.contains("none") { return "none" }
            if sorted.contains("minimal") { return "minimal" }
            return sorted.first
        case .low, .medium, .high:
            if sorted.contains(requested.rawValue) { return requested.rawValue }
            let targetRank = effortRank(requested.rawValue)
            return sorted.min { abs(effortRank($0) - targetRank) < abs(effortRank($1) - targetRank) }
        }
    }

    private static func effortRank(_ level: String) -> Int {
        orderedEffortScale.firstIndex(of: level.lowercased()) ?? orderedEffortScale.count
    }

    private static func splitAgyFamilyAndEffort(_ modelID: String) -> (family: String, effort: String?) {
        for suffix in agyEffortSuffixes {
            let dashSuffix = "-\(suffix)"
            if modelID.hasSuffix(dashSuffix), modelID.count > dashSuffix.count {
                return (String(modelID.dropLast(dashSuffix.count)), suffix)
            }
        }
        return (modelID, nil)
    }

    private static func stripTrailingEffortParenthetical(_ label: String) -> String {
        guard label.hasSuffix(")"), let open = label.lastIndex(of: "(") else { return label }
        return String(label[..<open]).trimmingCharacters(in: .whitespaces)
    }

    private static func stripANSI(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\u{001B}\[[0-9;?]*[A-Za-z]|\r"#) else {
            return text
        }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    private static func extractVersion(from slug: String) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)*)"#),
              let match = regex.firstMatch(in: slug, range: NSRange(slug.startIndex..., in: slug)),
              let range = Range(match.range(at: 1), in: slug) else {
            return []
        }
        return slug[range].split(separator: ".").compactMap { Int($0) }
    }

    private static func compareVersions(_ lhs: [Int], _ rhs: [Int]) -> Int {
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let l = index < lhs.count ? lhs[index] : 0
            let r = index < rhs.count ? rhs[index] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    private static func compareVersionsDescending(_ lhs: [Int], _ rhs: [Int]) -> Bool {
        compareVersions(lhs, rhs) > 0
    }
}

enum SubscriptionCLIProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case claude
    case agy

    var id: String { rawValue }

    var choiceID: String { "sub:\(rawValue)" }

    var modelId: String { "subscription-\(rawValue)" }

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .agy: "Antigravity"
        }
    }

    var engineLabel: String {
        switch self {
        case .codex: "Codex CLI"
        case .claude: "Claude CLI"
        case .agy: "Antigravity CLI"
        }
    }

    var locationLabel: String { "Via \(title)" }

    var executableName: String { rawValue }

    var loginCommand: String {
        switch self {
        case .codex: "codex login"
        case .claude: "claude auth login"
        case .agy: "agy login"
        }
    }

    var defaultContextWindow: Int { 131_072 }

    var defaultMaxTokens: Int { 16_384 }

    var defaultThinkingLevel: String { SubscriptionEffortLevel.off.rawValue }

    var effortDefaultsKey: String { "subscriptionCLI.effort.\(rawValue)" }

    var modelOverrideDefaultsKey: String { "subscriptionCLI.modelOverride.\(rawValue)" }

    var modelOverridePlaceholder: String {
        switch self {
        case .codex: "Automatic (latest mid-tier)"
        case .claude: "Automatic (latest Sonnet)"
        case .agy: "Automatic (latest Helium)"
        }
    }

    static func from(choiceID: String?) -> Self? {
        guard let choiceID, choiceID.hasPrefix("sub:") else { return nil }
        return Self(rawValue: String(choiceID.dropFirst(4)))
    }

    static func from(modelId: String?) -> Self? {
        guard let modelId, modelId.hasPrefix("subscription-") else { return nil }
        return Self(rawValue: String(modelId.dropFirst("subscription-".count)))
    }

    static func effort(for provider: Self, defaults: UserDefaults = .standard) -> SubscriptionEffortLevel {
        guard let raw = defaults.string(forKey: provider.effortDefaultsKey),
              let level = SubscriptionEffortLevel(rawValue: raw) else {
            return .off
        }
        return level
    }

    static func setEffort(_ level: SubscriptionEffortLevel, for provider: Self, defaults: UserDefaults = .standard) {
        defaults.set(level.rawValue, forKey: provider.effortDefaultsKey)
    }

    static func modelOverride(for provider: Self, defaults: UserDefaults = .standard) -> String? {
        let trimmed = (defaults.string(forKey: provider.modelOverrideDefaultsKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func setModelOverride(_ value: String?, for provider: Self, defaults: UserDefaults = .standard) {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            defaults.removeObject(forKey: provider.modelOverrideDefaultsKey)
        } else {
            defaults.set(trimmed, forKey: provider.modelOverrideDefaultsKey)
        }
    }

    enum ResponseMode: Equatable {
        case plainText
        case structuredSchema
        case toolEnvelope(allowedTools: Set<String>, requiresToolCall: Bool)
    }

    struct PreparedInvocation {
        let mode: ResponseMode
        let prompt: String
        let schema: [String: Any]
        let schemaJSON: String
        let originalResponseSchema: [String: Any]?
        let reasoningEffort: String?
    }

    struct ParsedCLIResult {
        let structuredObject: [String: Any]?
        let rawText: String?
        let durationMs: Int?
        let ttftMs: Int?
        let inputTokens: Int?
        let outputTokens: Int?
        let cachedTokens: Int?
    }

    struct ProtocolFailure: LocalizedError, Equatable {
        enum Kind: Equatable {
            case invalidRequest
            case cliNotInstalled
            case authenticationRequired
            case sandboxed
            case executionFailed
            case malformedOutput
        }

        let kind: Kind
        let message: String

        var errorDescription: String? { message }

        var isRetryableOutputFailure: Bool { kind == .malformedOutput }
    }

    static func prepareInvocation(from request: [String: Any], mcpToolNames: Set<String> = []) throws -> PreparedInvocation {
        guard let instructions = request["instructions"] as? String,
              let tools = request["tools"] as? [[String: Any]],
              let messages = request["messages"] as? [[String: Any]] else {
            throw ProtocolFailure(kind: .invalidRequest, message: "Invalid subscription inference request.")
        }

        let reasoning = request["reasoning"] as? String ?? "off"
        guard ["off", "minimal", "low", "medium", "high", "xhigh"].contains(reasoning) else {
            throw ProtocolFailure(kind: .invalidRequest, message: "Unsupported reasoning effort.")
        }

        let toolChoice = request["toolChoice"] as? String ?? "auto"
        guard ["auto", "required"].contains(toolChoice), toolChoice == "auto" || !tools.isEmpty else {
            throw ProtocolFailure(kind: .invalidRequest, message: "Unsupported tool choice.")
        }

        let mode: ResponseMode
        let schema: [String: Any]
        let originalResponseSchema: [String: Any]?

        if let responseSchema = request["responseSchema"] as? [String: Any] {
            guard tools.isEmpty else {
                throw ProtocolFailure(kind: .invalidRequest, message: "Structured responses cannot execute tools.")
            }
            mode = .structuredSchema
            originalResponseSchema = responseSchema
            schema = normalizeSchemaForCLI(responseSchema)
        } else if !tools.isEmpty {
            let names = try tools.map { tool -> String in
                guard let name = tool["name"] as? String, !name.isEmpty else {
                    throw ProtocolFailure(kind: .invalidRequest, message: "Missing tool name.")
                }
                guard tool["description"] is String, tool["parameters"] is [String: Any] else {
                    throw ProtocolFailure(kind: .invalidRequest, message: "Missing tool definition fields.")
                }
                return name
            }
            let requiresToolCall = toolChoice == "required"
            mode = .toolEnvelope(allowedTools: Set(names), requiresToolCall: requiresToolCall)
            originalResponseSchema = nil
            schema = toolEnvelopeSchema(toolNames: names, requiresToolCall: requiresToolCall)
        } else {
            mode = .plainText
            originalResponseSchema = nil
            schema = textEnvelopeSchema()
        }

        let schemaData = try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys])
        let schemaJSON = String(decoding: schemaData, as: UTF8.self)
        let prompt = try renderPrompt(
            instructions: instructions,
            tools: tools,
            messages: messages,
            mode: mode,
            responseSchema: originalResponseSchema,
            mcpToolNames: mcpToolNames
        )

        return PreparedInvocation(
            mode: mode,
            prompt: prompt,
            schema: schema,
            schemaJSON: schemaJSON,
            originalResponseSchema: originalResponseSchema,
            reasoningEffort: reasoning
        )
    }

    static func textEnvelopeSchema() -> [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "required": ["text"],
            "properties": [
                "text": ["type": "string"],
            ],
        ]
    }

    static func toolEnvelopeSchema(toolNames: [String], requiresToolCall: Bool) -> [String: Any] {
        let typeValues = requiresToolCall ? ["tool_calls"] : ["text", "tool_calls"]
        return [
            "type": "object",
            "additionalProperties": false,
            "required": ["type", "text", "tool_calls"],
            "properties": [
                "type": ["type": "string", "enum": typeValues],
                "text": ["type": "string"],
                "tool_calls": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["name", "arguments_json"],
                        "properties": [
                            "name": ["type": "string", "enum": toolNames],
                            "arguments_json": ["type": "string"],
                        ],
                    ],
                ],
            ],
        ]
    }

    static func normalizeSchemaForCLI(_ schema: [String: Any]) -> [String: Any] {
        var result = schema
        if let constValue = result.removeValue(forKey: "const") {
            if result["type"] == nil {
                result["type"] = inferredSchemaType(for: constValue)
            }
            result["enum"] = [constValue]
        }

        if let properties = result["properties"] as? [String: Any] {
            if result["type"] == nil {
                result["type"] = "object"
            }
            if result["additionalProperties"] == nil {
                result["additionalProperties"] = false
            }
            let existingRequired = Set(result["required"] as? [String] ?? [])
            var normalizedProperties: [String: Any] = [:]
            var allKeys: [String] = []
            for key in properties.keys.sorted() {
                allKeys.append(key)
                if let subschema = properties[key] as? [String: Any] {
                    var normalized = normalizeSchemaForCLI(subschema)
                    if !existingRequired.contains(key) {
                        normalized = makeNullableSchema(normalized)
                    }
                    normalizedProperties[key] = normalized
                } else {
                    normalizedProperties[key] = properties[key]
                }
            }
            result["properties"] = normalizedProperties
            result["required"] = allKeys
        }

        if let items = result["items"] as? [String: Any] {
            result["items"] = normalizeSchemaForCLI(items)
        }
        if let anyOf = result["anyOf"] as? [[String: Any]] {
            result["anyOf"] = anyOf.map { normalizeSchemaForCLI($0) }
        }
        if let oneOf = result["oneOf"] as? [[String: Any]] {
            result["oneOf"] = oneOf.map { normalizeSchemaForCLI($0) }
        }
        if let allOf = result["allOf"] as? [[String: Any]] {
            result["allOf"] = allOf.map { normalizeSchemaForCLI($0) }
        }
        return result
    }

    private static func inferredSchemaType(for value: Any) -> String {
        if value is String { return "string" }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return "boolean" }
            if CFNumberIsFloatType(number) { return "number" }
            return "integer"
        }
        if value is [Any] { return "array" }
        if value is [String: Any] { return "object" }
        return "string"
    }

    private static func makeNullableSchema(_ schema: [String: Any]) -> [String: Any] {
        var copy = schema
        if let typeString = copy["type"] as? String {
            if typeString != "null" {
                copy["type"] = [typeString, "null"]
            }
        } else if let types = copy["type"] as? [String] {
            if !types.contains("null") {
                copy["type"] = types + ["null"]
            }
        }
        if let enumValues = copy["enum"] as? [Any], !enumValues.contains(where: { $0 is NSNull }) {
            copy["enum"] = enumValues + [NSNull()]
        }
        return copy
    }

    static func stripSyntheticNulls(from value: Any, against originalSchema: [String: Any]?) -> Any {
        guard let originalSchema else { return value }
        if let dict = value as? [String: Any],
           let properties = originalSchema["properties"] as? [String: Any] {
            let required = Set(originalSchema["required"] as? [String] ?? [])
            var cleaned: [String: Any] = [:]
            for (key, item) in dict {
                let propSchema = properties[key] as? [String: Any]
                if item is NSNull && !required.contains(key) && !schemaAllowsNull(propSchema) {
                    continue
                }
                cleaned[key] = stripSyntheticNulls(from: item, against: propSchema)
            }
            return cleaned
        }
        if let array = value as? [Any],
           let itemSchema = originalSchema["items"] as? [String: Any] {
            return array.map { stripSyntheticNulls(from: $0, against: itemSchema) }
        }
        return value
    }

    private static func schemaAllowsNull(_ schema: [String: Any]?) -> Bool {
        guard let schema else { return false }
        if let typeString = schema["type"] as? String, typeString == "null" { return true }
        if let types = schema["type"] as? [String], types.contains("null") { return true }
        return false
    }

    static func renderPrompt(
        instructions: String,
        tools: [[String: Any]],
        messages: [[String: Any]],
        mode: ResponseMode,
        responseSchema: [String: Any]?,
        mcpToolNames: Set<String> = []
    ) throws -> String {
        var sections: [String] = []
        if mcpToolNames.isEmpty {
            sections.append(
                "You are operating as Banana's assistant model backend. Do not use any shell, filesystem, browser, web, or built-in coding CLI tools. Rely solely on the instructions, tool definitions, and conversation transcript below, and respond ONLY with a JSON object matching the enforced output schema."
            )
        } else {
            let mcpList = mcpToolNames.sorted().joined(separator: ", ")
            sections.append(
                "You are operating as Banana's assistant model backend. Do not use any host shell, filesystem, browser, or web tools. Read and sandbox tools (\(mcpList)) are directly callable via the connected `banana` MCP server—invoke them directly via MCP to gather all needed facts, read or download attachments, and run offline sandbox code in this single session. Write/confirmation tools (such as prepare_event, prepare_mail_draft, prepare_task) are NOT on the MCP server; after gathering all facts, return your final JSON object matching the output schema—either `{\"type\":\"tool_calls\",\"text\":\"\",\"tool_calls\":[...]}` to propose review cards or `{\"type\":\"text\",\"text\":\"<reply>\",\"tool_calls\":[]}` to answer directly."
            )
        }
        sections.append("<instructions>\n\(instructions)\n</instructions>")

        if !tools.isEmpty {
            var toolLines: [String] = []
            for tool in tools {
                guard let name = tool["name"] as? String,
                      let description = tool["description"] as? String,
                      let parameters = tool["parameters"] as? [String: Any] else {
                    throw ProtocolFailure(kind: .invalidRequest, message: "Invalid tool definition.")
                }
                let paramsData = try JSONSerialization.data(withJSONObject: parameters, options: [.sortedKeys])
                let paramsJSON = String(decoding: paramsData, as: UTF8.self)
                toolLines.append("- \(name): \(description)\n  parameters: \(paramsJSON)")
            }
            let toolGuidance: String
            switch mode {
            case .toolEnvelope(_, let requiresToolCall) where requiresToolCall:
                toolGuidance = "You MUST call at least one available tool: return {\"type\":\"tool_calls\",\"text\":\"\",\"tool_calls\":[{\"name\":\"<tool>\",\"arguments_json\":\"<json object string>\"}]}. Every arguments_json MUST be a valid JSON object string matching that tool's parameters schema (use \"{}\" if there are no parameters)."
            case .toolEnvelope:
                toolGuidance = "To call one or more available tools, return {\"type\":\"tool_calls\",\"text\":\"\",\"tool_calls\":[{\"name\":\"<tool>\",\"arguments_json\":\"<json object string>\"}]}. To reply directly to the user without calling tools, return {\"type\":\"text\",\"text\":\"<reply>\",\"tool_calls\":[]}. Every arguments_json MUST be a valid JSON object string matching that tool's parameters schema (use \"{}\" if there are no parameters)."
            case .plainText, .structuredSchema:
                toolGuidance = ""
            }
            sections.append("<available_tools>\n\(toolLines.joined(separator: "\n"))\n\n\(toolGuidance)\n</available_tools>")
        } else if let responseSchema {
            let schemaData = try JSONSerialization.data(withJSONObject: responseSchema, options: [.sortedKeys])
            let schemaText = String(decoding: schemaData, as: UTF8.self)
            sections.append("<response_schema>\n\(schemaText)\n</response_schema>")
        }

        var transcriptLines: [String] = []
        for item in messages {
            switch item["role"] as? String {
            case "user":
                guard let text = item["text"] as? String else {
                    throw ProtocolFailure(kind: .invalidRequest, message: "Invalid user message.")
                }
                transcriptLines.append("<user>\n\(text)\n</user>")
            case "assistant":
                guard let content = item["content"] as? [[String: Any]] else {
                    throw ProtocolFailure(kind: .invalidRequest, message: "Invalid assistant message.")
                }
                var parts: [String] = []
                for block in content {
                    switch block["type"] as? String {
                    case "text":
                        guard let text = block["text"] as? String else {
                            throw ProtocolFailure(kind: .invalidRequest, message: "Missing assistant text block.")
                        }
                        if !text.isEmpty { parts.append(text) }
                    case "thinking":
                        guard let thought = block["thinking"] as? String else {
                            throw ProtocolFailure(kind: .invalidRequest, message: "Missing assistant thinking block.")
                        }
                        if !thought.isEmpty { parts.append("<thinking>\(thought)</thinking>") }
                    case "toolCall":
                        guard let id = block["id"] as? String,
                              let name = block["name"] as? String,
                              let args = block["arguments"] as? [String: Any] else {
                            throw ProtocolFailure(kind: .invalidRequest, message: "Invalid assistant tool call.")
                        }
                        let argsData = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
                        let argsJSON = String(decoding: argsData, as: UTF8.self)
                        parts.append("<tool_call id=\"\(id)\" name=\"\(name)\">\(argsJSON)</tool_call>")
                    default:
                        throw ProtocolFailure(kind: .invalidRequest, message: "Unsupported assistant content block.")
                    }
                }
                transcriptLines.append("<assistant>\n\(parts.joined(separator: "\n"))\n</assistant>")
            case "toolResult":
                guard let toolCallId = item["toolCallId"] as? String,
                      let text = item["text"] as? String else {
                    throw ProtocolFailure(kind: .invalidRequest, message: "Invalid tool result.")
                }
                let toolName = item["toolName"] as? String ?? ""
                let isError = item["isError"] as? Bool == true
                let prefix = isError ? "Tool failed: " : ""
                let nameAttr = toolName.isEmpty ? "" : " name=\"\(toolName)\""
                transcriptLines.append("<tool_result id=\"\(toolCallId)\"\(nameAttr) is_error=\"\(isError)\">\n\(prefix)\(text)\n</tool_result>")
            default:
                throw ProtocolFailure(kind: .invalidRequest, message: "Unsupported message role.")
            }
        }
        sections.append("<conversation>\n\(transcriptLines.joined(separator: "\n"))\n</conversation>")
        sections.append("<task>Return the next assistant turn as a single JSON object matching the output schema.</task>")
        return sections.joined(separator: "\n\n")
    }

    static let codexMCPBearerTokenEnvVar = "BANANA_MCP_BEARER_TOKEN"

    static let allowedReadOnlyMCPToolNames: Set<String> = [
        "list_calendar_events",
        "find_free_time",
        "check_calendar_interval",
        "search_contacts",
        "read_booking_link",
        "read_personal_context",
        "list_tasks",
        "list_notes",
        "read_note",
        "read_mail_inbox",
        "read_mail_thread",
        "read_mail_attachments",
        "read_whatsapp_chats",
        "read_whatsapp_messages",
        "read_taken",
        "read_alarms",
        "read_travel",
        "read_morning_briefing",
        "fetch_url",
        "read_workouts",
        "read_sleep_health",
        "read_routines",
        "read_weather",
        "read_podcasts",
        "read_podcast_transcript",
        "read_nutrients",
        "day_plan",
        "run_sandbox",
    ]

    func cliArguments(
        schemaJSON: String,
        schemaFilePath: String,
        workingDirectory: String,
        model: String?,
        effort: SubscriptionEffortLevel,
        supportedEfforts: [String] = [],
        mcpConfigFilePath: String? = nil,
        mcpEndpointURL: String? = nil,
        mcpBearerToken: String? = nil
    ) -> [String] {
        switch self {
        case .claude:
            var args = [
                "-p",
                "--output-format", "stream-json",
                "--verbose",
                "--tools", "",
                "--no-session-persistence",
                "--disable-slash-commands",
                "--setting-sources", "",
                "--strict-mcp-config",
                "--json-schema", schemaJSON,
            ]
            if let mcpConfigFilePath, !mcpConfigFilePath.isEmpty {
                args += ["--mcp-config", mcpConfigFilePath, "--permission-mode", "bypassPermissions"]
            }
            let resolvedModel = (model?.isEmpty == false) ? model : SubscriptionModelCatalog.claudeDefault().modelId
            if let resolvedModel, !resolvedModel.isEmpty {
                args += ["--model", resolvedModel]
            }
            if effort == .off {
                args += ["--settings", "{\"alwaysThinkingEnabled\":false}"]
            } else {
                args += ["--effort", effort.rawValue]
            }
            return args
        case .codex:
            var args = [
                "exec",
                "-C", workingDirectory,
                "--ephemeral",
                "--skip-git-repo-check",
                "--ignore-user-config",
                "--ignore-rules",
                "-c", "approval_policy=\"never\"",
                "--disable", "plugins",
                "--disable", "apps",
                "--no-read-memories",
                "--no-subagents",
                "--web-search", "disabled",
                "--sandbox", "read-only",
                "--json",
                "--output-schema", schemaFilePath,
            ]
            if let mcpEndpointURL, !mcpEndpointURL.isEmpty,
               let mcpBearerToken, !mcpBearerToken.isEmpty {
                args += [
                    "-c", "mcp_servers.banana.url=\"\(mcpEndpointURL)\"",
                    "-c", "mcp_servers.banana.bearer_token_env_var=\"\(Self.codexMCPBearerTokenEnvVar)\"",
                ]
            }
            if let model, !model.isEmpty {
                args += ["-m", model]
            }
            if effort == .off {
                args += ["--reasoning-summary", "none"]
            }
            if let mapped = SubscriptionModelCatalog.resolveEffortValue(
                requested: effort,
                supportedEfforts: supportedEfforts
            ) {
                args += ["--effort", mapped]
            }
            args.append("-")
            return args
        case .agy:
            var args = [
                "--input-format", "stream-json",
                "--output-format", "stream-json",
                "--disable-slash-commands",
                "--json-schema", schemaFilePath,
            ]
            if let model, !model.isEmpty {
                args += ["--model", model]
            }
            if let mapped = SubscriptionModelCatalog.resolveEffortValue(
                requested: effort,
                supportedEfforts: supportedEfforts
            ) {
                args += ["--effort", mapped]
            }
            return args
        }
    }

    func extraEnvironment(
        for effort: SubscriptionEffortLevel,
        mcpBearerToken: String? = nil
    ) -> [String: String] {
        switch self {
        case .claude where effort == .off:
            return [
                "MAX_THINKING_TOKENS": "0",
                "CLAUDE_CODE_DISABLE_ADAPTIVE_THINKING": "1",
            ]
        case .codex:
            if let mcpBearerToken, !mcpBearerToken.isEmpty {
                return [Self.codexMCPBearerTokenEnvVar: mcpBearerToken]
            }
            return [:]
        case .claude, .agy:
            return [:]
        }
    }

    func stdinPayload(prompt: String) throws -> Data {
        switch self {
        case .claude, .codex:
            return Data((prompt + "\n").utf8)
        case .agy:
            let envelope: [String: Any] = [
                "event": "user",
                "message": ["content": prompt],
            ]
            var data = try JSONSerialization.data(withJSONObject: envelope)
            data.append(10)
            return data
        }
    }

    func isTerminalEventLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let event = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            return false
        }
        switch self {
        case .claude:
            return event["type"] as? String == "result"
        case .codex:
            let kind = event["type"] as? String
            return kind == "turn.completed" || kind == "turn.failed"
        case .agy:
            return event["event"] as? String == "result"
        }
    }

    func parseOutput(stdout: String, stderr: String, exitCode: Int32) throws -> ParsedCLIResult {
        switch self {
        case .claude:
            return try parseClaudeOutput(stdout: stdout, stderr: stderr, exitCode: exitCode)
        case .codex:
            return try parseCodexOutput(stdout: stdout, stderr: stderr, exitCode: exitCode)
        case .agy:
            return try parseAgyOutput(stdout: stdout, stderr: stderr, exitCode: exitCode)
        }
    }

    private func parseClaudeOutput(stdout: String, stderr: String, exitCode: Int32) throws -> ParsedCLIResult {
        var resultEvent: [String: Any]?
        var lastAssistantStructured: [String: Any]?
        var lastAssistantText: String?
        var apiErrorMessage: String?

        for line in stdout.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  let event = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
                continue
            }
            let eventType = event["type"] as? String
            if eventType == "assistant",
               let message = event["message"] as? [String: Any],
               let blocks = message["content"] as? [[String: Any]] {
                for block in blocks {
                    if block["type"] as? String == "tool_use",
                       block["name"] as? String == "StructuredOutput",
                       let input = block["input"] as? [String: Any] {
                        lastAssistantStructured = input
                    } else if block["type"] as? String == "text",
                              let text = block["text"] as? String, !text.isEmpty {
                        lastAssistantText = text
                    }
                }
                if event["is_api_error_message"] as? Bool == true {
                    apiErrorMessage = lastAssistantText ?? (event["api_error"] as? String)
                }
            } else if eventType == "result" {
                resultEvent = event
            }
        }

        if let resultEvent {
            let isError = resultEvent["is_error"] as? Bool == true
            if isError {
                let rawMessage = (resultEvent["result"] as? String)
                    ?? apiErrorMessage
                    ?? (resultEvent["api_error"] as? String)
                    ?? trimmedFailureDetail(stderr: stderr, exitCode: exitCode)
                throw classifyError(rawMessage)
            }
            let usage = resultEvent["usage"] as? [String: Any]
            let inputTokens = Self.intValue(usage?["input_tokens"])
            let outputTokens = Self.intValue(usage?["output_tokens"])
            let cachedTokens = Self.intValue(usage?["cache_read_input_tokens"])
            let durationMs = Self.intValue(resultEvent["duration_ms"])
            let ttftMs = Self.intValue(resultEvent["ttft_stream_ms"]) ?? Self.intValue(resultEvent["ttft_ms"])
            let structured = (resultEvent["structured_output"] as? [String: Any]) ?? lastAssistantStructured
            let rawText = (resultEvent["result"] as? String) ?? lastAssistantText
            return ParsedCLIResult(
                structuredObject: structured,
                rawText: rawText,
                durationMs: durationMs,
                ttftMs: ttftMs,
                inputTokens: inputTokens,
                outputTokens: outputTokens,
                cachedTokens: cachedTokens
            )
        }

        if let apiErrorMessage {
            throw classifyError(apiErrorMessage)
        }
        if exitCode != 0 {
            throw classifyError(trimmedFailureDetail(stderr: stderr, exitCode: exitCode))
        }
        if lastAssistantStructured != nil || lastAssistantText != nil {
            return ParsedCLIResult(
                structuredObject: lastAssistantStructured,
                rawText: lastAssistantText,
                durationMs: nil,
                ttftMs: nil,
                inputTokens: nil,
                outputTokens: nil,
                cachedTokens: nil
            )
        }
        throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned an empty response.")
    }

    private func parseCodexOutput(stdout: String, stderr: String, exitCode: Int32) throws -> ParsedCLIResult {
        var agentTexts: [String] = []
        var failureMessage: String?
        var inputTokens: Int?
        var outputTokens: Int?
        var cachedTokens: Int?

        for line in stdout.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  let event = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
                continue
            }
            switch event["type"] as? String {
            case "item.completed":
                if let item = event["item"] as? [String: Any],
                   item["type"] as? String == "agent_message",
                   let text = item["text"] as? String, !text.isEmpty {
                    agentTexts.append(text)
                }
            case "turn.completed":
                if let usage = event["usage"] as? [String: Any] {
                    inputTokens = Self.intValue(usage["input_tokens"])
                    outputTokens = Self.intValue(usage["output_tokens"])
                    cachedTokens = Self.intValue(usage["cached_input_tokens"])
                }
            case "turn.failed":
                if let error = event["error"] as? [String: Any],
                   let message = error["message"] as? String, !message.isEmpty {
                    failureMessage = message
                }
            case "error":
                if let message = event["message"] as? String, !message.isEmpty {
                    failureMessage = message
                }
            default:
                break
            }
        }

        if let failureMessage {
            throw classifyError(failureMessage)
        }
        if exitCode != 0 && agentTexts.isEmpty {
            throw classifyError(trimmedFailureDetail(stderr: stderr, exitCode: exitCode))
        }
        guard let lastText = agentTexts.last else {
            throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned an empty response.")
        }
        return ParsedCLIResult(
            structuredObject: Self.parseJSONObject(from: lastText),
            rawText: lastText,
            durationMs: nil,
            ttftMs: nil,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedTokens: cachedTokens
        )
    }

    private func parseAgyOutput(stdout: String, stderr: String, exitCode: Int32) throws -> ParsedCLIResult {
        var resultPayload: [String: Any]?
        var accumulatedDelta = ""

        for line in stdout.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  let event = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
                continue
            }
            switch event["event"] as? String {
            case "step_update":
                if let step = event["step_update"] as? [String: Any],
                   step["step_type"] as? String == "agent_response",
                   let delta = step["text_delta"] as? String {
                    accumulatedDelta += delta
                }
            case "result":
                if let payload = event["result"] as? [String: Any] {
                    resultPayload = payload
                }
            default:
                break
            }
        }

        if let resultPayload {
            let status = (resultPayload["status"] as? String ?? "").uppercased()
            if status != "SUCCESS" {
                let message = (resultPayload["error"] as? String)
                    ?? trimmedFailureDetail(stderr: stderr, exitCode: exitCode)
                throw classifyError(message)
            }
            let usage = resultPayload["usage"] as? [String: Any]
            let durationSeconds = Self.doubleValue(resultPayload["duration_seconds"])
            let durationMs = durationSeconds.map { Int(($0 * 1000).rounded()) }
            let rawResponse = (resultPayload["response"] as? String) ?? (accumulatedDelta.isEmpty ? nil : accumulatedDelta)
            let structured = (resultPayload["structured_output"] as? [String: Any])
                ?? rawResponse.flatMap { Self.parseJSONObject(from: $0) }
            return ParsedCLIResult(
                structuredObject: structured,
                rawText: rawResponse,
                durationMs: durationMs,
                ttftMs: nil,
                inputTokens: Self.intValue(usage?["input_tokens"]),
                outputTokens: Self.intValue(usage?["output_tokens"]),
                cachedTokens: Self.intValue(usage?["cache_read_tokens"])
            )
        }

        if exitCode != 0 {
            throw classifyError(trimmedFailureDetail(stderr: stderr, exitCode: exitCode))
        }
        let fallbackText = accumulatedDelta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallbackText.isEmpty else {
            throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned an empty response.")
        }
        return ParsedCLIResult(
            structuredObject: Self.parseJSONObject(from: fallbackText),
            rawText: fallbackText,
            durationMs: nil,
            ttftMs: nil,
            inputTokens: nil,
            outputTokens: nil,
            cachedTokens: nil
        )
    }

    func decodeBananaResponse(
        from parsed: ParsedCLIResult,
        invocation: PreparedInvocation,
        makeID: () -> String = { "call_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(24)) }
    ) throws -> String {
        let object: [String: Any]
        if let structured = parsed.structuredObject {
            object = structured
        } else if let raw = parsed.rawText, let decoded = Self.parseJSONObject(from: raw) {
            object = decoded
        } else {
            throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned an unreadable response.")
        }

        switch invocation.mode {
        case .plainText:
            guard let text = object["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned an empty answer.")
            }
            return try Self.encodeContent([["type": "text", "text": text]])

        case .structuredSchema:
            let cleaned = Self.stripSyntheticNulls(from: object, against: invocation.originalResponseSchema)
            let data = try JSONSerialization.data(withJSONObject: cleaned, options: [.sortedKeys])
            let text = String(decoding: data, as: UTF8.self)
            return try Self.encodeContent([["type": "text", "text": text]])

        case .toolEnvelope(let allowedTools, let requiresToolCall):
            guard let kind = object["type"] as? String else {
                throw ProtocolFailure(kind: .malformedOutput, message: "\(title) omitted the response type.")
            }
            let text = (object["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawCalls = object["tool_calls"] as? [[String: Any]] ?? []
            var content: [[String: Any]] = []

            switch kind {
            case "text":
                guard !requiresToolCall else {
                    throw ProtocolFailure(kind: .malformedOutput, message: "\(title) did not return a required tool call.")
                }
                guard !text.isEmpty else {
                    throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned an empty answer.")
                }
                content.append(["type": "text", "text": text])
            case "tool_calls":
                guard !rawCalls.isEmpty else {
                    throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned no tool calls.")
                }
                if !text.isEmpty {
                    content.append(["type": "text", "text": text])
                }
                for call in rawCalls {
                    guard let name = call["name"] as? String, allowedTools.contains(name) else {
                        let unknown = call["name"] as? String ?? "unknown"
                        throw ProtocolFailure(kind: .malformedOutput, message: "\(title) called unavailable tool \(unknown).")
                    }
                    let arguments: [String: Any]
                    if let argsObject = call["arguments"] as? [String: Any] {
                        arguments = argsObject
                    } else if let rawArgs = call["arguments_json"] as? String {
                        let trimmedArgs = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmedArgs.isEmpty {
                            arguments = [:]
                        } else if let parsedArgs = Self.parseJSONObject(from: trimmedArgs) {
                            arguments = parsedArgs
                        } else {
                            throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned malformed arguments for \(name).")
                        }
                    } else {
                        throw ProtocolFailure(kind: .malformedOutput, message: "\(title) omitted arguments for \(name).")
                    }
                    content.append([
                        "type": "toolCall",
                        "id": makeID(),
                        "name": name,
                        "arguments": arguments,
                    ])
                }
            default:
                throw ProtocolFailure(kind: .malformedOutput, message: "\(title) returned unsupported response type \(kind).")
            }
            return try Self.encodeContent(content)
        }
    }

    private func classifyError(_ raw: String) -> ProtocolFailure {
        let lower = raw.lowercased()
        let authSignals = [
            "not logged in",
            "please run /login",
            "authentication required",
            "authentication_failed",
            "no_credential",
            "unauthorized",
            "unauthenticated",
            "login required",
            "sign in",
            "invalid api key",
            "missing credential",
        ]
        if authSignals.contains(where: { lower.contains($0) }) {
            return ProtocolFailure(
                kind: .authenticationRequired,
                message: "Sign in to \(title) in Terminal (`\(loginCommand)`) to use it in Banana."
            )
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            return ProtocolFailure(kind: .executionFailed, message: "\(title) failed to generate a response.")
        }
        return ProtocolFailure(kind: .executionFailed, message: "\(title): \(String(cleaned.prefix(240)))")
    }

    private func trimmedFailureDetail(stderr: String, exitCode: Int32) -> String {
        let lines = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let last = lines.last {
            return last
        }
        return "CLI exited with status \(exitCode)."
    }

    static func parseJSONObject(from text: String) -> [String: Any]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = decodeDictionary(trimmed) {
            return direct
        }
        if trimmed.hasPrefix("```") {
            let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count >= 3 {
                let inner = lines.dropFirst().dropLast().joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let fenced = decodeDictionary(inner) {
                    return fenced
                }
            }
        }
        if let first = trimmed.firstIndex(of: "{"), let last = trimmed.lastIndex(of: "}"), first < last {
            let slice = String(trimmed[first...last])
            if let extracted = decodeDictionary(slice) {
                return extracted
            }
        }
        return nil
    }

    private static func decodeDictionary(_ raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private static func encodeContent(_ content: [[String: Any]]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["content": content])
        return String(decoding: data, as: UTF8.self)
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let value = raw as? Double { return value.isFinite ? value : nil }
        if let value = raw as? NSNumber {
            let double = value.doubleValue
            return double.isFinite ? double : nil
        }
        return nil
    }
}

struct MCPObservationSnapshot: Equatable, Sendable {
    let toolNames: [String]
    let eventKeys: [String]
    let selectionKeys: [String]

    var isEmpty: Bool {
        toolNames.isEmpty && eventKeys.isEmpty && selectionKeys.isEmpty
    }

    func jsonObject() -> [String: Any] {
        [
            "toolNames": toolNames,
            "eventKeys": eventKeys,
            "selectionKeys": selectionKeys,
        ]
    }
}

final class MCPObservationCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var toolNames: Set<String> = []
    private var eventKeys: Set<String> = []
    private var selectionKeys: Set<String> = []

    func record(toolName: String, resultJSON: String) {
        let trimmedTool = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
        var foundEventKeys: Set<String> = []
        var foundSelectionKeys: Set<String> = []
        if let data = resultJSON.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) {
            Self.collectKeys(from: parsed, eventKeys: &foundEventKeys, selectionKeys: &foundSelectionKeys)
        }
        lock.lock()
        if !trimmedTool.isEmpty {
            toolNames.insert(trimmedTool)
        }
        eventKeys.formUnion(foundEventKeys)
        selectionKeys.formUnion(foundSelectionKeys)
        lock.unlock()
    }

    func snapshot() -> MCPObservationSnapshot {
        lock.lock()
        let result = MCPObservationSnapshot(
            toolNames: toolNames.sorted(),
            eventKeys: eventKeys.sorted(),
            selectionKeys: selectionKeys.sorted()
        )
        lock.unlock()
        return result
    }

    static func attachingMCPObservations(_ responseJSON: String, snapshot: MCPObservationSnapshot) -> String {
        guard !snapshot.isEmpty,
              let data = responseJSON.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return responseJSON
        }
        object["mcpObserved"] = snapshot.jsonObject()
        guard let encoded = try? JSONSerialization.data(withJSONObject: object) else {
            return responseJSON
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    private static func collectKeys(
        from value: Any,
        eventKeys: inout Set<String>,
        selectionKeys: inout Set<String>
    ) {
        if let array = value as? [Any] {
            for element in array {
                collectKeys(from: element, eventKeys: &eventKeys, selectionKeys: &selectionKeys)
            }
            return
        }
        guard let dict = value as? [String: Any] else { return }
        if dict["isError"] as? Bool == true { return }
        if let eventKey = dict["eventKey"] as? String {
            let trimmed = eventKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { eventKeys.insert(trimmed) }
        }
        if let selectionKey = dict["selectionKey"] as? String {
            let trimmed = selectionKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { selectionKeys.insert(trimmed) }
        }
        if let choices = dict["choices"] as? [[String: Any]] {
            for choice in choices {
                if let key = choice["key"] as? String {
                    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { selectionKeys.insert(trimmed) }
                }
            }
        }
        for (_, child) in dict {
            if child is [String: Any] || child is [Any] {
                collectKeys(from: child, eventKeys: &eventKeys, selectionKeys: &selectionKeys)
            }
        }
    }
}
