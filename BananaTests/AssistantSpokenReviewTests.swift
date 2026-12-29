#if BANANA_AI
import Foundation
import os
import XCTest

@available(iOS 26.0, macOS 26.0, *)
final class AssistantSpokenReviewTests: XCTestCase {
    private struct Activity {
        var state = "{}"
        var tools: [String] = []
        var modelCalls = 0
    }

    @MainActor
    func testFirstIdleSnapshotIdentifiesTheCommittedChart() async throws {
        let resources = Bundle(for: Self.self)
        let bootstrap = try XCTUnwrap(resources.url(forResource: "pi-bootstrap", withExtension: "js"))
        let agent = try XCTUnwrap(resources.url(forResource: "pi-agent", withExtension: "js"))
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let generations = OSAllocatedUnfairLock(initialState: [String]())
        let origins = OSAllocatedUnfairLock(initialState: [AppleRuntimeHost.PreviewOrigin?]())
        let host = AppleRuntimeHost(
            databasePath: ":memory:",
            toolHandler: { raw in
                guard let input = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      input["name"] as? String == "nutrition_view",
                      let surface = input["arguments"] as? [String: Any], surface["end"] is String else {
                    throw AssistantFailure(message: "Unexpected tool")
                }
                reads.withLock { $0 += 1 }
                let summary: [String: Any] = ["meals": [["name": "Juniper breakfast"]], "hasMoreMeals": false,
                                              "fictionalSampleMealsInResults": 1, "loggedDays": 1, "loggedTotal": 24]
                let reply: [String: Any] = ["surface": surface, "summary": summary]
                return String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
            },
            modelHandler: { request, origin in
                origins.withLock { $0.append(origin) }
                let index = generations.withLock { rows in
                    rows.append(request)
                    return rows.count
                }
                if request.contains("select_capability") {
                    return #"{"content":[{"type":"toolCall","name":"select_capability","id":"choose-\#(index)","arguments":{"operation":"filter_nutrition","section":"nutrition","requirements":[]}}]}"#
                }
                return #"{"content":[{"type":"toolCall","name":"filter_nutrition","id":"filter-\#(index)","arguments":{"changes":["compare_previous"]}}]}"#
            },
            modelStatusHandler: { ["available": true, "reason": "available", "contextWindow": 4096] },
            eventHandler: { raw in events.withLock { $0.append(raw) } },
            completion: { _, _ in }
        )
        do {
            try await host.load(bootstrap: bootstrap, script: agent, nativeAgentConfiguration: "{}")
            _ = try await host.request("activate")
            func states() throws -> [[String: Any]] {
                try events.withLock { $0 }.map { event in
                    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any])
                }
            }
            let conversation = try XCTUnwrap(states().last?["selected"] as? String)
            func firstIdle(_ users: Int) async throws -> [String: Any] {
                for _ in 0..<300 {
                    if let state = try states().first(where: { state in
                        guard state["busy"] as? Bool == false, let messages = state["messages"] as? [[String: Any]] else { return false }
                        return messages.filter { $0["role"] as? String == "user" }.count == users
                    }) { return state }
                    try await Task.sleep(for: .milliseconds(25))
                }
                throw AssistantFailure(message: "A committed result did not become visible")
            }
            func send(_ question: String) async throws -> String {
                let payload: [String: Any] = ["text": question, "requestId": UUID().uuidString,
                                               "conversationId": conversation, "spoken": true]
                let raw = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
                let receipt = try await host.request("send", payload: raw)
                var input: String?
                let outcome = try AssistantSubmission.spokenReceipt(receipt) { input = $0 }
                XCTAssertEqual(outcome, .accepted)
                return try XCTUnwrap(input)
            }
            func lastUser(_ state: [String: Any]) -> String? {
                (state["messages"] as? [[String: Any]])?.last { $0["role"] as? String == "user" }?["id"] as? String
            }
            let first = try await send("Show my protein this month")
            let chart = try await firstIdle(1)
            XCTAssertEqual(lastUser(chart), first)
            XCTAssertEqual((chart["surface"] as? [String: Any])?["spokenRevision"] as? Int, 1)
            let second = try await send("Compare to the previous period")
            XCTAssertNotEqual(first, second)
            let compared = try await firstIdle(2)
            XCTAssertEqual(lastUser(compared), second)
            let view = try XCTUnwrap(compared["surface"] as? [String: Any])
            XCTAssertEqual(view["spokenRevision"] as? Int, 2)
            XCTAssertEqual(view["compare"] as? Bool, true)
            XCTAssertEqual(view["search"] as? String, "")
            XCTAssertEqual(reads.withLock { $0 }, 2)
            XCTAssertTrue(generations.withLock { $0.isEmpty })
            for (offset, request) in ["Do not read my nutrition data.", "Only weekdays.", "Stop."].enumerated() {
                let count = generations.withLock { $0.count }
                let receipt = try await send(request)
                let state = try await firstIdle(3 + offset)
                XCTAssertEqual(lastUser(state), receipt)
                XCTAssertNil(state["surface"] as? [String: Any])
                XCTAssertEqual(reads.withLock { $0 }, 2)
                XCTAssertFalse(generations.withLock { $0.contains { $0.contains("Juniper breakfast") } })
                let batch = origins.withLock { Array($0.dropFirst(count)) }
                XCTAssertEqual(batch.count, generations.withLock { $0.count } - count)
                for entry in batch {
                    let origin = try XCTUnwrap(entry)
                    XCTAssertTrue(origin.matches(conversation: conversation, input: receipt))
                    XCTAssertFalse(origin.matches(conversation: "another", input: receipt))
                    XCTAssertFalse(origin.matches(conversation: conversation, input: second))
                }
            }
            XCTAssertFalse(origins.withLock { $0.isEmpty })
            await host.stop()
        } catch {
            await host.stop()
            throw error
        }
    }

    @MainActor
    func testBundledAssistantHoldsSpokenFollowUpsBeforeInferenceAndAllowsExplicitSend() async throws {
        let resources = Bundle(for: Self.self)
        let bootstrap = try XCTUnwrap(resources.url(forResource: "pi-bootstrap", withExtension: "js"))
        let agent = try XCTUnwrap(resources.url(forResource: "pi-agent", withExtension: "js"))
        let log = OSAllocatedUnfairLock(initialState: Activity())
        let host = AppleRuntimeHost(
            databasePath: ":memory:",
            toolHandler: { raw in
                let input = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
                let name = input?["name"] as? String ?? ""
                log.withLock { $0.tools.append(name) }
                switch name {
                case "read_mail_thread":
                    return #"{"matches":["Transit pass appointment"],"messages":[{"sender":"Noor","sent":"2026-12-25","coverage":"cached excerpt","text":"The transit pass appointment is scheduled 2026-12-28T15:00-05:00 to 2026-12-28T15:45-05:00."}]}"#
                case "app_workspace":
                    var proposal = input?["arguments"] as? [String: Any] ?? [:]
                    proposal["id"] = "appointment"
                    return String(decoding: try JSONSerialization.data(withJSONObject: proposal), as: UTF8.self)
                default:
                    throw AssistantFailure(message: "Unexpected tool")
                }
            },
            modelHandler: { _, _ in
                let start = log.withLock { activity in
                    activity.modelCalls += 1
                    return activity.modelCalls == 1
                }
                if start {
                    return #"{"content":[{"type":"toolCall","name":"read_mail_thread","id":"initial-read","arguments":{"query":"transit pass"}}]}"#
                }
                return #"{"content":[{"type":"text","text":"Understood."}]}"#
            },
            modelStatusHandler: { ["available": true, "reason": "available", "contextWindow": 8192] },
            eventHandler: { event in log.withLock { $0.state = event } },
            completion: { _, _ in }
        )
        try await host.load(bootstrap: bootstrap, script: agent, nativeAgentConfiguration: #"{"mailAvailable":true,"mailEvidenceAvailable":true}"#)
        _ = try await host.request("activate")
        func snapshot() throws -> [String: Any] {
            let raw = log.withLock { $0.state }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        }
        func settled(users: Int) async throws -> [String: Any] {
            for _ in 0..<300 {
                _ = try await host.request("refresh")
                let state = try snapshot()
                let messages = state["messages"] as? [[String: Any]] ?? []
                if state["busy"] as? Bool == false, messages.filter({ $0["role"] as? String == "user" }).count == users {
                    return state
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw AssistantFailure(message: "Conversation did not settle")
        }
        func submit(_ text: String, in conversation: String? = nil) async throws -> AssistantSubmission {
            var payload: [String: Any] = ["text": text, "requestId": UUID().uuidString]
            if let conversation {
                payload["spoken"] = true
                payload["conversationId"] = conversation
            }
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            return try AssistantSubmission.spokenReceipt(await host.request("send", payload: raw))
        }
        let ready = try await settled(users: 0)
        let id = try XCTUnwrap(ready["selected"] as? String)
        let question = "Use my transit pass confirmation email to prepare a calendar draft."
        let initial = try await submit(question, in: id)
        XCTAssertEqual(initial, .accepted)
        let original = try await settled(users: 1)
        let workspace = try XCTUnwrap(original["workspace"] as? NSDictionary)
        XCTAssertEqual((workspace["action"] as? NSDictionary)?["kind"] as? String, "event")
        let encoded = try JSONSerialization.data(withJSONObject: workspace)
        let prepared = try JSONDecoder().decode(AssistantWorkspaceState.self, from: encoded)
        XCTAssertTrue(prepared.hasNewProposal(for: question, since: nil))
        XCTAssertFalse(prepared.hasNewProposal(for: question, since: prepared))
        XCTAssertFalse(prepared.hasNewProposal(for: "Read it again.", since: nil))
        var stale = prepared
        stale.revision += 1
        XCTAssertFalse(stale.hasNewProposal(for: question, since: prepared))
        let oldAction = try XCTUnwrap(prepared.allActions.first)
        var unrelated = oldAction
        unrelated.kind = .search
        XCTAssertFalse(AssistantWorkspaceState(revision: 1, action: unrelated).hasNewProposal(for: question, since: nil))
        let empty = AssistantWorkspaceState(revision: 1, action: nil)
        XCTAssertFalse(empty.hasNewProposal(for: question, since: nil))
        XCTAssertEqual(log.withLock { $0.tools }, ["read_mail_thread", "app_workspace"])
        let calls = log.withLock { $0.modelCalls }
        for prompt in ["Stop.", "You can open the message again."] {
            let result = try await submit(prompt, in: id)
            XCTAssertEqual(result, .review)
        }
        let reviewed = try await settled(users: 1)
        XCTAssertEqual(reviewed["messages"] as? NSArray, original["messages"] as? NSArray)
        XCTAssertEqual(reviewed["workspace"] as? NSDictionary, workspace)
        XCTAssertEqual(log.withLock { $0.modelCalls }, calls)
        XCTAssertEqual(log.withLock { $0.tools }, ["read_mail_thread", "app_workspace"])
        let retry = ["text": "Do not read any more email.", "requestId": UUID().uuidString]
        func sendTypedRetry(to conversation: String) async throws -> AssistantSubmission {
            var payload = retry
            payload["conversationId"] = conversation
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            return try AssistantSubmission.spokenReceipt(await host.request("send", payload: raw))
        }
        do {
            _ = try await sendTypedRetry(to: "another-conversation")
            XCTFail("A confirmed transcript must stay in the selected conversation.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("conversation changed"), error.localizedDescription)
        }
        let unchanged = try await settled(users: 1)
        XCTAssertEqual(unchanged["messages"] as? NSArray, original["messages"] as? NSArray)
        XCTAssertEqual(log.withLock { $0.modelCalls }, calls)
        let typed = try await sendTypedRetry(to: id)
        XCTAssertEqual(typed, .accepted)
        _ = try await settled(users: 2)
        let ordinary = try await submit("Thanks.", in: id)
        XCTAssertEqual(ordinary, .accepted)
        _ = try await settled(users: 3)
        XCTAssertEqual(log.withLock { $0.tools }, ["read_mail_thread", "app_workspace"])
        await host.stop()
    }
}
#endif
