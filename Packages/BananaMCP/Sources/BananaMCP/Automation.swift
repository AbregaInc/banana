import Foundation
import MCP
import Observation

extension MCP.Tool {
    var allowsAutomation: Bool {
        isVisibleToModel && annotations.readOnlyHint == true && annotations.destructiveHint != true
    }
}

actor RunAllowance {
    private let tool: MCP.Tool
    private(set) var calls: [[String: Value]] = []

    init(_ tool: MCP.Tool) { self.tool = tool }

    func approve(_ requested: MCP.Tool, _ arguments: [String: Value]) throws -> Bool {
        try Task.checkCancellation()
        guard requested == tool, tool.allowsAutomation, calls.count < 4,
              try JSONEncoder().encode(arguments).count <= 8192 else { throw AutomationFailure.denied }
        calls.append(arguments)
        return true
    }
}

enum AutomationFailure: Error { case denied, invalidResponse, stalled }

struct EventType: Codable, Hashable, Sendable {
    let name: String
    let delivery: [String]
    let inputSchema: Value
}

enum EventList: MCP.Method {
    static let name = "events/list"
    typealias Parameters = [String: Value]
    struct Result: Codable, Hashable, Sendable {
        let events: [EventType]
        let nextCursor: String?
    }
}

enum EventPoll: MCP.Method {
    static let name = "events/poll"
    typealias Parameters = [String: Value]
    struct Occurrence: Codable, Hashable, Sendable {
        let eventId: String
        let name: String
        let data: Value
    }
    struct Result: Codable, Hashable, Sendable {
        let events: [Occurrence]
        let cursor: String?
        let truncated: Bool
        let hasMore: Bool
        let nextPollMs: Int
    }
}

struct EventPosition {
    let name: String
    private(set) var cursor: String?
    private var recent: [String] = []

    init(name: String) { self.name = name }

    mutating func accept(_ page: EventPoll.Result) throws -> [EventPoll.Occurrence] {
        guard page.events.count <= 50, page.nextPollMs >= 0,
              page.events.allSatisfy({ $0.name == name && !$0.eventId.isEmpty }) else {
            throw AutomationFailure.invalidResponse
        }
        guard !page.hasMore || page.cursor != cursor else { throw AutomationFailure.stalled }
        cursor = page.cursor
        let unseen = page.events.filter { event in
            guard !recent.contains(event.eventId) else { return false }
            recent.append(event.eventId)
            return true
        }
        recent = Array(recent.suffix(512))
        return unseen
    }
}

enum EventAPI {
    static let identifier = "io.modelcontextprotocol/events"

    static func setHeaders(_ request: inout URLRequest) throws {
        guard let data = request.httpBody, let message = try? JSONDecoder().decode([String: Value].self, from: data),
              let method = message["method"]?.stringValue, method == EventList.name || method == EventPoll.name else { return }
        request.setValue(method, forHTTPHeaderField: "Mcp-Method")
        guard method == EventPoll.name else { return }
        guard let name = message["params"]?.objectValue?["name"]?.stringValue, !name.isEmpty else {
            throw AutomationFailure.invalidResponse
        }
        let plain = name.utf8.allSatisfy { (32...126).contains($0) } && !name.hasPrefix(" ") &&
            !name.hasSuffix(" ") && !(name.hasPrefix("=?base64?") && name.hasSuffix("?="))
        let encoded = plain ? name : "=?base64?" + Data(name.utf8).base64EncodedString() + "?="
        request.setValue(encoded, forHTTPHeaderField: "Mcp-Name")
    }

    static func client() -> Client {
        var capabilities = Client.Capabilities(extensions: [identifier: [:]])
        capabilities.ui = .enabled
        return Client(name: "Banana", version: "1", capabilities: capabilities)
    }

    static func discover(_ client: Client, capabilities: Server.Capabilities) async throws -> [EventType] {
        guard capabilities.extensions?[identifier]?.objectValue != nil else { return [] }
        var types: [EventType] = []
        var cursors = Set<String>()
        var params: [String: Value] = [:]
        while true {
            let page = try await client.perform(EventList.request(params))
            types += page.events.filter {
                guard $0.delivery.contains("poll"), !$0.name.isEmpty, $0.name.utf8.count <= 256 else { return false }
                let schema = MCP.Tool(name: $0.name, inputSchema: $0.inputSchema)
                return (try? schema.headerParameters().isEmpty) == true
            }
            guard types.count <= 500, Set(types.map(\.name)).count == types.count else {
                throw AutomationFailure.invalidResponse
            }
            guard let cursor = page.nextCursor else { return types }
            guard cursors.count < 50, cursors.insert(cursor).inserted else { throw AutomationFailure.stalled }
            params["cursor"] = .string(cursor)
        }
    }
}

@Observable @MainActor
final class EventWatch {
    static let shared = EventWatch()
    private var client: Client?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private(set) var owner: String?
    private(set) var connectionID: UUID?
    private(set) var retry: WatchRequest?
    var active: Bool { owner != nil }
    private(set) var server = ""
    private(set) var eventName = ""
    private(set) var actionName = ""
    private(set) var status = ""
    private(set) var latest: Value?
    private(set) var response = ""
    private(set) var output = ""
    private(set) var count = 0
    private(set) var truncated = false
    var running: Bool { task != nil }

    func stop(connectionID: UUID) {
        guard self.connectionID == connectionID else { return }
        stop()
    }

    func belongs(to chat: String) -> Bool { owner == chat && !chat.isEmpty }

    func stop() {
        generation = UUID()
        task?.cancel()
        task = nil
        if let client { Task { await client.disconnect() } }
        client = nil
        server = ""
        eventName = ""
        actionName = ""
        owner = nil
        connectionID = nil
        retry = nil
        output = ""
        latest = nil
        response = ""
        status = ""
        truncated = false
        count = 0
    }

    func start(client: Client, host: String, event: EventType, filters: [String: Value],
               tool: MCP.Tool?, arguments: [String: Value], chat: String = UUID().uuidString,
               connectionID: UUID = UUID(), request: WatchRequest? = nil) throws {
        guard !active, !chat.isEmpty, event.delivery.contains("poll"), tool?.allowsAutomation != false else {
            throw AutomationFailure.denied
        }
        stop()
        self.client = client
        let id = generation
        server = host
        eventName = event.name
        actionName = tool?.displayTitle ?? "Show latest event"
        owner = chat
        self.connectionID = connectionID
        retry = request
        status = "Starting…"
        task = Task {
            var position = EventPosition(name: event.name)
            do {
                while id == generation {
                    try Task.checkCancellation()
                    let page = try await client.perform(EventPoll.request([
                        "name": .string(event.name), "arguments": .object(filters),
                        "cursor": position.cursor.map(Value.string) ?? .null, "maxEvents": 50
                    ]))
                    guard id == generation else { return }
                    let fresh = try position.accept(page)
                    truncated = truncated || page.truncated
                    if let last = fresh.last {
                        count += fresh.count
                        latest = last.data
                        response = ""
                        output = String(ExternalTools.display(last.data).prefix(8192))
                        if let tool {
                            status = "Running \(tool.displayTitle)…"
                            try Task.checkCancellation()
                            let result = try await client.callTool(name: tool.name, arguments: arguments)
                            guard id == generation else { return }
                            guard !result.isError else { throw AutomationFailure.invalidResponse }
                            let text = result.content.compactMap(\.textValue).joined(separator: "\n")
                            let summary = text.isEmpty ? result.structuredContent.map(ExternalTools.display) ?? "Completed" : text
                            response = String(summary.prefix(8192))
                            output += "\n\n" + response
                        }
                    }
                    status = "Watching · \(count) received"
                    try await Task.sleep(for: .milliseconds(page.hasMore ? 250 : max(1000, page.nextPollMs)))
                }
            } catch {
                guard id == generation else { return }
                status = "Watch stopped"
                task = nil
                self.client = nil
                await client.disconnect()
            }
        }
    }
}
