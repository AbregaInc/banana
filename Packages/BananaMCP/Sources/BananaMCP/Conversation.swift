import Foundation
import MCP
import Observation
import SwiftUI

@MainActor @Observable
final class ConnectedCall {
    enum State { case asking, running, finished, skipped, failed(String) }
    let id: String
    let source: MCPConnection
    let tool: MCP.Tool
    let arguments: [String: Value]
    let chat: String
    let model: String
    var state: State = .asking
    var output: ConnectionOutput?
    var approval: CheckedContinuation<Bool, Never>?
    var allowFurtherReads = false

    init(id: String, source: MCPConnection, tool: MCP.Tool, arguments: [String: Value], chat: String, model: String) {
        self.id = id
        self.source = source
        self.tool = tool
        self.arguments = arguments
        self.chat = chat
        self.model = model
    }

    func answer(_ granted: Bool) {
        let waiting = approval
        approval = nil
        state = granted ? .running : .skipped
        waiting?.resume(returning: granted)
    }

    func ask() async -> Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                approval = continuation
                if Task.isCancelled { answer(false) }
            }
        } onCancel: {
            Task { @MainActor in if self.approval != nil { self.answer(false) } }
        }
    }
}

@MainActor @Observable
public final class MCPActivity {
    public static let shared = MCPActivity()
    struct Turn {
        let id: String
        let chat: String
        let source: MCPConnection
        let model: String
        let automatic: Bool
        var calls = 0
        var writes: Set<String> = []
        var allowed: MCP.Tool?
        var budget: RunAllowance?
        var running: ConnectedCall?
    }
    private var previous: (id: String, chat: String, source: MCPConnection, model: String)?
    var turn: Turn?
    var calls: [String: ConnectedCall] = [:]
    var recent: [String] = []

    func reset() {
        cancel()
        calls.removeAll()
        recent.removeAll()
    }

    public func cancel(connection: UUID? = nil) {
        if connection == nil || previous?.source.id == connection { previous = nil }
        guard connection == nil || turn?.source.id == connection else { return }
        if let waiting = turn?.running, waiting.approval != nil { waiting.answer(false) }
        turn = nil
    }

    public func finish() {
        guard let current = turn else { return }
        if MCPConnections.shared.selection(current.chat) == current.source {
            MCPConnections.shared.select(nil, chat: current.chat)
        }
        cancel()
        if current.calls > 0 && current.running == nil {
            previous = (current.id, current.chat, current.source, current.model)
        }
    }

    public func begin(chat: String, model: String, request: String, prompt: String) throws -> String? {
        let last = previous
        cancel()
        guard let source = MCPConnections.shared.selection(chat) else { return nil }
        let eligible = source.tools.filter(\.isVisibleToModel)
        guard !eligible.isEmpty else { throw ConnectionFailure.changed }
        let words = Set(prompt.lowercased().split(whereSeparator: { !$0.isLetter }).filter { $0.count > 2 })
        let ranked = eligible.map { tool -> (MCP.Tool, Int) in
            let terms = (tool.name + " " + tool.displayTitle + " " + (tool.description ?? "")).lowercased()
            return (tool, words.intersection(terms.split(whereSeparator: { !$0.isLetter })).count)
        }.sorted { $0.1 > $1.1 }
        var definitions = [Value]()
        var bytes = 0
        for (tool, _) in ranked.prefix(16) {
            let scope = tool.readOnly ? "Read. " : "May change data. Use only for a change explicitly requested by the user. "
            let item: Value = ["name": .string(tool.name), "description": .string(scope + (tool.description ?? tool.displayTitle).prefix(320)),
                               "parameters": tool.inputSchema]
            let size = try JSONEncoder().encode(item).count
            if bytes + size > 7200 { continue }
            definitions.append(item)
            bytes += size
        }
        guard !definitions.isEmpty else { throw ConnectionFailure.changed }
        turn = Turn(id: request, chat: chat, source: source, model: model, automatic: MCPConnections.shared.runsAutomatically)
        var scope: [String: Value] = ["ticket": .string(request), "tools": .array(definitions), "source": .string(source.name)]
        if let last, last.source == source, last.chat == chat, last.model == model {
            scope["previous"] = .string(last.id)
        }
        return ExternalTools.display(.object(scope))
    }

    public func invoke(chat: String, ticket: String, id: String, name: String, arguments raw: String) async throws -> String {
        guard let current = turn, current.chat == chat, current.id == ticket, current.running == nil,
              let tool = current.source.tools.first(where: { $0.name == name && $0.isVisibleToModel }),
              MCPConnections.shared.selection(chat) == current.source, calls[id] == nil,
              raw.utf8.count <= 8192 else { throw ConnectionFailure.changed }
        guard current.calls < 4 else { throw ConnectionFailure.limit }
        let arguments = try ExternalTools.arguments(raw)
        let call = ConnectedCall(id: id, source: current.source, tool: tool, arguments: arguments, chat: chat, model: current.model)
        turn?.running = call
        turn?.calls += 1
        calls[id] = call
        recent.append(id)
        if recent.count > 32 { calls.removeValue(forKey: recent.removeFirst()) }
        defer { if turn?.id == ticket { turn?.running = nil } }
        let signature = ExternalTools.display(["name": .string(name), "arguments": .object(arguments)])
        let automatic = current.automatic && MCPConnections.shared.runsAutomatically && !current.writes.contains(signature)
        if automatic {
            call.state = .running
        } else if current.allowed == tool && tool.allowsAutomation, let budget = current.budget {
            _ = try await budget.approve(tool, arguments)
            call.state = .running
        } else {
            guard await call.ask() else {
                if turn?.id == ticket { finish() }
                return ExternalTools.display(["stopped": true, "reason": "Skipped"])
            }
        }
        do {
            try Task.checkCancellation()
            guard turn?.id == ticket, MCPConnections.shared.selection(chat) == current.source else { throw ConnectionFailure.changed }
            if call.allowFurtherReads && tool.allowsAutomation {
                let budget = RunAllowance(tool)
                _ = try await budget.approve(tool, arguments)
                guard turn?.id == ticket else { throw ConnectionFailure.changed }
                turn?.allowed = tool
                turn?.budget = budget
            }
            if !tool.allowsAutomation { turn?.writes.insert(signature) }
            let result = try await MCPConnections.shared.execute(current.source, tool, arguments)
            try Task.checkCancellation()
            guard turn?.id == ticket else { throw ConnectionFailure.changed }
            call.output = result
            call.state = .finished
            return ExternalTools.display(["result": .string(String(result.text.prefix(4000))), "truncated": .bool(result.text.count > 4000),
                                          "source": .string(current.source.name), "action": .string(tool.displayTitle)])
        } catch {
            let reason = (error as? ConnectionFailure ?? .failure).localizedDescription
            call.state = .failed(reason)
            if turn?.id == ticket { finish() }
            return ExternalTools.display(["stopped": true, "reason": .string(reason)])
        }
    }
}

public struct MCPSourceButton: View {
    let chat: String
    let open: () -> Void
    public init(chat: String, open: @escaping () -> Void) { self.chat = chat; self.open = open }

    public var body: some View {
        let store = MCPConnections.shared
        let selected = store.selection(chat)
        let mode = store.runsAutomatically ? "Auto" : "Ask"
        Button(action: open) {
            HStack(spacing: 5) {
                Image(systemName: selected?.owner?.symbol ?? "puzzlepiece.extension")
                if let selected {
                    Text(verbatim: selected.name + " · " + (selected.owner?.name ?? store.deviceName) + " · " + mode)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Image(systemName: "chevron.down").font(.caption2)
                } else {
                    Text("Tools")
                }
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, selected == nil ? 2 : 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(selected == nil ? 0 : 0.09), in: Capsule())
            .frame(minWidth: 40, minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary)
        .accessibilityLabel(selected.map { "Connection, \($0.name), \($0.owner?.name ?? store.deviceName)" } ?? "Choose a connection")
        .accessibilityValue(selected == nil ? "" : store.runsAutomatically ? "Runs automatically" : "Asks before running")
        .help("Choose tools for your next message")
    }
}

public struct MCPCallRow: View {
    let id: String
    let chat: String
    let summary: String
    let stop: () -> Void
    let manage: () -> Void
    @State private var expanded = false
    @State private var appFailed = false
    @State private var appReady = false
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(id: String, chat: String, summary: String, stop: @escaping () -> Void, manage: @escaping () -> Void) {
        self.id = id
        self.chat = chat
        self.summary = summary
        self.stop = stop
        self.manage = manage
    }

    public var body: some View {
        if let call = MCPActivity.shared.calls[id], call.chat == chat {
            VStack(alignment: .leading, spacing: 10) {
                switch call.state {
                case .asking: approval(call)
                case .running:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(verbatim: call.tool.displayTitle + " · " + location(call))
                        Spacer()
                        Button("Stop", action: stop)
                    }.font(.subheadline)
                case .finished: receipt(call)
                case .skipped: Label("Skipped · " + call.tool.displayTitle, systemImage: "minus.circle").font(.subheadline).foregroundStyle(.secondary)
                case .failed(let reason):
                    Label(reason, systemImage: "exclamationmark.circle")
                    if !call.tool.readOnly { Text("Check whether the action completed before trying again.").font(.footnote) }
                    Button("Check connection", action: manage)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Label(summary, systemImage: "puzzlepiece.extension").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func location(_ call: ConnectedCall) -> String { call.source.owner?.name ?? MCPConnections.shared.deviceName }

    @ViewBuilder private func details(_ call: ConnectedCall) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ToolPresentation.summary(ExternalTools.display(.object(call.arguments))), id: \.0) { key, value in
                LabeledContent { Text(verbatim: value).foregroundStyle(.primary).textSelection(.enabled) }
                    label: { Text(verbatim: ToolPresentation.title(key)).foregroundStyle(.secondary) }
            }
        }.font(.body)
        DisclosureGroup("Request details") {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Tool", value: call.tool.name)
                Text(verbatim: ExternalTools.display(.object(call.arguments))).font(.caption.monospaced()).textSelection(.enabled)
            }.padding(.top, 6)
        }.font(.subheadline).tint(.primary)
    }

    private var approvalSurface: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    private func approval(_ call: ConnectedCall) -> some View {
        @Bindable var binding = call
        let write = !call.tool.readOnly
        let confirm = write ? call.tool.displayTitle : call.allowFurtherReads ? "Allow reads" : "Allow once"
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Label(call.source.name, systemImage: call.source.owner?.symbol ?? "puzzlepiece.extension")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: call.tool.displayTitle + "?").font(.title3.bold())
                Text(verbatim: location(call) + " → " + call.source.domain)
                    .font(.subheadline).textSelection(.enabled)
                Text(verbatim: "Model " + call.model.prefix(1).lowercased() + call.model.dropFirst())
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Divider()
            details(call)
            if call.tool.allowsAutomation {
                Toggle(isOn: $binding.allowFurtherReads) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Allow up to 4 reads").font(.subheadline.weight(.medium))
                        Text("Only this tool, for this request").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } else {
                Label("May change data", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            }
            let layout = typeSize.isAccessibilitySize || confirm.count > 22 ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
            layout {
                Button("Skip") { call.answer(false) }.buttonStyle(.bordered)
                Button { call.answer(true) } label: {
                    Text(verbatim: confirm).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }
        .padding(17)
        .frame(maxWidth: 460, alignment: .leading)
        .background(approvalSurface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary, lineWidth: 0.5))
    }

    @ViewBuilder private func receipt(_ call: ConnectedCall) -> some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: call.source.name).font(.subheadline.bold())
                Text(verbatim: call.source.domain + " · Model " + call.model.prefix(1).lowercased() + call.model.dropFirst()).font(.caption).foregroundStyle(.secondary)
                details(call)
                if let output = call.output, !output.text.isEmpty {
                    Text(verbatim: output.text).font(.subheadline).textSelection(.enabled)
                }
            }.padding(.top, 6)
        } label: {
            Label(call.tool.displayTitle + " · " + location(call), systemImage: "checkmark.circle")
                .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
        }
        if let app = call.output?.app, !appFailed {
            EmbeddedApp(panel: app, ready: { appReady = true }, failed: { appFailed = true })
                .frame(maxWidth: 480).frame(height: 215)
                .opacity(appReady ? 1 : 0)
                .overlay { if !appReady { ProgressView("Opening app…") } }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .id(app.id)
        }
        if appFailed || call.output?.appFailed == true {
            Text("Couldn’t open the app. View the result above.").font(.footnote).foregroundStyle(.secondary)
        }
        if call.tool.readOnly && call.source.owner == nil && call.source.hasEvents {
            WatchForChanges(connection: call.source, chat: chat, tool: call.tool, arguments: call.arguments)
        }
    }
}
