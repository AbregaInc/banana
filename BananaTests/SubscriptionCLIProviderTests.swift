import XCTest

final class SubscriptionCLIProviderTests: XCTestCase {
    private var sampleTool: [String: Any] {
        [
            "name": "list_calendar_events",
            "description": "List events in a date range",
            "parameters": [
                "type": "object",
                "required": ["day"],
                "properties": [
                    "day": ["type": "string"],
                    "calendar": ["type": "string"],
                ],
            ],
        ]
    }

    func testSelectionPolicyTreatsAllSubscriptionsAsNonLocalTiers() {
        let gib: UInt64 = 1 << 30
        for provider in SubscriptionCLIProvider.allCases {
            XCTAssertEqual(LocalModelSelectionPolicy.subscriptionProvider(for: provider.choiceID), provider)
            XCTAssertEqual(SubscriptionCLIProvider.from(modelId: provider.modelId), provider)
            XCTAssertNil(LocalModelSelectionPolicy.resolve(
                choiceID: provider.choiceID,
                physicalBytes: 64 * gib,
                supportsLargeEngine: true
            ))
        }
        XCTAssertNil(LocalModelSelectionPolicy.subscriptionProvider(for: LocalModelSelectionPolicy.automaticChoiceID))
        XCTAssertNil(LocalModelSelectionPolicy.subscriptionProvider(for: LocalModelSelectionPolicy.appleChoiceID))
        XCTAssertNil(LocalModelSelectionPolicy.subscriptionProvider(for: "sub:unknown"))
        XCTAssertEqual(
            LocalModelSelectionPolicy.resolve(choiceID: "large", physicalBytes: 64 * gib, supportsLargeEngine: true),
            .large
        )
    }

    func testEffortDefaultsToOffAndPersistsPerProvider() {
        let suiteName = "SubscriptionCLIProviderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        for provider in SubscriptionCLIProvider.allCases {
            XCTAssertEqual(SubscriptionCLIProvider.effort(for: provider, defaults: defaults), .off)
            XCTAssertEqual(provider.defaultThinkingLevel, "off")
        }
        SubscriptionCLIProvider.setEffort(.medium, for: .claude, defaults: defaults)
        XCTAssertEqual(SubscriptionCLIProvider.effort(for: .claude, defaults: defaults), .medium)
        XCTAssertEqual(SubscriptionCLIProvider.effort(for: .codex, defaults: defaults), .off)
    }

    func testDynamicCodexCatalogPicksLatestMidTierAndAdaptsToNewReleases() throws {
        let currentCache = """
        {
          "models": [
            {"slug":"gpt-6.3-astra","display_name":"GPT-6.3-Astra","visibility":"list","priority":1,"description":"Our most capable model.","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]},
            {"slug":"gpt-6.2-astra","display_name":"GPT-6.2-Astra","visibility":"list","priority":2,"description":"Previous generation model for complex coding.","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"}]},
            {"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list","priority":3,"description":"Fast, go-to model for coding and everyday work.","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"}]},
            {"slug":"gpt-6.1-sol","display_name":"GPT-6.1-Sol","visibility":"list","priority":6,"description":"Previous generation model for coding and everyday work.","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"}]}
          ]
        }
        """
        let resolved = try XCTUnwrap(SubscriptionModelCatalog.resolveCodexDefault(from: Data(currentCache.utf8)))
        XCTAssertEqual(resolved.modelId, "gpt-6.2-sol")
        XCTAssertEqual(resolved.displayName, "GPT-6.2-Sol")
        XCTAssertEqual(resolved.supportedEfforts, ["low", "medium", "high"])
        XCTAssertEqual(SubscriptionModelCatalog.resolveEffortValue(requested: .off, supportedEfforts: resolved.supportedEfforts), "low")

        let futureCache = """
        {
          "models": [
            {"slug":"gpt-7.1-astra","display_name":"GPT-7.1-Astra","visibility":"list","priority":1,"description":"Flagship model.","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"}]},
            {"slug":"gpt-7.0-sol","display_name":"GPT-7.0-Sol","visibility":"list","priority":2,"description":"Fast, go-to model for everyday work.","supported_reasoning_levels":[{"effort":"none"},{"effort":"low"},{"effort":"medium"}]},
            {"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","visibility":"list","priority":4,"description":"Previous generation model.","supported_reasoning_levels":[{"effort":"low"}]}
          ]
        }
        """
        let future = try XCTUnwrap(SubscriptionModelCatalog.resolveCodexDefault(from: Data(futureCache.utf8)))
        XCTAssertEqual(future.modelId, "gpt-7.0-sol")
        XCTAssertEqual(SubscriptionModelCatalog.resolveEffortValue(requested: .off, supportedEfforts: future.supportedEfforts), "none")

        let renamedFamilyCache = """
        {
          "models": [
            {"slug":"omega-1-pro","display_name":"Omega 1 Pro","visibility":"list","priority":1,"description":"Top reasoning model.","supported_reasoning_levels":[{"effort":"medium"},{"effort":"high"}]},
            {"slug":"omega-1-core","display_name":"Omega 1 Core","visibility":"list","priority":2,"description":"Balanced model.","supported_reasoning_levels":[{"effort":"minimal"},{"effort":"low"},{"effort":"medium"}]}
          ]
        }
        """
        let renamed = try XCTUnwrap(SubscriptionModelCatalog.resolveCodexDefault(from: Data(renamedFamilyCache.utf8)))
        XCTAssertEqual(renamed.modelId, "omega-1-core")
        XCTAssertEqual(SubscriptionModelCatalog.resolveEffortValue(requested: .off, supportedEfforts: renamed.supportedEfforts), "minimal")
    }

    func testDynamicAgyCatalogPicksLatestMidTierAndClampsEffort() throws {
        let output = """
        \r\u{001B}[2Kgemini-4-neon-high            Gemini Neon (High)
        gemini-4-neon-low             Gemini Neon (Low)
        gemini-helium-high            Gemini Helium (High)
        gemini-helium-medium          Gemini Helium (Medium)
        gemini-helium-low             Gemini Helium (Low)
        gemini-4-hydrogen-low         Gemini Hydrogen (Low)
        gemini-pro-orchestrator-neon  Orchestrator (Neon)
        claude-sonnet-5-5-low         Claude Sonnet 5.5 (Low)
        """
        let resolved = try XCTUnwrap(SubscriptionModelCatalog.resolveAgyDefault(from: output))
        XCTAssertEqual(resolved.modelId, "gemini-helium")
        XCTAssertEqual(resolved.displayName, "Gemini Helium")
        XCTAssertEqual(resolved.supportedEfforts, ["low", "medium", "high"])
        XCTAssertEqual(SubscriptionModelCatalog.resolveEffortValue(requested: .off, supportedEfforts: resolved.supportedEfforts), "low")

        let futureOutput = """
        gemini-5-neon-high            Gemini 5 Neon (High)
        gemini-5-helium-none          Gemini 5 Helium (None)
        gemini-5-helium-low           Gemini 5 Helium (Low)
        gemini-4-helium-low           Gemini 4 Helium (Low)
        """
        let future = try XCTUnwrap(SubscriptionModelCatalog.resolveAgyDefault(from: futureOutput))
        XCTAssertEqual(future.modelId, "gemini-5-helium")
        XCTAssertEqual(SubscriptionModelCatalog.resolveEffortValue(requested: .off, supportedEfforts: future.supportedEfforts), "none")
    }

    func testModelOverridePersistsTrimmedValueAndClearsWhenBlank() {
        let suiteName = "SubscriptionCLIProviderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertNil(SubscriptionCLIProvider.modelOverride(for: .claude, defaults: defaults))
        SubscriptionCLIProvider.setModelOverride("  sonnet  ", for: .claude, defaults: defaults)
        XCTAssertEqual(SubscriptionCLIProvider.modelOverride(for: .claude, defaults: defaults), "sonnet")
        SubscriptionCLIProvider.setModelOverride("   ", for: .claude, defaults: defaults)
        XCTAssertNil(SubscriptionCLIProvider.modelOverride(for: .claude, defaults: defaults))
    }

    func testSchemaNormalizationHandlesConstOptionalPropertiesAndStripsSyntheticNulls() throws {
        let original: [String: Any] = [
            "type": "object",
            "required": ["kind", "title"],
            "properties": [
                "kind": ["const": "summary"],
                "title": ["type": "string"],
                "note": ["type": "string"],
                "items": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "required": ["id"],
                        "properties": [
                            "id": ["type": "string"],
                            "owner": ["type": "string"],
                        ],
                    ],
                ],
            ],
        ]

        let normalized = SubscriptionCLIProvider.normalizeSchemaForCLI(original)
        XCTAssertEqual(normalized["additionalProperties"] as? Bool, false)
        let required = Set(normalized["required"] as? [String] ?? [])
        XCTAssertEqual(required, ["items", "kind", "note", "title"])
        let props = try XCTUnwrap(normalized["properties"] as? [String: [String: Any]])
        XCTAssertNil(props["kind"]?["const"])
        XCTAssertEqual(props["kind"]?["type"] as? String, "string")
        XCTAssertEqual(props["kind"]?["enum"] as? [String], ["summary"])
        XCTAssertEqual(props["note"]?["type"] as? [String], ["string", "null"])

        let rawOutput: [String: Any] = [
            "kind": "summary",
            "title": "Plan",
            "note": NSNull(),
            "items": [["id": "1", "owner": NSNull()]],
        ]
        let cleaned = try XCTUnwrap(
            SubscriptionCLIProvider.stripSyntheticNulls(from: rawOutput, against: original) as? [String: Any]
        )
        XCTAssertEqual(cleaned["kind"] as? String, "summary")
        XCTAssertEqual(cleaned["title"] as? String, "Plan")
        XCTAssertNil(cleaned["note"])
        let items = try XCTUnwrap(cleaned["items"] as? [[String: Any]])
        XCTAssertEqual(items.first?["id"] as? String, "1")
        XCTAssertNil(items.first?["owner"])
    }

    func testPrepareInvocationBuildsToolEnvelopeAndPromptTranscript() throws {
        let request: [String: Any] = [
            "instructions": "Help Noor manage her calendar.",
            "tools": [sampleTool],
            "toolChoice": "required",
            "reasoning": "high",
            "messages": [
                ["role": "user", "text": "What is on tomorrow?"],
                [
                    "role": "assistant",
                    "content": [
                        ["type": "thinking", "thinking": "Need events"],
                        ["type": "toolCall", "id": "call-1", "name": "list_calendar_events", "arguments": ["day": "tomorrow"]],
                    ],
                ],
                [
                    "role": "toolResult",
                    "toolCallId": "call-1",
                    "toolName": "list_calendar_events",
                    "text": "Timeout",
                    "isError": true,
                ],
            ],
        ]

        let invocation = try SubscriptionCLIProvider.prepareInvocation(from: request)
        XCTAssertEqual(
            invocation.mode,
            .toolEnvelope(allowedTools: ["list_calendar_events"], requiresToolCall: true)
        )
        let properties = try XCTUnwrap(invocation.schema["properties"] as? [String: [String: Any]])
        XCTAssertEqual(properties["type"]?["enum"] as? [String], ["tool_calls"])
        XCTAssertTrue(invocation.prompt.contains("Help Noor manage her calendar."))
        XCTAssertTrue(invocation.prompt.contains("list_calendar_events"))
        XCTAssertTrue(invocation.prompt.contains("Tool failed: Timeout"))
        XCTAssertTrue(invocation.prompt.contains("<tool_call id=\"call-1\" name=\"list_calendar_events\">"))
    }

    func testPrepareInvocationRejectsInvalidInputs() {
        XCTAssertThrowsError(try SubscriptionCLIProvider.prepareInvocation(from: ["instructions": "Hi"]))
        XCTAssertThrowsError(try SubscriptionCLIProvider.prepareInvocation(from: [
            "instructions": "Hi",
            "tools": [[String: Any]](),
            "messages": [["role": "user", "text": "Hi"]],
            "toolChoice": "required",
        ]))
        XCTAssertThrowsError(try SubscriptionCLIProvider.prepareInvocation(from: [
            "instructions": "Hi",
            "tools": [sampleTool],
            "messages": [["role": "user", "text": "Hi"]],
            "responseSchema": ["type": "object", "properties": [:]],
        ]))
    }

    func testCLIArgumentsAndStdinPayloadsMatchEachCLIContract() throws {
        let claudeOffArgs = SubscriptionCLIProvider.claude.cliArguments(
            schemaJSON: "{\"type\":\"object\"}",
            schemaFilePath: "/tmp/schema.json",
            workingDirectory: "/tmp/work",
            model: nil,
            effort: .off
        )
        XCTAssertTrue(claudeOffArgs.contains("-p"))
        XCTAssertTrue(claudeOffArgs.contains("--tools"))
        XCTAssertTrue(claudeOffArgs.contains("--no-session-persistence"))
        XCTAssertFalse(claudeOffArgs.contains("--bare"))
        XCTAssertTrue(claudeOffArgs.contains("--model"))
        XCTAssertTrue(claudeOffArgs.contains("sonnet"))
        XCTAssertTrue(claudeOffArgs.contains("--settings"))
        XCTAssertTrue(claudeOffArgs.contains("{\"alwaysThinkingEnabled\":false}"))
        XCTAssertFalse(claudeOffArgs.contains("--effort"))
        let claudeOffEnv = SubscriptionCLIProvider.claude.extraEnvironment(for: .off)
        XCTAssertEqual(claudeOffEnv["MAX_THINKING_TOKENS"], "0")
        XCTAssertEqual(claudeOffEnv["CLAUDE_CODE_DISABLE_ADAPTIVE_THINKING"], "1")

        let claudeHighArgs = SubscriptionCLIProvider.claude.cliArguments(
            schemaJSON: "{\"type\":\"object\"}",
            schemaFilePath: "/tmp/schema.json",
            workingDirectory: "/tmp/work",
            model: "sonnet",
            effort: .high
        )
        XCTAssertTrue(claudeHighArgs.contains("--effort"))
        XCTAssertTrue(claudeHighArgs.contains("high"))
        XCTAssertFalse(claudeHighArgs.contains("--settings"))
        XCTAssertTrue(SubscriptionCLIProvider.claude.extraEnvironment(for: .high).isEmpty)

        let codexOffArgs = SubscriptionCLIProvider.codex.cliArguments(
            schemaJSON: "{\"type\":\"object\"}",
            schemaFilePath: "/tmp/schema.json",
            workingDirectory: "/tmp/work",
            model: "gpt-6.2-sol",
            effort: .off,
            supportedEfforts: ["low", "medium", "high"]
        )
        XCTAssertEqual(codexOffArgs.first, "exec")
        XCTAssertTrue(codexOffArgs.contains("--ephemeral"))
        XCTAssertTrue(codexOffArgs.contains("--output-schema"))
        XCTAssertTrue(codexOffArgs.contains("/tmp/schema.json"))
        XCTAssertTrue(codexOffArgs.contains("gpt-6.2-sol"))
        XCTAssertTrue(codexOffArgs.contains("--reasoning-summary"))
        XCTAssertTrue(codexOffArgs.contains("none"))
        XCTAssertTrue(codexOffArgs.contains("--effort"))
        XCTAssertTrue(codexOffArgs.contains("low"))
        XCTAssertEqual(codexOffArgs.last, "-")

        let agyOffArgs = SubscriptionCLIProvider.agy.cliArguments(
            schemaJSON: "{\"type\":\"object\"}",
            schemaFilePath: "/tmp/schema.json",
            workingDirectory: "/tmp/work",
            model: "gemini-helium",
            effort: .off,
            supportedEfforts: ["low", "medium", "high", "xhigh"]
        )
        XCTAssertTrue(agyOffArgs.contains("--input-format"))
        XCTAssertTrue(agyOffArgs.contains("stream-json"))
        XCTAssertTrue(agyOffArgs.contains("--json-schema"))
        XCTAssertTrue(agyOffArgs.contains("gemini-helium"))
        XCTAssertTrue(agyOffArgs.contains("--effort"))
        XCTAssertTrue(agyOffArgs.contains("low"))

        let agyStdin = try SubscriptionCLIProvider.agy.stdinPayload(prompt: "Hello")
        let agyEnvelope = try XCTUnwrap(JSONSerialization.jsonObject(with: agyStdin) as? [String: Any])
        XCTAssertEqual(agyEnvelope["event"] as? String, "user")
        XCTAssertEqual((agyEnvelope["message"] as? [String: Any])?["content"] as? String, "Hello")
    }

    func testParsesClaudeCodexAndAgyOutputsIncludingMetricsAndAuthErrors() throws {
        let claudeOut = """
        {"type":"system","subtype":"init"}
        {"type":"result","is_error":false,"duration_ms":910,"ttft_stream_ms":420,"structured_output":{"type":"text","text":"All clear.","tool_calls":[]},"usage":{"input_tokens":120,"output_tokens":18,"cache_read_input_tokens":80}}
        """
        let claudeParsed = try SubscriptionCLIProvider.claude.parseOutput(stdout: claudeOut, stderr: "", exitCode: 0)
        XCTAssertEqual(claudeParsed.durationMs, 910)
        XCTAssertEqual(claudeParsed.ttftMs, 420)
        XCTAssertEqual(claudeParsed.cachedTokens, 80)
        XCTAssertEqual(claudeParsed.structuredObject?["text"] as? String, "All clear.")

        let claudeAuthFail = """
        {"type":"result","is_error":true,"api_error":"no_credential","result":"Not logged in · Please run /login"}
        """
        XCTAssertThrowsError(try SubscriptionCLIProvider.claude.parseOutput(stdout: claudeAuthFail, stderr: "", exitCode: 1)) { error in
            let failure = error as? SubscriptionCLIProvider.ProtocolFailure
            XCTAssertEqual(failure?.kind, .authenticationRequired)
            XCTAssertTrue(failure?.message.contains("claude auth login") == true)
        }

        let codexOut = """
        {"type":"thread.started","thread_id":"t1"}
        {"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":"{\\"type\\":\\"tool_calls\\",\\"text\\":\\"\\",\\"tool_calls\\":[{\\"name\\":\\"list_calendar_events\\",\\"arguments_json\\":\\"{\\\\\\"day\\\\\\":\\\\\\"tomorrow\\\\\\"}\\"}]}"}}
        {"type":"turn.completed","usage":{"input_tokens":500,"cached_input_tokens":200,"output_tokens":45}}
        """
        let codexParsed = try SubscriptionCLIProvider.codex.parseOutput(stdout: codexOut, stderr: "", exitCode: 0)
        XCTAssertEqual(codexParsed.inputTokens, 500)
        XCTAssertEqual(codexParsed.cachedTokens, 200)
        XCTAssertEqual(codexParsed.outputTokens, 45)
        XCTAssertEqual(codexParsed.structuredObject?["type"] as? String, "tool_calls")

        let agyOut = """
        {"event":"init","conversation_id":"c1"}
        {"event":"result","result":{"status":"SUCCESS","duration_seconds":2.5,"structured_output":{"text":"Done"},"usage":{"input_tokens":300,"output_tokens":20,"cache_read_tokens":150}}}
        """
        let agyParsed = try SubscriptionCLIProvider.agy.parseOutput(stdout: agyOut, stderr: "", exitCode: 0)
        XCTAssertEqual(agyParsed.durationMs, 2500)
        XCTAssertEqual(agyParsed.cachedTokens, 150)
        XCTAssertEqual(agyParsed.structuredObject?["text"] as? String, "Done")
    }

    func testDecodesParallelToolCallsAndEnforcesRequiredAndAllowedToolInvariants() throws {
        let request: [String: Any] = [
            "instructions": "Help",
            "tools": [
                sampleTool,
                ["name": "list_tasks", "description": "List tasks", "parameters": ["type": "object", "properties": [:]]],
            ],
            "toolChoice": "required",
            "messages": [["role": "user", "text": "Plan my day"]],
        ]
        let invocation = try SubscriptionCLIProvider.prepareInvocation(from: request)

        let parallelResult = SubscriptionCLIProvider.ParsedCLIResult(
            structuredObject: [
                "type": "tool_calls",
                "text": "",
                "tool_calls": [
                    ["name": "list_calendar_events", "arguments_json": "{\"day\":\"today\"}"],
                    ["name": "list_tasks", "arguments_json": ""],
                ],
            ],
            rawText: nil,
            durationMs: nil,
            ttftMs: nil,
            inputTokens: nil,
            outputTokens: nil,
            cachedTokens: nil
        )
        var counter = 0
        let decoded = try SubscriptionCLIProvider.codex.decodeBananaResponse(
            from: parallelResult,
            invocation: invocation,
            makeID: {
                counter += 1
                return "call-\(counter)"
            }
        )
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(decoded.utf8)) as? [String: Any])
        let content = try XCTUnwrap(payload["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[0]["id"] as? String, "call-1")
        XCTAssertEqual(content[0]["name"] as? String, "list_calendar_events")
        XCTAssertEqual((content[0]["arguments"] as? [String: Any])?["day"] as? String, "today")
        XCTAssertEqual(content[1]["id"] as? String, "call-2")
        XCTAssertEqual(content[1]["name"] as? String, "list_tasks")
        XCTAssertEqual((content[1]["arguments"] as? [String: Any])?.isEmpty, true)

        let textWhenRequired = SubscriptionCLIProvider.ParsedCLIResult(
            structuredObject: ["type": "text", "text": "Not calling a tool", "tool_calls": []],
            rawText: nil,
            durationMs: nil,
            ttftMs: nil,
            inputTokens: nil,
            outputTokens: nil,
            cachedTokens: nil
        )
        XCTAssertThrowsError(try SubscriptionCLIProvider.codex.decodeBananaResponse(from: textWhenRequired, invocation: invocation))

        let disallowedTool = SubscriptionCLIProvider.ParsedCLIResult(
            structuredObject: [
                "type": "tool_calls",
                "text": "",
                "tool_calls": [["name": "run_shell", "arguments_json": "{}"]],
            ],
            rawText: nil,
            durationMs: nil,
            ttftMs: nil,
            inputTokens: nil,
            outputTokens: nil,
            cachedTokens: nil
        )
        XCTAssertThrowsError(try SubscriptionCLIProvider.codex.decodeBananaResponse(from: disallowedTool, invocation: invocation))

        let malformedArgs = SubscriptionCLIProvider.ParsedCLIResult(
            structuredObject: [
                "type": "tool_calls",
                "text": "",
                "tool_calls": [["name": "list_calendar_events", "arguments_json": "[1,2]"]],
            ],
            rawText: nil,
            durationMs: nil,
            ttftMs: nil,
            inputTokens: nil,
            outputTokens: nil,
            cachedTokens: nil
        )
        XCTAssertThrowsError(try SubscriptionCLIProvider.codex.decodeBananaResponse(from: malformedArgs, invocation: invocation))
        XCTAssertTrue(SubscriptionCLIProvider.claude.isTerminalEventLine(#"{"type":"result","is_error":false,"result":"OK"}"#))
        XCTAssertFalse(SubscriptionCLIProvider.claude.isTerminalEventLine(#"{"type":"assistant","message":{}}"#))
        XCTAssertTrue(SubscriptionCLIProvider.codex.isTerminalEventLine(#"{"type":"turn.completed","usage":{}}"#))
        XCTAssertTrue(SubscriptionCLIProvider.codex.isTerminalEventLine(#"{"type":"turn.failed","error":{"message":"err"}}"#))
        XCTAssertFalse(SubscriptionCLIProvider.codex.isTerminalEventLine(#"{"type":"item.completed","item":{}}"#))
        XCTAssertTrue(SubscriptionCLIProvider.agy.isTerminalEventLine(#"{"event":"result","result":{"status":"SUCCESS"}}"#))
        XCTAssertFalse(SubscriptionCLIProvider.agy.isTerminalEventLine(#"{"event":"step_update"}"#))
    }

    func testSettingsPresentationFormatsSubscriptionProviders() {
        for provider in SubscriptionCLIProvider.allCases {
            XCTAssertEqual(
                LocalModelSettingsPresentation.capacitySummary(
                    usesAppleIntelligence: false,
                    contextWindow: nil,
                    subscriptionProvider: provider
                ),
                "Long conversations"
            )
            XCTAssertEqual(
                LocalModelSettingsPresentation.engineLabel(
                    usesAppleIntelligence: false,
                    serverModel: nil,
                    supportsMlxServe: false,
                    subscriptionProvider: provider
                ),
                provider.engineLabel
            )
            XCTAssertEqual(
                LocalModelSettingsPresentation.contextLabel(
                    usesAppleIntelligence: false,
                    contextWindow: nil,
                    subscriptionProvider: provider
                ),
                "128K tokens"
            )
        }
    }

    func testMCPCLIArgumentsAndPromptGuidanceForClaudeAndCodex() throws {
        let claudeMCP = SubscriptionCLIProvider.claude.cliArguments(
            schemaJSON: "{}",
            schemaFilePath: "/tmp/schema.json",
            workingDirectory: "/tmp/work",
            model: "sonnet",
            effort: .off,
            mcpConfigFilePath: "/tmp/mcp.json"
        )
        XCTAssertTrue(claudeMCP.contains("--mcp-config"))
        XCTAssertTrue(claudeMCP.contains("/tmp/mcp.json"))
        XCTAssertTrue(claudeMCP.contains("--strict-mcp-config"))
        XCTAssertTrue(claudeMCP.contains("--tools"))

        let codexMCP = SubscriptionCLIProvider.codex.cliArguments(
            schemaJSON: "{}",
            schemaFilePath: "/tmp/schema.json",
            workingDirectory: "/tmp/work",
            model: "gpt-6.2-sol",
            effort: .off,
            mcpEndpointURL: "http://127.0.0.1:51234/mcp",
            mcpBearerToken: "tok-123"
        )
        XCTAssertTrue(codexMCP.contains("mcp_servers.banana.url=\"http://127.0.0.1:51234/mcp\""))
        XCTAssertTrue(codexMCP.contains("mcp_servers.banana.bearer_token_env_var=\"\(SubscriptionCLIProvider.codexMCPBearerTokenEnvVar)\""))
        XCTAssertFalse(codexMCP.joined(separator: " ").contains("tok-123"))

        let codexEnv = SubscriptionCLIProvider.codex.extraEnvironment(for: .off, mcpBearerToken: "tok-123")
        XCTAssertEqual(codexEnv[SubscriptionCLIProvider.codexMCPBearerTokenEnvVar], "tok-123")

        XCTAssertFalse(SubscriptionCLIProvider.allowedReadOnlyMCPToolNames.contains("save_personal_preference"))
        XCTAssertFalse(SubscriptionCLIProvider.allowedReadOnlyMCPToolNames.contains("control_podcast"))
        XCTAssertFalse(SubscriptionCLIProvider.allowedReadOnlyMCPToolNames.contains("prepare_mail_draft"))
        XCTAssertFalse(SubscriptionCLIProvider.allowedReadOnlyMCPToolNames.contains("prepare_whatsapp_reply"))
        XCTAssertTrue(SubscriptionCLIProvider.allowedReadOnlyMCPToolNames.contains("read_mail_thread"))

        let mcpInvocation = try SubscriptionCLIProvider.prepareInvocation(
            from: [
                "instructions": "Be helpful.",
                "tools": [
                    ["name": "read_mail_attachments", "description": "Read attachments", "parameters": ["type": "object", "properties": [:]]],
                    ["name": "prepare_event", "description": "Prepare event", "parameters": ["type": "object", "properties": [:]]],
                ],
                "messages": [["role": "user", "text": "Add events from the PDF"]],
            ],
            mcpToolNames: ["read_mail_attachments"]
        )
        XCTAssertTrue(mcpInvocation.prompt.contains("connected `banana` MCP server"))
        XCTAssertTrue(mcpInvocation.prompt.contains("read_mail_attachments"))
    }

    func testMCPObservationCollectorExtractsOpaqueKeysAndAttachesEnvelope() throws {
        let collector = MCPObservationCollector()
        collector.record(
            toolName: "list_calendar_events",
            resultJSON: #"{"events":[{"eventKey":"evt_1","title":"Session A"},{"eventKey":"evt_2","title":"Session B"}]}"#
        )
        collector.record(
            toolName: "read_mail_thread",
            resultJSON: #"{"selectionKey":"sel_top","choices":[{"key":"sel_choice"}],"threads":[{"selectionKey":"sel_nested"}]}"#
        )
        collector.record(
            toolName: "read_mail_attachments",
            resultJSON: #"{"isError":true,"eventKey":"ignored_err_key"}"#
        )
        let snapshot = collector.snapshot()
        XCTAssertEqual(snapshot.toolNames, ["list_calendar_events", "read_mail_attachments", "read_mail_thread"])
        XCTAssertEqual(snapshot.eventKeys, ["evt_1", "evt_2"])
        XCTAssertEqual(snapshot.selectionKeys, ["sel_choice", "sel_nested", "sel_top"])

        let enriched = MCPObservationCollector.attachingMCPObservations(#"{"content":[{"type":"text","text":"ok"}]}"#, snapshot: snapshot)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(enriched.utf8)) as? [String: Any])
        let observed = try XCTUnwrap(obj["mcpObserved"] as? [String: Any])
        XCTAssertEqual(observed["eventKeys"] as? [String], ["evt_1", "evt_2"])
        XCTAssertEqual(observed["selectionKeys"] as? [String], ["sel_choice", "sel_nested", "sel_top"])
        XCTAssertEqual(observed["toolNames"] as? [String], ["list_calendar_events", "read_mail_attachments", "read_mail_thread"])
    }
}
