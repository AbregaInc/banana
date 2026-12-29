#if !BANANA_PUBLIC
import SwiftUI

struct MailReplySlot: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    let conversation: MailConversationID
    let draft: MailDraftID?
    let preview: MailDraft?
    let inline: Bool
    let reveal: () -> Void
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        if let composer = navigation.composer {
            MailReplySlotComposer(session: session, composer: composer, conversation: conversation,
                                  inline: inline, reveal: reveal)
        } else if let draft {
            MailDraftMarker(session: session, navigation: session.navigation, conversation: conversation, draft: draft,
                            loaded: preview?.id == draft ? preview : nil)
        }
    }
}

private struct MailReplySlotComposer: View {
    let session: MailSession
    @ObservedObject var composer: MailComposerModel
    let conversation: MailConversationID
    let inline: Bool
    let reveal: () -> Void
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        if composer.host == conversation, inline, !bottomBarShell, !wideShell {
            MailComposerView(session: session, model: composer, frame: .card)
                .id(ObjectIdentifier(composer))
                .onAppear { DispatchQueue.main.async(execute: reveal) }
        }
    }
}

private struct MailDraftMarker: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    let conversation: MailConversationID
    let draft: MailDraftID
    let loaded: MailDraft?

    private var isOvernightAI: Bool {
        guard let loaded, loaded.id == draft else { return false }
        return loaded.receivedOvernight ?? (loaded.editToken == "local" && draft.isOvernightAI)
    }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: isOvernightAI ? "sparkles" : "square.and.pencil")
                .foregroundStyle(isOvernightAI ? DS.Palette.accent : DS.Palette.danger)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                HStack(spacing: DS.Space.xs) {
                    Text(headerTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isOvernightAI ? DS.Palette.accent : DS.Palette.danger)
                    if isOvernightAI {
                        Label("AI draft", systemImage: "sparkles")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, DS.Space.xs)
                            .padding(.vertical, DS.Space.hair)
                            .background(DS.Palette.accent.opacity(DS.Tint.soft), in: Capsule())
                            .accessibilityLabel("AI prepared draft")
                            .accessibilityIdentifier(MailID.draftMarkerAIBadge)
                    }
                }
                if let recipientLine {
                    Text(recipientLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let preview {
                    Text(preview)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: DS.Space.s)
            Button("Continue") { resume() }
                .accessibilityIdentifier(MailID.continueDraft)
            Button("Discard") {
                if let loaded { session.discardKept(loaded) }
            }
                .disabled(loaded?.format != .banana)
                .accessibilityIdentifier(MailID.discard)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .contentShape(Rectangle())
        .onTapGesture { resume() }
        .accessibilityElement(children: .contain)
        .disabled(navigation.discardingDrafts.contains(draft))
        .accessibilityIdentifier(MailID.draftMarker)
    }

    private var headerTitle: String {
        switch loaded.flatMap(MailComposerModel.replyStyle(for:)) {
        case .forward: "Forward draft"
        case .replyAll: "Reply to all draft"
        case .reply: "Reply draft"
        case nil: "Draft"
        }
    }

    private var recipientLine: String? {
        guard let loaded else { return nil }
        return MailRecipientSummary.preview(to: loaded.to, cc: loaded.cc.count, bcc: loaded.bcc.count)
    }

    private var preview: String? {
        guard let loaded else { return nil }
        let line = MailPlainText.firstLine(MailPlainText.string(loaded.body))
        return MailPlainText.isBlank(line) ? nil : line
    }

    private func resume() {
        guard !session.discardPending(draft) else { return }
        let host: MailConversationID? = loaded.map { $0.isReply || $0.isForward ? $0.conversation : nil }
            ?? (conversation.thread.hasPrefix("local:") ? nil : conversation)
        let style = loaded.flatMap(MailComposerModel.replyStyle(for:))
        session.begin(.continuing(draft), host: host, replyStyle: style)
    }
}

struct MailComposerSheet: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel
    @ObservedObject private var files: MailComposerFiles
    @StateObject private var assistant = MailComposerAssistantCoordinator()

    init(session: MailSession, model: MailComposerModel) {
        self.session = session
        _model = ObservedObject(wrappedValue: model)
        _files = ObservedObject(wrappedValue: model.files)
    }

    var body: some View {
        NavigationStack {
            editor
                .navigationTitle(model.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    SheetClose(id: MailID.composerClose) {
                        if session.composer === model { session.requestCloseComposer() }
                    }
                }
        }
        .interactiveDismissDisabled(model.requiresExplicitClose)
        .toastHost(edge: .top)
        #if os(macOS)
        .frame(width: DS.Mail.composerSheetWidth, height: DS.Mail.composerSheetHeight)
        #else
        .presentationDetents([.large])
        #endif
    }

    @ViewBuilder private var editor: some View {
        #if os(macOS)
        ScrollView {
            MailComposerView(session: session, model: model, frame: .sheet, sharedAssistant: assistant)
                .padding(DS.Space.l)
        }
        #else
        ScrollViewReader { proxy in
            ScrollView {
                MailComposerView(session: session, model: model, frame: .sheet, sharedAssistant: assistant)
                    .padding(DS.Space.l)
                Color.clear.frame(height: 1).id("composer.bottom")
            }
            .onChange(of: model.timePicker != nil, initial: true) { _, open in
                guard open else { return }
                DispatchQueue.main.async {
                    proxy.scrollTo("composer.bottom", anchor: .bottom)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.timePicker == nil {
                MailComposerFooter(
                    session: session,
                    model: model,
                    onAsk: MailDraftAssistant.isAvailable && !assistant.asking ? { assistant.beginAsking() } : nil
                )
                    .disabled(model.isResolving)
                    .padding(.horizontal, DS.Space.l)
                    .padding(.vertical, DS.Space.xs)
                    .background(.bar)
            }
        }
        #endif
    }
}

#endif
