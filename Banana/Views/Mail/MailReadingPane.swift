#if !BANANA_PUBLIC
import SwiftUI

struct MailReadingPane: View {
    let session: MailSession
    @ObservedObject var pane: MailPaneModel
    @ObservedObject var navigation: MailNavigation
    let arrangement: MailArrangement
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif

    var body: some View {
        VStack(spacing: 0) {
            if !bottomBarShell {
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                let hasWhatsApp = featureAccess.whatsAppAvailable && pane.whatsAppID != nil
                #else
                let hasWhatsApp = false
                #endif
                MailPaneHeader(session: session, arrangement: arrangement,
                               hasConversation: pane.reader != nil || hasWhatsApp)
                if !wideShell { MailDivider(axis: .horizontal) }
            }
            if let composer = navigation.composer {
                MailReadingPaneWithComposer(session: session, pane: pane, navigation: navigation, composer: composer)
            } else {
                MailReadingPaneReaderContent(session: session, pane: pane, navigation: navigation)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.pane)
    }
}

private struct MailReadingPaneWithComposer: View {
    let session: MailSession
    @ObservedObject var pane: MailPaneModel
    @ObservedObject var navigation: MailNavigation
    @ObservedObject var composer: MailComposerModel
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        if composer.host == nil, !bottomBarShell, !wideShell {
            ScrollView {
                MailComposerView(session: session, model: composer, frame: .card)
                    .id(ObjectIdentifier(composer))
                    .frame(maxWidth: DS.Mail.readingMeasure, alignment: .leading)
                    .padding(DS.Space.l)
                    .frame(maxWidth: .infinity)
            }
        } else if isBoxShown, navigation.dock?.mode == .full {
            box
        } else {
            MailReadingPaneReaderContent(session: session, pane: pane, navigation: navigation)
            if isBoxShown { box }
        }
    }

    private var isBoxShown: Bool {
        guard wideShell, navigation.reader == nil else { return false }
        return composer.host == nil || composer.host == pane.reader?.id
    }

    @ViewBuilder private var box: some View {
        Group {
            if navigation.dock?.isFolded == true {
                MailComposerFoldedField(session: session, model: composer)
            } else {
                MailComposerBox(session: session, model: composer, navigation: navigation)
                    .frame(maxWidth: DS.Mail.readingMeasure + 2 * DS.Space.l)
            }
        }
        .id(ObjectIdentifier(composer))
        .padding(.horizontal, DS.Space.m)
        .padding(.bottom, DS.Space.m)
    }
}

private struct MailReadingPaneReaderContent: View {
    let session: MailSession
    @ObservedObject var pane: MailPaneModel
    @ObservedObject var navigation: MailNavigation
    @Environment(\.bottomBarShell) private var bottomBarShell
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable, let whatsAppID = pane.whatsAppID {
            MailWhatsAppPaneReader(session: session, id: whatsAppID)
                .id(whatsAppID)
        } else if let reader = pane.reader {
            MailConversationContent(session: session, reader: reader, inlineComposer: navigation.open == nil,
                                    titleMenu: bottomBarShell)
                .id(reader.id)
        } else {
            MailPaneEmpty()
        }
        #else
        if let reader = pane.reader {
            MailConversationContent(session: session, reader: reader, inlineComposer: navigation.open == nil,
                                    titleMenu: bottomBarShell)
                .id(reader.id)
        } else {
            MailPaneEmpty()
        }
        #endif
    }
}

private struct MailPaneHeader: View {
    let session: MailSession
    let arrangement: MailArrangement
    let hasConversation: Bool
    @Environment(\.showsWorkspaceChat) private var showsWorkspaceChat

    var body: some View {
        HStack(spacing: DS.Space.hair) {
            Spacer(minLength: 0)
            MailReplyMenu(session: session)
                .disabled(!hasConversation || session.pane.whatsAppID != nil)
            button("archivebox", "Archive (E)", MailID.done) { session.act(.done) }
                .disabled(!session.canPerform(.done))
            button("star", "Star (S)", MailID.star) { session.act(.toggleStar) }
                .disabled(!session.canPerform(.toggleStar))
            button("envelope.badge", "Mark unread (U)", MailID.unread) { session.act(.toggleRead) }
                .disabled(!session.canPerform(.toggleRead))
            button("arrow.up.left.and.arrow.down.right", "Open full width (Return)", MailID.expand) {
                if let id = session.model.cursor { session.open(id) }
            }
            if arrangement.canShowDetails && !showsWorkspaceChat {
                MailDivider(axis: .vertical).frame(height: DS.Space.l)
                Button { session.toggleDetails() } label: {
                    Image(systemName: arrangement.showsDetails ? "sidebar.trailing" : "info.circle")
                        .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(arrangement.showsDetails ? "Hide details" : "Show details")
                .accessibilityIdentifier(MailID.toggleDetails)
                .help(arrangement.showsDetails ? "Hide the details column (])" : "Show the details column (])")
            }
        }
        .padding(.horizontal, DS.Space.xs)
        .frame(height: DS.Mail.header)
    }

    private func button(_ symbol: String, _ label: String, _ identifier: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!hasConversation)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .help(label)
    }
}

struct MailPaneMoreMenu: View {
    let session: MailSession
    @ObservedObject private var navigation: MailNavigation

    init(session: MailSession) {
        self.session = session
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        Menu {
            Section {
                Button { session.reply(.reply) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                Button { session.reply(.replyAll) } label: { Label("Reply to all", systemImage: "arrowshape.turn.up.left.2") }
                Button { session.reply(.forward) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
            }
            .disabled(!session.allowsComposing)
            Section { MailSpamItems(session: session) }
            Section {
                Button { session.act(.done) } label: { Label("Archive", systemImage: "archivebox") }
                    .disabled(!session.canPerform(.done))
                    .accessibilityIdentifier(MailID.done)
                Button { session.act(.toggleStar) } label: { Label("Star", systemImage: "star") }
                    .disabled(!session.canPerform(.toggleStar))
                    .accessibilityIdentifier(MailID.star)
                Button { session.act(.toggleRead) } label: { Label("Mark unread", systemImage: "envelope.badge") }
                    .disabled(!session.canPerform(.toggleRead))
                    .accessibilityIdentifier(MailID.unread)
                MailSnoozeMenu(session: session)
            }
            Section {
                Button {
                    if let id = session.model.cursor { session.open(id) }
                } label: { Label("Open full width", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .accessibilityIdentifier(MailID.expand)
                Button { session.askForDetails(toggles: true) } label: {
                    Label("Details", systemImage: "info.circle")
                }
                .accessibilityIdentifier("mail.more.details")
                MailDiscardDraftItem(session: session)
            }
            ReportProblemMenuItem()
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
        .accessibilityIdentifier("mail.pane.more")
    }
}

struct MailSpamItems: View {
    let session: MailSession
    private var inSpam: Bool { session.scope.place == .mailbox(.spam) }
    private var inTrash: Bool { session.scope.place == .mailbox(.trash) }
    var body: some View {
        Button {
            session.act(inSpam ? .notSpam : .spam)
        } label: {
            Label(inSpam ? "Not spam" : "Mark as spam", systemImage: inSpam ? "tray" : "exclamationmark.shield")
        }
        .disabled(!session.canPerform(inSpam ? .notSpam : .spam))
        .accessibilityIdentifier(inSpam ? "mail.action.notSpam" : "mail.action.spam")
        Button {
            session.act(inTrash ? .restore : .trash)
        } label: {
            Label(inTrash ? "Restore" : "Move to Trash", systemImage: inTrash ? "arrow.uturn.backward" : "trash")
        }
        .disabled(!session.canPerform(inTrash ? .restore : .trash))
        .accessibilityIdentifier(inTrash ? "mail.action.restore" : "mail.action.trash")
        MailCurrentSenderBlockItem(session: session)
    }
}

struct MailCurrentSenderBlockItem: View {
    let session: MailSession
    @ObservedObject private var navigation: MailNavigation
    @ObservedObject private var pane: MailPaneModel
    init(session: MailSession) {
        self.session = session
        _navigation = ObservedObject(wrappedValue: session.navigation)
        _pane = ObservedObject(wrappedValue: session.pane)
    }
    var body: some View {
        if session.source.supportsSenderBlocking, let reader = navigation.reader ?? pane.reader {
            MailReaderBlockActions(session: session, reader: reader)
        }
    }
}

private struct MailReaderBlockActions: View {
    let session: MailSession
    @ObservedObject var reader: MailReaderModel

    var body: some View {
        if let message = reader.messages.first(where: { !$0.senderIsMe }) {
            ForEach(MailSenderPolicyTarget.orderedBlockTargets(for: message.senderAddress), id: \.self) { target in
                MailBlockSenderItem(session: session, message: message, sender: target)
            }
        }
    }
}

struct MailBlockSenderItem: View {
    let session: MailSession
    let ask: MailSenderBlockAsk
    @ObservedObject private var status: MailSenderPolicyStatus

    init(session: MailSession, message: MailMessageDisplay, sender: String) {
        self.session = session
        ask = MailSenderBlockAsk(message: message, sender: sender)
        _status = ObservedObject(wrappedValue: session.source.senderPolicyStatus(account: message.id.account, sender: sender))
    }
    private var want: Bool { status.failed ? status.desiredBlocked : !(status.pending ? status.desiredBlocked : status.blocked) }
    private var title: String {
        let target = ask.isDomain ? ask.label : "sender"
        if status.pending { return status.desiredBlocked ? "Cancel blocking \(target)" : "Cancel unblocking \(target)" }
        if status.failed { return status.desiredBlocked ? "Retry blocking \(target)" : "Retry unblocking \(target)" }
        return status.blocked ? "Unblock \(target)" : "Block \(target)"
    }
    var body: some View {
        Button {
            if want && !status.pending {
                session.askToBlockSender(ask.message, sender: ask.sender)
            } else {
                session.changeSenderBlock(want, message: ask.message, sender: ask.sender)
            }
        } label: { Label(title, systemImage: status.blocked ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.xmark") }
        .disabled(status.loading || !session.canPerform(.spam))
        .accessibilityIdentifier(ask.isDomain
            ? (want ? "mail.domain.block" : "mail.domain.unblock")
            : (want ? "mail.sender.block" : "mail.sender.unblock"))
    }
}

struct MailSenderBlockHost: ViewModifier {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    func body(content: Content) -> some View {
        content.confirmationDialog(navigation.senderBlockAsk?.isDomain == true ? "Block domain?" : "Block sender?", isPresented: Binding(
            get: { navigation.senderBlockAsk != nil },
            set: { if !$0 { session.closeSenderBlockConfirmation() } }),
            titleVisibility: .visible, presenting: navigation.senderBlockAsk) { ask in
                Button(ask.isDomain ? "Block domain" : "Block sender", role: .destructive) {
                    session.changeSenderBlock(true, message: ask.message, sender: ask.sender)
                }
                Button("Cancel", role: .cancel) {}
            } message: { ask in
                Text(ask.isDomain
                    ? "Future messages from addresses at \(ask.label) will go to Spam. This message will also move to Spam."
                    : "Future messages from \(ask.label) will go to Spam. This message will also move to Spam.")
            }
            .alert("Couldn’t save sender settings", isPresented: Binding(
                get: { navigation.senderBlockFailed },
                set: { if !$0 { session.closeSenderBlockFailure() } })) {
                    Button("OK", role: .cancel) {}
                }
    }
}

private struct MailPaneEmpty: View {
    var body: some View {
        VStack(spacing: DS.Space.xs) {
            Image(systemName: "envelope.open")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text("No conversation selected")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
private struct MailWhatsAppPaneReader: View {
    let session: MailSession
    let id: MailConversationID

    #if os(iOS)
    @ObservedObject private var account = MobileWhatsApp.shared
    @State private var anchor: String?
    #elseif os(macOS)
    @ObservedObject private var account = MacWhatsAppAccount.shared
    #endif

    private var chat: WhatsAppChat {
        let jid = id.whatsAppChatJID ?? id.thread
        #if os(iOS)
        if let found = account.chats.first(where: { $0.id == jid }) { return found }
        #elseif os(macOS)
        if let found = account.chats.first(where: { $0.id == jid })
            ?? account.unreadChats.first(where: { $0.id == jid })
            ?? account.draftChats[jid] {
            return found
        }
        #endif
        let row = session.model.rows.first(where: { $0.id == id })
        return WhatsAppChat(
            jid: jid,
            name: row?.subject ?? jid,
            kind: jid.hasSuffix("@g.us") ? "group" : "dm",
            last_message_ts: row?.date ?? Date(),
            archived: false,
            unread: row?.isUnread ?? false
        )
    }

    var body: some View {
        #if os(iOS)
        MobileWhatsAppReader(chat: chat, anchor: $anchor, onMarkRead: { session.noteConversationRead(id) })
            .id(chat.id)
        #elseif os(macOS)
        WhatsAppConversationView(account: account, accountID: id.whatsAppOwner ?? account.accountID ?? "", chat: chat, onMarkRead: { session.noteConversationRead(id) })
            .id(chat.id)
            .onAppear { account.selected = chat }
            .onChange(of: id) { _, _ in account.selected = chat }
            .onDisappear { if account.selected?.id == chat.id { account.selected = nil } }
        #endif
    }
}
#endif

#endif
