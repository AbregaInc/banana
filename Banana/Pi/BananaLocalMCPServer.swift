#if BANANA_AI && os(macOS)
import Foundation
import Network
import Security
import os

final class BananaLocalMCPServer: @unchecked Sendable {
    struct ToolDefinition: Sendable {
        let name: String
        let description: String
        let inputSchemaJSON: Data
    }

    typealias ToolExecutor = @Sendable (_ name: String, _ arguments: [String: Any]) async throws -> String

    struct Endpoint: Sendable {
        let url: URL
        let bearerToken: String
    }

    private let tools: [ToolDefinition]
    private let executor: ToolExecutor
    private let maxToolCalls: Int
    private let bearerToken: String
    private let sessionID = UUID().uuidString
    private let queue = DispatchQueue(label: "com.boris.banana.local-mcp", qos: .userInitiated)
    private let listener: NWListener
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let toolCallCount = OSAllocatedUnfairLock(initialState: 0)

    static let maxToolCallsPerSession = 25

    static var allowedMCPToolNames: Set<String> {
        SubscriptionCLIProvider.allowedReadOnlyMCPToolNames
    }

    init(
        tools: [ToolDefinition],
        maxToolCalls: Int = BananaLocalMCPServer.maxToolCallsPerSession,
        executor: @escaping ToolExecutor
    ) throws {
        self.tools = tools.filter { Self.allowedMCPToolNames.contains($0.name) }
        self.maxToolCalls = max(1, maxToolCalls)
        self.executor = executor
        self.bearerToken = Self.generateToken()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        params.allowLocalEndpointReuse = true
        self.listener = try NWListener(using: params)
    }

    func start() async throws -> Endpoint {
        let token = bearerToken
        let listener = self.listener
        return try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Result<Endpoint, Error>) -> Void = { result in
                let first = resumed.withLock { flag -> Bool in
                    guard !flag else { return false }
                    flag = true
                    return true
                }
                guard first else { return }
                continuation.resume(with: result)
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let port = listener.port?.rawValue, port > 0,
                          let url = URL(string: "http://127.0.0.1:\(port)/mcp") else {
                        finish(.failure(AssistantFailure(message: "Local MCP server did not bind a loopback port.")))
                        return
                    }
                    finish(.success(Endpoint(url: url, bearerToken: token)))
                case .failed(let error):
                    finish(.failure(error))
                case .cancelled:
                    finish(.failure(CancellationError()))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection: connection)
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        let first = stopped.withLock { flag -> Bool in
            guard !flag else { return false }
            flag = true
            return true
        }
        guard first else { return }
        listener.cancel()
    }

    deinit {
        stop()
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var next = buffer
            if let chunk, !chunk.isEmpty {
                next.append(chunk)
            }
            if next.count > 2_097_152 {
                self.sendHTTP(status: "413 Payload Too Large", body: Data(), on: connection)
                return
            }
            if let parsed = Self.parseHTTPRequest(next) {
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let self else {
                        connection.cancel()
                        return
                    }
                    let response = await self.process(parsed)
                    self.sendHTTP(status: response.status, body: response.body, contentType: response.contentType, on: connection)
                }
                return
            }
            if error != nil || isComplete {
                connection.cancel()
                return
            }
            self.receiveHTTPRequest(on: connection, buffer: next)
        }
    }

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private struct HTTPResponse: Sendable {
        let status: String
        let contentType: String
        let body: Data
    }

    private static func parseHTTPRequest(_ data: Data) -> ParsedHTTPRequest? {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = data.range(of: separator) else { return nil }
        let headerData = data[..<range.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let path = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let bodyStart = range.upperBound
        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        guard data.count - bodyStart >= contentLength else { return nil }
        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        return ParsedHTTPRequest(method: method, path: path, headers: headers, body: body)
    }

    private func process(_ request: ParsedHTTPRequest) async -> HTTPResponse {
        guard request.path == "/mcp" || request.path.hasPrefix("/mcp?") else {
            return HTTPResponse(status: "404 Not Found", contentType: "application/json", body: Data("{\"error\":\"not_found\"}".utf8))
        }
        guard let auth = request.headers["authorization"],
              Self.constantTimeEquals(auth, "Bearer \(bearerToken)") else {
            return HTTPResponse(status: "401 Unauthorized", contentType: "application/json", body: Data("{\"error\":\"unauthorized\"}".utf8))
        }
        if request.method == "DELETE" {
            return HTTPResponse(status: "200 OK", contentType: "application/json", body: Data("{}".utf8))
        }
        guard request.method == "POST" else {
            return HTTPResponse(status: "405 Method Not Allowed", contentType: "application/json", body: Data("{\"error\":\"method_not_allowed\"}".utf8))
        }
        guard let rpc = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let method = rpc["method"] as? String else {
            return jsonRPCError(id: nil, code: -32700, message: "Parse error")
        }
        let id = rpc["id"]
        if method.hasPrefix("notifications/") {
            return HTTPResponse(status: "202 Accepted", contentType: "application/json", body: Data())
        }
        switch method {
        case "initialize":
            let result: [String: Any] = [
                "protocolVersion": "2025-03-26",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "banana", "version": "1.0.0"],
            ]
            return jsonRPCResult(id: id, result: result)
        case "ping":
            return jsonRPCResult(id: id, result: [:])
        case "tools/list":
            let toolObjects: [[String: Any]] = tools.map { tool in
                let schema = (try? JSONSerialization.jsonObject(with: tool.inputSchemaJSON) as? [String: Any])
                    ?? ["type": "object", "properties": [String: Any]()]
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "inputSchema": schema,
                    "annotations": [
                        "readOnlyHint": true,
                        "destructiveHint": false,
                        "idempotentHint": true,
                        "openWorldHint": false,
                    ],
                ]
            }
            return jsonRPCResult(id: id, result: ["tools": toolObjects])
        case "tools/call":
            guard let params = rpc["params"] as? [String: Any],
                  let name = params["name"] as? String,
                  Self.allowedMCPToolNames.contains(name),
                  tools.contains(where: { $0.name == name }) else {
                return jsonRPCError(id: id, code: -32602, message: "Unknown tool")
            }
            let allowedCall = toolCallCount.withLock { count -> Bool in
                guard count < maxToolCalls else { return false }
                count += 1
                return true
            }
            guard allowedCall else {
                return jsonRPCResult(id: id, result: [
                    "content": [["type": "text", "text": "Reached the per-turn tool call limit. Answer using the results already gathered."]],
                    "isError": true,
                ])
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try await executor(name, arguments)
                return jsonRPCResult(id: id, result: [
                    "content": [["type": "text", "text": text]],
                    "isError": false,
                ])
            } catch {
                let message = AssistantFailure.message(for: error)
                return jsonRPCResult(id: id, result: [
                    "content": [["type": "text", "text": message]],
                    "isError": true,
                ])
            }
        default:
            return jsonRPCError(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func jsonRPCResult(id: Any?, result: [String: Any]) -> HTTPResponse {
        var payload: [String: Any] = ["jsonrpc": "2.0", "result": result]
        if let id { payload["id"] = id }
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        return HTTPResponse(status: "200 OK", contentType: "application/json", body: data)
    }

    private func jsonRPCError(id: Any?, code: Int, message: String) -> HTTPResponse {
        var payload: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": message],
        ]
        if let id { payload["id"] = id }
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        return HTTPResponse(status: "200 OK", contentType: "application/json", body: data)
    }

    private func sendHTTP(status: String, body: Data, contentType: String = "application/json", on connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nMcp-Session-Id: \(sessionID)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}
#endif
