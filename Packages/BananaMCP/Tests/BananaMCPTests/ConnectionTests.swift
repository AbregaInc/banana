import Foundation
import MCP
import Testing
@testable import BananaMCP

private final class ConnectionServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try #require(request.url)
            #expect(url.host == "plan.example")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer owner-only-token")
            let mode = request.value(forHTTPHeaderField: "Sample-Mode")
            var bytes = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    bytes.append(contentsOf: buffer.prefix(count))
                }
            }
            let message = try JSONDecoder().decode([String: Value].self, from: bytes)
            var body = Data()
            if let id = message["id"] {
                let method = message["method"]?.stringValue
                let result: Value
                switch method {
                case "server/discover": result = [:]
                case "initialize":
                    result = ["protocolVersion": "2025-11-25", "capabilities": ["tools": [:]],
                              "serverInfo": ["name": "sample", "version": "1"]]
                case "tools/list":
                    let schema: Value = mode == "changed" ? ["type": "object", "required": ["extra"]] : ["type": "object"]
                    result = ["tools": [
                        ["name": "lookup", "inputSchema": schema, "annotations": ["readOnlyHint": true]],
                        ["name": "other", "inputSchema": ["type": "object"], "annotations": ["readOnlyHint": true]],
                        ["name": "edit", "inputSchema": ["type": "object"]]
                    ]]
                case "tools/call":
                    #expect(mode != "changed")
                    #expect(message["params"]?.objectValue?["name"] == "lookup")
                    let output: Value = mode == "leak" ? "owner-only-token" : "Friday"
                    result = ["content": [["type": "text", "text": output]]]
                default: throw URLError(.unsupportedURL)
                }
                let response: Value = method == "server/discover"
                    ? ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
                    : ["jsonrpc": "2.0", "id": id, "result": result]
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

@MainActor private final class DevicePair {
    let desktop = MCPPeer(id: "mac-key", name: "Office", symbol: "desktopcomputer")
    let phone = MCPPeer(id: "phone-key", name: "Phone", symbol: "iphone")
    let tablet = MCPPeer(id: "pad-key", name: "Tablet", symbol: "ipad")
    let mac = MCPConnections()
    let mobile = MCPConnections()
    var mode = "normal"
    var relayCount = 0
    var switchDuringRelay = false

    init() {
        mac.linked = { [phone, tablet] in [phone, tablet] }
        mobile.linked = { [desktop] in [desktop] }
        mac.configuration = { [weak self] in
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ConnectionServer.self]
            config.httpAdditionalHeaders = ["Sample-Mode": self?.mode ?? "normal"]
            return config
        }
        mobile.configuration = {
            Issue.record("A shared connection must execute on its owner.")
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ConnectionServer.self]
            return config
        }
        mobile.relay = { [weak self] payload, key in
            guard let self else { throw ConnectionFailure.unavailable }
            #expect(key == self.desktop.id)
            self.relayCount += 1
            let reply = await self.mac.receive(payload: payload, peer: self.phone.id)
            for message in [payload, reply] {
                #expect(!message.contains("owner-only-token"))
                #expect(!message.contains("private-path"))
                #expect(!message.contains("pad-key"))
            }
            if self.switchDuringRelay { self.mobile.linked = { [] } }
            return reply
        }
    }

    func setup() async throws -> MCPConnection {
        let source = try await mac.save(id: nil, name: "  Calendar  ", endpoint: "https://plan.example/private-path", secret: "owner-only-token")
        #expect(source.name == "Calendar")
        #expect(throws: ConnectionFailure.self) { try mac.share(source, with: phone, tools: ["edit"]) }
        #expect(throws: ConnectionFailure.self) { try mac.share(source, with: desktop, tools: ["lookup"]) }
        try mac.share(source, with: phone, tools: ["lookup"])
        try mac.share(try #require(mac.local.first), with: tablet, tools: ["other"])
        await mobile.refresh()
        return try #require(mobile.remote.first)
    }

    func assertDenied(_ source: MCPConnection, arguments: [String: Value] = [:]) async throws {
        let tool = try #require(source.tools.first)
        do {
            _ = try await mobile.execute(source, tool, arguments)
            Issue.record("Unexpected success after access changed.")
        } catch is ConnectionFailure {}
    }
}

@Test @MainActor func sharingIsPeerSpecific() async throws {
    let pair = DevicePair()
    let source = try await pair.setup()
    #expect(source.owner == pair.desktop)
    #expect(source.grants.isEmpty && !source.hasEvents)
    #expect(source.tools.map(\.name) == ["lookup"])
    #expect(pair.mobile.credentials(source).secret.isEmpty)
    let tablet = await pair.mac.receive(payload: "{}", peer: pair.tablet.id)
    let list = try JSONDecoder().decode(LinkResponse.self, from: Data(tablet.utf8))
    #expect(list.sources?.first?.tools.map(\.name) == ["other"])
    let output = try await pair.mobile.execute(source, try #require(source.tools.first), [:])
    #expect(output.text == "Friday")
    #expect(pair.mac.lastUse[source.id]?[pair.phone.id]?.state == "Completed")
    #expect(pair.mac.lastUse[source.id]?[pair.tablet.id] == nil)
    pair.mac.revoke(peer: pair.phone.id)
    try await pair.assertDenied(source)
    await pair.mobile.refresh()
    #expect(pair.mobile.remote.isEmpty)
    #expect(pair.mac.local.first?.offered(to: pair.tablet.id) != nil)
}

@Test @MainActor func reauthorizationAndRemoval() async throws {
    let pair = DevicePair()
    let old = try await pair.setup()
    pair.mac.linked = { [] }
    try await pair.assertDenied(old)
    pair.mac.linked = { [phone = pair.phone] in [phone] }
    try pair.mac.share(try #require(pair.mac.local.first), with: pair.phone, tools: [])
    try await pair.assertDenied(old)
    try pair.mac.share(try #require(pair.mac.local.first), with: pair.phone, tools: ["lookup"])
    try await pair.assertDenied(old)
    await pair.mobile.refresh()
    let latest = try #require(pair.mobile.remote.first)
    #expect(latest.revision != old.revision)
    let local = try #require(pair.mac.local.first)
    pair.mac.select(local, chat: "one")
    #expect(pair.mac.selection("one") == local)
    #expect(pair.mac.selection("two") == nil)
    try pair.mac.remove(local)
    #expect(pair.mac.selection("one") == nil)
    try await pair.assertDenied(latest)
}

@Test @MainActor func rejectChangedOwnerOrSchema() async throws {
    let pair = DevicePair()
    let source = try await pair.setup()
    pair.mode = "changed"
    try await pair.assertDenied(source)
    pair.mode = "leak"
    try await pair.assertDenied(source)
    pair.mode = "normal"
    pair.switchDuringRelay = true
    try await pair.assertDenied(source)
    pair.mobile.linked = { [MCPPeer(id: "other-key", name: "Office", symbol: "desktopcomputer")] }
    let calls = pair.relayCount
    try await pair.assertDenied(source)
    #expect(pair.relayCount == calls)
}

@Test @MainActor func rejectExcessiveRelayData() async throws {
    let pair = DevicePair()
    let source = try await pair.setup()
    let calls = pair.relayCount
    try await pair.assertDenied(source, arguments: ["query": .string(String(repeating: "x", count: 8193))])
    #expect(pair.relayCount == calls)
    let huge = "{}" + String(repeating: " ", count: 32768)
    let response = await pair.mac.receive(payload: huge, peer: pair.phone.id)
    let denial = try JSONDecoder().decode(LinkResponse.self, from: Data(response.utf8))
    #expect(denial.error == true)
    pair.mobile.relay = { _, _ in #"{"text":"wrong"}"# + String(repeating: " ", count: 1048576) }
    try await pair.assertDenied(source)
}

@Test @MainActor func pendingInputCannotChangeSource() async throws {
    let pair = DevicePair()
    let remote = try await pair.setup()
    let chat = "chat"
    #expect(pair.mobile.matches(nil, chat: chat))
    pair.mobile.select(remote, chat: chat)
    #expect(!pair.mobile.matches(nil, chat: chat))
    let revision = try #require(pair.mobile.selectionRevision(chat))
    #expect(pair.mobile.matches(revision, chat: chat))
    #expect(!pair.mobile.matches(revision, chat: "another"))
    pair.mobile.select(nil, chat: chat)
    #expect(!pair.mobile.matches(revision, chat: chat))
}
