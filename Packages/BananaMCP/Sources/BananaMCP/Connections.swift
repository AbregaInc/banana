import CryptoKit
import Foundation
import MCP
import Observation
import Security
#if os(iOS)
import UIKit
#endif

public struct MCPPeer: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    public let symbol: String

    public init(id: String, name: String, symbol: String) {
        self.id = id
        self.name = name
        self.symbol = symbol
    }
}

struct MCPConnection: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let name: String
    let domain: String
    let owner: MCPPeer?
    let tools: [MCP.Tool]
    var grants: [String: Set<String>] = [:]
    let hasEvents: Bool
    var revision = UUID()

    func offered(to key: String) -> Self? {
        guard let allowed = grants[key] else { return nil }
        let shared = tools.filter { allowed.contains($0.name) && $0.allowsAutomation }
        guard !shared.isEmpty else { return nil }
        return Self(id: id, name: name, domain: domain, owner: nil, tools: shared, hasEvents: false, revision: revision)
    }

    func on(_ peer: MCPPeer) -> Self {
        Self(id: id, name: name, domain: domain, owner: peer, tools: tools.filter(\.allowsAutomation),
             hasEvents: false, revision: revision)
    }
}

struct SavedConnection: Codable, Sendable {
    var source: MCPConnection
    let endpoint: String
    let secret: String
}

enum ConnectionFailure: LocalizedError {
    case invalid, unavailable, changed, locked, failure, noTools, limit
    var errorDescription: String? {
        switch self {
        case .invalid: "Enter a name and an HTTPS server address."
        case .unavailable: "Check Desktop Link and wake your Mac, then try again."
        case .changed: "Access changed. Check the connection and select it again."
        case .locked: "Unlock this device to use saved connections."
        case .failure: "Couldn’t get a result. Check the server and your access."
        case .noTools: "This server has no compatible tools for the assistant."
        case .limit: "This request reached its four-call limit."
        }
    }
}

struct ConnectionVault {
    let account: String

    init(_ owner: String?) {
        account = Data(SHA256.hash(data: Data((owner.map { "account:" + $0 } ?? "device").utf8))).base64EncodedString()
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Banana") + ".mcp.v1",
         kSecAttrAccount as String: account,
         kSecUseDataProtectionKeychain as String: true,
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> [SavedConnection] {
        var fields = query
        fields[kSecReturnData as String] = true
        var raw: CFTypeRef?
        let status = SecItemCopyMatching(fields as CFDictionary, &raw)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = raw as? Data else { throw ConnectionFailure.locked }
        return try JSONDecoder().decode([SavedConnection].self, from: data)
    }

    func write(_ records: [SavedConnection]) throws {
        let data = try JSONEncoder().encode(records)
        let changes: [String: Any] = [kSecValueData as String: data,
                                      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(changes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ConnectionFailure.locked }
    }
}

struct LinkRequest: Codable {
    struct Call: Codable {
        let id: UUID
        let revision: UUID
        let tool: String
        let arguments: [String: Value]
    }
    var call: Call?
}

struct LinkResponse: Codable {
    var sources: [MCPConnection]?
    var text: String?
    var error: Bool?
}

struct ConnectionOutput {
    let text: String
    var app: AppPanel?
    var appFailed = false
}

@Observable @MainActor
public final class MCPConnections {
    public static let shared = MCPConnections()
    private let preferences: UserDefaults
    private var preferenceKey: String
    private(set) var runsAutomatically: Bool

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        let key = Self.reviewKey(ConnectionVault(nil))
        preferenceKey = key
        runsAutomatically = !preferences.bool(forKey: key)
    }

    private static func reviewKey(_ vault: ConnectionVault) -> String {
        "assistant.mcp.askBeforeRunning." + vault.account
    }

    func setAutomatic(_ enabled: Bool) {
        runsAutomatically = enabled
        preferences.set(!enabled, forKey: preferenceKey)
    }

    func loadPreference(_ owner: ConnectionVault) {
        preferenceKey = Self.reviewKey(owner)
        runsAutomatically = !preferences.bool(forKey: preferenceKey)
    }

    var records: [SavedConnection] = []
    var local: [MCPConnection] { records.map(\.source) }
    var remote: [MCPConnection] = []
    var peers: [MCPPeer] { linked() }
    var remoteFailure: String?
    var refreshing = false
    var choices: [String: MCPConnection] = [:]
    var linked: () -> [MCPPeer] = { [] }
    var relay: ((String, String) async throws -> String)?
    var configuration: () -> URLSessionConfiguration = { .ephemeral }
    var vault: ConnectionVault?
    var locked = false
    var generation = UUID()
    private var fetching = UUID()
    struct DeviceUse {
        let tool: String
        let time: Date
        var state: String
    }
    var lastUse: [UUID: [String: DeviceUse]] = [:]
    private var active = Set<String>()
    var deviceName: String {
        #if os(macOS)
        "This Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "This iPad" : "This iPhone"
        #endif
    }

    public func configure(owner: String?, peers: @escaping () -> [MCPPeer], relay: ((String, String) async throws -> String)? = nil) {
        linked = peers
        self.relay = relay
        let next = ConnectionVault(owner)
        guard next.account != vault?.account || locked else { return }
        generation = UUID()
        fetching = UUID()
        refreshing = false
        remoteFailure = nil
        remote = []
        lastUse = [:]
        choices = [:]
        EventWatch.shared.stop()
        MCPActivity.shared.reset()
        loadPreference(next)
        vault = next
        do {
            records = try next.read()
            locked = false
        } catch {
            records = []
            locked = true
        }
    }

    func commit(_ updates: [SavedConnection]) throws {
        guard !locked else { throw ConnectionFailure.locked }
        try vault?.write(updates)
        records = updates
    }

    public func selectionRevision(_ chat: String?) -> UUID? { chat.flatMap { choices[$0]?.revision } }
    public func hasSelection(_ chat: String?) -> Bool { selectionRevision(chat) != nil }

    public func matches(_ revision: UUID?, chat: String) -> Bool { selectionRevision(chat) == revision }

    func missingChoice(_ chat: String) -> MCPConnection? {
        guard !refreshing, let source = choices[chat], source.owner != nil, !remote.contains(source) else { return nil }
        return source
    }

    func selection(_ chat: String) -> MCPConnection? { choices[chat] }

    func select(_ connection: MCPConnection?, chat: String) {
        if let connection, !(local + remote).contains(connection) { return }
        choices[chat] = connection
    }

    func credentials(_ connection: MCPConnection) -> (endpoint: String, secret: String) {
        guard let record = records.first(where: { $0.source == connection }) else { return ("", "") }
        return (record.endpoint, record.secret)
    }

    private func open(endpoint: String, secret: String) async throws -> (Client, [MCP.Tool], Server.Capabilities) {
        guard let url = ExternalTools.endpoint(endpoint) else { throw ConnectionFailure.invalid }
        let client = EventAPI.client()
        do {
            let info = try await client.connect(transport: ExternalTools.transport(url, secret: secret, configuration: configuration()))
            let tools = try await ExternalTools.discover(client).filter(\.isVisibleToModel)
            try Task.checkCancellation()
            return (client, tools, info.capabilities)
        } catch {
            await client.disconnect()
            throw ConnectionFailure.failure
        }
    }

    @discardableResult
    func save(id: UUID?, name: String, endpoint: String, secret: String) async throws -> MCPConnection {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = ExternalTools.endpoint(endpoint), let host = url.host, !label.isEmpty,
              label.count <= 100, !secret.contains(where: \.isNewline) else { throw ConnectionFailure.invalid }
        let before = records.first { $0.source.id == id }?.source
        guard id == nil || before != nil else { throw ConnectionFailure.changed }
        let session = generation
        let (client, tools, capabilities) = try await open(endpoint: endpoint, secret: secret)
        await client.disconnect()
        try Task.checkCancellation()
        guard generation == session, before == records.first(where: { $0.source.id == id })?.source else { throw ConnectionFailure.changed }
        guard tools.contains(where: { ((try? JSONEncoder().encode($0.inputSchema).count) ?? Int.max) < 6700 }) else {
            throw ConnectionFailure.noTools
        }
        let new = MCPConnection(id: id ?? UUID(), name: label, domain: host + (url.port.map { ":\($0)" } ?? ""),
                                owner: nil, tools: tools, hasEvents: capabilities.extensions?[EventAPI.identifier] != nil)
        let item = SavedConnection(source: new, endpoint: endpoint, secret: secret)
        try commit(records.filter { $0.source.id != id } + [item])
        if let id { clear(id) }
        return new
    }

    func share(_ connection: MCPConnection, with peer: MCPPeer, tools: Set<String>) throws {
        guard let index = local.firstIndex(of: connection),
              tools.isEmpty || (peers.contains(peer) && tools.isSubset(of: connection.tools.filter(\.allowsAutomation).map(\.name))) else {
            throw ConnectionFailure.changed
        }
        var changes = records
        changes[index].source.grants[peer.id] = tools.isEmpty ? nil : tools
        changes[index].source.revision = UUID()
        try commit(changes)
        choices = choices.mapValues { $0 == connection ? changes[index].source : $0 }
    }

    public func revoke(peer: String) {
        var changes = records
        var changed = false
        for i in changes.indices where changes[i].source.grants.removeValue(forKey: peer) != nil {
            changes[i].source.revision = UUID()
            changed = true
        }
        guard changed else { return }
        for source in records { lastUse[source.source.id]?[peer] = nil }
        do { try commit(changes) }
        catch { records = changes; locked = true }
    }

    private func clear(_ id: UUID) {
        lastUse.removeValue(forKey: id)
        EventWatch.shared.stop(connectionID: id)
        choices = choices.filter { $0.value.id != id || $0.value.owner != nil }
        MCPActivity.shared.cancel(connection: id)
    }

    func remove(_ connection: MCPConnection) throws {
        guard local.contains(connection) else { throw ConnectionFailure.changed }
        try commit(records.filter { $0.source != connection })
        clear(connection.id)
    }

    func watch(_ source: MCPConnection) async throws -> (Client, [EventType]) {
        guard let item = records.first(where: { $0.source == source }) else { throw ConnectionFailure.changed }
        let (client, tools, capabilities) = try await open(endpoint: item.endpoint, secret: item.secret)
        do {
            guard local.contains(source), tools == source.tools else { throw ConnectionFailure.changed }
            let events = try await EventAPI.discover(client, capabilities: capabilities)
            return (client, events)
        } catch {
            await client.disconnect()
            throw error
        }
    }

    private func request(_ call: LinkRequest.Call?, peer: MCPPeer) async throws -> LinkResponse {
        guard peers.contains(peer), let relay else { throw ConnectionFailure.unavailable }
        let session = generation
        let data = try JSONEncoder().encode(LinkRequest(call: call))
        let reply: String
        do { reply = try await relay(String(decoding: data, as: UTF8.self), peer.id) }
        catch { throw ConnectionFailure.unavailable }
        guard generation == session, peers.contains(peer), reply.utf8.count <= 1048576 else { throw ConnectionFailure.changed }
        let result = try JSONDecoder().decode(LinkResponse.self, from: Data(reply.utf8))
        if result.error == true { throw ConnectionFailure.changed }
        return result
    }

    public func refreshSharedTools() async { await refresh() }

    func refresh() async {
        let id = UUID()
        fetching = id
        remoteFailure = nil
        refreshing = false
        remote = []
        guard let mac = peers.first, relay != nil else { return }
        refreshing = true
        defer { if id == fetching { refreshing = false } }
        do {
            let result = try await request(nil, peer: mac)
            guard id == fetching, let sources = result.sources else { return }
            remote = sources.map { $0.on(mac) }.filter { !$0.tools.isEmpty }
        } catch {
            if id == fetching { remoteFailure = "Can’t reach \(mac.name). Check Desktop Link and wake the Mac." }
        }
    }

    public func receive(payload: String, peer: String) async -> String {
        let failure = #"{"error":true}"#
        guard !locked, peers.contains(where: { $0.id == peer }), payload.utf8.count <= 32768,
              let request = try? JSONDecoder().decode(LinkRequest.self, from: Data(payload.utf8)) else { return failure }
        do {
            let response: LinkResponse
            if let call = request.call {
                guard let source = local.first(where: { $0.id == call.id && $0.revision == call.revision }),
                      let tool = source.offered(to: peer)?.tools.first(where: { $0.name == call.tool }),
                      active.insert(peer).inserted else { return failure }
                defer { active.remove(peer) }
                lastUse[source.id, default: [:]][peer] = DeviceUse(tool: tool.displayTitle, time: .now, state: "Running")
                do {
                    let output = try await execute(source, tool, call.arguments, for: peer)
                    lastUse[source.id]?[peer]?.state = "Completed"
                    response = LinkResponse(text: output.text)
                } catch {
                    lastUse[source.id]?[peer]?.state = "Stopped"
                    throw error
                }
            } else {
                response = LinkResponse(sources: local.compactMap { $0.offered(to: peer) })
            }
            let data = try JSONEncoder().encode(response)
            guard data.count <= 1048576 else { return failure }
            return String(decoding: data, as: UTF8.self)
        } catch { return failure }
    }

    func execute(_ source: MCPConnection, _ tool: MCP.Tool, _ arguments: [String: Value], for peer: String? = nil) async throws -> ConnectionOutput {
        try Task.checkCancellation()
        guard !locked, source.tools.contains(tool), try JSONEncoder().encode(arguments).count <= 8192 else { throw ConnectionFailure.changed }
        if let mac = source.owner {
            guard peer == nil, tool.allowsAutomation else { throw ConnectionFailure.changed }
            let reply = try await request(.init(id: source.id, revision: source.revision, tool: tool.name, arguments: arguments), peer: mac)
            guard let text = reply.text else { throw ConnectionFailure.failure }
            return ConnectionOutput(text: text)
        }
        func authorized() -> Bool {
            guard local.contains(source), !locked, !Task.isCancelled else { return false }
            guard let peer else { return true }
            return peers.contains(where: { $0.id == peer }) && source.offered(to: peer)?.tools.contains(tool) == true
        }
        guard authorized() else { throw ConnectionFailure.changed }
        let record = credentials(source)
        let (client, tools, _) = try await open(endpoint: record.endpoint, secret: record.secret)
        defer { Task { await client.disconnect() } }
        guard tools.contains(tool), authorized() else { throw ConnectionFailure.changed }
        let result = try await client.callTool(name: tool.name, arguments: arguments)
        guard authorized() else { throw ConnectionFailure.changed }
        guard !result.isError else { throw ConnectionFailure.failure }
        let raw = result.content.compactMap(\.textValue).joined(separator: "\n")
        let text = raw.isEmpty ? result.structuredContent.map(ExternalTools.display) ?? "" : raw
        guard record.secret.isEmpty || !text.contains(record.secret) else { throw ConnectionFailure.failure }
        var output = ConnectionOutput(text: String(text.prefix(16384)))
        if peer == nil, let uri = tool.ui?.resourceURI {
            output.app = try? await AppPanel.load(client, uri: uri, arguments: arguments, result: result)
            output.appFailed = output.app == nil
        }
        guard authorized() else { throw ConnectionFailure.changed }
        return output
    }
}
