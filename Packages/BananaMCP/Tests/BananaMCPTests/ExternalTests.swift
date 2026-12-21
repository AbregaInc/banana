import Foundation
import MCP
import Testing
@testable import BananaMCP

private final class SampleServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample")
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
            }
            let message = try JSONDecoder().decode([String: Value].self, from: data)
            var body = Data()
            if let id = message["id"] {
                let result: Value
                switch message["method"]?.stringValue {
                case "server/discover": result = [:]
                case "initialize":
                    result = ["protocolVersion": "2025-11-25", "capabilities": ["tools": [:], "resources": [:],
                              "extensions": [EventAPI.identifier: [:]]],
                              "serverInfo": ["name": "sample", "version": "1"]]
                case "events/list":
                    #expect(request.value(forHTTPHeaderField: "Mcp-Method") == "events/list")
                    result = ["events": [["name": "arrival", "delivery": ["poll"], "inputSchema": ["type": "object"]],
                                         ["name": "pushOnly", "delivery": ["push"], "inputSchema": ["type": "object"]]]]
                case "events/poll":
                    #expect(request.value(forHTTPHeaderField: "Mcp-Name") == "arrival")
                    let first = message["params"]?.objectValue?["cursor"] == .null
                    let event: Value = ["eventId": "one", "name": "arrival", "data": ["name": "override"]]
                    result = ["events": first ? [] : [event, event], "cursor": first ? "one" : "two",
                              "hasMore": first ? true : false, "truncated": false, "nextPollMs": 30000]
                case "resources/read":
                    result = ["contents": [["uri": "ui://sample/card", "mimeType": .string(UIResource.mimeType),
                                            "text": "<p>hello</p>"]]]
                case "tools/list":
                    let last = message["params"]?.objectValue?["cursor"] == "next"
                    let item: Value = ["name": last ? "alpha" : "beta", "inputSchema": ["type": "object"]]
                    result = last ? ["tools": [item]] : ["tools": [item], "nextCursor": "next"]
                case "tools/call":
                    #expect(message["params"]?.objectValue?["name"] == "alpha")
                    #expect(message["params"]?.objectValue?["arguments"]?.objectValue?["name"] == nil)
                    result = ["content": [["type": "text", "text": "sample result"]]]
                default: throw URLError(.unsupportedURL)
                }
                let response: Value = message["method"] == "server/discover"
                    ? ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
                    : ["jsonrpc": "2.0", "id": id, "result": result]
                body = try JSONEncoder().encode(response)
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: body.isEmpty ? 202 : 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

@Test func externalSession() async throws {
    let client = Client(name: "test", version: "1")
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SampleServer.self]
    let url = try #require(ExternalTools.endpoint("https://plan.example/mcp"))
    let transport = ExternalTools.transport(url, secret: "sample", configuration: configuration)
    try await client.connect(transport: transport)
    let tools = try await ExternalTools.discover(client)
    #expect(tools.map(\.name) == ["alpha", "beta"])
    let response = try await client.callTool(name: "alpha", arguments: [:])
    #expect(response.content.first?.textValue == "sample result")
    await client.disconnect()
}

@Test @MainActor func watchRunsFixedToolAndLoadsApp() async throws {
    let client = EventAPI.client()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SampleServer.self]
    let url = try #require(ExternalTools.endpoint("https://plan.example/mcp"))
    let info = try await client.connect(transport: ExternalTools.transport(url, secret: "sample", configuration: configuration))
    let types = try await EventAPI.discover(client, capabilities: info.capabilities)
    #expect(types.map(\.name) == ["arrival"])
    let panel = try await AppPanel.load(client, uri: "ui://sample/card", arguments: [:], result: .text("ok"))
    #expect(panel.document.contains("sandbox=\"allow-scripts\""))
    let watch = EventWatch()
    defer { watch.stop() }
    try watch.start(client: client, host: "plan.example", event: try #require(types.first), filters: [:],
                    tool: MCP.Tool(name: "alpha", annotations: [.readOnly]), arguments: [:])
    for _ in 0..<100 where !watch.output.contains("sample result") {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(watch.count == 1)
    #expect(watch.output.contains("sample result"))
    #expect(watch.response == "sample result")
    #expect(watch.latest?.objectValue?["name"] == "override")
    watch.stop()
    #expect(!watch.running && watch.output.isEmpty)
}
