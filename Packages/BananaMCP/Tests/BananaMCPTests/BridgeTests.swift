import Testing
import Foundation
import MCP
@testable import BananaMCP
#if os(macOS)
import Network

@Test @MainActor func socketAccess() async throws {
    let bridge = BananaBridge()
    var reads = 0
    bridge.approve = { _, _ in false }
    bridge.start(mail: false) { operation, _ in
        reads += 1
        return operation.rawValue
    }
    defer { bridge.stop() }
    for _ in 0..<100 where bridge.path == nil { try await Task.sleep(for: .milliseconds(20)) }
    let path = try #require(bridge.path)
    let client = Client(name: "test", version: "1")
    let connection = NWConnection(to: .unix(path: path), using: .tcp)
    try await client.connect(transport: NetworkTransport(connection: connection))
    let tools = try await ExternalTools.discover(client)
    #expect(Set(tools.map(\.name)) == ["list_calendar_events", "find_free_time"])
    let args: [String: Value] = ["date": "2027-02-01"]
    let denied = try await client.callTool(name: "find_free_time", arguments: args)
    #expect(denied.isError)
    #expect(reads == 0)
    bridge.approve = { _, _ in true }
    let allowed = try await client.callTool(name: "find_free_time", arguments: args)
    #expect(!allowed.isError)
    #expect(reads == 1)
    bridge.stop()
    #expect(!FileManager.default.fileExists(atPath: path))
    await client.disconnect()
}

@Test func narrowInputs() {
    #expect(!BananaRead.mail.accepts(["query": " "]))
    #expect(!BananaRead.mail.accepts(["query": "plans", "includeRemote": true]))
    #expect(BananaRead.mail.accepts(["query": "plans"]))
    #expect(!BananaRead.events.accepts([:]))
    #expect(!BananaRead.openings.accepts(["date": "2027-01-12", "durationMinutes": -1]))
}
#endif

@Test func externalInputs() throws {
    #expect(ExternalTools.endpoint("http://plan.example") == nil)
    #expect(ExternalTools.endpoint("https://user:pass@plan.example") == nil)
    #expect(ExternalTools.endpoint("https://plan.example/mcp") != nil)
    #expect(throws: (any Error).self) { try ExternalTools.arguments("[]") }
    let args = try ExternalTools.arguments(#"{"count":2}"#)
    #expect(args["count"] == .int(2))
}

#if os(macOS)
@Test @MainActor func stdioConfiguration() async throws {
    let bridge = BananaBridge()
    bridge.start(mail: true) { _, _ in
        Issue.record("Discovery must not read records.")
        return ""
    }
    defer { bridge.stop() }
    for _ in 0..<100 where bridge.path == nil { try await Task.sleep(for: .milliseconds(20)) }
    let path = try #require(bridge.path)
    let attributes = try FileManager.default.attributesOfItem(atPath: URL(filePath: path).deletingLastPathComponent().path)
    #expect(attributes[.posixPermissions] as? Int == 0o700)
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.executableURL = URL(filePath: "/usr/bin/nc")
    process.arguments = ["-U", path]
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    let request = """
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test","version":"1"},"capabilities":{}}}

    """
    try input.fileHandleForWriting.write(contentsOf: Data(request.utf8))
    var lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
    let watchdog = Task {
        try await Task.sleep(for: .seconds(5))
        if process.isRunning { process.terminate() }
    }
    defer { watchdog.cancel() }
    let first = try await lines.next()
    #expect(first?.contains("Banana") == true)
    let list = """
    {"jsonrpc":"2.0","method":"notifications/initialized"}
    {"jsonrpc":"2.0","id":2,"method":"tools/list"}

    """
    try input.fileHandleForWriting.write(contentsOf: Data(list.utf8))
    let second = try await lines.next()
    #expect(second?.contains("search_mail") == true)
}
#endif
