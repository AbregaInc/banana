import Foundation
import MCP
import Testing
@testable import BananaMCP

private final class ConversationServer: URLProtocol, @unchecked Sendable {
    static let tools = [MCP.Tool(name: "lookup", annotations: [.readOnly]),
                        MCP.Tool(name: "availability", annotations: [.readOnly]),
                        MCP.Tool(name: "edit")]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try #require(request.url)
            #expect(url.host == "plan.example")
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&bytes, maxLength: bytes.count)
                    guard count > 0 else { break }
                    data.append(contentsOf: bytes.prefix(count))
                }
            }
            let message = try JSONDecoder().decode([String: Value].self, from: data)
            var body = Data()
            if let id = message["id"] {
                var response: [String: Value] = ["jsonrpc": "2.0", "id": id]
                switch message["method"]?.stringValue {
                case "server/discover":
                    response["error"] = ["code": -32601, "message": "Method not found"]
                case "initialize":
                    response["result"] = ["protocolVersion": "2025-11-25", "capabilities": ["tools": [:]],
                                          "serverInfo": ["name": "sample", "version": "1"]]
                case "tools/list":
                    let tools = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(Self.tools))
                    response["result"] = ["tools": tools]
                case "tools/call":
                    let name = try #require(message["params"]?.objectValue?["name"])
                    response["result"] = ["content": [["type": "text", "text": name]]]
                default: throw URLError(.unsupportedURL)
                }
                body = try JSONEncoder().encode(response)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: body.isEmpty ? 202 : 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@MainActor private final class ConversationFixture {
    let activity = MCPActivity()
    let source = MCPConnection(id: UUID(), name: "Schedule", domain: "plan.example", owner: nil,
                               tools: ConversationServer.tools, hasEvents: false)
    let chat = UUID().uuidString
    var ticket = UUID().uuidString
    var connectionsOpened = 0

    func isolated(automatic: Bool = false, _ test: () async throws -> Void) async throws {
        let store = MCPConnections.shared
        let savedPreference = store.runsAutomatically
        store.setAutomatic(automatic)
        let saved = (store.records, store.choices, store.configuration, store.locked)
        defer {
            activity.reset()
            store.setAutomatic(savedPreference)
            (store.records, store.choices, store.configuration, store.locked) = saved
        }
        store.records = [SavedConnection(source: source, endpoint: "https://plan.example/mcp", secret: "")]
        store.choices = [:]
        store.locked = false
        store.configuration = {
            self.connectionsOpened += 1
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [ConversationServer.self]
            return configuration
        }
        store.select(source, chat: chat)
        try begin()
        try await test()
    }

    func begin() throws {
        ticket = UUID().uuidString
        let prompt = try activity.begin(chat: chat, model: "Local", request: ticket, prompt: "Find a meeting")
        #expect(prompt?.contains(ticket) == true)
    }

    func call(_ id: String, name: String = "lookup") -> Task<String, Error> {
        let task = Task { [activity, chat, ticket] in
            try await activity.invoke(chat: chat, ticket: ticket, id: id, name: name, arguments: "{}")
        }
        Task {
            try? await Task.sleep(for: .seconds(5))
            task.cancel()
        }
        return task
    }

    func waiting(_ id: String) async throws -> ConnectedCall {
        for _ in 0..<200 {
            if let call = activity.calls[id], call.approval != nil { return call }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw ConnectionFailure.failure
    }

    func finish(_ task: Task<String, Error>, result: String) async throws {
        let response = try await task.value
        #expect(try ExternalTools.arguments(response)["result"] == .string(result))
    }

    func stopped(_ task: Task<String, Error>) async throws {
        let response = try await task.value
        #expect(try ExternalTools.arguments(response)["stopped"] == .bool(true))
        #expect(activity.turn == nil)
        #expect(connectionsOpened == 0)
    }

    func deny(chat: String, ticket: String, limit: Bool = false) async throws {
        do {
            _ = try await callDenied(chat: chat, ticket: ticket)
            Issue.record("Unexpected invocation")
        } catch ConnectionFailure.changed where !limit {
        } catch ConnectionFailure.limit where limit {}
    }

    private func callDenied(chat: String, ticket: String) async throws -> String {
        let task = Task { [activity] in
            try await activity.invoke(chat: chat, ticket: ticket, id: "denied", name: "lookup", arguments: "{}")
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            task.cancel()
        }
        return try await task.value
    }
}

@Suite(.serialized) @MainActor
struct ConversationTests {
    @Test func executionDefaultsToAutomaticAndOptOutStaysWithTheOwner() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MCPConnections(preferences: defaults)
        #expect(store.runsAutomatically)
        store.setAutomatic(false)
        let reopened = MCPConnections(preferences: defaults)
        #expect(!reopened.runsAutomatically)
        reopened.loadPreference(ConnectionVault("other"))
        #expect(reopened.runsAutomatically)
        reopened.loadPreference(ConnectionVault(nil))
        #expect(!reopened.runsAutomatically)
    }

    @Test func automaticReadAndWriteReturnToNativeToolsAfterSubmission() async throws {
        let f = ConversationFixture()
        try await f.isolated(automatic: true) {
            try await f.finish(f.call("find"), result: "lookup")
            try await f.finish(f.call("book", name: "edit"), result: "edit")
            #expect(f.connectionsOpened == 2)
            f.activity.finish()
            #expect(!MCPConnections.shared.hasSelection(f.chat))
            let next = try f.activity.begin(chat: f.chat, model: "Local", request: "next", prompt: "What is on my calendar?")
            #expect(next == nil)
            #expect(f.connectionsOpened == 2)
            try await f.deny(chat: f.chat, ticket: f.ticket)
        }
    }

    @Test func reattachingMayUseTheLastReplyWithoutInheritingPermission() async throws {
        let f = ConversationFixture()
        try await f.isolated(automatic: true) {
            try await f.finish(f.call("read"), result: "lookup")
            f.activity.finish()
            let store = MCPConnections.shared
            store.setAutomatic(false)
            store.select(f.source, chat: f.chat)
            let scope = try #require(try f.activity.begin(chat: f.chat, model: "Local", request: "next", prompt: "And tomorrow?"))
            let fields = try ExternalTools.arguments(scope)
            #expect(fields["previous"] == .string(f.ticket))
            #expect(f.activity.turn?.automatic == false)
            #expect(f.activity.turn?.allowed == nil)
            #expect(scope.contains("only for a change explicitly requested"))
            f.activity.finish()
            let direct = try f.activity.begin(chat: f.chat, model: "Local", request: "native", prompt: "What is on my calendar?")
            #expect(direct == nil)
            store.select(f.source, chat: f.chat)
            let later = try #require(try f.activity.begin(chat: f.chat, model: "Local", request: "later", prompt: "Search"))
            #expect(try ExternalTools.arguments(later)["previous"] == nil)
        }
    }

    @Test func automaticModeDoesNotDuplicateTheSameWrite() async throws {
        let f = ConversationFixture()
        try await f.isolated(automatic: true) {
            try await f.finish(f.call("book", name: "edit"), result: "edit")
            let repeatCall = f.call("again", name: "edit")
            try await f.waiting("again").answer(false)
            let response = try await repeatCall.value
            #expect(try ExternalTools.arguments(response)["stopped"] == .bool(true))
            #expect(f.connectionsOpened == 1)
            #expect(!MCPConnections.shared.hasSelection(f.chat))
        }
    }

    @Test func optingOutStopsFurtherAutomaticCallsInTheTurn() async throws {
        let f = ConversationFixture()
        try await f.isolated(automatic: true) {
            MCPConnections.shared.setAutomatic(false)
            let pending = f.call("review")
            try await f.waiting("review").answer(false)
            try await f.stopped(pending)
        }
    }

    @Test func enablingAutomaticDoesNotBypassPendingReview() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            MCPConnections.shared.setAutomatic(true)
            let pending = f.call("review")
            try await f.waiting("review").answer(false)
            try await f.stopped(pending)
        }
    }

    @Test func cancelWaitingApproval() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            let task = f.call("cancel")
            let pending = try await f.waiting("cancel")
            task.cancel()
            try await f.stopped(task)
            #expect(pending.approval == nil)
        }
    }

    @Test func skipEndsTurnBeforeOpeningServer() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            let task = f.call("skip")
            try await f.waiting("skip").answer(false)
            try await f.stopped(task)
            try await f.deny(chat: f.chat, ticket: f.ticket)
        }
    }

    @Test func mismatchedChatAndTicketCannotConsumeTurn() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            try await f.deny(chat: f.chat, ticket: "wrong")
            try await f.deny(chat: "wrong", ticket: f.ticket)
            #expect(f.activity.turn?.calls == 0)
            #expect(f.activity.calls.isEmpty)
            #expect(f.connectionsOpened == 0)
        }
    }

    @Test func disconnectRevokesPendingAndFutureRequests() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            let task = f.call("pending")
            let pending = try await f.waiting("pending")
            MCPConnections.shared.select(nil, chat: f.chat)
            pending.answer(true)
            try await f.stopped(task)
            let prompt = try f.activity.begin(chat: f.chat, model: "Local", request: "next", prompt: "Find meetings")
            #expect(prompt == nil)
            try await f.deny(chat: f.chat, ticket: "next")
        }
    }

    @Test func repeatedReadsAreBoundToOneToolAndTurn() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            let first = f.call("first")
            let approval = try await f.waiting("first")
            approval.allowFurtherReads = true
            approval.answer(true)
            try await f.finish(first, result: "lookup")
            try await f.finish(f.call("automatic"), result: "lookup")
            let other = f.call("other", name: "availability")
            try await f.waiting("other").answer(true)
            try await f.finish(other, result: "availability")
            try f.begin()
            let next = f.call("next")
            try await f.waiting("next").answer(true)
            try await f.finish(next, result: "lookup")
            #expect(f.connectionsOpened == 4)
        }
    }

    @Test func fourCallCapAppliesToApprovedReads() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            let first = f.call("first")
            let approval = try await f.waiting("first")
            approval.allowFurtherReads = true
            approval.answer(true)
            try await f.finish(first, result: "lookup")
            for i in 2...4 { try await f.finish(f.call("read-\(i)"), result: "lookup") }
            try await f.deny(chat: f.chat, ticket: f.ticket, limit: true)
            #expect(f.connectionsOpened == 4)
            #expect(f.activity.calls["denied"] == nil)
        }
    }

    @Test func writesRequireApprovalWhenAutomaticIsOff() async throws {
        let f = ConversationFixture()
        try await f.isolated {
            for i in 1...2 {
                let id = "edit-\(i)"
                let task = f.call(id, name: "edit")
                let approval = try await f.waiting(id)
                approval.allowFurtherReads = true
                approval.answer(true)
                try await f.finish(task, result: "edit")
                #expect(f.activity.turn?.allowed == nil)
            }
        }
    }
}
