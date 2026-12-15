#if BANANA_AI
import SwiftUI

struct AgentInputField: View {
    enum Context: Equatable {
        case conversation, review

        var prompt: String { self == .conversation ? "Message Banana" : "Ask Banana" }
        var identifier: String { self == .conversation ? "assistant" : "agent" }
        var lineLimit: Int { self == .conversation ? 6 : 4 }
    }

    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var context: Context = .conversation
    let send: () -> Void
    var choose: ((AssistantOfflineChoice) -> Void)? = nil
    var talk: (() -> Void)? = nil
    var dictate: (() -> Void)? = nil
    @ObservedObject private var assistant = AssistantStore.shared

    #if os(macOS)
    private let buttonSize: CGFloat = 32
    private let iconSize: CGFloat = 24
    private let radius: CGFloat = 16
    #else
    private let buttonSize: CGFloat = 44
    private let iconSize: CGFloat = 32
    private let radius: CGFloat = 26
    #endif

    private var hasWords: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var canSend: Bool {
        assistant.available && !assistant.sending && !assistant.changingConversation && hasWords
    }

    private var route: AssistantRoute {
        #if os(iOS)
        guard choose != nil, assistant.available || !assistant.checkingAvailability else { return .send }
        return assistant.offlineRoute
        #else
        return .send
        #endif
    }

    private func submit() {
        guard let choose, route.offersChoice else { return send() }
        if let choice = route.returnKeyChoice, allows(choice) { choose(choice) }
    }

    private func allows(_ choice: AssistantOfflineChoice) -> Bool {
        guard hasWords, assistant.selected != nil, !assistant.busy, !assistant.sending, !assistant.changingConversation else { return false }
        return choice == .sendWhenMacIsBack || assistant.available
    }

    var body: some View {
        let offered = assistant.busy || !hasWords ? [] : route.choices
        VStack(alignment: .trailing, spacing: 0) {
            field(showsSend: offered.isEmpty)
            if let choose, let primary = offered.first {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DS.Space.s) {
                        choiceButton(primary.other, prominent: false, choose: choose)
                        choiceButton(primary, prominent: true, choose: choose)
                    }
                    VStack(alignment: .trailing, spacing: DS.Space.xs) {
                        choiceButton(primary, prominent: true, choose: choose)
                        choiceButton(primary.other, prominent: false, choose: choose)
                    }
                }
                .padding(.horizontal, DS.Space.xs)
                .padding(.bottom, DS.Space.xs)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("\(context.identifier).offline")
            }
        }
        .padding(.vertical, DS.Space.xs)
        .background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape.fill(.regularMaterial)
                .overlay { shape.strokeBorder(borderColor) }
                .allowsHitTesting(false)
        }
    }

    private func choiceButton(_ choice: AssistantOfflineChoice, prominent: Bool,
                              choose: @escaping (AssistantOfflineChoice) -> Void) -> some View {
        Button { choose(choice) } label: {
            Text(choice.title(deviceName: DeviceRole.current.name))
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .frame(minHeight: 36)
        }
            .buttonStyle(AppButtonStyle(kind: prominent ? .primary : .secondary, size: .small))
            .disabled(!allows(choice))
            .accessibilityIdentifier(choice.identifier)
    }

    private func field(showsSend: Bool) -> some View {
        HStack(alignment: .bottom, spacing: DS.Space.xs) {
            TextField(context.prompt, text: $text,
                      prompt: Text(context.prompt).foregroundColor(DS.Palette.quietText), axis: .vertical)
                .font(.body)
                .textFieldStyle(.plain)
                .labelsHidden()
                .lineLimit(1...context.lineLimit)
                .focused(focused)
                .submitLabel(.send)
                .onSubmit(submit)
                .onChange(of: text) { _, value in
                    guard value.hasSuffix("\n") else { return }
                    text = String(value.dropLast()).trimmingCharacters(in: .whitespaces)
                    submit()
                }
                .disabled(context == .review && assistant.busy)
                .padding(.vertical, DS.Space.s)
                .frame(minHeight: buttonSize)
                .accessibilityIdentifier("\(context.identifier).input")

            if let dictate, text.isEmpty, !assistant.busy, assistant.available {
                Button(action: dictate) {
                    Image(systemName: "mic.fill")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(DS.Palette.quietText)
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(assistant.sending || assistant.changingConversation)
                .accessibilityLabel("Dictate")
                .accessibilityIdentifier("voice.dictate")
            }
            if let talk, text.isEmpty, !assistant.busy, assistant.available {
                Button(action: talk) {
                    Image(systemName: "waveform")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(DS.Palette.accent)
                        .frame(width: buttonSize, height: buttonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(assistant.sending || assistant.changingConversation)
                .accessibilityLabel("Talk to Banana")
                .accessibilityIdentifier("assistant.voice")
            }
            if assistant.busy {
                Button { Task { await assistant.stop() } } label: {
                    actionIcon("stop.fill", enabled: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")
                .accessibilityIdentifier("\(context.identifier).stop")
            } else if showsSend {
                Button(action: send) {
                    actionIcon("arrow.up", enabled: canSend)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(context == .conversation ? "Send message" : "Ask Banana")
                .accessibilityIdentifier("\(context.identifier).send")
                .disabled(!canSend)
            }
        }
        .padding(.leading, DS.Space.l)
        .padding(.trailing, DS.Space.xs)
    }

    private var borderColor: Color {
        #if os(macOS)
        if focused.wrappedValue { return DS.Palette.accent.opacity(0.65) }
        #endif
        return DS.Palette.separator
    }

    private func actionIcon(_ symbol: String, enabled: Bool) -> some View {
        Image(systemName: symbol)
            .font(.callout.weight(.semibold))
            .foregroundStyle(enabled ? DS.Palette.onAccent : DS.Palette.quietText)
            .frame(width: iconSize, height: iconSize)
            .background(enabled ? DS.Palette.accent : DS.Palette.selection, in: .circle)
            .frame(width: buttonSize, height: buttonSize)
            .contentShape(Rectangle())
    }
}

struct AgentAskRow: View {
    let asked: () -> Void
    @ObservedObject private var assistant = AssistantStore.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        AgentInputField(text: $text, focused: $focused, context: .review, send: send)
            .task { assistant.activate() }
    }

    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        Task {
            guard await assistant.newConversation() else { return }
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

#endif
