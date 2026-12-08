#if !BANANA_PUBLIC
import SwiftUI

struct MailPlaceTitleMenu: View {
    let session: MailSession
    let font: Font?
    @ObservedObject var navigation: MailNavigation
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?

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
        if session.source is MailLiveSource { return true }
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

    var body: some View {
        Menu {
            Section {
                Button { session.reply(.reply) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
                Button { session.reply(.replyAll) } label: { Label("Reply to all", systemImage: "arrowshape.turn.up.left.2") }
                Button { session.reply(.forward) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
            }
            .disabled(!session.allowsComposing)
            Section {
                Button { session.act(.done) } label: { Label("Archive", systemImage: "checkmark") }
                    .disabled(!session.canPerform(.done))
                Button { session.act(.toggleStar) } label: { Label("Star", systemImage: "star") }
                    .disabled(!session.canPerform(.toggleStar))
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
    }
}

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
            MailShellHeaderStatus(session: session)
            ShellToolbarField()
            if ShellAssistant.isAvailable {
                ShellAIButton()
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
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
