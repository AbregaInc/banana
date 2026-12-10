#if !BANANA_PUBLIC
import SwiftUI

struct MailReplySlot: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    let conversation: MailConversationID
    let draft: MailDraftID?
    let inline: Bool
    let reveal: () -> Void
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        if let composer = navigation.composer {
            MailReplySlotComposer(session: session, composer: composer, conversation: conversation,
                                  inline: inline, reveal: reveal)
        } else if let draft {
            MailDraftMarker(session: session, conversation: conversation, draft: draft)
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
    let conversation: MailConversationID
    let draft: MailDraftID
    @State private var loaded: MailDraft?

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "square.and.pencil")
                .foregroundStyle(DS.Palette.danger)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text(headerTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.Palette.danger)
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
            Button("Discard") { session.discardKept(draft) }
                .accessibilityIdentifier(MailID.discard)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .contentShape(Rectangle())
        .onTapGesture { resume() }
        .task(id: draft) { loaded = await session.source.draft(draft) }
        .accessibilityElement(children: .contain)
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
        let people = loaded.to + loaded.cc + loaded.bcc
        guard !people.isEmpty else { return nil }
        return "To " + people.map(\.chipLabel).joined(separator: ", ")
    }

    private var preview: String? {
        guard let loaded else { return nil }
        let line = MailPlainText.firstLine(MailPlainText.string(loaded.body))
        return MailPlainText.isBlank(line) ? nil : line
    }

    private func resume() {
        let host: MailConversationID? = loaded.map { $0.isReply || $0.isForward ? $0.conversation : nil }
            ?? (conversation.thread.hasPrefix("local:") ? nil : conversation)
        let style = loaded.flatMap(MailComposerModel.replyStyle(for:))
        session.begin(.continuing(draft), host: host, replyStyle: style)
    }
}

struct MailComposerSheet: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel

    var body: some View {
        #if os(macOS)
        ScrollView {
            MailComposerView(session: session, model: model, frame: .sheet)
                .padding(DS.Space.l)
        }
        .toastHost(edge: .top)
        .frame(width: DS.Mail.composerSheetWidth, height: DS.Mail.composerSheetHeight)
        #else
        ScrollViewReader { proxy in
            ScrollView {
                MailComposerView(session: session, model: model, frame: .sheet)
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
                MailComposerFooter(session: session, model: model, showsTools: false)
                    .disabled(model.isResolving)
                    .padding(.horizontal, DS.Space.l)
                    .padding(.vertical, DS.Space.xs)
                    .background(.bar)
            }
        }
        .toastHost(edge: .top)
        .presentationDetents([.large])
        #endif
    }
}

#endif
