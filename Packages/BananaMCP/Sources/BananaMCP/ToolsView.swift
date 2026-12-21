import SwiftUI
import MCP

enum ExternalTools {
    static func endpoint(_ raw: String) -> URL? {
        guard let url = URL(string: raw, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil else { return nil }
        return url
    }

    static func transport(_ url: URL, secret: String, configuration: URLSessionConfiguration = .ephemeral) -> HTTPClientTransport {
        configuration.timeoutIntervalForRequest = 30
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return HTTPClientTransport(endpoint: url, configuration: configuration,
            maximumMessageLength: 1048576, opensStandaloneStream: false,
            requestModifier: { request in
                try EventAPI.setHeaders(&request)
                if !secret.isEmpty { request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization") }
            })
    }

    static func arguments(_ text: String) throws -> [String: Value] {
        try JSONDecoder().decode([String: Value].self, from: Data(text.utf8))
    }

    static func discover(_ client: Client) async throws -> [MCP.Tool] {
        var cursor: String?
        var seen = Set<String>()
        var tools = [MCP.Tool]()
        repeat {
            let page = try await client.listTools(cursor: cursor)
            tools += page.tools
            cursor = page.nextCursor
            guard tools.count <= 500, seen.count < 50,
                  cursor.map({ seen.insert($0).inserted }) ?? true else { throw URLError(.badServerResponse) }
        } while cursor != nil
        guard Set(tools.map(\.name)).count == tools.count else { throw URLError(.badServerResponse) }
        return tools.sorted { $0.name < $1.name }
    }

    static func display(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

struct ToolExecutionControl: View {
    private let store = MCPConnections.shared

    var body: some View {
        Section {
            Toggle("Run tools automatically", isOn: Binding(get: { store.runsAutomatically }, set: { store.setAutomatic($0) }))
        } footer: {
            Text(store.runsAutomatically ? "In all chats on this device, connected tools can make changes without asking." : "Review connected tools before they run in any chat on this device.")
        }
    }
}

public struct MCPToolsView: View {
    @Environment(\.dismiss) private var dismiss
    private let store = MCPConnections.shared
    private let chat: String
    private let manage: Bool

    #if os(macOS)
    private let mail: Bool
    private let read: BananaReader

    public init(mail: Bool, read: @escaping BananaReader, chat: String, manage: Bool) {
        self.mail = mail
        self.read = read
        self.chat = chat
        self.manage = manage
    }
    #else
    private let desktopLink: (() -> AnyView)?
    public init(chat: String, manage: Bool, desktopLink: (() -> AnyView)? = nil) {
        self.desktopLink = desktopLink
        self.chat = chat
        self.manage = manage
    }
    #endif

    public var body: some View {
        NavigationStack {
            Group {
                if manage { management }
                else { picker }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 490, minHeight: 310, idealHeight: manage ? 510 : 450)
        #else
        .presentationDetents([.large])
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        .presentationDragIndicator(.visible)
        .task { await store.refresh() }
        #endif
    }

    @ViewBuilder private var management: some View {
        #if os(macOS)
        ConnectionManager(mail: mail, read: read)
        #else
        ConnectionManager()
        #endif
    }

    private var picker: some View {
        Form {
            ToolExecutionControl()
            if store.locked {
                Section { Label("Unlock this device to access connections.", systemImage: "lock") }
            }
            if store.missingChoice(chat) == nil {
                Section("Next message") { choice(nil) }
            }
            if let missing = store.missingChoice(chat), let owner = missing.owner {
                Section(owner.name) {
                    Label(missing.name + " is unavailable", systemImage: "exclamationmark.circle")
                    if let reason = store.remoteFailure {
                        Text(reason).foregroundStyle(.secondary)
                        Button("Try again") { Task { await store.refresh() } }
                    }
                    Button("Use built-in tools") {
                        store.select(nil, chat: chat)
                        dismiss()
                    }
                }
            }
            if !store.local.isEmpty {
                Section(store.deviceName) {
                    ForEach(store.local) { connection in choice(connection) }
                }
            }
            #if os(iOS)
            ForEach(remoteOwners, id: \.id) { peer in
                Section {
                    ForEach(store.remote.filter { $0.owner?.id == peer.id }) { connection in choice(connection) }
                } header: {
                    Label("Via " + peer.name, systemImage: peer.symbol)
                }
            }
            if store.missingChoice(chat) == nil { RemoteConnectionStatus() }
            if store.peers.isEmpty, let desktopLink {
                Section {
                    NavigationLink { desktopLink() } label: {
                        Label("Use tools from a Mac", systemImage: "desktopcomputer")
                    }
                }
            }
            #endif
            Section {
                if store.local.isEmpty && store.remote.isEmpty {
                    NavigationLink {
                        ConnectionEditor(connection: nil) { saved in
                            store.select(saved, chat: chat)
                            dismiss()
                        }
                    } label: {
                        Label("Add connection", systemImage: "plus")
                    }
                }
                NavigationLink {
                    management
                } label: {
                    Label("Manage connections", systemImage: "gearshape")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Tools")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var remoteOwners: [MCPPeer] {
        var owners = Set<String>()
        return store.remote.compactMap(\.owner).filter { owners.insert($0.id).inserted }
    }

    private func choice(_ connection: MCPConnection?) -> some View {
        let selected = store.selection(chat) == connection
        return Button {
            store.select(connection, chat: chat)
            dismiss()
        } label: {
            HStack {
                if let connection {
                    ConnectionIdentity(connection: connection)
                } else {
                    Label("Built-in tools", systemImage: "square.grid.2x2")
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
