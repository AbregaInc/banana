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
            if composer.host == conversation, inline, !bottomBarShell, !wideShell {
                MailComposerView(session: session, model: composer, frame: .card)
                    .id(ObjectIdentifier(composer))
                    .onAppear { DispatchQueue.main.async(execute: reveal) }
            }
        } else if let draft {
            MailDraftMarker(session: session, conversation: conversation, draft: draft)
        }
    }
}

private struct MailDraftMarker: View {
    let session: MailSession
    let conversation: MailConversationID
    let draft: MailDraftID

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "square.and.pencil")
                .foregroundStyle(DS.Palette.danger)
            VStack(alignment: .leading, spacing: DS.Space.hair) {
                Text("Draft")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DS.Palette.danger)
                Text(conversation.thread.hasPrefix("local:")
                     ? "This message is kept until you send or discard it."
                     : "You began a reply here. It is kept until you send or discard it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: DS.Space.s)
            Button("Continue") { session.begin(.continuing(draft)) }
                .accessibilityIdentifier(MailID.continueDraft)
            Button("Discard") { session.discardKept(draft) }
                .accessibilityIdentifier(MailID.discard)
        }
        .padding(DS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.draftMarker)
    }
}

struct MailComposerSheet: View {
    let session: MailSession
    @ObservedObject var model: MailComposerModel

    var body: some View {
        ScrollView {
            MailComposerView(session: session, model: model, frame: .sheet)
                .padding(DS.Space.l)
        }
        .toastHost()
        #if os(macOS)
        .frame(width: DS.Mail.composerSheetWidth, height: DS.Mail.composerSheetHeight)
        #else
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MailComposerFooter(session: session, model: model, showsTools: false)
                .disabled(model.isResolving)
                .padding(.horizontal, DS.Space.l)
                .background(.bar)
        }
        .presentationDetents([.large])
        #endif
    }
}

#endif
