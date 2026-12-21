import MCP
import SwiftUI

#if os(macOS)
private struct LocalAgentAccess: View {
    let mail: Bool
    let read: BananaReader
    private let bridge = BananaBridge.shared
    @State private var copied = false
    @State private var copyFailed = false

    var body: some View {
        Section("Local MCP clients") {
            Toggle("Allow local apps to use Banana tools", isOn: Binding(
                get: { bridge.enabled },
                set: { enabled in
                    copied = false
                    copyFailed = false
                    if enabled { bridge.start(mail: mail, read: read) }
                    else { bridge.stop() }
                }
            ))
            if let path = bridge.path {
                Button(copied ? "Copied" : "Copy MCP configuration", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    let config = ExternalTools.display(["mcpServers": ["banana": [
                        "command": "/usr/bin/nc", "args": ["-U", .string(path)]
                    ]]])
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(config, forType: .string)
                    copyFailed = !copied
                }
                if copyFailed { Text("Couldn’t copy the configuration. Try again.").foregroundStyle(.red) }
                DisclosureGroup("Connection command") {
                    Text(verbatim: "/usr/bin/nc -U " + path).font(.body.monospaced()).textSelection(.enabled)
                }
                Text("Close this sheet to approve each read. Sharing ends when Banana quits.").foregroundStyle(.secondary)
            } else if bridge.enabled {
                ProgressView("Starting…")
            }
            if let failure = bridge.failure { Text(failure).foregroundStyle(.red) }
        }
    }
}
#endif

struct ConnectionIdentity: View {
    let connection: MCPConnection

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: connection.name)
                if connection.name != connection.domain {
                    Text(verbatim: connection.domain).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: connection.owner?.symbol ?? "server.rack")
                .foregroundStyle(.tint)
        }
    }
}

#if os(iOS)
struct RemoteConnectionStatus: View {
    private let store = MCPConnections.shared

    var body: some View {
        if store.refreshing {
            Section {
                ProgressView("Checking Desktop Link…")
            }
        } else if let message = store.remoteFailure {
            Section("Desktop Link") {
                Label(message, systemImage: "exclamationmark.triangle")
                Button("Try again") { Task { await store.refresh() } }
            }
        } else if store.remote.isEmpty && !store.peers.isEmpty {
            Section("Desktop Link") {
                Text("Share tools in Connections on \(store.peers.first?.name ?? "your Mac").").foregroundStyle(.secondary)
                Button("Check again") { Task { await store.refresh() } }
            }
        }
    }
}
#endif

struct ConnectionManager: View {
    private let store = MCPConnections.shared
    #if os(macOS)
    let mail: Bool
    let read: BananaReader
    #endif

    var body: some View {
        Form {
            ToolExecutionControl()
            Section(store.deviceName) {
                ForEach(store.local) { connection in
                    NavigationLink {
                        ConnectionDetail(connection: connection)
                    } label: {
                        ConnectionIdentity(connection: connection)
                        #if os(macOS)
                        if !connection.grants.isEmpty {
                            Spacer()
                            let total = connection.grants.count
                            Text(total == 1 ? "1 device" : "\(total) devices")
                                .foregroundStyle(.secondary)
                        }
                        #endif
                    }
                }
                NavigationLink {
                    ConnectionEditor(connection: nil)
                } label: {
                    Label("Add connection", systemImage: "plus")
                }
            }
            #if os(macOS)
            LocalAgentAccess(mail: mail, read: read)
            #else
            if !store.remote.isEmpty {
                Section("Shared with this device") {
                    ForEach(store.remote) { source in
                        NavigationLink {
                            ConnectionDetail(connection: source)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                ConnectionIdentity(connection: source)
                                if let owner = source.owner {
                                    Text(verbatim: owner.name).foregroundStyle(.secondary).font(.caption)
                                }
                            }
                        }
                    }
                }
            }
            RemoteConnectionStatus()
            #endif
        }
        .formStyle(.grouped)
        .navigationTitle("Connections")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

struct ConnectionDetail: View {
    let connection: MCPConnection
    private let store = MCPConnections.shared
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var removing = false
    @State private var failure: String?

    #if os(macOS)
    private func devices(_ saved: MCPConnection) -> [MCPPeer] {
        let known = Set(store.peers.map(\.id))
        let missing = saved.grants.keys.filter { !known.contains($0) && saved.grants[$0]?.isEmpty == false }.sorted()
        return store.peers + missing.enumerated().map { index, id in
            MCPPeer(id: id, name: missing.count == 1 ? "Disconnected device" : "Disconnected device \(index + 1)", symbol: "iphone.slash")
        }
    }
    #endif

    private var current: MCPConnection {
        let list = connection.owner == nil ? store.local : store.remote
        return list.first { $0.id == connection.id && $0.owner?.id == connection.owner?.id } ?? connection
    }

    var body: some View {
        let saved = current
        let tools = saved.tools.filter { tool in
            tool.isVisibleToModel && (filter.isEmpty || tool.displayTitle.localizedCaseInsensitiveContains(filter)
                || tool.name.localizedCaseInsensitiveContains(filter))
        }
        return Form {
            Section {
                LabeledContent("Server", value: saved.domain)
                LabeledContent("Runs on", value: saved.owner?.name ?? store.deviceName)
                if saved.owner == nil {
                    NavigationLink("Edit connection") { ConnectionEditor(connection: saved) }
                } else {
                    LabeledContent("Access", value: "Read-only")
                    Text("Keep Banana open on the Mac. Its token stays there.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let failure { Section { Text(failure).foregroundStyle(.red) } }
            #if os(macOS)
            if saved.owner == nil {
                Section("Share read-only tools") {
                    if devices(saved).isEmpty {
                        Text("Pair a device in Desktop Link to share tools.").foregroundStyle(.secondary)
                    }
                    ForEach(devices(saved), id: \.id) { peer in
                        NavigationLink {
                            DeviceGrantEditor(connection: saved, peer: peer)
                        } label: {
                            let count = saved.grants[peer.id]?.count ?? 0
                            LabeledContent {
                                Text(count == 0 ? "Off" : count == 1 ? "1 tool" : "\(count) tools")
                            } label: {
                                Label(peer.name, systemImage: peer.symbol)
                            }
                        }
                    }
                }
            }
            #endif
            Section("Tools") {
                if saved.tools.count > 8 {
                    TextField("Find a tool", text: $filter)
                        .autocorrectionDisabled()
                }
                if tools.isEmpty { Text(filter.isEmpty ? "No tools available" : "No matching tools").foregroundStyle(.secondary) }
                ForEach(tools, id: \.name) { tool in
                    DisclosureGroup {
                        if let description = tool.description { Text(verbatim: description) }
                        Text(verbatim: tool.name).font(.caption.monospaced()).textSelection(.enabled)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: tool.displayTitle)
                            Text(tool.readOnly ? "Reported read-only" : "May change data")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if saved.owner == nil {
                Section {
                    Button("Remove connection", role: .destructive) { removing = true }
                        .confirmationDialog("Remove \(saved.name)?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove connection", role: .destructive) {
                                do {
                                    try store.remove(saved)
                                    dismiss()
                                } catch { failure = "Couldn’t remove this connection. Try again." }
                            }
                        } message: {
                            Text("This removes the saved credentials and stops sharing this connection.")
                        }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(saved.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

struct ConnectionEditor: View {
    let connection: MCPConnection?
    private let store = MCPConnections.shared
    private let onAdd: ((MCPConnection) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var endpoint = ""
    @State private var secret = ""
    @State private var originalEndpoint = ""
    @State private var storedToken = false
    @State private var replace = false
    @State private var loaded = false
    @State private var confirm = false
    @State private var failure: String?
    @State private var saving: Task<Void, Never>?

    init(connection: MCPConnection?, onAdd: ((MCPConnection) -> Void)? = nil) {
        self.connection = connection
        self.onAdd = onAdd
    }

    private var address: String { endpoint.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var displayName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var keepToken: Bool { storedToken && originalEndpoint == address && !replace }
    private var valid: Bool { !displayName.isEmpty && ExternalTools.endpoint(address) != nil }

    var body: some View {
        Form {
            Section("Server") {
                #if os(iOS)
                LabeledContent("Name") {
                    TextField("Room booking", text: $name).multilineTextAlignment(.trailing)
                }
                #else
                TextField("Name", text: $name, prompt: Text("Room booking"))
                    .textFieldStyle(.roundedBorder)
                #endif
                TextField("Server URL", text: $endpoint, prompt: Text(verbatim: "https://server.example/mcp"))
                    #if os(macOS)
                    .textFieldStyle(.roundedBorder)
                    #endif
                    .accessibilityLabel("Server URL")
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onChange(of: endpoint) { secret = "" }
                if !address.isEmpty && ExternalTools.endpoint(address) == nil {
                    Text("Enter an HTTPS address without sign-in details.").foregroundStyle(.red)
                }
            }
            Section {
                if storedToken && address == originalEndpoint {
                    Toggle("Use saved token", isOn: Binding(get: { !replace }, set: { use in
                        replace = !use
                        secret = ""
                    }))
                }
                if !keepToken {
                    SecureField("Bearer token", text: $secret, prompt: Text("Optional bearer token"))
                        #if os(macOS)
                        .textFieldStyle(.roundedBorder)
                        #endif
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            } header: {
                Text("Access")
            } footer: {
                Text("Saved in Keychain on this device only.")
            }
            if let failure {
                Section { Text(failure).foregroundStyle(.red) }
            }
            Section {
                if saving != nil {
                    ProgressView("Checking connection…")
                } else {
                    Button {
                        if connection?.grants.values.contains(where: { !$0.isEmpty }) == true {
                            confirm = true
                        } else { save() }
                    } label: {
                        Text(connection == nil ? "Connect" : "Save")
                            #if os(iOS)
                            .frame(maxWidth: .infinity)
                            #endif
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!valid)
                    .confirmationDialog("Save and stop sharing?", isPresented: $confirm, titleVisibility: .visible) {
                        Button("Save and stop sharing", role: .destructive) { save() }
                    } message: {
                        Text("You’ll need to share tools with your devices again.")
                    }
                }
            }
        }
        .disabled(saving != nil)
        .formStyle(.grouped)
        .navigationTitle(connection == nil ? "Add connection" : "Edit connection")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            guard !loaded, let connection else { return }
            loaded = true
            let credentials = store.credentials(connection)
            name = connection.name
            originalEndpoint = credentials.endpoint
            endpoint = originalEndpoint
            storedToken = !credentials.secret.isEmpty
        }
        .onDisappear {
            saving?.cancel()
            saving = nil
            secret = ""
        }
    }

    private func save() {
        guard valid, saving == nil else { return }
        let token: String
        if keepToken, let connection {
            let current = store.credentials(connection)
            guard current.endpoint == address, !current.secret.isEmpty else {
                failure = "This connection changed. Reopen it before saving."
                return
            }
            token = current.secret
        } else {
            token = secret
        }
        failure = nil
        saving = Task {
            do {
                let saved = try await store.save(id: connection?.id, name: displayName, endpoint: address, secret: token)
                guard !Task.isCancelled else { return }
                saving = nil
                if let onAdd { onAdd(saved) }
                else { dismiss() }
            } catch {
                guard !Task.isCancelled else { return }
                saving = nil
                failure = (error as? ConnectionFailure)?.localizedDescription ?? "Couldn’t save this connection. Check the server address and token, then try again."
            }
        }
    }
}

#if os(macOS)
struct DeviceGrantEditor: View {
    let connection: MCPConnection
    let peer: MCPPeer
    private let store = MCPConnections.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String>
    @State private var failure: String?
    @State private var revoking = false

    init(connection: MCPConnection, peer: MCPPeer) {
        self.connection = connection
        self.peer = peer
        let visible = Set(connection.tools.filter(\.allowsAutomation).map(\.name))
        _selection = State(initialValue: (connection.grants[peer.id] ?? []).intersection(visible))
    }

    var body: some View {
        let eligible = store.peers.contains { $0.id == peer.id } ? connection.tools.filter(\.allowsAutomation) : []
        let original = connection.grants[peer.id] ?? []
        return Form {
            Section {
                ConnectionIdentity(connection: connection)
                LabeledContent("Share with") { Label(peer.name, systemImage: peer.symbol) }
                LabeledContent("Runs on", value: store.deviceName)
            }
            Section {
                if eligible.isEmpty { Text("No shareable tools").foregroundStyle(.secondary) }
                ForEach(eligible, id: \.name) { tool in
                    Toggle(isOn: Binding(
                        get: { selection.contains(tool.name) },
                        set: { enabled in
                            if enabled { selection.insert(tool.name) }
                            else { selection.remove(tool.name) }
                        }
                    )) {
                        Text(verbatim: tool.displayTitle).help(tool.name)
                    }
                }
            } header: {
                Text("Reported read-only")
            } footer: {
                Text("\(peer.name) can run these reads automatically while Banana is open. Credentials stay on this Mac.")
            }
            if let latest = store.lastUse[connection.id]?[peer.id] {
                Section("Last request") {
                    LabeledContent(latest.tool) { Text(latest.time, style: .relative) }
                    Text(latest.state).foregroundStyle(.secondary)
                }
            }
            if let failure { Section { Text(failure).foregroundStyle(.red) } }
            Section {
                if !selection.isEmpty && !eligible.isEmpty && selection != original {
                    Button(original.isEmpty ? "Share selected tools" : "Save changes") { apply(selection) }
                        .buttonStyle(.borderedProminent)
                }
                if !original.isEmpty {
                    Button("Stop sharing", role: .destructive) { revoking = true }
                        .confirmationDialog("Stop sharing \(connection.name) with \(peer.name)?",
                                            isPresented: $revoking, titleVisibility: .visible) {
                            Button("Stop sharing", role: .destructive) { apply([]) }
                        }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Device access")
    }

    private func apply(_ tools: Set<String>) {
        do {
            try store.share(connection, with: peer, tools: tools)
            dismiss()
        } catch {
            failure = "Couldn’t update access. Check Desktop Link and try again."
        }
    }
}
#endif
