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
            modelHandler: { _ in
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
