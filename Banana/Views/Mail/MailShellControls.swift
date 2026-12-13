#if !BANANA_PUBLIC
import SwiftUI

struct MailPlaceTitleMenu: View {
    let session: MailSession
    let font: Font?
    @ObservedObject var navigation: MailNavigation
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?
    #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif

    init(session: MailSession, font: Font? = nil) {
        self.session = session
        self.font = font
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        let title = MailPlacesModel.title(of: navigation.scope)
        Group {
            if let font {
                Menu { items } label: {
                    HStack(spacing: DS.Space.xs) {
                        Text(title).font(font).lineLimit(1)
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MailID.placeMenu)
            } else {
                PageTitleMenu(title: title, identifier: MailID.placeMenu, fitLabel: isSearch) { items }
            }
        }
        .onAppear {
            if observation == nil, showsAccounts {
                observation = session.source.observeAccounts { if $0 != accounts { accounts = $0 } }
            }
        }
        .onDisappear { observation?.cancel(); observation = nil }
    }

    private var isSearch: Bool {
        if case .search = navigation.scope.place { return true }
        return false
    }

    private var showsAccounts: Bool {
        if session.source.liveMailSource != nil { return true }
        #if DEBUG
        return (session.source as? MailFixtureSource)?.syncFixture != nil
        #else
        return false
        #endif
    }

    @ViewBuilder private var items: some View {
        if case .search(let expression) = navigation.scope.place {
            MailEditSearchButton(expression: expression)
        }
        ForEach(MailPlacesModel.all) { place in
            Button { session.show(place.mailbox) } label: {
                Label(place.title, systemImage: place.mailbox == navigation.scope.mailbox ? "checkmark" : place.symbol)
            }
        }
        if showsAccounts {
            Menu {
                MailAccountsMenuItems(source: session.source, accounts: accounts)
            } label: {
                Label("Accounts", systemImage: "person.crop.circle")
            }
            .accessibilityIdentifier("mail.accounts")
        }
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable {
            Divider()
            MessagesFilterMenuItems(session: session, scope: navigation.scope)
        }
        #endif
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
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @State private var showsNewWhatsApp = false
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #if os(macOS)
    @ObservedObject private var macWhatsApp = MacWhatsAppAccount.shared
    #elseif os(iOS)
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    #endif
    #endif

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
        Menu {
            let target = session.openConversation ?? session.model.cursor
            Section {
                Button { session.reply(.reply) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                if target?.isWhatsApp != true {
                    Button { session.reply(.replyAll) } label: { Label("Reply to all", systemImage: "arrowshape.turn.up.left.2") }
                    Button { session.reply(.forward) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                }
            }
            .disabled(target?.isWhatsApp == true ? !session.allowsChanges : !session.allowsComposing)
            Section {
                let archive = MailArchiveCommand(session.model.rows.first { $0.id == target })
                Button { session.act(archive.action) } label: { Label(archive.title, systemImage: archive.icon) }
                    .disabled(!session.canPerform(archive.action))
                if target?.isWhatsApp != true {
                    Button { session.act(.toggleStar) } label: { Label("Star", systemImage: "star") }
                        .disabled(!session.canPerform(.toggleStar))
                }
                Button { session.act(.toggleRead) } label: { Label("Mark unread", systemImage: "envelope.badge") }
                    .disabled(!session.canPerform(.toggleRead))
                MailSnoozeMenu(session: session)
            }
            Section { MailSpamItems(session: session) }
            Section {
                Button { session.askForDetails(toggles: true) } label: { Label("Details", systemImage: "info.circle") }
                    .accessibilityIdentifier("mail.more.details")
                Button { session.compose() } label: { Label("New message", systemImage: "square.and.pencil") }
                    .disabled(!session.allowsComposing)
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if whatsAppLinked {
                    Button { showsNewWhatsApp = true } label: {
                        Label("New WhatsApp message", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                #endif
                MailDiscardDraftItem(session: session)
            }
            ReportProblemMenuItem()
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
}

#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
struct MessagesInboxLanePicker: View {
    @ObservedObject private var inboxController = MessagesInboxController.shared

    var body: some View {
        Picker("Inbox", selection: $inboxController.lane) {
            ForEach(MessagesInboxLane.allCases, id: \.self) { lane in
                Text(lane.title).tag(lane)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
    }

    static func shows(for scope: MailScope) -> Bool {
        guard FeatureAccessStore.shared.whatsAppAvailable else { return false }
        let controller = MessagesInboxController.shared
        let isInbox = scope.place == .mailbox(.inbox) || {
            if case .split = scope.place { return true }
            return false
        }()
        guard isInbox else { return false }
        #if os(macOS)
        return MacWhatsAppAccount.shared.accountID != nil || !MacWhatsAppAccount.shared.chats.isEmpty
            || controller.lane == .secondary || controller.accountScope != .all || controller.inboxFilter.isEnabled
        #elseif os(iOS)
        let whatsApp = MobileWhatsApp.shared
        return whatsApp.isLinked || !whatsApp.chats.isEmpty
            || controller.lane == .secondary || controller.accountScope != .all || controller.inboxFilter.isEnabled
        #else
        return false
        #endif
    }
}

struct MessagesInboxFilterMenuItems: View {
    let session: MailSession
    let scope: MailScope
    @ObservedObject private var inboxController = MessagesInboxController.shared

    private var scopeUnread: Bool { scope.filters.contains(.unread) }
    private var isActive: Bool {
        inboxController.inboxFilter.isActive(for: inboxController.accountScope, scopeHasUnread: scopeUnread)
    }

    var enabledBinding: Binding<Bool> {
        Binding(
            get: { isActive },
            set: { enabled in
                if !enabled, scopeUnread {
                    session.switchTo(MailListModel.scope(toggling: .unread, in: scope))
                }
                inboxController.setFilterEnabled(enabled)
            }
        )
    }

    var unreadMailBinding: Binding<Bool> {
        Binding(
            get: { scopeUnread || inboxController.inboxFilter.unreadMail },
            set: { value in
                if !value, scopeUnread {
                    session.switchTo(MailListModel.scope(toggling: .unread, in: scope))
                }
                inboxController.setFilterUnreadMail(value)
            }
        )
    }

    var unreadWhatsAppBinding: Binding<Bool> {
        Binding(
            get: { scopeUnread || inboxController.inboxFilter.unreadWhatsApp },
            set: { value in
                if !value, scopeUnread {
                    session.switchTo(MailListModel.scope(toggling: .unread, in: scope))
                }
                inboxController.setFilterUnreadWhatsApp(value)
            }
        )
    }

    var body: some View {
        Toggle("Filter enabled", isOn: enabledBinding)
        Divider()
        Section("Filter config") {
            Toggle("Unread email only", isOn: unreadMailBinding)
            Toggle("Unread WhatsApp only", isOn: unreadWhatsAppBinding)
        }
    }
}

struct MessagesInboxFilterControl: View {
    let session: MailSession
    let scope: MailScope
    @ObservedObject private var inboxController = MessagesInboxController.shared

    private var scopeUnread: Bool { scope.filters.contains(.unread) }
    private var isActive: Bool {
        inboxController.inboxFilter.isActive(for: inboxController.accountScope, scopeHasUnread: scopeUnread)
    }

    var body: some View {
        let menuItems = MessagesInboxFilterMenuItems(session: session, scope: scope)
        HStack(spacing: 0) {
            Button { menuItems.enabledBinding.wrappedValue = !isActive } label: {
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    Text("Filter")
                }
                .padding(.leading, DS.Space.s)
                .padding(.trailing, DS.Space.xs)
                .padding(.vertical, DS.Space.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive ? DS.Palette.accent : Color.primary)
            .accessibilityLabel("Filter")
            .accessibilityValue(isActive ? "On" : "Off")
            .accessibilityIdentifier("messages.inbox.filter.toggle")
            .help(isActive ? "Filter on: \(inboxController.inboxFilter.summary)" : "Filter off (\(inboxController.inboxFilter.summary))")

            Rectangle()
                .fill(DS.Palette.separator)
                .frame(width: 1, height: 14)

            Menu {
                menuItems
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, DS.Space.xs + 2)
                    .padding(.vertical, DS.Space.xs)
                    .contentShape(Rectangle())
            }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(isActive ? DS.Palette.accent : Color.secondary)
            .accessibilityLabel("Filter config")
            .accessibilityIdentifier("messages.inbox.filter.config")
            .help("Filter config")
        }
        .font(.caption.weight(.medium))
        .background(isActive ? DS.Palette.accent.opacity(0.14) : Color.primary.opacity(0.06), in: Capsule())
        .overlay {
            Capsule().strokeBorder(isActive ? DS.Palette.accent.opacity(0.45) : DS.Palette.separator.opacity(0.6))
        }
    }
}
#endif

#if os(iOS)
#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
private struct MessagesWideInboxControls: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared

    var body: some View {
        let _ = (featureAccess.whatsAppAvailable, mobileWhatsApp.isLinked, mobileWhatsApp.chats.count,
                 inboxController.lane, inboxController.accountScope, inboxController.inboxFilter)
        if MessagesInboxLanePicker.shows(for: navigation.scope) {
            MessagesInboxLanePicker()
            MessagesInboxFilterControl(session: session, scope: navigation.scope)
        }
    }
}

private struct MessagesShellInboxControls: View {
    @ObservedObject var navigation: MailNavigation
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared

    var body: some View {
        let _ = (featureAccess.whatsAppAvailable, mobileWhatsApp.isLinked, mobileWhatsApp.chats.count, inboxController.lane)
        if MessagesInboxLanePicker.shows(for: navigation.scope) {
            MessagesInboxLanePicker()
        }
    }
}
#endif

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
                MessagesShellInboxControls(navigation: session.navigation)
                #endif
            }
            MailActionsMenu(session: session)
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
            MessagesWideInboxControls(session: session, navigation: session.navigation)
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
