#if !BANANA_PUBLIC
import SwiftUI

struct MailListColumn: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared

    private var showsInboxLaneControls: Bool {
        let _ = featureAccess.whatsAppAvailable
        return MessagesInboxLanePicker.shows(for: scope)
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            if !bottomBarShell && !wideShell {
                MailSearchField(session: session, scope: scope)
            }
            MailListHeader(session: session, arrangement: arrangement, scope: scope)
            #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if showsInboxLaneControls {
                HStack(spacing: DS.Space.s) {
                    MessagesInboxLanePicker()
                    Spacer(minLength: 0)
                    MessagesInboxFilterControl(session: session, scope: scope)
                }
                .padding(.horizontal, DS.Space.m)
                .padding(.bottom, DS.Space.xs)
                if !wideShell { MailDivider(axis: .horizontal) }
            }
            #endif
            MailListHost(session: session, style: MailRowStyle(arrangement),
                         opensOnTap: arrangement.tapOpens)
                .ignoresSafeArea(.container, edges: .bottom)
                .id(scope)
                .accessibilityIdentifier(MailID.list)
                .overlay {
                    MailEmptyState(feed: session.feed, scope: scope, isSample: session.isSample) {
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
            if !titleRowInBar { header }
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
                MailListBarItems(session: session, scope: scope, showsLanes: showsPhoneLanes,
                                 titleInBar: titleRowInBar) { composeControl }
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
    private var titleRowInBar: Bool {
        SideBarControls.titleRowInBar(verticalBar: verticalBarShell, accessibilityText: textSize.isAccessibilitySize)
    }
    private var composeInSideBar: Bool { bottomBarShell && verticalBarShell }
    #else
    private var composeInSideBar: Bool { false }
    #endif

    private var showsPhoneLanes: Bool {
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let _ = featureAccess.whatsAppAvailable
        return bottomBarShell && !wideShell && MessagesInboxLanePicker.shows(for: scope)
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
                if bottomBarShell {
                    Button { session.show(.inbox) } label: {
                        Image(systemName: "xmark.circle.fill")
                            #if os(iOS)
                            .font(.system(size: 20))
                            #endif
                            .foregroundStyle(.secondary)
                            .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close search")
                    .accessibilityIdentifier("mail.search.close")
                }
            } else if wideShell {
                #if os(macOS)
                MacMailSourceMenu(session: session, scope: scope)
                #endif
                Spacer(minLength: 0)
            } else {
                #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if showsPhoneLanes && textSize.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DS.Space.s) {
                            title.layoutPriority(1)
                            MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                            MessagesInboxLanePicker()
                        }
                        VStack(alignment: .leading, spacing: DS.Space.xs) {
                            HStack(spacing: DS.Space.s) {
                                title.layoutPriority(1)
                                MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                            }
                            MessagesInboxLanePicker()
                        }
                    }
                } else {
                    title.layoutPriority(showsPhoneLanes ? 1 : 0)
                    MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                    if showsPhoneLanes { MessagesInboxLanePicker() }
                }
                #else
                title.layoutPriority(showsPhoneLanes ? 1 : 0)
                MailHeaderSyncStatus(source: session.source, scope: scope, titleFont: titleFont)
                #endif
            }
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
            Text(MailPlacesModel.title(of: scope)).font(titleFont).lineLimit(1)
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
    let scope: MailScope
    let showsLanes: Bool
    let titleInBar: Bool
    @ObservedObject private var navigation: MailNavigation
    @ObservedObject private var chrome = ShellChrome.shared
    private let compose: Compose

    init(session: MailSession, scope: MailScope, showsLanes: Bool, titleInBar: Bool, @ViewBuilder compose: () -> Compose) {
        self.session = session
        self.scope = scope
        self.showsLanes = showsLanes
        self.titleInBar = titleInBar
        self.compose = compose()
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some ToolbarContent {
        let screen = SideBarControls.mailScreen(readerOpen: navigation.reader != nil,
                                                chatOpen: navigation.openWhatsApp != nil)
        if screen == .mailList {
            if titleInBar {
                ToolbarItem(placement: .topBarLeading) {
                    if case .search = scope.place {
                        HStack(spacing: DS.Space.s) {
                            MailSearchHeading(feed: session.feed) { MailPlaceTitleMenu(session: session) }
                            Button { session.show(.inbox) } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .accessibilityLabel("Close search")
                            .accessibilityIdentifier("mail.search.close")
                        }
                    } else {
                        MailPlaceTitleMenu(session: session)
                    }
                }
                .horizontalBarOnly()
                ToolbarItem(placement: .topBarLeading) {
                    MailHeaderSyncStatus(source: session.source, scope: scope, alignment: .leading)
                        .frame(width: 22)
                }
                .sharedBackgroundVisibility(.hidden)
                .horizontalBarOnly()
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if showsLanes {
                    ToolbarItem(placement: .topBarLeading) { MessagesInboxLanePicker() }
                        .sharedBackgroundVisibility(.hidden)
                        .horizontalBarOnly()
                }
                #endif
            }
            if !chrome.mailComposing {
                ToolbarItem(placement: .topBarTrailing) { compose }
                    .verticalBarPreferred()
                ToolbarItem(placement: .topBarTrailing) { MailActionsMenu(session: session) }
                    .verticalBarPreferred()
            }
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
        item(.init(.all))
        Divider()
        item(.init(.email))
        ForEach(accounts) { account in
            item(.init(.email, account: account.id), title: account.shortName.isEmpty ? account.id : account.shortName)
        }
        if linked {
            Divider()
            item(.init(.whatsApp))
        }
    }

    private func item(_ choice: MessagesAccountSelection, title: String? = nil) -> some View {
        Button {
            controller.selection = choice
            session.switchTo(choice.destination(from: scope))
            didSelect()
        } label: {
            Label(title ?? choice.scope.title(email: nil), systemImage: controller.selection == choice ? "checkmark" : choice.symbol)
        }
    }
}
#endif

#if os(macOS)
private struct MacMailSourceMenu: View {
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
            return controller.selection.symbol
        }
        #endif
        return scope.account == nil ? "tray.2" : "person.crop.circle"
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
                    HStack(spacing: DS.Space.xs) {
                        Image(systemName: activeSymbol)
                            .font(.subheadline)
                            .foregroundStyle(DS.Palette.accent)
                        Text(activeTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, DS.Space.s)
                    .frame(height: 28)
                    .background(hovering ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .onHover { hovering = $0 }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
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

    @ViewBuilder private var items: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if featureAccess.whatsAppAvailable {
            MessagesAccountMenuItems(session: session, scope: scope, accounts: accounts, linked: messaging.accountID != nil)
            if let source = session.source.liveMailSource {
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
        Button {
            session.switchTo(MailScope(place: .mailbox(scope.mailbox ?? .inbox), filters: scope.filters, account: nil))
        } label: {
            Label("All accounts", systemImage: scope.account == nil ? "checkmark" : "tray.2")
        }
        ForEach(accounts) { account in
            let selected = scope.account == account.id
            Button {
                session.switchTo(MailScope(place: .mailbox(scope.mailbox ?? .inbox), filters: scope.filters, account: account.id))
            } label: {
                Label(displayName(for: account.id), systemImage: selected ? "checkmark" : "person.crop.circle")
            }
        }
    }

}
#endif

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
        if feed.shown.hasDelivered {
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
        Text(MailToastText.number(feed.shown.total.value) + (feed.shown.total.isAtLeast ? "+" : ""))
            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityIdentifier(MailID.listCount)
    }
}

private struct MailEmptyState: View {
    @ObservedObject var feed: MailListFeed
    let scope: MailScope
    let isSample: Bool
    var retry: () -> Void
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
            if !feed.shown.hasDelivered {
                ProgressView("Searching…")
            } else if feed.shown.remote == .failed {
                VStack { Text("Mail search couldn’t finish."); Button("Retry", action: retry) }
            } else if feed.shown.rows.isEmpty {
                switch feed.shown.remote {
                case .pending?:
                    ProgressView("Searching Gmail…")
                case .offline?:
                    VStack(spacing: DS.Space.xs) {
                        Text("No matches on this device")
                        Text("Gmail couldn’t be reached").font(.subheadline).foregroundStyle(.secondary)
                        Button("Retry", action: retry)
                    }
                    .accessibilityIdentifier(MailID.searchOffline)
                default:
                    ContentUnavailableView("No matches", systemImage: "magnifyingglass")
                }
            }
        } else if feed.shown.hasDelivered, feed.shown.rows.isEmpty {
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            let scopeUnread = scope.filters.contains(.unread)
            if featureAccess.whatsAppAvailable,
               inboxController.inboxFilter.isActive(for: inboxController.accountScope, scopeHasUnread: scopeUnread) {
                let onlyEmailUnread = inboxController.accountScope == .email
                    && inboxController.inboxFilter.hidesReadMail(scopeHasUnread: scopeUnread)
                let onlyWhatsAppUnread = inboxController.accountScope == .whatsApp
                    && inboxController.inboxFilter.hidesReadWhatsApp(scopeHasUnread: scopeUnread)
                let bothUnread = inboxController.inboxFilter.hidesReadMail(scopeHasUnread: scopeUnread)
                    && inboxController.inboxFilter.hidesReadWhatsApp(scopeHasUnread: scopeUnread)
                emptyCheckmark(onlyEmailUnread || onlyWhatsAppUnread || bothUnread ? "No unread messages" : "No matching messages")
            } else if featureAccess.whatsAppAvailable, scope.mailbox == .inbox, inboxController.lane == .secondary {
                emptyCheckmark("No conversations")
            } else {
                standardEmptyBody
            }
            #else
            standardEmptyBody
            #endif
        }
    }

    @ViewBuilder private var standardEmptyBody: some View {
        if !isSample {
            if feed.shown.remote == .pending {
                ProgressView("Downloading mail…")
            } else if feed.shown.remote == .failed {
                VStack { Text("Mail couldn’t download."); Button("Retry", action: retry) }
            } else {
                ContentUnavailableView("No downloaded mail", systemImage: "tray",
                    description: Text("Connect Google and allow Mail above. Downloaded messages will appear here."))
            }
        } else {
            emptyCheckmark(
                scope.mailbox == .inbox ? "Inbox clear" : "Nothing in \(MailPlacesModel.title(of: scope))",
                showSampleReset: scope.mailbox == .inbox && scope.filters.isEmpty
            )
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

#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
struct MessagesFilterMenuItems: View {
    let session: MailSession
    let scope: MailScope
    var showsLanes = true
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared

    var body: some View {
        if featureAccess.whatsAppAvailable {
            if showsLanes {
                Picker("View", selection: $inboxController.lane) {
                    ForEach(MessagesInboxLane.allCases, id: \.self) { lane in
                        Text(lane.title).tag(lane)
                    }
                }
            }
            Picker("Source", selection: $inboxController.accountScope) {
                Text("All accounts").tag(MessagesAccountScope.all)
                Text("All Mail").tag(MessagesAccountScope.email)
                Text("WhatsApp").tag(MessagesAccountScope.whatsApp)
            }
            let filterMenu = MessagesInboxFilterMenuItems(session: session, scope: scope)
            Toggle("Filter enabled", isOn: filterMenu.enabledBinding)
            Menu("Filter config") {
                Toggle("Unread email only", isOn: filterMenu.unreadMailBinding)
                Toggle("Unread WhatsApp only", isOn: filterMenu.unreadWhatsAppBinding)
            }
            if !mobileWhatsApp.isLinked {
                Button("Link WhatsApp") { mobileWhatsApp.setup = true }
            }
        }
    }
}
#endif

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
    @State private var returnScope: MailScope?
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
                    if case .search = scope.place { session.switchTo(returnScope ?? MailSession.inbox) }
                } else {
                    if case .search = scope.place {} else { returnScope = scope }
                    session.switchTo(MailScope(place: .search(value.searchExpression), filters: scope.filters, account: scope.account))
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
