import SwiftUI
import MCP

struct WatchRequest {
    let id = UUID()
    let connection: MCPConnection
    let chat: String
    let tool: MCP.Tool
    let arguments: [String: Value]
    let event: EventType
    let filters: [String: Value]
    let repeatTool: Bool

    @MainActor func begin(client: Client) throws {
        guard MCPConnections.shared.local.contains(connection) else { throw AutomationFailure.denied }
        try EventWatch.shared.start(client: client, host: connection.domain, event: event, filters: filters,
                                    tool: repeatTool ? tool : nil, arguments: arguments, chat: chat,
                                    connectionID: connection.id, request: self)
    }
}

struct WatchForChanges: View {
    let connection: MCPConnection
    let chat: String
    let tool: MCP.Tool
    let arguments: [String: Value]
    @State private var setup = false
    private let watch = EventWatch.shared

    var body: some View {
        if !watch.active && !chat.isEmpty && MCPConnections.shared.local.contains(connection) {
            Button("Watch for changes", systemImage: "bell") { setup = true }
                .sheet(isPresented: $setup) {
                    WatchSetup(connection: connection, chat: chat, tool: tool, arguments: arguments)
                }
        }
    }
}

private struct WatchSetup: View {
    let connection: MCPConnection
    let chat: String
    let tool: MCP.Tool
    let arguments: [String: Value]
    @Environment(\.dismiss) private var dismiss
    @State private var client: Client?
    @State private var events: [EventType] = []
    @State private var selected: EventType?
    @State private var repeatTool = false
    @State private var filters = "{}"
    @State private var message: String?
    @State private var loading = true
    @State private var reload = UUID()

    var body: some View {
        NavigationStack {
            Form {
                Section("When this happens") {
                    LabeledContent(connection.name, value: connection.domain)
                    if loading {
                        ProgressView("Finding events…")
                    } else if events.isEmpty {
                        Text(message ?? "This server has no events available to watch.")
                        Button("Try again") { reload = UUID() }
                    } else {
                        Picker("Event", selection: $selected) {
                            Text("Choose an event").tag(nil as EventType?)
                            ForEach(events, id: \.name) { item in
                                Text(verbatim: ToolPresentation.title(item.name)).tag(Optional(item))
                            }
                        }.onChange(of: selected) { filters = "{}"; message = nil }
                        if let selected {
                            DisclosureGroup("Filters") {
                                ToolEditor(schema: selected.inputSchema, arguments: $filters).id(selected.name)
                            }
                        }
                    }
                }
                if let selected, let client {
                    Section("For each new batch") {
                        if tool.allowsAutomation {
                            Picker("Action", selection: $repeatTool) {
                                Text("Show latest event").tag(false)
                                Text("Run \(tool.displayTitle)").tag(true)
                            }
                            if repeatTool {
                                ToolArguments(json: ExternalTools.display(.object(arguments)))
                                Text("The server reports this tool as read-only. Each run uses these same arguments.")
                            }
                        } else {
                            Text("Show latest event")
                        }
                    }
                    Section {
                        Text("Updates appear in this chat on this device. Watching continues until you stop it or quit Banana.")
                        if let message { Text(verbatim: message).foregroundStyle(.red) }
                        Button { begin(selected, client) } label: {
                            Text("Start watching").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Watch for changes")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
        .task(id: reload) {
            loading = true
            message = nil
            do {
                let (remote, options) = try await MCPConnections.shared.watch(connection)
                guard !Task.isCancelled, !options.isEmpty else {
                    await remote.disconnect()
                    if !Task.isCancelled { loading = false }
                    return
                }
                events = options
                if options.count == 1 { selected = options.first }
                client = remote
            } catch {
                guard !Task.isCancelled else { return }
                message = "Couldn’t load events. Check the connection."
            }
            loading = false
        }
        .onDisappear {
            if let client { Task { await client.disconnect() } }
        }
    }

    private func begin(_ event: EventType, _ remote: Client) {
        guard let values = try? ExternalTools.arguments(filters) else {
            message = "Enter a JSON object for filters."
            return
        }
        do {
            try WatchRequest(connection: connection, chat: chat, tool: tool, arguments: arguments,
                             event: event, filters: values, repeatTool: repeatTool).begin(client: remote)
            client = nil
            dismiss()
        } catch {
            message = "Check the connection and stop any current watch before starting."
        }
    }
}

public struct MCPWatchStatus: View {
    private let chat: String
    private let watch = EventWatch.shared
    @State private var expanded = false
    @State private var retrying = false
    @State private var retryFailed = false

    public init(chat: String) { self.chat = chat }

    public var body: some View {
        if watch.active {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if watch.belongs(to: chat) {
                        Button {
                            expanded.toggle()
                        } label: {
                            Label(watch.status, systemImage: watch.running ? "bell.badge" : "exclamationmark.triangle")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        }
                        .accessibilityHint("Shows watch details and the latest event")
                    } else {
                        Label(watch.running ? "Watching in another chat" : "Watch stopped in another chat",
                              systemImage: "bell")
                    }
                    Spacer()
                    Button(watch.running ? "Stop" : "Clear", role: .destructive) { watch.stop() }
                        .accessibilityLabel(watch.running ? "Stop watching" : "Clear stopped watch")
                }
                .frame(minHeight: 44)
                if expanded && watch.belongs(to: chat) {
                    Text(verbatim: "\(watch.server) · \(ToolPresentation.title(watch.eventName))")
                    if watch.truncated { Text("Some older events were unavailable.") }
                    if !watch.output.isEmpty {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                if let latest = watch.latest {
                                    let fields = ToolPresentation.summary(ExternalTools.display(latest))
                                    if fields.isEmpty {
                                        Text(verbatim: latest.stringValue ?? String(ExternalTools.display(latest).prefix(8192)))
                                    } else {
                                        ForEach(fields, id: \.0) { key, value in
                                            LabeledContent(ToolPresentation.title(key), value: String(value.prefix(2048)))
                                        }
                                    }
                                }
                                if !watch.response.isEmpty {
                                    Text(verbatim: watch.actionName).font(.subheadline.bold())
                                    Text(verbatim: watch.response)
                                }
                            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 150)
                    }
                    if !watch.running, let request = watch.retry {
                        Text(retryFailed ? "Reconnect to the server and set up a new watch." : "Check the server. Restarting watches for new events only.")
                        Button(retrying ? "Connecting…" : "Restart watch") {
                            retrying = true
                            Task { await restart(request) }
                        }.disabled(retrying)
                    }
                }
            }
            .font(.callout)
            .padding(.horizontal)
            .onChange(of: chat) { expanded = false; retryFailed = false }
        }
    }

    private func restart(_ request: WatchRequest) async {
        defer { retrying = false }
        do {
            let (client, options) = try await MCPConnections.shared.watch(request.connection)
            guard watch.retry?.id == request.id, !watch.running, options.contains(request.event),
                  MCPConnections.shared.local.contains(request.connection) else {
                await client.disconnect()
                retryFailed = true
                return
            }
            watch.stop()
            try request.begin(client: client)
            retryFailed = false
        } catch { retryFailed = true }
    }
}
