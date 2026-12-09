#if !BANANA_PUBLIC
import SwiftUI

struct MailListColumn: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @ObservedObject private var macWhatsApp = MacWhatsAppAccount.shared

    private var showsInboxLaneControls: Bool {
        let _ = (macWhatsApp.accountID, macWhatsApp.chats.count, inboxController.lane)
        return MessagesInboxLanePicker.shows(for: scope)
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            if !bottomBarShell && !wideShell {
                MailSearchField(session: session, scope: scope)
            }
            MailListHeader(session: session, feed: session.feed, arrangement: arrangement, scope: scope)
            #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if showsInboxLaneControls {
                HStack(spacing: DS.Space.s) {
                    MessagesInboxLanePicker()
                    Spacer(minLength: 0)
                    MessagesUnreadToggle(session: session, scope: scope)
                }
                .padding(.horizontal, DS.Space.m)
                .padding(.bottom, DS.Space.xs)
                if !wideShell { MailDivider(axis: .horizontal) }
            }
            #endif
            MailListHost(session: session, style: MailRowStyle(arrangement),
                         opensOnTap: arrangement.tapOpens)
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
    @ObservedObject var feed: MailListFeed
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var textSize
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    #endif
    #endif

    var body: some View {
        if !(bottomBarShell && arrangement.showsPane) { header }
    }

    private var showsPhoneLanes: Bool {
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let _ = (mobileWhatsApp.status.Linked, mobileWhatsApp.chats.count, inboxController.lane)
        return bottomBarShell && !wideShell && MessagesInboxLanePicker.shows(for: scope)
        #else
        return false
        #endif
    }

    private var hidesCountForLanes: Bool {
        #if os(iOS)
        return textSize.isAccessibilitySize && showsPhoneLanes
        #else
        return false
        #endif
    }

    private var header: some View {
        HStack(alignment: headerAlignment, spacing: DS.Space.s) {
            if !wideShell { title }
            if bottomBarShell, case .search = scope.place {
                Button { session.show(.inbox) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Close search")
                .accessibilityIdentifier("mail.search.close")
            }
            if feed.shown.hasDelivered && !hidesCountForLanes {
                Text(MailToastText.number(feed.shown.total.value) + (feed.shown.total.isAtLeast ? "+" : ""))
                    .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier(MailID.listCount)
            }
            #if os(iOS)
            if let progress = session.source.syncProgress { MailHeaderSyncProgress(progress: progress) }
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            if showsPhoneLanes { MessagesInboxLanePicker() }
            #endif
            #endif
            Spacer(minLength: 0)
            Button { session.compose() } label: {
                Image(systemName: "square.and.pencil")
                    #if os(iOS)
                    .font(.system(size: 20))
                    #endif
                    .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("New message")
            .disabled(!session.allowsComposing)
            .accessibilityIdentifier(MailID.compose)
            .help("New message (C)")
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
        .padding(.leading, DS.Space.l)
        .padding(.trailing, DS.Space.xs)
        #if os(iOS)
        .frame(minHeight: DS.Mail.header)
        .anchorPreference(key: ShellPageHeaderBounds.self, value: .bounds) { bounds in
            bottomBarShell ? [.mail: bounds] : [:]
        }
        #else
        .frame(height: DS.Mail.header)
        #endif
    }

    private var headerAlignment: VerticalAlignment {
        #if os(iOS)
        .center
        #else
        .firstTextBaseline
        #endif
    }

    @ViewBuilder private var title: some View {
        let name = Text(MailPlacesModel.title(of: scope))
            .font(titleFont).lineLimit(1)
        if arrangement.showsControl {
            name
        } else {
            Menu {
                if bottomBarShell, case .search(let expression) = scope.place {
                    MailEditSearchButton(expression: expression)
                }
                ForEach(MailPlacesModel.all) { place in
                    Button {
                        session.show(place.mailbox)
                    } label: {
                        Label(place.title, systemImage: place.mailbox == scope.mailbox ? "checkmark" : place.symbol)
                    }
                }
                if bottomBarShell, let source = session.source.liveMailSource {
                    Menu {
                        MailAccountsMenuItems(source: source, accounts: source.accounts)
                    } label: {
                        Label("Accounts", systemImage: "person.crop.circle")
                    }
                    .accessibilityIdentifier("mail.accounts")
                }
                #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                Divider()
                MessagesFilterMenuItems(session: session, scope: scope)
                #endif
            } label: {
                HStack(spacing: DS.Space.xs) {
                    name
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(MailID.placeMenu)
        }
    }

    private var titleFont: Font {
        #if os(iOS)
        if textSize.isAccessibilitySize { return .headline.weight(.bold) }
        #endif
        return bottomBarShell ? .title.weight(.bold) : .title3.weight(.semibold)
    }
}

private struct MailEmptyState: View {
    @ObservedObject var feed: MailListFeed
    let scope: MailScope
    let isSample: Bool
    var retry: () -> Void
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var inboxController = MessagesInboxController.shared
    #if os(iOS)
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    #elseif os(macOS)
    @ObservedObject private var macWhatsApp = MacWhatsAppAccount.shared
    #endif
    #endif

    var body: some View {
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if inboxController.accountScope == .whatsApp, scope.mailbox == .inbox {
            #if os(iOS)
            if !mobileWhatsApp.status.Linked {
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
            if scope.filters.contains(.unread) {
                emptyCheckmark("No unread messages")
            } else if scope.mailbox == .inbox && inboxController.lane == .secondary {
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
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared

    var body: some View {
        Picker("View", selection: $inboxController.lane) {
            ForEach(MessagesInboxLane.allCases, id: \.self) { lane in
                Text(lane.title).tag(lane)
            }
        }
        Picker("Source", selection: $inboxController.accountScope) {
            Text("All accounts").tag(MessagesAccountScope.all)
            Text("All Mail").tag(MessagesAccountScope.email)
            Text("WhatsApp").tag(MessagesAccountScope.whatsApp)
        }
        Toggle("Unread only", isOn: Binding(
            get: { scope.filters.contains(.unread) },
            set: { _ in session.switchTo(MailListModel.scope(toggling: .unread, in: scope)) }
        ))
        if !mobileWhatsApp.status.Linked {
            Button("Link WhatsApp") { mobileWhatsApp.setup = true }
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
