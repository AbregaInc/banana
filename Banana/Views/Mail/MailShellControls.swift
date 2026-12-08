#if !BANANA_PUBLIC
import SwiftUI

struct MailPlaceTitleMenu: View {
    let session: MailSession
    @ObservedObject var navigation: MailNavigation

    init(session: MailSession) {
        self.session = session
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        PageTitleMenu(title: MailPlacesModel.title(of: navigation.scope), identifier: MailID.placeMenu) {
            if case .search(let expression) = navigation.scope.place {
                MailEditSearchButton(expression: expression)
            }
            ForEach(MailPlacesModel.all) { place in
                Button { session.show(place.mailbox) } label: {
                    Label(place.title, systemImage: place.mailbox == navigation.scope.mailbox ? "checkmark" : place.symbol)
                }
            }
            if let source = session.source as? MailLiveSource {
                Menu {
                    MailAccountsMenuItems(source: source, accounts: source.accounts)
                } label: {
                    Label("Accounts", systemImage: "person.crop.circle")
                }
                .accessibilityIdentifier("mail.accounts")
            }
        }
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

    var body: some View {
        HStack(spacing: DS.Space.s) {
            MailPlaceTitleMenu(session: session)
            MailFeedCount(feed: session.feed)
            if let progress = session.source.syncProgress { MailHeaderSyncProgress(progress: progress) }
            Spacer(minLength: DS.Space.m)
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

private struct MailFeedCount: View {
    @ObservedObject var feed: MailListFeed

    var body: some View {
        if feed.shown.hasDelivered {
            Text(MailToastText.number(feed.shown.total.value) + (feed.shown.total.isAtLeast ? "+" : ""))
                .font(.title3).monospacedDigit().foregroundStyle(.secondary)
                .accessibilityIdentifier(MailID.listCount)
        }
    }
}

struct MailWideTopRow: View {
    let session: MailSession

    var body: some View {
        HStack(spacing: DS.Space.m) {
            MailPlaceTitleMenu(session: session)
                .padding(.horizontal, DS.Space.s)
                .frame(minHeight: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
            Spacer(minLength: DS.Space.m)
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
