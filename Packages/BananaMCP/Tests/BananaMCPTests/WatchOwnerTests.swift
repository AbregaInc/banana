import Foundation
import MCP
import Testing
@testable import BananaMCP

@Test @MainActor func watchBelongsToOneChatAndOneConnection() throws {
    let watch = EventWatch()
    let connection = UUID()
    let client = Client(name: "sample", version: "1")
    let event = EventType(name: "changed", delivery: ["poll"], inputSchema: [:])
    defer { watch.stop() }
    try watch.start(client: client, host: "plan.example", event: event, filters: [:], tool: nil,
                    arguments: [:], chat: "first", connectionID: connection)
    #expect(watch.belongs(to: "first"))
    #expect(!watch.belongs(to: "other"))
    #expect(!watch.belongs(to: ""))
    watch.stop(connectionID: UUID())
    #expect(watch.running)
    watch.stop(connectionID: connection)
    #expect(!watch.active)
    #expect(!watch.running)
    #expect(!watch.belongs(to: "first"))
    #expect(watch.server.isEmpty && watch.output.isEmpty)
}
