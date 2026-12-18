#if !BANANA_PUBLIC
import SwiftUI

struct MailPlaceTitleMenu: View {
    let session: MailSession
    let font: Font?
    @ObservedObject var navigation: MailNavigation
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var controller = MessagesInboxController.shared
    #if os(iOS)
    @ObservedObject private var messaging = MobileWhatsApp.shared
    private var linked: Bool { messaging.isLinked }
    #else
    @ObservedObject private var messaging = MacWhatsAppAccount.shared
    private var linked: Bool { messaging.accountID != nil }
    #endif

    private var accountTitle: String {
        controller.accountScope.title(email: controller.emailAccount.map { id in
            let name = accounts.first { $0.id == id }?.shortName ?? ""
            return name.isEmpty ? id : name
        })
    }
    #endif

    private var subtitle: String? {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable && controller.accountScope != .all { return accountTitle }
        #endif
        return nil
    }

    private var title: String {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable, let folder = MessagesFolder(navigation.scope, lane: controller.lane) {
            return folder.title(for: controller.accountScope)
        }
        #endif
        return MailPlacesModel.title(of: navigation.scope)
    }

    init(session: MailSession, font: Font? = nil) {
        self.session = session
        self.font = font
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        Group {
            if let font {
                Menu { items } label: {
                    HStack(spacing: DS.Space.xs) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(title).font(font).lineLimit(1)
                            if let subtitle {
                                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MailID.placeMenu)
            } else {
                PageTitleMenu(title: title, subtitle: subtitle, identifier: MailID.placeMenu, fitLabel: isSearch) { items }
            }
        }
        .onAppear {
            if observation == nil, observesAccounts {
                observation = session.source.observeAccounts { if $0 != accounts { accounts = $0 } }
            }
        }
        .onDisappear { observation?.cancel(); observation = nil }
    }

    private var isSearch: Bool {
        if case .search = navigation.scope.place { return true }
        return false
    }

    private var observesAccounts: Bool {
        if session.source.liveMailSource != nil { return true }
        #if DEBUG
        let mail = (session.source as? MessagesCompositeSource)?.email ?? session.source
        return (mail as? MailFixtureSource)?.syncFixture != nil
        #else
        return false
        #endif
    }

    @ViewBuilder private var items: some View {
        if case .search(let expression) = navigation.scope.place {
            MailEditSearchButton(expression: expression)
        }
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable {
            Menu {
                MessagesAccountMenuItems(session: session, scope: navigation.scope,
                                         accounts: accounts.filter { $0.state != .notConnected }, linked: linked)
                #if os(iOS)
                if !linked { Button("Link WhatsApp") { messaging.setup = true } }
                #endif
            } label: {
                Label(accountTitle, systemImage: controller.selection.symbol)
            }
            .accessibilityIdentifier("shell.mail.account")
            Divider()
            ForEach(controller.selection.folders, id: \.self) { folder in
                let selected = MessagesFolder(navigation.scope, lane: controller.lane) == folder
                Button { session.showMessagesFolder(folder) } label: {
                    Label(folder.title(for: controller.accountScope), systemImage: selected ? "checkmark" : folder.symbol)
                }
            }
            Divider()
        } else {
            mailboxes
        }
        #else
        mailboxes
        #endif
    }

    private var mailboxes: some View {
        ForEach(MailPlacesModel.all) { place in
            Button { session.show(place.mailbox) } label: {
                Label(place.title, systemImage: place.mailbox == navigation.scope.mailbox ? "checkmark" : place.symbol)
            }
        }
    }
}

struct MailShellHeaderStatus: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation

    init(session: MailSession) {
        self.session = session
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        MailHeaderSyncStatus(source: session.source, scope: navigation.scope, alignment: .leading)
    }
}

struct MailActionsMenu: View {
    let session: MailSession
    let conversationActions: Bool
    @ObservedObject private var commands: MailCommandState
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @State private var showsNewWhatsApp = false
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #if os(macOS)
    @ObservedObject private var macWhatsApp = MacWhatsAppAccount.shared
    #elseif os(iOS)
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    #endif
    #endif

    init(session: MailSession, conversationActions: Bool = true) {
        self.session = session
        self.conversationActions = conversationActions
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    private var whatsAppLinked: Bool {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        guard featureAccess.whatsAppAvailable else { return false }
        #if os(macOS)
        return macWhatsApp.isLinked
        #elseif os(iOS)
        return mobileWhatsApp.isLinked
        #else
        return false
        #endif
        #else
        return false
        #endif
    }

    var body: some View {
        let state = commands.snapshot
        PageMenu {
            if conversationActions { conversationItems(state) }
            Section {
                if conversationActions {
                    Button { session.askForDetails(toggles: true) } label: { Label("Details", systemImage: "info.circle") }
                        .accessibilityIdentifier("mail.more.details")
                }
                Button { session.compose() } label: { Label("New message", systemImage: "square.and.pencil") }
                    .disabled(!session.allowsComposing)
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if whatsAppLinked {
                    Button { showsNewWhatsApp = true } label: {
                        Label("New WhatsApp message", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                #endif
                if conversationActions { MailDiscardDraftItem(session: session) }
            }
        } label: {
            Image(systemName: "ellipsis")
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                #endif
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
        .accessibilityIdentifier("mail.more")
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .onChange(of: featureAccess.whatsAppAvailable) { _, allowed in
            if !allowed { showsNewWhatsApp = false }
        }
        .sheet(isPresented: $showsNewWhatsApp) {
            NewWhatsAppMessageSheet(session: session)
        }
        #endif
    }

    @ViewBuilder private func conversationItems(_ state: MailCommandState.Snapshot) -> some View {
        Section {
            Button { session.reply(.reply) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            if !state.targetIsWhatsApp {
                Button { session.reply(.replyAll) } label: { Label("Reply to all", systemImage: "arrowshape.turn.up.left.2") }
                Button { session.reply(.forward) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
            }
        }
        .disabled(state.targetIsWhatsApp ? !session.allowsChanges : !session.allowsComposing)
        Section {
            let archive = MailArchiveCommand(archived: state.archiveArchived)
            Button { session.act(archive.action) } label: { Label(archive.title, systemImage: archive.icon) }
                .disabled(!state.canArchive)
            if !state.targetIsWhatsApp {
                Button { session.act(.toggleStar) } label: { Label("Star", systemImage: "star") }
                    .disabled(!state.canToggleStar)
            }
            Button { session.act(.toggleRead) } label: { Label("Mark unread", systemImage: "envelope.badge") }
                .disabled(!state.canToggleRead)
            MailSnoozeMenu(session: session)
        }
        Section { MailSpamItems(session: session) }
    }
}

#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
extension MailSession {
    func showMessagesFolder(_ folder: MessagesFolder) {
        MessagesInboxController.shared.lane = folder == .secondary ? .secondary : .main
        switchTo(folder.destination)
    }
}

struct MessagesInboxFilterControl: View {
    let session: MailSession
    let scope: MailScope
    var background: MessagesFocusBackground = .tint
    @ObservedObject private var controller = MessagesInboxController.shared
    @ObservedObject private var access = FeatureAccessStore.shared
    @ObservedObject private var search = ShellSearch.shared.fieldMode

    private var enabled: Bool { controller.inboxFilter.isEnabled || scope.filters.contains(.unread) }

    var body: some View {
        if access.whatsAppAvailable && !search.mode.showsResults && controller.lane.supportsFocus(in: scope) {
            MessagesFocusControl(enabled: enabled, modified: controller.hasOverrides, background: background) {
                let next = !enabled
                clearUnread()
                controller.setFilterEnabled(next)
            } settings: {
                MessagesFocusSettings(controller: controller, feed: session.feed, unread: scope.filters.contains(.unread), clearUnread: clearUnread)
            }
        }
    }

    private func clearUnread() {
        if scope.filters.contains(.unread) {
            session.switchTo(MailListModel.scope(toggling: .unread, in: scope))
        }
    }
}

private struct MessagesFocusSettings: View {
    @ObservedObject var controller: MessagesInboxController
    @ObservedObject var feed: MailListFeed
    let unread: Bool
    let clearUnread: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Focus").font(.headline)
                    if !controller.inboxFilter.isEnabled && !unread {
                        Text("Off").foregroundStyle(.secondary)
                    } else if feed.shown.hasDelivered {
                        let total = feed.shown.total
                        Text(MailToastText.number(total.value) + (total.isAtLeast ? "+" : "") + " in Inbox")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                if controller.accountScope != .whatsApp {
                    rule("Email", all: "All inbox emails", value: controller.inboxFilter.unreadMail, set: controller.setFilterUnreadMail)
                }
                if controller.accountScope != .email {
                    rule("WhatsApp", all: "All chats", value: controller.inboxFilter.unreadWhatsApp, set: controller.setFilterUnreadWhatsApp)
                }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { defaultActions }
                    VStack(alignment: .leading, spacing: 12) { defaultActions }
                }
                .disabled(!controller.hasOverrides)
                if controller.accountScope == .all && (controller.savedFilter.unreadMail || !controller.savedFilter.unreadWhatsApp) {
                    Button("Reset to original defaults") {
                        clearUnread()
                        controller.resetFilter()
                    }
                }
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sheetSpansSideBar()
        #if os(macOS)
        .frame(width: 332, height: controller.accountScope == .all ? 350 : 240)
        #else
        .frame(idealWidth: 350, idealHeight: 390)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder private var defaultActions: some View {
        Button("Save as default") { controller.saveFilter() }
            .buttonStyle(.borderedProminent)
        Button("Restore defaults") { controller.restoreFilter() }
            .buttonStyle(.borderless)
    }

    private func rule(_ title: String, all: String, value: Bool, set: @escaping (Bool) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            let binding = Binding(get: { unread || value }, set: { value in
                clearUnread()
                set(value)
            })
            if textSize.isAccessibilitySize {
                ForEach([false, true], id: \.self) { onlyUnread in
                    Button {
                        binding.wrappedValue = onlyUnread
                    } label: {
                        Label(onlyUnread ? "Unread only" : all,
                              systemImage: binding.wrappedValue == onlyUnread ? "checkmark.circle.fill" : "circle")
                            .frame(minHeight: 44)
                    }
                    .accessibilityAddTraits(binding.wrappedValue == onlyUnread ? .isSelected : [])
                }
            } else {
                Picker(title, selection: binding) {
                    Text(all).tag(false)
                    Text("Unread only").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
        }
    }
}
#endif

#if os(iOS)
struct MailShellTopRow: View {
    let session: MailSession
    let scope: MailScope

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if case .search = scope.place {
                MailSearchHeading(feed: session.feed) { MailPlaceTitleMenu(session: session) }
                Spacer(minLength: DS.Space.m)
            } else {
                MailPlaceTitleMenu(session: session)
                MailHeaderSyncStatus(source: session.source, scope: scope)
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                MessagesInboxFilterControl(session: session, scope: scope)
                #endif
            }
            MailActionsMenu(session: session, conversationActions: false)
                .font(.title3)
                .frame(width: 44, height: 44)
        }
        .padding(.leading, DS.Space.m)
        .padding(.trailing, DS.Space.xs)
        .frame(minHeight: 52)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xs)
        .anchorPreference(key: ShellPageHeaderBounds.self, value: .bounds) { [.mail: $0] }
    }
}

struct MailWideTopRow: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation

    var body: some View {
        HStack(spacing: DS.Space.m) {
            ShellRailToggle()
                .font(.title3)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
            MailPlaceTitleMenu(session: session)
                .padding(.horizontal, DS.Space.s)
                .frame(minHeight: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            MessagesInboxFilterControl(session: session, scope: navigation.scope, background: .glass)
            #endif
            MailShellHeaderStatus(session: session)
            ShellToolbarField()
            MailActionsMenu(session: session)
                .font(.title3)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.s)
    }
}
#endif
#endif
