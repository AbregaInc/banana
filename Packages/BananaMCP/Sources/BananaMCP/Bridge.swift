#if os(macOS)
import AppKit
import MCP
import Network
import Observation

public enum BananaRead: String, CaseIterable, Sendable {
    case openings = "find_free_time"
    case events = "list_calendar_events"
    case mail = "search_mail"

    var title: String {
        switch self {
        case .openings: "Find calendar openings"
        case .events: "Read calendar events"
        case .mail: "Read matching email threads"
        }
    }

    var fields: [String: String] {
        switch self {
        case .openings: ["date": "YYYY-MM-DD", "after": "HH:mm", "before": "HH:mm", "durationMinutes": "Minimum minutes"]
        case .events: ["startDate": "YYYY-MM-DD", "endDate": "YYYY-MM-DD", "query": "Optional keyword"]
        case .mail: ["query": "Search local mail"]
        }
    }

    var required: [String] {
        switch self {
        case .openings: ["date"]
        case .events: ["startDate", "endDate"]
        case .mail: ["query"]
        }
    }

    var tool: MCP.Tool {
        let properties = Dictionary(uniqueKeysWithValues: fields.map { key, description in
            let schema: Value = ["type": key == "durationMinutes" ? "integer" : "string", "description": .string(description)]
            return (key, schema)
        })
        return MCP.Tool(name: rawValue, description: title, inputSchema: [
            "type": "object", "properties": .object(properties), "additionalProperties": false,
            "required": .array(required.map(Value.string))
        ])
    }

    func accepts(_ values: [String: Value]) -> Bool {
        required.allSatisfy { values[$0] != nil } && values.allSatisfy { key, value in
            guard fields[key] != nil else { return false }
            if key == "durationMinutes", case .int(let minutes) = value { return (1...720).contains(minutes) }
            guard case .string(let text) = value, key != "durationMinutes",
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 120,
                  text.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
            switch key {
            case "after", "before": return text.wholeMatch(of: /[0-9]{2}:[0-9]{2}/) != nil
            case "query": return true
            default: return text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
            }
        }
    }
}

public typealias BananaReader = @MainActor @Sendable (BananaRead, Data) async throws -> String

@Observable @MainActor
public final class BananaBridge {
    public static let shared = BananaBridge()
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var directory: URL?
    private var alert: NSAlert?
    public private(set) var path: String?
    public private(set) var failure: String?
    public var enabled: Bool { listener != nil }

    func start(mail: Bool, read: @escaping BananaReader) {
        guard !enabled else { return }
        failure = nil
        do {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            directory = folder
            let socket = folder.appending(path: "mcp").path
            guard socket.utf8.count < 104 else { throw URLError(.badURL) }
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .unix(path: socket)
            let service = try NWListener(using: parameters)
            listener = service
            service.stateUpdateHandler = { [weak self, weak service] state in
                Task { @MainActor in
                    guard let self, let service, self.listener === service else { return }
                    switch state {
                    case .ready: self.path = socket
                    case .failed, .waiting: self.failed()
                    default: break
                    }
                }
            }
            service.newConnectionHandler = { [weak self, weak service] connection in
                Task { @MainActor in
                    guard let self, let service, self.listener === service, self.connections.count < 8 else {
                        connection.cancel()
                        return
                    }
                    await self.serve(connection, mail: mail, read: read)
                }
            }
            service.start(queue: .global(qos: .utility))
        } catch { failed() }
    }

    private func failed() {
        stop()
        failure = "Couldn’t open the local socket. Try again."
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        if let window = alert?.window, let parent = window.sheetParent { parent.endSheet(window, returnCode: .cancel) }
        path = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    var approve: (@MainActor (BananaRead, String) async -> Bool)?
    private func requestApproval(_ operation: BananaRead, _ arguments: String) async -> Bool {
        if let approve { return await approve(operation, arguments) }
        return await confirm(operation, arguments)
    }

    private func confirm(_ operation: BananaRead, _ arguments: String) async -> Bool {
        guard alert == nil, let window = NSApp.mainWindow, window.attachedSheet == nil else { return false }
        let prompt = NSAlert()
        alert = prompt
        defer { alert = nil }
        prompt.messageText = "\(operation.title) for a local MCP client?"
        prompt.informativeText = "The requesting app’s identity is unverified. It will receive the results.\n\n\(arguments)"
        prompt.addButton(withTitle: "Deny")
        prompt.addButton(withTitle: "Allow Once")
        return await prompt.beginSheetModal(for: window) == .alertSecondButtonReturn
    }

    private func serve(_ connection: NWConnection, mail: Bool, read: @escaping BananaReader) async {
        let id = UUID()
        connections[id] = connection
        defer { connections[id] = nil; connection.cancel() }
        let server = Server(name: "Banana", version: "1")
        for operation in BananaRead.allCases where mail || operation != .mail {
            await server.addTool(operation.tool) { [weak self] args, _ in
                guard operation.accepts(args), let self else { return .error("Invalid arguments.") }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(args)
                return await self.perform(operation, data, id, read)
            }
        }
        do {
            try await server.start(transport: NetworkTransport(connection: connection, maximumMessageLength: 65536))
            try await server.waitUntilFinished()
        } catch { await server.stop() }
    }

    private func perform(_ operation: BananaRead, _ data: Data, _ id: UUID, _ read: BananaReader) async -> CallTool.Result {
        guard connections[id] != nil, !Task.isCancelled,
              await requestApproval(operation, String(decoding: data, as: UTF8.self)),
              connections[id] != nil, !Task.isCancelled else { return .error("Access denied.") }
        do {
            let result = try await read(operation, data)
            guard connections[id] != nil, !Task.isCancelled else { return .error("Access revoked.") }
            return .text(result)
        } catch { return .error("Read failed. Check the filters and access in Banana.") }
    }
}
#endif
