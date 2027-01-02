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
                let whatsAppAvailable = featureAccess.whatsAppAvailable
                #else
                let whatsAppAvailable = false
                #endif
                MailPaneHeader(session: session, commands: session.commands,
                               arrangement: arrangement, whatsAppAvailable: whatsAppAvailable)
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
            MailWhatsAppPaneReader(session: session, id: whatsAppID, marksRead: pane.readsWhatsApp)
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
    @ObservedObject var commands: MailCommandState
    let arrangement: MailArrangement
    let whatsAppAvailable: Bool
    @Environment(\.showsWorkspaceChat) private var showsWorkspaceChat

    private var hasConversation: Bool {
        let state = commands.snapshot
        return state.paneHasReader || (whatsAppAvailable && state.paneWhatsAppID != nil)
    }

    var body: some View {
        let state = commands.snapshot
        let hasWhatsApp = whatsAppAvailable && state.paneWhatsAppID != nil
        HStack(spacing: DS.Space.hair) {
            Spacer(minLength: 0)
            if hasWhatsApp, let id = state.paneWhatsAppID {
                button("arrowshape.turn.up.left", "Reply (R)", "mail.whatsapp.reply") { session.reply(.reply) }
                let archive = MailArchiveCommand(archived: state.paneArchiveArchived)
                button(archive.icon, archive.archived ? "Unarchive (⇧E)" : "Archive (E)", MailID.done) {
                    session.act(archive.action, on: id)
                }
                .disabled(!state.canPaneArchive)
            } else {
                MailReplyMenu(session: session)
                    .disabled(!hasConversation)
                button("archivebox", "Archive (E)", MailID.done) { session.act(.done) }
                    .disabled(!state.canArchive)
                button(state.star.icon, "\(state.star.title) (S)", MailID.star) { session.act(.toggleStar) }
                    .disabled(!state.canToggleStar)
            }
            button("envelope.badge", "Mark unread (U)", MailID.unread) { session.act(.toggleRead) }
                .disabled(!state.canToggleRead)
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

struct MailPaneTitleActions: View {
    let session: MailSession
    @ObservedObject private var commands: MailCommandState

    init(session: MailSession) {
        self.session = session
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    var body: some View {
        let state = commands.snapshot
        button("archivebox", "Archive", MailID.done) { session.act(.done) }
            .disabled(!state.canArchive)
    }

    private func button(_ symbol: String, _ label: String, _ identifier: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(.primary)
                .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .tint(.primary)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

struct MailPaneMoreMenu: View {
    let session: MailSession
    @ObservedObject private var commands: MailCommandState

    init(session: MailSession) {
        self.session = session
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    var body: some View {
        let state = commands.snapshot
        PageMenu {
            MailMessageMenuItems(session: session)
            Section {
                Button { session.act(.done) } label: { Label("Archive", systemImage: "archivebox") }
                    .disabled(!state.canArchive)
                    .accessibilityIdentifier(MailID.done)
                Button { session.act(.toggleStar) } label: { Label(state.star.title, systemImage: state.star.icon) }
                    .disabled(!state.canToggleStar)
                    .accessibilityIdentifier(MailID.star)
                Button { session.act(.toggleRead) } label: { Label("Mark unread", systemImage: "envelope.badge") }
                    .disabled(!state.canToggleRead)
                    .accessibilityIdentifier(MailID.unread)
                MailSnoozeMenu(session: session)
                MailTrashItem(session: session)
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
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                .contentShape(Rectangle())
        }
        .tint(.primary)
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
        .accessibilityIdentifier("mail.pane.more")
    }
}

struct MailMessageMenuItems: View {
    let session: MailSession
    @ObservedObject private var commands: MailCommandState

    init(session: MailSession) {
        self.session = session
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    var body: some View {
        let state = commands.snapshot
        let spam = MailSpamCommand(inSpam: state.scope.place == .mailbox(.spam))
        Section {
            ForEach(MailMessageAction.menu, id: \.self) { action in
                switch action {
                case .reply:
                    Group {
                        Button { session.reply(.reply) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                        Button { session.reply(.replyAll) } label: { Label("Reply to all", systemImage: "arrowshape.turn.up.left.2") }
                        Button { session.reply(.forward) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                    }
                    .disabled(!session.allowsComposing)
                case .showOriginal:
                    MailShowOriginalItem(session: session)
                case .blockSender:
                    MailCurrentSenderBlockItem(session: session)
                case .reportSpam:
                    Button { session.act(spam.action) } label: { Label(spam.title, systemImage: spam.icon) }
                        .disabled(!state.canSpam)
                        .accessibilityIdentifier(spam.menuIdentifier)
                }
            }
        }
    }
}

struct MailTrashItem: View {
    let session: MailSession
    @ObservedObject private var commands: MailCommandState

    init(session: MailSession) {
        self.session = session
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    var body: some View {
        let state = commands.snapshot
        let inTrash = state.scope.place == .mailbox(.trash)
        Button {
            session.act(inTrash ? .restore : .trash)
        } label: {
            Label(inTrash ? "Restore" : "Move to Trash", systemImage: inTrash ? "arrow.uturn.backward" : "trash")
        }
        .disabled(!state.canTrash)
        .accessibilityIdentifier(inTrash ? "mail.action.restore" : "mail.action.trash")
    }
}

struct MailShowOriginalItem: View {
    let session: MailSession
    @ObservedObject private var navigation: MailNavigation
    @ObservedObject private var pane: MailPaneModel

    init(session: MailSession) {
        self.session = session
        _navigation = ObservedObject(wrappedValue: session.navigation)
        _pane = ObservedObject(wrappedValue: session.pane)
    }

    var body: some View {
        if let reader = navigation.reader ?? pane.reader {
            MailReaderOriginalToggle(reader: reader)
        } else {
            Toggle(isOn: .constant(false)) { Label("Show original", systemImage: "doc.richtext") }
                .disabled(true)
                .accessibilityIdentifier("mail.action.original")
        }
    }
}

private struct MailReaderOriginalToggle: View {
    @ObservedObject var reader: MailReaderModel

    var body: some View {
        let target = reader.originalMessageID
        Toggle(isOn: Binding(
            get: { target.map { reader.bodyLayout($0) == .original } ?? false },
            set: { _ in if let target { reader.toggleBodyLayout(target) } })) {
            Label("Show original", systemImage: "doc.richtext")
        }
        .disabled(target == nil)
        .accessibilityIdentifier("mail.action.original")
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
        if let message = reader.senderToBlock {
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
    var body: some View {
        let command = ask.command(status)
        Button { session.block(command, for: ask) } label: { Label(command.title, systemImage: command.icon) }
            .disabled(status.loading || !session.canPerform(.spam))
            .accessibilityIdentifier(command.menuIdentifier)
    }
}

extension MailSenderBlockAsk {
    @MainActor func command(_ status: MailSenderPolicyStatus) -> MailSenderBlockCommand {
        MailSenderBlockCommand(isDomain: isDomain, label: label, blocked: status.blocked, pending: status.pending,
                               desiredBlocked: status.desiredBlocked, failed: status.failed)
    }
}

extension MailSession {
    func block(_ command: MailSenderBlockCommand, for ask: MailSenderBlockAsk) {
        switch command.step {
        case .confirm: askToBlockSender(ask.message, sender: ask.sender)
        case .change(let blocked): changeSenderBlock(blocked, message: ask.message, sender: ask.sender)
        }
    }
}

struct MailQuickSpamButton: View {
    let session: MailSession
    @ObservedObject private var commands: MailCommandState
    @State private var hovering = false

    init(session: MailSession) {
        self.session = session
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    var body: some View {
        let state = commands.snapshot
        let spam = MailSpamCommand(inSpam: state.scope.place == .mailbox(.spam))
        Button { session.act(spam.action) } label: { MailMessageHeaderActionLabel(symbol: spam.icon, hovering: hovering) }
            .buttonStyle(.borderless)
            .onHover { hovering = $0 }
            .disabled(!state.canSpam)
            .accessibilityLabel(spam.title)
            .accessibilityIdentifier(spam.quickIdentifier)
            .help(spam.help)
    }
}

struct MailQuickBlockButton: View {
    let session: MailSession
    let ask: MailSenderBlockAsk
    @ObservedObject private var status: MailSenderPolicyStatus
    @State private var hovering = false

    init(session: MailSession, message: MailMessageDisplay) {
        self.session = session
        ask = MailSenderBlockAsk(message: message, sender: message.senderAddress)
        _status = ObservedObject(wrappedValue: session.source.senderPolicyStatus(account: message.id.account,
                                                                                 sender: message.senderAddress))
    }

    var body: some View {
        let command = ask.command(status)
        Button { session.block(command, for: ask) } label: { MailMessageHeaderActionLabel(symbol: command.icon, hovering: hovering) }
            .buttonStyle(.borderless)
            .onHover { hovering = $0 }
            .disabled(status.loading || !session.canPerform(.spam))
            .accessibilityLabel(command.title)
            .accessibilityIdentifier(command.quickIdentifier)
            .help(command.title)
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
    let marksRead: Bool

    #if os(iOS)
    @ObservedObject private var account = MobileWhatsApp.shared
    @State private var anchor: String?
    @State private var showingChatInfo = WhatsAppInspectorPreview.opensOnLaunch
    #elseif os(macOS)
    @ObservedObject private var account = MacWhatsAppAccount.shared
    #endif

    private var chat: WhatsAppChat { session.whatsAppChat(for: id) }

    var body: some View {
        #if os(iOS)
        VStack(spacing: 0) {
            HStack {
                Button { showingChatInfo = true } label: {
                    MobileWhatsAppChatTitle(chat: chat, title: account.names.title(chat), online: account.status.Online)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Show chat info")
                .accessibilityIdentifier("mail.whatsApp.chatInfo")
                Spacer()
                PageMenu {
                    Button(chat.unread ? "Mark read" : "Mark unread") { session.act(.toggleRead, on: id) }
                        .disabled(!session.canPerform(.toggleRead, on: id))
                    let archive: MailAction = chat.archived ? .notDone : .done
                    Button(chat.archived ? "Unarchive" : "Archive") { session.act(archive, on: id) }
                        .disabled(!session.canPerform(archive, on: id))
                    Button("Snooze") { session.askToSnooze(id) }
                } label: {
                    Image(systemName: "ellipsis").modifier(MobileWhatsAppGlassButton())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("More")
            }
            .padding(.horizontal, DS.Space.m)
            .frame(minHeight: DS.Mail.header)
            MailDivider(axis: .horizontal)
            MobileWhatsAppReader(owner: id.whatsAppOwner ?? "", chat: chat, anchor: $anchor, replyRequests: session.whatsAppReplyRequests(for: id, inPane: true), marksRead: marksRead, onReading: { session.noteConversationBeingRead(id) }, onMarkRead: { session.noteConversationRead(id) },
                                 inspectorPresentation: $showingChatInfo, inspector: { messages in
                                     AnyView(MailWhatsAppInspectorSheet(session: session, id: id, messages: messages))
                                 })
        }
            .id(id)
            .onAppear { publishActiveWhatsApp() }
            .onChange(of: id) { _, _ in publishActiveWhatsApp() }
            .onDisappear {
                if PageChrome.shared.activeWhatsApp?.jid == chat.jid {
                    PageChrome.shared.activeWhatsApp = nil
                }
            }
        #elseif os(macOS)
        WhatsAppConversationView(account: account, accountID: id.whatsAppOwner ?? account.accountID ?? "", chat: chat, replyRequests: session.whatsAppReplyRequests(for: id, inPane: true), marksRead: marksRead, onReading: { session.noteConversationBeingRead(id) }, onMarkRead: { session.noteConversationRead(id) }, inspectorActions: { session.whatsAppInspectorActions(for: id) }, timerRequests: session.pane.whatsAppTimerRequests.eraseToAnyPublisher())
            .id(id)
            .onAppear {
                account.selected = chat
                publishActiveWhatsApp()
            }
            .onChange(of: id) { _, _ in
                account.selected = chat
                publishActiveWhatsApp()
            }
            .onDisappear {
                if account.selected?.id == chat.id { account.selected = nil }
                if PageChrome.shared.activeWhatsApp?.jid == chat.jid {
                    PageChrome.shared.activeWhatsApp = nil
                }
            }
        #endif
    }

    private func publishActiveWhatsApp() {
        #if os(macOS)
        let title = account.names.title(chat)
        #else
        let title = account.names.title(chat)
        #endif
        PageChrome.shared.activeWhatsApp = PageChrome.ActiveWhatsAppContext(
            jid: chat.jid,
            title: title.isEmpty ? chat.title : title,
            isGroup: chat.kind == "group"
        )
    }
}
#endif

#endif
