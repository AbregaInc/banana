#if !BANANA_PUBLIC
import SwiftUI

struct MailListColumn: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @FocusState private var editingLocalField: Bool

    private func searchMoreChats() { session.send(.searchMoreChats) }

    var body: some View {
        VStack(spacing: 0) {
            if !bottomBarShell && !wideShell {
                MailSearchField(session: session, scope: scope).focused($editingLocalField)
            }
            MailListHeader(session: session, arrangement: arrangement, scope: scope)
            if scope.isSearching {
                MailSearchTools(session: session, scope: scope, localFocus: editingLocalField)
                MailSearchNotice(feed: session.feed, retry: session.retrySearch, moreChats: searchMoreChats)
            }
            MailListHost(session: session, style: MailRowStyle(arrangement),
                         opensOnTap: arrangement.tapOpens)
                .ignoresSafeArea(.container, edges: .bottom)
                .id(scope)
                .accessibilityIdentifier(MailID.list)
                .overlay {
                    MailEmptyState(feed: session.feed, source: session.source, scope: scope, isSample: session.isSample,
                                   moreChats: searchMoreChats) {
                        if case .search = scope.place { session.retrySearch() }
                        else { session.source.checkNow() }
                    }.id(scope)
                }
        }
    }
}

private struct MailListHeader: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @Environment(\.verticalBarShell) private var verticalBarShell
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var textSize
    #endif
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @State private var showsNewWhatsApp = false
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var inboxController = MessagesInboxController.shared
    #if os(macOS)
    @ObservedObject private var macWhatsApp = MacWhatsAppAccount.shared
    #elseif os(iOS)
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    #endif
    #endif

    var body: some View {
        #if os(iOS)
        if bottomBarShell && verticalBarShell {
            barHeader
            header
        } else if !(bottomBarShell && arrangement.showsPane) {
            header
        }
        #else
        if !(bottomBarShell && arrangement.showsPane) { header }
        #endif
    }

    #if os(iOS)
    private var barHeader: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 0)
            .anchorPreference(key: ShellPageHeaderBounds.self, value: .bounds) { [.mail: $0] }
            .toolbar {
                MailListBarItems(session: session) { composeControl }
            }
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .onChange(of: featureAccess.whatsAppAvailable) { _, allowed in
            if !allowed { showsNewWhatsApp = false }
        }
        .sheet(isPresented: $showsNewWhatsApp) {
            NewWhatsAppMessageSheet(session: session)
        }
        #endif
    }
    #endif

    #if os(iOS)
    private var composeInSideBar: Bool { bottomBarShell && verticalBarShell }
    #else
    private var composeInSideBar: Bool { false }
    #endif

    private var showsPhoneFocus: Bool {
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        return bottomBarShell && !wideShell && featureAccess.whatsAppAvailable && inboxController.lane.supportsFocus(in: scope)
        #else
        return false
        #endif
    }

    private var header: some View {
        HStack(alignment: headerAlignment, spacing: DS.Space.s) {
            if case .search = scope.place {
                if wideShell {
                    MailSearchResultCount(feed: session.feed)
                } else {
                    MailSearchHeading(feed: session.feed, titleFont: titleFont) { title }
                }
                Spacer(minLength: 0)
                if bottomBarShell || wideShell {
                    Button { session.leaveSearch() } label: {
                        Image(systemName: "xmark.circle.fill")
                            #if os(iOS)
                            .font(.system(size: 20))
                            .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                            #else
                            .font(.system(size: 14))
                            .frame(width: 28, height: 28)
                            #endif
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Close search")
                    .accessibilityLabel("Close search")
                    .accessibilityIdentifier("mail.search.close")
                }
            } else if wideShell {
                #if os(macOS)
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if featureAccess.whatsAppAvailable {
                    MessagesInboxFilterControl(session: session, scope: scope)
                } else {
                    MacMailSourceMenu(session: session, scope: scope)
                }
                #else
                MacMailSourceMenu(session: session, scope: scope)
                #endif
                #endif
                Spacer(minLength: 0)
            } else {
                #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if showsPhoneFocus && textSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DS.Space.s) {
                            title.layoutPriority(1)
                            MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                            MessagesInboxFilterControl(session: session, scope: scope)
                        }
                        VStack(alignment: .leading, spacing: DS.Space.xs) {
                            HStack(spacing: DS.Space.s) {
                                title.layoutPriority(1)
                                MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                            }
                            MessagesInboxFilterControl(session: session, scope: scope)
                        }
                    }
                } else {
                    title.layoutPriority(showsPhoneFocus ? 1 : 0)
                    MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                    if showsPhoneFocus { MessagesInboxFilterControl(session: session, scope: scope) }
                }
                #else
                title.layoutPriority(showsPhoneFocus ? 1 : 0)
                MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                #endif
            }
            #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if !wideShell { MessagesInboxFilterControl(session: session, scope: scope) }
            #endif
            if !composeInSideBar { composeControl }
            if arrangement.canShowPane {
                Button { session.togglePane() } label: {
                    Image(systemName: arrangement.showsPane ? "rectangle.righthalf.inset.filled" : "rectangle.split.2x1")
                        .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(arrangement.showsPane ? "Hide reading pane" : "Show reading pane")
                .accessibilityIdentifier(MailID.togglePane)
                .help(arrangement.showsPane ? "Hide the reading pane (\\)" : "Show the reading pane (\\)")
            }
        }
        .padding(.leading, leadingPadding)
        .padding(.trailing, DS.Space.xs)
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .onChange(of: featureAccess.whatsAppAvailable) { _, allowed in
            if !allowed { showsNewWhatsApp = false }
        }
        .sheet(isPresented: $showsNewWhatsApp) {
            NewWhatsAppMessageSheet(session: session)
        }
        #endif
        #if os(iOS)
        .frame(minHeight: DS.Mail.header)
        .anchorPreference(key: ShellPageHeaderBounds.self, value: .bounds) { bounds in
            bottomBarShell ? [.mail: bounds] : [:]
        }
        #else
        .frame(height: DS.Mail.header)
        #endif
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

    @ViewBuilder private var composeControl: some View {
        let inBar = bottomBarShell && verticalBarShell
        let icon = Image(systemName: "square.and.pencil")
            #if os(iOS)
            .font(inBar ? nil : .system(size: 20))
            #endif
            .frame(width: inBar ? nil : DS.Row.minHeight, height: inBar ? nil : DS.Mail.header)
            .contentShape(Rectangle())

        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if whatsAppLinked && inboxController.accountScope == .whatsApp {
            Button { showsNewWhatsApp = true } label: { icon }
                .buttonStyle(.borderless)
                .accessibilityLabel("New WhatsApp message")
                .accessibilityIdentifier(MailID.compose)
                .help("New WhatsApp message")
        } else if whatsAppLinked && inboxController.accountScope == .all {
            Menu {
                Button {
                    session.compose()
                } label: {
                    Label("New Email", systemImage: "envelope")
                }
                .disabled(!session.allowsComposing)
                Button {
                    showsNewWhatsApp = true
                } label: {
                    Label("New WhatsApp message", systemImage: "bubble.left.and.bubble.right")
                }
            } label: { icon }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            #endif
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("New message")
            .accessibilityIdentifier(MailID.compose)
            .help("New message")
        } else {
            Button { session.compose() } label: { icon }
                .buttonStyle(.borderless)
                .accessibilityLabel("New message")
                .disabled(!session.allowsComposing)
                .accessibilityIdentifier(MailID.compose)
                .help("New message (C)")
        }
        #else
        Button { session.compose() } label: { icon }
            .buttonStyle(.borderless)
            .accessibilityLabel("New message")
            .disabled(!session.allowsComposing)
            .accessibilityIdentifier(MailID.compose)
            .help("New message (C)")
        #endif
    }

    private var leadingPadding: CGFloat {
        #if os(macOS)
        if wideShell, case .search = scope.place {} else if wideShell { return DS.Space.s }
        #endif
        return DS.Space.l
    }

    private var headerAlignment: VerticalAlignment {
        #if os(iOS)
        .center
        #else
        wideShell ? .center : .firstTextBaseline
        #endif
    }

    @ViewBuilder private var title: some View {
        if arrangement.showsControl {
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if featureAccess.whatsAppAvailable, let folder = MessagesFolder(scope, lane: inboxController.lane) {
                Text(folder.title(for: inboxController.accountScope)).font(titleFont).lineLimit(1)
            } else {
                Text(MailPlacesModel.title(of: scope)).font(titleFont).lineLimit(1)
            }
            #else
            Text(MailPlacesModel.title(of: scope)).font(titleFont).lineLimit(1)
            #endif
        } else {
            MailPlaceTitleMenu(session: session, font: titleFont)
        }
    }

    private var titleFont: Font {
        #if os(iOS)
        if textSize.isAccessibilitySize { return .headline.weight(.bold) }
        #endif
        return bottomBarShell ? .title.weight(.bold) : .title3.weight(.semibold)
    }
}

#if os(iOS)
private struct MailListBarItems<Compose: View>: ToolbarContent {
    let session: MailSession
    @ObservedObject private var navigation: MailNavigation
    @ObservedObject private var presence = ShellChrome.shared.presence
    private let compose: Compose

    init(session: MailSession, @ViewBuilder compose: () -> Compose) {
        self.session = session
        self.compose = compose()
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some ToolbarContent {
        let screen = SideBarControls.mailScreen(readerOpen: navigation.reader != nil,
                                                chatOpen: navigation.openWhatsApp != nil)
        if screen == .mailList && !presence.mailComposing {
            ToolbarItem(placement: .topBarTrailing) { compose }
                .verticalBarPreferred()
            ToolbarItem(placement: .topBarTrailing) { MailActionsMenu(session: session) }
                .verticalBarPreferred()
        }
    }
}
#endif

#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
struct MessagesAccountMenuItems: View {
    let session: MailSession
    let scope: MailScope
    let accounts: [MailAccount]
    let linked: Bool
    var didSelect: () -> Void = {}
    @ObservedObject private var controller = MessagesInboxController.shared

    var body: some View {
        toggleItem(.init(.all), title: "All Accounts", symbol: "tray.2")
        if !accounts.isEmpty {
            Section("Email") {
                if accounts.count > 1 {
                    toggleItem(.init(.email), title: "All Email", symbol: "envelope")
                }
                ForEach(accounts) { account in
                    let label = account.shortName.isEmpty ? account.id : account.shortName
                    toggleItem(.init(.email, account: account.id), title: label, symbol: "envelope")
                }
            }
        }
        if linked {
            Section("Messaging") {
                toggleItem(.init(.whatsApp), title: "WhatsApp", symbol: "bubble.left.and.bubble.right")
            }
        }
    }

    private func toggleItem(_ choice: MessagesAccountSelection, title: String, symbol: String) -> some View {
        Toggle(isOn: Binding(
            get: { controller.selection == choice },
            set: { selected in
                guard selected || controller.selection != choice else { return }
                controller.selection = choice
                session.switchTo(choice.destination(from: scope))
                didSelect()
            }
        )) {
            Label(title, systemImage: symbol)
        }
    }
}
#endif

#if os(macOS)
struct MacMailSourceMenu: View {
    let session: MailSession
    let scope: MailScope
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var messaging = MacWhatsAppAccount.shared
    @ObservedObject private var controller = MessagesInboxController.shared
    #endif
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    private var showsMenu: Bool {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        return featureAccess.whatsAppAvailable ? true : !accounts.isEmpty
        #else
        return !accounts.isEmpty
        #endif
    }

    private var activeTitle: String {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable {
            return controller.accountScope.title(email: controller.emailAccount.map(displayName(for:)))
        }
        #endif
        if let account = scope.account, accounts.contains(where: { $0.id == account }) {
            return displayName(for: account)
        }
        return "All accounts"
    }

    private var activeSymbol: String {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable {
            switch controller.accountScope {
            case .all: return "tray.2"
            case .email: return "envelope"
            case .whatsApp: return "bubble.left.and.bubble.right"
            }
        }
        #endif
        return scope.account == nil ? "tray.2" : "envelope"
    }

    private func displayName(for id: String) -> String {
        guard let name = accounts.first(where: { $0.id == id })?.shortName, !name.isEmpty else { return id }
        return name
    }

    var body: some View {
        Group {
            if showsMenu {
                Menu {
                    items
                } label: {
                    HStack(spacing: DS.Space.s) {
                        Image(systemName: activeSymbol)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text(activeTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, DS.Space.s)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(buttonSurface)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(hovering ? 0.2 : 0.13), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0 : 0.05), radius: 1, y: 0.5)
                    .contentShape(Rectangle())
                }
                .onHover { hovering = $0 }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Account")
                .accessibilityIdentifier("shell.mail.account")
                .help("Switch account or source")
            }
        }
        .onAppear {
            observation = session.source.observeAccounts { new in
                let usable = new.filter { $0.state != .notConnected }
                if accounts != usable { accounts = usable }
            }
        }
        .onDisappear {
            observation?.cancel()
            observation = nil
        }
    }

    private var buttonSurface: Color {
        if colorScheme == .dark {
            return Color.white.opacity(hovering ? 0.1 : 0.06)
        }
        return hovering ? Color(nsColor: .controlBackgroundColor).opacity(0.92) : Color(nsColor: .controlBackgroundColor)
    }

    @ViewBuilder private var items: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable {
            MessagesAccountMenuItems(session: session, scope: scope, accounts: accounts, linked: messaging.accountID != nil)
            if let source = session.source.liveMailSource {
                Divider()
                MessagesAddAccountMenu(source: source)
            }
        } else {
            emailAccountItems
        }
        #else
        emailAccountItems
        #endif
    }

    @ViewBuilder private var emailAccountItems: some View {
        Toggle(isOn: Binding(
            get: { scope.account == nil },
            set: { if $0 { session.switchTo(MailScope(place: .mailbox(scope.mailbox ?? .inbox), filters: scope.filters, account: nil)) } }
        )) {
            Label("All Accounts", systemImage: "tray.2")
        }
        if !accounts.isEmpty {
            Section("Email") {
                ForEach(accounts) { account in
                    Toggle(isOn: Binding(
                        get: { scope.account == account.id },
                        set: { if $0 { session.switchTo(MailScope(place: .mailbox(scope.mailbox ?? .inbox), filters: scope.filters, account: account.id)) } }
                    )) {
                        Label(displayName(for: account.id), systemImage: "envelope")
                    }
                }
            }
        }
    }

}
#endif

struct MailSearchFilters: View {
    var scope: MailScope? = nil
    var editing: Bool
    var chatsOnly = false
    var toggle: (MailFilter) -> Void

    private struct Choice {
        let filter: MailFilter
        let title: String
    }

    private static let choices = [
        Choice(filter: .unread, title: "Unread"), Choice(filter: .starred, title: "Starred"),
        Choice(filter: .files, title: "Files"), Choice(filter: .invites, title: "Invites")
    ]

    var body: some View {
        let visible = Self.choices.filter { item in
            scope?.filters.contains(item.filter) == true || (editing && (!chatsOnly || item.filter.supportsChats))
        }
        if !visible.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Space.s) {
                    if scope?.requiresDownloadedDetails == true {
                        Text("On device")
                            .font(.footnote)
                            .foregroundStyle(DS.Palette.quietText)
                            .accessibilityLabel("Searching mail with downloaded file or invitation details")
                            .accessibilityIdentifier("mail.search.onDevice")
                    }
                    ForEach(visible, id: \.filter) { item in
                        filterChoice(item)
                            .fixedSize()
                            .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                            .contentShape(Rectangle())
                            .accessibilityLabel(item.title)
                            .accessibilityIdentifier("mail.search.filter." + item.filter.rawValue)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    @ViewBuilder private func filterChoice(_ item: Choice) -> some View {
        if let scope {
            let selected = scope.filters.contains(item.filter)
            ChoiceChip(isOn: Binding(get: { selected }, set: { value in
                if value != selected { toggle(item.filter) }
            }), size: DS.Mail.choiceSize, neutralSelection: true) {
                HStack(spacing: DS.Space.xs) {
                    Text(item.title)
                    if selected { Image(systemName: "xmark").imageScale(.small).accessibilityHidden(true) }
                }
            }
            .accessibilityHint(selected ? "Remove filter" : "Filter mail results")
        } else {
            Button(item.title) { toggle(item.filter) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(DS.Mail.choiceSize)
                .accessibilityHint("Show filtered mail results")
        }
    }
}

private struct MailSearchTools: View {
    let session: MailSession
    let scope: MailScope
    let localFocus: Bool
    @ObservedObject private var field = ShellSearch.shared.fieldMode
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @ObservedObject private var access = FeatureAccessStore.shared
    #endif

    private var chatsOnly: Bool {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        access.whatsAppAvailable && inboxController.accountScope == .whatsApp && scope.localSearchOnly != true
        #else
        false
        #endif
    }

    var body: some View {
        MailSearchFilters(scope: scope, editing: field.mode == .page || localFocus, chatsOnly: chatsOnly) { filter in
            let search = ShellSearch.shared
            let basis = field.mode == .page ? search.editedMailScope(scope, words: search.text) : scope
            let target = MailListModel.scope(toggling: filter, in: basis)
            session.search(target, emailOnly: false)
        }
        .padding(.horizontal, DS.Space.l)
    }
}

private struct MailChatSearchControl: View {
    let phase: MailChatSearch?
    let more: () -> Void

    var body: some View {
        switch phase {
        case .more?:
            Button(action: more) {
                Text("Search more chats")
                    .frame(minHeight: DS.Mail.controlTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("mail.search.moreChats")
        case .limited?:
            Text("Narrow your search to check more chats.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }
}

private struct MailSearchNotice: View {
    @ObservedObject var feed: MailListFeed
    var retry: () -> Void
    var moreChats: () -> Void

    var body: some View {
        let shown = feed.shown
        if !shown.rows.isEmpty {
            MailChatSearchControl(phase: shown.chatSearch, more: moreChats)
                .padding(.horizontal, DS.Space.l)
        }
        if !shown.rows.isEmpty && shown.searchUnavailable {
            HStack(spacing: DS.Space.s) {
                Text(shown.remote == .offline ? "Gmail offline" : "Search incomplete")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: retry) {
                    Text("Retry")
                        .frame(minWidth: DS.Mail.controlTarget, minHeight: DS.Mail.controlTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier(MailID.listRetry)
            }
            .font(.subheadline)
            .padding(.horizontal, DS.Space.l)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(MailID.searchOffline)
        }
    }
}

struct MailSearchHeading<Title: View>: View {
    let feed: MailListFeed
    var titleFont: Font = .title3.weight(.bold)
    @ViewBuilder var title: Title
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                title
                MailSearchResultCount(feed: feed, reservesLine: true)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } else {
            HStack(spacing: DS.Space.s) {
                title
                MailSearchResultCount(feed: feed, titleFont: titleFont)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

struct MailSearchResultCount: View {
    @ObservedObject var feed: MailListFeed
    var titleFont: Font?
    var reservesLine = false

    var body: some View {
        if feed.shown.searchCount != nil {
            if let titleFont {
                label.hidden()
                    .overlay {
                        MailTitleBaseline(font: titleFont)
                            .overlay(alignment: Alignment(horizontal: .center, vertical: .firstTextBaseline)) {
                                label.fixedSize()
                            }
                    }
            } else {
                label
            }
        } else if reservesLine {
            Text(verbatim: " ").font(.subheadline).hidden().accessibilityHidden(true)
        }
    }

    private var label: some View {
        let count = feed.shown.searchCount ?? feed.shown.total
        return Text(MailToastText.number(count.value) + (count.isAtLeast ? "+" : ""))
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityLabel(feed.shown.searchCountLabel ?? "")
            .accessibilityIdentifier(MailID.listCount)
    }
}

private struct MailEmptyState: View {
    @ObservedObject var feed: MailListFeed
    let source: any MailSource
    let scope: MailScope
    let isSample: Bool
    let moreChats: () -> Void
    var retry: () -> Void
    @State private var accounts: [MailAccount]?
    @State private var observation: MailObservation?
    @ObservedObject private var actions = MailAccountActions.shared
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var inboxController = MessagesInboxController.shared
    #if os(iOS)
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    #elseif os(macOS)
    @ObservedObject private var macWhatsApp = MacWhatsAppAccount.shared
    #endif
    #endif

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable, inboxController.accountScope == .whatsApp, scope.mailbox == .inbox {
            #if os(iOS)
            if !mobileWhatsApp.isLinked {
                Button("Link WhatsApp") { mobileWhatsApp.setup = true }
                    .buttonStyle(.borderedProminent)
            } else { emptyBody }
            #elseif os(macOS)
            if macWhatsApp.accountID == nil {
                WhatsAppLinkView(account: macWhatsApp, retry: macWhatsApp.connect, cancel: { macWhatsApp.cancelPairing() })
            } else { emptyBody }
            #else
            emptyBody
            #endif
        } else { emptyBody }
        #else
        emptyBody
        #endif
    }

    @ViewBuilder private var emptyBody: some View {
        if case .search = scope.place {
            let shown = feed.shown
            if !shown.hasDelivered || (shown.rows.isEmpty && shown.chatSearch == .checking) {
                ProgressView("Searching…")
            } else if shown.rows.isEmpty {
                VStack(spacing: DS.Space.xs) {
                    switch shown.remote {
                    case .failed?:
                        Text("Mail search couldn’t finish.")
                        Button("Retry", action: retry)
                    case .pending?:
                        ProgressView("Searching Gmail…")
                    case .done(_, more: true)?:
                        Text("No matches yet")
                        Button("Search more mail", action: retry)
                    case .offline?:
                        VStack(spacing: DS.Space.xs) {
                            Text("No matches on this device")
                            Text("Gmail couldn’t be reached").font(.subheadline).foregroundStyle(.secondary)
                            Button("Retry", action: retry)
                        }
                        .accessibilityIdentifier(MailID.searchOffline)
                    default:
                        if shown.chatSearch != nil {
                            Text("No matches yet")
                        } else {
                            ContentUnavailableView(scope.requiresDownloadedDetails ? "No matches in downloaded mail" : "No matches",
                                                   systemImage: "magnifyingglass")
                        }
                    }
                    MailChatSearchControl(phase: shown.chatSearch, more: moreChats)
                }
            }
        } else if feed.shown.hasDelivered, feed.shown.rows.isEmpty {
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if featureAccess.whatsAppAvailable, scope.mailbox == .inbox, inboxController.lane == .secondary {
                emptyCheckmark("Secondary is empty")
            } else if featureAccess.whatsAppAvailable, scope.mailbox == .inbox,
                      inboxController.filter(for: scope).isActive(for: inboxController.accountScope, scopeHasUnread: scope.filters.contains(.unread)) {
                emptyCheckmark("All caught up")
            } else if featureAccess.whatsAppAvailable, let folder = MessagesFolder(scope, lane: inboxController.lane),
                      folder == .history || inboxController.accountScope == .whatsApp {
                emptyCheckmark("Nothing in " + folder.title(for: inboxController.accountScope))
            } else {
                standardEmptyBody
            }
            #else
            standardEmptyBody
            #endif
        }
    }

    private var standardEmptyBody: some View {
        ZStack {
            switch MailMailboxEmptyState(
                accounts: accounts ?? source.accounts,
                scope: scope,
                remote: feed.shown.remote,
                isSample: isSample
            ) {
            case .downloading:
                ProgressView("Downloading mail…")
            case .failed:
                VStack { Text("Mail couldn’t download."); Button("Retry", action: retry) }
            case .disconnected(let account):
                ContentUnavailableView {
                    Label("Mail isn’t connected", systemImage: "tray")
                } description: {
                    Text("Connect Google and allow Mail to download messages.")
                } actions: {
                    if let live = source.liveMailSource {
                        Button("Connect Mail") {
                            if let account {
                                actions.allow(account, source: live)
                            } else {
                                actions.add(source: live)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(actions.busy)
                    }
                }
            case .empty:
                emptyCheckmark(
                    scope.mailbox == .inbox ? "Inbox clear" : "Nothing in \(MailPlacesModel.title(of: scope))",
                    showSampleReset: isSample && scope.mailbox == .inbox && scope.filters.isEmpty
                )
            }
        }
        .onAppear {
            observation?.cancel()
            observation = source.observeAccounts { new in
                if accounts != new { accounts = new }
            }
        }
        .onDisappear {
            observation?.cancel()
            observation = nil
        }
    }

    private func emptyCheckmark(_ title: String, showSampleReset: Bool = false) -> some View {
        VStack(spacing: DS.Space.xs) {
            Image(systemName: "checkmark.circle")
                .font(.largeTitle)
                .foregroundStyle(DS.Palette.success)
            Text(title)
                .font(.headline)
            if showSampleReset {
                Text("Relaunch for a fresh sample mailbox.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .allowsHitTesting(false)
    }
}

struct MailEditSearchButton: View {
    let expression: String

    var body: some View {
        Section {
            Button { ShellSearch.shared.edit(mailSearch: expression) } label: {
                Label("Edit search", systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("mail.search.edit")
        }
    }
}

private struct MailSearchField: View {
    let session: MailSession
    let scope: MailScope
    @State private var filter = LiveFilter(scope: "mail")
    private static var typed: String? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--mail-search-typed"), arguments.indices.contains(index + 1) { return arguments[index + 1] }
        #endif
        return nil
    }

    var body: some View {
        LiveFilterSearch(scope: "mail", filter: $filter, typed: Self.typed)
            .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
            .onChange(of: filter) { _, value in
                if value.isEmpty {
                    session.leaveSearch()
                } else {
                    session.switchTo(scope.editingSearch(value.searchExpression))
                }
            }
            .onChange(of: scope, initial: true) { _, value in
                if case .search(let expression) = value.place {
                    let next = LiveFilter.fromSearchExpression(expression, scope: "mail") ?? LiveFilter(scope: "mail", terms: [.init(field: "text", op: "contains", value: expression)])
                    if filter != next { filter = next }
                } else if !filter.isEmpty { filter = LiveFilter(scope: "mail") }
            }
    }
}

#endif
