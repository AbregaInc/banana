import XCTest

final class LocalInferenceTransportTests: XCTestCase {
    private func input(_ messages: [[String: Any]] = [["role": "user", "text": "Hello"]]) -> [String: Any] {
        ["instructions": "Be helpful", "tools": [], "messages": messages, "reasoning": "medium", "maxTokens": 8192]
    }
    private func response(_ message: [String: Any], finish: String = "stop") -> [String: Any] {
        ["choices": [["finish_reason": finish, "message": message.merging(["role": "assistant"]) { original, _ in original }]]]
    }
    func testPairedTransportRequiresTheGrantedRecipientAndKeepsItsMarkerLocal() throws {
        let message = #"{"pairedRecipient":"fixture-peer","messages":[{"role":"user","text":"hello"}]}"#
        let payload = try LocalInferenceTransport.pairedPayload(message, recipient: "fixture-peer")
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        XCTAssertNil(parsed["pairedRecipient"])
        XCTAssertEqual((parsed["messages"] as? [[String: String]])?.first?["text"], "hello")
        XCTAssertThrowsError(try LocalInferenceTransport.pairedPayload(message, recipient: "another-peer"))
        XCTAssertThrowsError(try LocalInferenceTransport.pairedPayload(#"{"messages":[]}"#, recipient: "fixture-peer"))
    }

    func testSuppressedPreviewsRemainLocalWhileTheStreamStillRuns() throws {
        var request = input()
        XCTAssertTrue(LocalInferenceTransport.permitsLivePreview(request))
        request["withholdPreview"] = true
        request["pairedRecipient"] = "fixture-peer"
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let encoded = try LocalInferenceTransport.pairedPayload(raw, recipient: "fixture-peer")
        let received = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
        XCTAssertFalse(LocalInferenceTransport.permitsLivePreview(received))
        let sent = try LocalInferenceTransport.payload(received, serverModel: "mlx/test", maxTokens: 8192, backend: .mlxServe, stream: true)
        XCTAssertEqual(sent["stream"] as? Bool, true)
        XCTAssertNil(sent["withholdPreview"])
        request["withholdPreview"] = false
        XCTAssertTrue(LocalInferenceTransport.permitsLivePreview(request))
    }

    func testPreservesReasoningToolsAndFailedResults() throws {
        let request = input([
            ["role": "assistant", "content": [["type": "thinking", "thinking": "Context"], ["type": "text", "text": "Looking"],
                ["type": "toolCall", "id": "call-1", "name": "list_notes", "arguments": ["limit": 3]]]],
            ["role": "toolResult", "toolCallId": "call-1", "toolName": "list_notes", "text": "Unavailable", "isError": true],
        ])
        let payload = try LocalInferenceTransport.payload(request, serverModel: "locals/test", maxTokens: 8192)
        let messages = payload["messages"] as! [[String: Any]]
        XCTAssertEqual(messages[1]["reasoning_content"] as? String, "Context")
        XCTAssertEqual(messages[1]["content"] as? String, "Looking")
        let calls = messages[1]["tool_calls"] as! [[String: Any]]
        XCTAssertEqual(calls[0]["id"] as? String, "call-1")
        XCTAssertEqual(messages[2]["tool_call_id"] as? String, "call-1")
        XCTAssertEqual(messages[2]["content"] as? String, "Tool failed: Unavailable")
    }
    func testRejectsUnsupportedInputBeforeInference() {
        XCTAssertThrowsError(try LocalInferenceTransport.payload(input([["role": "assistant", "content": [["type": "image"]]]]), serverModel: "locals/test", maxTokens: 8192))
        XCTAssertThrowsError(try LocalInferenceTransport.payload(input([["role": "unknown"]]), serverModel: "locals/test", maxTokens: 8192))
    }
    func testUsesProfileSamplingAndHonorsExplicitRequestTemperature() throws {
        var request = input()
        let profile = try LocalInferenceTransport.payload(request, serverModel: "mlx/test", maxTokens: 4096, temperature: 0.1, topP: 1, topK: 0)
        XCTAssertEqual(profile["temperature"] as? Double, 0.1)
        XCTAssertEqual(profile["top_p"] as? Double, 1)
        XCTAssertEqual(profile["top_k"] as? Int, 0)
        request["temperature"] = 0.3
        let explicit = try LocalInferenceTransport.payload(request, serverModel: "mlx/test", maxTokens: 4096, temperature: 0.1)
        XCTAssertEqual(explicit["temperature"] as? Double, 0.3)
        let original = try LocalInferenceTransport.payload(input(), serverModel: "locals/test", maxTokens: 4096)
        XCTAssertEqual(original["temperature"] as? Double, 0.6)
        XCTAssertEqual(original["top_p"] as? Double, 0.95)
        XCTAssertEqual(original["top_k"] as? Int, 20)
    }
    func testRejectsInvalidProfileSamplingBeforeInference() {
        XCTAssertThrowsError(try LocalInferenceTransport.payload(input(), serverModel: "mlx/test", maxTokens: 4096, temperature: .nan))
        XCTAssertThrowsError(try LocalInferenceTransport.payload(input(), serverModel: "mlx/test", maxTokens: 4096, topP: 0))
        XCTAssertThrowsError(try LocalInferenceTransport.payload(input(), serverModel: "mlx/test", maxTokens: 4096, topK: -1))
        var request = input(); request["temperature"] = -1.0
        XCTAssertThrowsError(try LocalInferenceTransport.payload(request, serverModel: "mlx/test", maxTokens: 4096))
    }
    func testCapsBudgetAndPassesExplicitReasoningPolicy() throws {
        var request = input()
        let medium = try LocalInferenceTransport.payload(request, serverModel: "locals/test", maxTokens: 4096)
        XCTAssertEqual(medium["max_tokens"] as? Int, 4096)
        XCTAssertEqual(medium["reasoning_effort"] as? String, "medium")
        request["reasoning"] = "off"
        let off = try LocalInferenceTransport.payload(request, serverModel: "locals/test", maxTokens: 4096)
        XCTAssertEqual(off["reasoning_effort"] as? String, "none")
        XCTAssertEqual((off["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool, false)
    }
    func testCapturesIntentWithoutExecutingAndKeepsIdentity() throws {
        let raw = try LocalInferenceTransport.content(response(["reasoning_content": "Think", "content": "Review this", "tool_calls": [
            ["id": "exact-id", "type": "function", "function": ["name": "prepare_meal_copy", "arguments": "{\"day\":\"tomorrow\",\"mealID\":\"exact-meal\"}"]],
        ]], finish: "tool_calls"))
        let content = (try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(content.map { $0["type"] as! String }, ["thinking", "text", "toolCall"])
        XCTAssertEqual(content[2]["id"] as? String, "exact-id")
        XCTAssertEqual((content[2]["arguments"] as? [String: Any])?["mealID"] as? String, "exact-meal")
    }
    func testRejectsTruncatedToolIntentEvenWhenArgumentsLookComplete() {
        XCTAssertThrowsError(try LocalInferenceTransport.content(response(["tool_calls": [["id": "x", "type": "function", "function": ["name": "create_note", "arguments": "{\"text\":\"x\"}"]]]], finish: "length")))
    }
    func testRejectsMalformedArgumentsAndReasoningWithoutAnswer() {
        for arguments in ["[]", "invalid", "null"] {
            XCTAssertThrowsError(try LocalInferenceTransport.content(response(["tool_calls": [["id": "x", "type": "function", "function": ["name": "create_note", "arguments": arguments]]]])))
        }
        XCTAssertThrowsError(try LocalInferenceTransport.content(response(["reasoning_content": "Still thinking"])))
        XCTAssertThrowsError(try LocalInferenceTransport.content(response(["content": "Done", "tool_calls": ["function": "invalid"]])))
        XCTAssertThrowsError(try LocalInferenceTransport.content(response(["content": "Done", "role": "user"])))
    }
    private var tool: [String: Any] {
        ["name": "write_reply", "description": "Write the reply", "parameters": ["type": "object", "properties": [:]]]
    }
    func testRequiredToolChoiceReachesBothBackends() throws {
        var request = input(); request["tools"] = [tool]; request["toolChoice"] = "required"
        for backend in [LocalInferenceTransport.Backend.worker, .mlxServe] {
            let payload = try LocalInferenceTransport.payload(request, serverModel: "mlxserve/test", maxTokens: 4096, backend: backend)
            XCTAssertEqual(payload["tool_choice"] as? String, "required")
        }
        request["toolChoice"] = nil
        XCTAssertEqual(try LocalInferenceTransport.payload(request, serverModel: "locals/test", maxTokens: 4096)["tool_choice"] as? String, "auto")
    }
    func testRejectsUnknownOrToollessToolChoice() {
        var request = input(); request["tools"] = [tool]; request["toolChoice"] = "none"
        XCTAssertThrowsError(try LocalInferenceTransport.payload(request, serverModel: "locals/test", maxTokens: 4096))
        var toolless = input(); toolless["toolChoice"] = "required"
        XCTAssertThrowsError(try LocalInferenceTransport.payload(toolless, serverModel: "locals/test", maxTokens: 4096))
    }
    func testMlxServeGetsTopLevelThinkingControls() throws {
        var request = input(); request["reasoning"] = "off"
        let off = try LocalInferenceTransport.payload(request, serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe)
        XCTAssertEqual(off["enable_thinking"] as? Bool, false)
        XCTAssertEqual(off["reasoning_effort"] as? String, "none")
        XCTAssertNil(off["chat_template_kwargs"])
        XCTAssertNil(off["reasoning_budget_tokens"])
        request["reasoning"] = "low"; request["reasoningBudget"] = 512
        let low = try LocalInferenceTransport.payload(request, serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe)
        XCTAssertEqual(low["enable_thinking"] as? Bool, true)
        XCTAssertEqual(low["reasoning_effort"] as? String, "low")
        XCTAssertEqual(low["reasoning_budget_tokens"] as? Int, 512)
        request["reasoningBudget"] = 0
        XCTAssertThrowsError(try LocalInferenceTransport.payload(request, serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe))
    }
    func testWorkerKeepsChatTemplateThinkingControls() throws {
        var request = input(); request["reasoningBudget"] = 512
        let payload = try LocalInferenceTransport.payload(request, serverModel: "locals/test", maxTokens: 4096)
        XCTAssertEqual((payload["chat_template_kwargs"] as? [String: Any])?["enable_thinking"] as? Bool, true)
        XCTAssertNil(payload["enable_thinking"])
        XCTAssertNil(payload["reasoning_budget_tokens"])
    }
    func testMacTierNeedsThirtyTwoGiBAndTheLargeEngine() {
        let gib: UInt64 = 1 << 30
        XCTAssertEqual(MacInferenceTier.select(physicalBytes: 16 * gib, supportsLargeEngine: true), .compact)
        XCTAssertEqual(MacInferenceTier.select(physicalBytes: 18 * gib, supportsLargeEngine: true), .compact)
        XCTAssertEqual(MacInferenceTier.select(physicalBytes: 24 * gib, supportsLargeEngine: true), .medium)
        XCTAssertEqual(MacInferenceTier.select(physicalBytes: 24 * gib, supportsLargeEngine: false), .compact)
        XCTAssertEqual(MacInferenceTier.select(physicalBytes: 32 * gib, supportsLargeEngine: true), .large)
        XCTAssertEqual(MacInferenceTier.select(physicalBytes: 64 * gib, supportsLargeEngine: true), .large)
        XCTAssertEqual(MacInferenceTier.select(physicalBytes: 64 * gib, supportsLargeEngine: false), .compact)
        XCTAssertEqual(MacInferenceTier.large.manifestResource, "pi-local-model-gemma")
        XCTAssertEqual(MacInferenceTier.medium.manifestResource, "pi-local-model-nemotron")
        XCTAssertEqual(MacInferenceTier.compact.manifestResource, "pi-local-model")
    }
    func testNemotronPinDecodesWithShardedWeightsAndMlxServeEngine() throws {
        let url = SourceTree.root.appending(path: "Banana/Pi/Resources/pi-local-model-nemotron.json")
        let manifest = try JSONDecoder().decode(PinnedModelFiles.Manifest.self, from: Data(contentsOf: url))
        XCTAssertEqual(manifest.revision, "0c204a16b6b186d1434e70f5fc2ca2e30984a006")
        XCTAssertTrue(manifest.profile.serverModel.hasPrefix("mlxserve/"))
        XCTAssertNotNil(manifest.files["model.safetensors.index.json"])
        XCTAssertNil(manifest.files["optiq_vision.safetensors"])
        XCTAssertEqual(manifest.files.keys.filter { $0.hasSuffix(".safetensors") }.count, 2)
        XCTAssertTrue(manifest.files.values.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 })
        XCTAssertLessThan(manifest.profile.maxTokens, manifest.profile.contextWindow)
    }
    func testGemmaPinDecodesWithShardedWeightsAndMlxServeEngine() throws {
        let url = SourceTree.root.appending(path: "Banana/Pi/Resources/pi-local-model-gemma.json")
        let manifest = try JSONDecoder().decode(PinnedModelFiles.Manifest.self, from: Data(contentsOf: url))
        XCTAssertEqual(manifest.revision, "0d77464eeb233a2da68ebf9d7dc4edaac7db956d")
        XCTAssertTrue(manifest.profile.serverModel.hasPrefix("mlxserve/"))
        XCTAssertNotNil(manifest.files["model.safetensors.index.json"])
        XCTAssertEqual(manifest.files.keys.filter { $0.hasSuffix(".safetensors") }.count, 3)
        XCTAssertTrue(manifest.files.values.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 })
        XCTAssertLessThan(manifest.profile.maxTokens, manifest.profile.contextWindow)
    }

    func testReasoningFieldFallbackAndPrecedence() throws {
        let fallbackRaw = try LocalInferenceTransport.content(response(["reasoning": "Step A", "content": "Done"]))
        let fallbackContent = (try JSONSerialization.jsonObject(with: Data(fallbackRaw.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(fallbackContent[0]["thinking"] as? String, "Step A")
        XCTAssertEqual(fallbackContent[1]["text"] as? String, "Done")

        let bothRaw = try LocalInferenceTransport.content(response(["reasoning_content": "Primary", "reasoning": "Secondary", "content": "Ok"]))
        let bothContent = (try JSONSerialization.jsonObject(with: Data(bothRaw.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(bothContent[0]["thinking"] as? String, "Primary")

        let emptyPrimaryRaw = try LocalInferenceTransport.content(response(["reasoning_content": "", "reasoning": "Fallback", "content": "Ok"]))
        let emptyPrimaryContent = (try JSONSerialization.jsonObject(with: Data(emptyPrimaryRaw.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(emptyPrimaryContent[0]["thinking"] as? String, "Fallback")

        XCTAssertThrowsError(try LocalInferenceTransport.content(response(["reasoning": "Only thinking"])))
    }

    func testDistinguishesEmptyResponseFromReasoningOnlyResponse() {
        do {
            _ = try LocalInferenceTransport.content(response(["content": ""]))
            XCTFail("Expected empty response error")
        } catch let error as LocalInferenceTransport.EmptyResponseError {
            XCTAssertEqual(error, .empty)
            XCTAssertEqual(error.localizedDescription, "The local model returned an empty response.")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try LocalInferenceTransport.content(response(["reasoning_content": "Still thinking"]))
            XCTFail("Expected reasoning-only response error")
        } catch let error as LocalInferenceTransport.EmptyResponseError {
            XCTAssertEqual(error, .reasoningOnly)
            XCTAssertEqual(error.localizedDescription, "The local model returned reasoning without an answer.")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testToolRecoveryPayloadBuildsGrammarSchemaAndDisablesThinking() throws {
        XCTAssertNil(try LocalInferenceTransport.toolRecoveryPayload(input(), serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe))

        var structured = input()
        structured["tools"] = [[String: Any]]()
        structured["responseSchema"] = ["type": "object", "properties": [:]]
        XCTAssertNil(try LocalInferenceTransport.toolRecoveryPayload(structured, serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe))

        var requiredRequest = input()
        requiredRequest["tools"] = [tool]
        requiredRequest["toolChoice"] = "required"
        requiredRequest["reasoning"] = "low"
        requiredRequest["reasoningBudget"] = 256
        let requiredPayload = try XCTUnwrap(try LocalInferenceTransport.toolRecoveryPayload(
            requiredRequest, serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe))
        XCTAssertNil(requiredPayload["tools"])
        XCTAssertNil(requiredPayload["tool_choice"])
        XCTAssertNil(requiredPayload["parallel_tool_calls"])
        XCTAssertEqual(requiredPayload["enable_thinking"] as? Bool, false)
        XCTAssertEqual(requiredPayload["reasoning_effort"] as? String, "none")
        XCTAssertNil(requiredPayload["reasoning_budget_tokens"])
        let requiredFormat = try XCTUnwrap(requiredPayload["response_format"] as? [String: Any])
        let requiredJSON = try XCTUnwrap(requiredFormat["json_schema"] as? [String: Any])
        XCTAssertEqual(requiredJSON["name"] as? String, "tool_recovery")
        let requiredSchema = try XCTUnwrap(requiredJSON["schema"] as? [String: Any])
        XCTAssertNil(requiredSchema["anyOf"])
        let requiredSystem = try XCTUnwrap((requiredPayload["messages"] as? [[String: Any]])?.first?["content"] as? String)
        XCTAssertTrue(requiredSystem.contains("- write_reply: Write the reply"))

        var autoRequest = input()
        autoRequest["tools"] = [tool]
        autoRequest["toolChoice"] = "auto"
        let autoPayload = try XCTUnwrap(try LocalInferenceTransport.toolRecoveryPayload(
            autoRequest, serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe))
        let autoFormat = try XCTUnwrap(autoPayload["response_format"] as? [String: Any])
        let autoJSON = try XCTUnwrap(autoFormat["json_schema"] as? [String: Any])
        let autoSchema = try XCTUnwrap(autoJSON["schema"] as? [String: Any])
        let variants = try XCTUnwrap(autoSchema["anyOf"] as? [[String: Any]])
        XCTAssertEqual(variants.count, 2)
        let textProps = try XCTUnwrap(variants[1]["properties"] as? [String: Any])
        XCTAssertEqual((textProps["type"] as? [String: Any])?["const"] as? String, "text")
        XCTAssertEqual((textProps["text"] as? [String: Any])?["minLength"] as? Int, 1)

        var toolResultRequest = input([
            ["role": "user", "text": "Can we approve this?"],
            ["role": "assistant", "content": [["type": "toolCall", "id": "call_1", "name": "write_reply", "arguments": ["body": "Yes"]]]],
            ["role": "toolResult", "toolCallId": "call_1", "text": #"{"accepted":false}"#, "isError": false],
        ])
        toolResultRequest["tools"] = [tool]
        toolResultRequest["toolChoice"] = "required"
        let cappedPayload = try XCTUnwrap(try LocalInferenceTransport.toolRecoveryPayload(
            toolResultRequest, serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe))
        XCTAssertEqual(cappedPayload["max_tokens"] as? Int, 768)
        let cappedMessages = try XCTUnwrap(cappedPayload["messages"] as? [[String: Any]])
        XCTAssertEqual(cappedMessages.last?["role"] as? String, "user")
        XCTAssertEqual(
            cappedMessages.last?["content"] as? String,
            "Return the next action as a single JSON object matching the response schema."
        )
    }

    func testRecoveredContentTranslatesToolCallAndTextAndFailsClosed() throws {
        var req = input([["role": "user", "text": "Upcoming PT sessions with Noor on the 3rd, 8th, 10th, 15th, and 17th — confirm?"]])
        let selectTool: [String: Any] = [
            "name": "select_capability",
            "description": "Classify outcome",
            "parameters": ["type": "object", "properties": ["operation": ["type": "string"], "section": ["type": "string"]]],
        ]
        req["tools"] = [selectTool, tool]
        req["toolChoice"] = "auto"

        let callJSON = #"{"type":"tool_call","name":"select_capability","arguments":{"operation":"clarify","section":"plan"}}"#
        let toolOut = try LocalInferenceTransport.recoveredContent(
            response(["reasoning_content": "Brief thought", "content": callJSON]),
            request: req,
            makeID: { "fixed-id" })
        let toolBlocks = (try JSONSerialization.jsonObject(with: Data(toolOut.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(toolBlocks.map { $0["type"] as! String }, ["thinking", "toolCall"])
        XCTAssertEqual(toolBlocks[1]["id"] as? String, "fixed-id")
        XCTAssertEqual(toolBlocks[1]["name"] as? String, "select_capability")
        XCTAssertEqual((toolBlocks[1]["arguments"] as? [String: Any])?["operation"] as? String, "clarify")

        let textOut = try LocalInferenceTransport.recoveredContent(
            response(["content": #"{"type":"text","text":"Could you share which dates to check?"}"#]),
            request: req)
        let textBlocks = (try JSONSerialization.jsonObject(with: Data(textOut.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(textBlocks.map { $0["type"] as! String }, ["text"])
        XCTAssertEqual(textBlocks[0]["text"] as? String, "Could you share which dates to check?")

        var requiredReq = req
        requiredReq["toolChoice"] = "required"
        for bad in [
            response(["content": #"{"type":"text","text":"Not allowed when required"}"#]),
            response(["content": #"{"type":"tool_call","name":"unknown_tool","arguments":{}}"#]),
            response(["content": #"{"type":"tool_call","name":"select_capability","arguments":[]}"#]),
            response(["content": #"{"type":"text","text":"   "}"#]),
            response(["content": "not json"]),
            response(["content": callJSON], finish: "length"),
        ] {
            let targetReq = (bad["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String == "stop"
                && ((bad["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String == #"{"type":"text","text":"Not allowed when required"}"#
                ? requiredReq : req
            XCTAssertThrowsError(try LocalInferenceTransport.recoveredContent(bad, request: targetReq))
        }
    }

    func testAssistantFailureMessageExtractsLocalizedDescription() {
        let failure = AssistantFailure(message: "The local model returned an empty response.")
        XCTAssertEqual(AssistantFailure.message(for: failure), "The local model returned an empty response.")
        XCTAssertEqual(AssistantFailure.message(for: LocalInferenceTransport.EmptyResponseError.empty), "The local model returned an empty response.")
        XCTAssertEqual(String(describing: failure), "The local model returned an empty response.")
    }

    func testStreamingPayloadIncludesStreamOptionsOnlyWhenStreaming() throws {
        let off = try LocalInferenceTransport.payload(input(), serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe)
        XCTAssertEqual(off["stream"] as? Bool, false)
        XCTAssertNil(off["stream_options"])

        let on = try LocalInferenceTransport.payload(input(), serverModel: "mlxserve/test", maxTokens: 4096, backend: .mlxServe, stream: true)
        XCTAssertEqual(on["stream"] as? Bool, true)
        XCTAssertEqual((on["stream_options"] as? [String: Any])?["include_usage"] as? Bool, true)
    }

    func testStreamAccumulatorAssemblesTextReasoningUsageAndTimings() throws {
        var acc = LocalInferenceTransport.StreamAccumulator()
        XCTAssertNil(try acc.ingest(sseLine: ""))
        XCTAssertNil(try acc.ingest(sseLine: ": keepalive"))
        XCTAssertNil(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}"#))
        XCTAssertNil(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{"reasoning_content":"Plan"},"finish_reason":null}]}"#))
        XCTAssertEqual(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{"content":"Hello"},"finish_reason":null}]}"#), "Hello")
        XCTAssertEqual(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{"content":" world"},"finish_reason":null}]}"#), " world")
        XCTAssertNil(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#))
        XCTAssertNil(try acc.ingest(sseLine: #"data: {"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":2,"prompt_tokens_details":{"cached_tokens":96}},"timings":{"predicted_per_second":84.5,"prompt_ms":112.4,"cached_n":96}}"#))
        XCTAssertNil(try acc.ingest(sseLine: "data: [DONE]"))
        XCTAssertTrue(acc.sawDone)
        XCTAssertFalse(acc.hasToolCalls)
        XCTAssertEqual(acc.text, "Hello world")
        XCTAssertEqual(acc.completionTokens, 2)
        XCTAssertEqual(acc.cachedTokens, 96)
        XCTAssertEqual(acc.predictedTokensPerSecond, 84.5)

        let raw = try LocalInferenceTransport.content(acc.buildResponse())
        let blocks = (try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(blocks.map { $0["type"] as! String }, ["thinking", "text"])
        XCTAssertEqual(blocks[0]["thinking"] as? String, "Plan")
        XCTAssertEqual(blocks[1]["text"] as? String, "Hello world")
    }

    func testStreamAccumulatorAssemblesChunkedToolCallsAndSuppressesTextPreview() throws {
        var acc = LocalInferenceTransport.StreamAccumulator()
        XCTAssertNil(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"read_","arguments":"{\"id\":"}}]},"finish_reason":null}]}"#))
        XCTAssertTrue(acc.hasToolCalls)
        XCTAssertNil(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"name":"note","arguments":"\"abc\"}"}}],"content":"Trailing"},"finish_reason":null}]}"#))
        XCTAssertNil(try acc.ingest(sseLine: #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"#))

        let raw = try LocalInferenceTransport.content(acc.buildResponse())
        let blocks = (try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any])["content"] as! [[String: Any]]
        let call = try XCTUnwrap(blocks.first { ($0["type"] as? String) == "toolCall" })
        XCTAssertEqual(call["id"] as? String, "call_1")
        XCTAssertEqual(call["name"] as? String, "read_note")
        XCTAssertEqual((call["arguments"] as? [String: Any])?["id"] as? String, "abc")
    }

    func testStreamAccumulatorRejectsMalformedOrErrorPayloads() {
        var acc = LocalInferenceTransport.StreamAccumulator()
        XCTAssertThrowsError(try acc.ingest(sseLine: "data: {not json"))
        XCTAssertThrowsError(try acc.ingest(sseLine: #"data: {"error":{"message":"Engine overloaded"}}"#))
    }

    func testDetectsLeakedToolCallMarkupAndNarrowsRecoverySchema() throws {
        let leaked = "<|tool_call>call:read_mail_inbox()<tool_call|>"
        XCTAssertTrue(LocalInferenceTransport.containsRawToolCallMarkup(leaked))
        XCTAssertEqual(LocalInferenceTransport.extractMarkupToolName(from: leaked), "read_mail_inbox")
        XCTAssertTrue(LocalInferenceTransport.containsRawToolCallMarkup("<tool_call>{\"name\":\"list_tasks\"}</tool_call>"))
        XCTAssertEqual(LocalInferenceTransport.extractMarkupToolName(from: "<tool_call>{\"name\":\"list_tasks\"}</tool_call>"), "list_tasks")
        XCTAssertFalse(LocalInferenceTransport.containsRawToolCallMarkup("Your inbox has no unread messages."))
        XCTAssertNil(LocalInferenceTransport.extractMarkupToolName(from: "call:read_mail_inbox()"))

        let markupResponse: [String: Any] = [
            "choices": [[
                "finish_reason": "stop",
                "message": ["role": "assistant", "content": leaked],
            ]],
        ]
        XCTAssertThrowsError(try LocalInferenceTransport.content(markupResponse, hasTools: true)) { error in
            XCTAssertEqual(error as? LocalInferenceTransport.ToolRecoveryError, .leakedToolMarkup(toolName: "read_mail_inbox"))
        }

        let badArgsResponse: [String: Any] = [
            "choices": [[
                "finish_reason": "tool_calls",
                "message": [
                    "role": "assistant",
                    "tool_calls": [["id": "c1", "type": "function", "function": ["name": "read_mail_inbox", "arguments": "{bad"]]],
                ],
            ]],
        ]
        XCTAssertThrowsError(try LocalInferenceTransport.content(badArgsResponse, hasTools: true)) { error in
            XCTAssertEqual(error as? LocalInferenceTransport.ToolRecoveryError, .malformedToolArguments(toolName: "read_mail_inbox"))
        }

        let req: [String: Any] = [
            "instructions": "Help the owner.",
            "tools": [
                ["name": "read_mail_inbox", "description": "Read inbox", "parameters": ["type": "object", "properties": [String: Any]()]],
                ["name": "list_tasks", "description": "List tasks", "parameters": ["type": "object", "properties": [String: Any]()]],
            ],
            "messages": [["role": "user", "text": "Check inbox"]],
        ]
        let narrowed = try XCTUnwrap(LocalInferenceTransport.toolRecoveryPayload(req, serverModel: "gemma", maxTokens: 512, preferredToolName: "read_mail_inbox"))
        let format = try XCTUnwrap(narrowed["response_format"] as? [String: Any])
        let schema = try XCTUnwrap((format["json_schema"] as? [String: Any])?["schema"] as? [String: Any])
        let props = try XCTUnwrap(schema["properties"] as? [String: Any])
        XCTAssertNil(schema["anyOf"])
        XCTAssertEqual((props["name"] as? [String: Any])?["const"] as? String, "read_mail_inbox")

        let leakedEnvelope: [String: Any] = [
            "choices": [[
                "finish_reason": "stop",
                "message": ["role": "assistant", "content": #"{"type":"text","text":"<|tool_call>call:read_mail_inbox()<tool_call|>"}"#],
            ]],
        ]
        XCTAssertThrowsError(try LocalInferenceTransport.recoveredContent(leakedEnvelope, request: req))

        let proseWhenRequired: [String: Any] = [
            "choices": [[
                "finish_reason": "stop",
                "message": ["role": "assistant", "content": "I am busy at that time."],
            ]],
        ]
        XCTAssertNoThrow(try LocalInferenceTransport.content(proseWhenRequired, hasTools: true, requiresToolCall: false))
        XCTAssertThrowsError(try LocalInferenceTransport.content(proseWhenRequired, hasTools: true, requiresToolCall: true)) { error in
            XCTAssertEqual(error as? LocalInferenceTransport.ToolRecoveryError, .missingRequiredToolCall)
        }
        var requiredReq = req
        requiredReq["toolChoice"] = "required"
        let requiredRecovery = try XCTUnwrap(LocalInferenceTransport.toolRecoveryPayload(requiredReq, serverModel: "gemma", maxTokens: 512))
        let reqFormat = try XCTUnwrap(requiredRecovery["response_format"] as? [String: Any])
        let reqSchema = try XCTUnwrap((reqFormat["json_schema"] as? [String: Any])?["schema"] as? [String: Any])
        let variants = try XCTUnwrap(reqSchema["anyOf"] as? [[String: Any]])
        XCTAssertEqual(variants.count, 2)
        XCTAssertFalse(variants.contains { ((($0["properties"] as? [String: Any])?["type"] as? [String: Any])?["const"] as? String) == "text" })

        let mlxRequired = try XCTUnwrap(LocalInferenceTransport.toolRecoveryPayload(requiredReq, serverModel: "mlxserve/gemma", maxTokens: 512, backend: .mlxServe))
        let mlxFormat = try XCTUnwrap(mlxRequired["response_format"] as? [String: Any])
        let mlxSchema = try XCTUnwrap((mlxFormat["json_schema"] as? [String: Any])?["schema"] as? [String: Any])
        XCTAssertNil(mlxSchema["anyOf"])
        XCTAssertEqual(mlxSchema["type"] as? String, "object")
        let mlxProps = try XCTUnwrap(mlxSchema["properties"] as? [String: Any])
        XCTAssertEqual((mlxProps["type"] as? [String: Any])?["const"] as? String, "tool_call")
        XCTAssertEqual((mlxProps["name"] as? [String: Any])?["enum"] as? [String], ["read_mail_inbox", "list_tasks"])
        XCTAssertEqual((mlxProps["arguments"] as? [String: Any])?["type"] as? String, "object")
    }

    func testContentRejectsDisallowedToolCallsForRecovery() throws {
        let disallowedResponse: [String: Any] = [
            "choices": [[
                "finish_reason": "tool_calls",
                "message": [
                    "role": "assistant",
                    "tool_calls": [[
                        "id": "c1",
                        "type": "function",
                        "function": ["name": "submit_reply", "arguments": #"{"body":"Hi"}"#],
                    ]],
                ],
            ]],
        ]
        let allowed: Set<String> = ["ask_owner", "no_reply_needed"]
        XCTAssertThrowsError(try LocalInferenceTransport.content(
            disallowedResponse, hasTools: true, requiresToolCall: true, allowedTools: allowed
        )) { error in
            XCTAssertEqual(error as? LocalInferenceTransport.ToolRecoveryError, .disallowedToolCall(toolName: "submit_reply"))
        }

        let malformedDisallowedResponse: [String: Any] = [
            "choices": [[
                "finish_reason": "tool_calls",
                "message": [
                    "role": "assistant",
                    "tool_calls": [[
                        "id": "c1",
                        "type": "function",
                        "function": ["name": "submit_reply", "arguments": "{bad"],
                    ]],
                ],
            ]],
        ]
        XCTAssertThrowsError(try LocalInferenceTransport.content(
            malformedDisallowedResponse, hasTools: true, requiresToolCall: true, allowedTools: allowed
        )) { error in
            XCTAssertEqual(error as? LocalInferenceTransport.ToolRecoveryError, .disallowedToolCall(toolName: "submit_reply"))
        }

        let allowedResponse: [String: Any] = [
            "choices": [[
                "finish_reason": "tool_calls",
                "message": [
                    "role": "assistant",
                    "tool_calls": [[
                        "id": "c2",
                        "type": "function",
                        "function": ["name": "ask_owner", "arguments": #"{"note":"Confirm?"}"#],
                    ]],
                ],
            ]],
        ]
        XCTAssertNoThrow(try LocalInferenceTransport.content(
            allowedResponse, hasTools: true, requiresToolCall: true, allowedTools: allowed
        ))
    }

    func testToolRecoveryAfterExhaustingSubmitReplyRestrictsSchemaToRemainingTools() throws {
        let req: [String: Any] = [
            "instructions": "Help the owner.",
            "tools": [
                ["name": "ask_owner", "description": "Ask the owner.", "parameters": ["type": "object", "properties": ["note": ["type": "string"]]]],
                ["name": "no_reply_needed", "description": "No reply needed.", "parameters": ["type": "object", "properties": ["reason": ["type": "string"]]]],
            ],
            "toolChoice": "required",
            "messages": [["role": "user", "text": "Decide how to handle this email."]],
        ]
        let mlxRecovery = try XCTUnwrap(LocalInferenceTransport.toolRecoveryPayload(
            req, serverModel: "mlxserve/gemma", maxTokens: 512, backend: .mlxServe, preferredToolName: nil
        ))
        let mlxFormat = try XCTUnwrap(mlxRecovery["response_format"] as? [String: Any])
        let mlxSchema = try XCTUnwrap((mlxFormat["json_schema"] as? [String: Any])?["schema"] as? [String: Any])
        let mlxProps = try XCTUnwrap(mlxSchema["properties"] as? [String: Any])
        XCTAssertEqual((mlxProps["name"] as? [String: Any])?["enum"] as? [String], ["ask_owner", "no_reply_needed"])

        let workerRecovery = try XCTUnwrap(LocalInferenceTransport.toolRecoveryPayload(
            req, serverModel: "gemma", maxTokens: 512, backend: .worker, preferredToolName: nil
        ))
        let workerFormat = try XCTUnwrap(workerRecovery["response_format"] as? [String: Any])
        let workerSchema = try XCTUnwrap((workerFormat["json_schema"] as? [String: Any])?["schema"] as? [String: Any])
        let variants = try XCTUnwrap(workerSchema["anyOf"] as? [[String: Any]])
        let toolNames = variants.compactMap { (($0["properties"] as? [String: Any])?["name"] as? [String: Any])?["const"] as? String }
        XCTAssertEqual(toolNames, ["ask_owner", "no_reply_needed"])
    }

    func testMlxServeModelFlagsForHybridAndDenseArchitectures() {
        XCTAssertEqual(LocalInferenceTransport.mlxServeModelFlags(forModelType: "gemma4"), ["--kv-quant", "8"])
        XCTAssertEqual(
            LocalInferenceTransport.mlxServeModelFlags(forModelType: "qwen3_5"),
            ["--prefill-chunk", "512", "--ssm-checkpoint-stride", "512"]
        )
        XCTAssertEqual(
            LocalInferenceTransport.mlxServeModelFlags(forModelType: "qwen4_moe"),
            ["--prefill-chunk", "512", "--ssm-checkpoint-stride", "512"]
        )
        XCTAssertEqual(
            LocalInferenceTransport.mlxServeModelFlags(forModelType: "inkling2_loop"),
            ["--kv-quant", "8", "--prefill-chunk", "512", "--ssm-checkpoint-stride", "512"]
        )
        XCTAssertEqual(
            LocalInferenceTransport.mlxServeModelFlags(forModelType: "lfm2"),
            ["--prefill-chunk", "256", "--ssm-checkpoint-stride", "256"]
        )
        XCTAssertEqual(LocalInferenceTransport.mlxServeModelFlags(forModelType: "llama"), [])
    }
}
