#if BANANA_AI
import SwiftUI

struct AgentInputField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let send: () -> Void
    @ObservedObject private var assistant = AssistantStore.shared

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Ask Banana", text: $text,
                      prompt: Text("Ask: protein this month, find yogurt…"), axis: .vertical)
                .labelsHidden()
                .lineLimit(1...4)
                .focused(focused)
                .submitLabel(.send)
                .onSubmit(send)
                .onChange(of: text) { _, value in
                    guard value.hasSuffix("\n") else { return }
                    text = String(value.dropLast()).trimmingCharacters(in: .whitespaces)
                    send()
                }
                .disabled(assistant.busy)
                .accessibilityIdentifier("agent.input")
            if assistant.busy {
                Button { Task { await assistant.stop() } } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")
                .accessibilityIdentifier("agent.stop")
            } else {
                Button(action: send) { AgentSendGlyph() }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ask")
                    .accessibilityIdentifier("agent.send")
                    .disabled(!assistant.available || assistant.sending
                              || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

struct AgentAskRow: View {
    let asked: () -> Void
    @ObservedObject private var assistant = AssistantStore.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        AgentInputField(text: $text, focused: $focused, send: send)
            .task { assistant.activate() }
    }

    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        Task {
            await assistant.newConversation()
            if await assistant.send(words) {
                text = ""
                focused = false
                asked()
            }
        }
    }
}

struct AgentRecentQuestions: View {
    let open: () -> Void
    @ObservedObject private var assistant = AssistantStore.shared

    var body: some View {
        ForEach(assistant.conversations.filter { !$0.title.isEmpty && $0.title != "New conversation" }.prefix(3)) { conversation in
            Button {
                Task { await assistant.select(conversation.id); open() }
            } label: {
                HStack(spacing: DS.Space.m) {
                    IconTile(systemImage: "clock.arrow.circlepath", tint: DS.Palette.accent)
                    Text(conversation.title).lineLimit(1)
                }
            }
            .tint(.primary)
            .accessibilityIdentifier("agent.recent.\(conversation.id)")
        }
    }
}

struct AgentSendGlyph: View {
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Image(systemName: "sparkles")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(enabled ? DS.Palette.accent : Color.secondary.opacity(0.4)))
            .accessibilityHidden(true)
    }
}

#endif
