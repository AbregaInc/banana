#if !BANANA_PUBLIC
import SwiftUI

struct MailSection: View {
    @ObservedObject private var application = MailApplication.shared
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        let _ = RenderStats.note("MailSection")
        Group {
            if let session = application.session {
                VStack(spacing: 0) {
                    #if os(iOS)
                    if wideShell { MailWideTopRow(session: session) }
                    #endif
                    if let source = session.source as? MailLiveSource {
                        MailConnectionBar(source: source, session: session)
                    }
                    MailScreen(session: session)
                }
            } else {
                VStack(spacing: DS.Space.s) {
                    if application.failed {
                        Text("Mail couldn’t open its saved data.").font(.headline)
                        Text("Your saved data has been kept. Retry to open Mail.")
                            .foregroundStyle(.secondary)
                        Button("Retry") { application.start() }
                    } else { ProgressView("Opening Mail…") }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { application.start() }
        .modifier(GooglePermissionUpgradePrompt())
        #if os(macOS)
        .macToolbarLeading {
            if let session = application.session {
                HStack(spacing: DS.Space.s) {
                    MailPlaceTitleMenu(session: session)
                    MailShellHeaderStatus(session: session)
                }
            } else {
                PageTitleText(title: AppSection.mail.title)
            }
        }
        .macToolbarActions {
            if let session = application.session {
                MailActionsMenu(session: session)
            }
        }
        #endif
    }
}

@MainActor
final class MailAccountActions: ObservableObject {
    static let shared = MailAccountActions()
    @Published var busy = false
    @Published var failed = false

    func allow(_ account: String, source: MailLiveSource) {
        busy = true; failed = false
        Task {
            let result = await source.requestPermission(account: account)
            failed = result != .granted && result != .cancelled
            busy = false
        }
    }

    func add(source: MailLiveSource) {
        busy = true; failed = false
        Task {
            await GoogleCalendarService.shared.connect()
            source.checkNow(); busy = false
        }
    }
}

struct MailAccountsMenuItems: View {
    let source: any MailSource
    let accounts: [MailAccount]

    var body: some View {
        let live = source as? MailLiveSource
        let isOnline = live != nil ? NetworkMonitor.shared.isOnline : source.status.value.isOnline
        ForEach(accounts, id: \.id) { account in
            Section(account.id) {
                if account.state != .connected {
                    if let live {
                        Button("Connect") { MailAccountActions.shared.allow(account.id, source: live) }
                    }
                } else {
                    if let lastSync = account.lastSyncAt {
                        let date = lastSync.formatted(
                            date: Calendar.current.isDateInToday(lastSync) ? .omitted : .abbreviated,
                            time: .shortened)
                        Text("Last checked " + date)
                    } else {
                        Text("Connected")
                    }
                    if let text = statusText(account, isOnline: isOnline) { Text(text) }
                    #if os(macOS) && BANANA_AI
                    if live != nil { MailOvernightDraftToggle(account: account.id) }
                    #endif
                }
            }
        }
        if let live {
            Button("Add account") { MailAccountActions.shared.add(source: live) }
            Button("Check mail") { live.checkNow() }
        }
    }

    private func statusText(_ account: MailAccount, isOnline: Bool) -> String? {
        if !isOnline { return account.downloadingOlderMail ? "Older mail downloads when you’re online" : "Offline" }
        switch account.health {
        case .offline: return "Couldn’t check mail · retrying automatically"
        case .limited(let date): return "Google limit · retry after " + date.formatted(date: .omitted, time: .shortened)
        case .bytesSpent(let date): return "Download budget reached · resumes " + date.formatted(date: .abbreviated, time: .shortened)
        case .apiDisabled: return "Gmail API is disabled for this Google project"
        case .notAllowedByAdmin: return "Gmail access is blocked by your organization"
        case .wrongAccount: return "Google returned a different account · reconnect required"
        case .live, .firstSync, .catchingUp, .checking:
            if account.checkingForNewMail { return MailHeaderStatus.checking.title }
            if account.downloadingOlderMail { return "Downloading older mail…" }
            return nil
        }
    }
}

#if os(macOS) && BANANA_AI
private struct MailOvernightDraftToggle: View {
    let account: String
    @ObservedObject private var drafts = MailOvernightDraftScheduler.shared
    var body: some View {
        Toggle("Prepare reply drafts overnight", isOn: Binding(
            get: { drafts.accounts.contains(account.lowercased()) },
            set: { drafts.setEnabled($0, account: account) }))
            .help("Prepare replies for review between 10 p.m. and 6 a.m. while Banana is running on this Mac.")
    }
}
#endif

private struct MailConnectionBar: View {
    let source: MailLiveSource
    let session: MailSession
    @State private var accounts: [MailAccount] = []
    @State private var observation: MailObservation?
    @ObservedObject private var actions = MailAccountActions.shared
    @Environment(\.bottomBarShell) private var bottomBarShellOnly
    @Environment(\.wideShell) private var wideShell
    private var bottomBarShell: Bool { bottomBarShellOnly || wideShell }
    var body: some View {
        VStack(alignment: .leading, spacing: bottomBarShell ? 0 : 8) {
            if !bottomBarShell {
                HStack {
                    Spacer()
                    Menu {
                        MailAccountsMenuItems(source: source, accounts: accounts)
                    } label: {
                        Label(accounts.isEmpty ? "Connect Mail" : "Accounts", systemImage: "person.crop.circle")
                    }
                    .disabled(actions.busy)
                    .accessibilityIdentifier("mail.accounts")
                }
            }
            Group {
                MailRefusalNotice(source: source, status: source.status)
                MailRemovalNotice(source: source, status: source.status)
                MailDraftNotice(session: session, status: source.status)
                if actions.busy { ProgressView() }
                if actions.failed { Text("Mail isn’t connected. Try Connect again.").font(.caption) }
            }
            .padding(.vertical, bottomBarShell ? DS.Space.xs : 0)
        }
        .padding(.horizontal).padding(.vertical, bottomBarShell ? 0 : 8)
        .onAppear { observation = source.observeAccounts { accounts = $0 } }
        .onDisappear { observation?.cancel(); observation = nil }
    }
}

private struct MailRefusalNotice: View {
    let source: MailLiveSource
    @ObservedObject var status: MailStatus
    @State private var showsFailures = false

    var body: some View {
        Group {
            if !status.value.refused.isEmpty {
                Button {
                    showsFailures = true
                } label: {
                    Label("Some changes couldn’t reach Gmail · Review", systemImage: "exclamationmark.circle")
                }
                .accessibilityIdentifier("mail.delivery.review")
            }
        }
        .sheet(isPresented: $showsFailures) {
            MailRefusalSheet(source: source, status: status)
        }
    }
}

private struct MailRefusalSheet: View {
    let source: MailLiveSource
    @ObservedObject var status: MailStatus
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [MailRefusedChange] = []
    @State private var after: MailReceipt?
    @State private var previous: [MailReceipt?] = []
    @State private var hasMore = false
    @State private var loading = true
    @State private var failed = false
    @State private var revision = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if case .cannotSave = status.value.store {
                    Text("Mail couldn’t save the retry. The failed change has been kept.")
                        .foregroundStyle(.secondary).padding(.horizontal)
                }
                if case .unavailable = status.value.store {
                    Text("Mail needs to reopen its saved data before continuing.")
                        .foregroundStyle(.secondary).padding(.horizontal)
                    Button("Check mail") { source.checkNow() }
                }
                if loading { ProgressView("Loading saved changes…") }
                if failed {
                    Text("Saved changes couldn’t be read. Your changes have been kept.")
                    Button("Try again") { revision += 1 }
                } else if rows.isEmpty && !loading {
                    ContentUnavailableView("No failed changes on this page", systemImage: "checkmark.circle")
                } else {
                    List(rows) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text((row.isUndo ? "Undo · " : "") + title(row.change)).font(.headline)
                            Text(row.account.isEmpty ? "Multiple accounts" : row.account).font(.caption)
                            Text("\(row.count) conversation(s): " + MailToastText.reason(for: row.failure))
                                .foregroundStyle(.secondary)
                            Button("Retry") {
                                loading = true
                                Task { await source.retryAndWait(row.receipt); revision += 1 }
                            }
                                .disabled(loading)
                                .accessibilityIdentifier("mail.delivery.retry.\(row.id)")
                        }
                        .padding(.vertical, 4)
                    }
                }
                HStack {
                    Button("Previous") {
                        after = previous.removeLast(); revision += 1
                    }.disabled(previous.isEmpty || loading)
                    Spacer()
                    Button("Next") {
                        previous.append(after); after = rows.last?.receipt; revision += 1
                    }.disabled(!hasMore || loading)
                }
                .padding(.horizontal)
            }
            .padding(.vertical)
            .navigationTitle("Changes needing attention")
            .toolbar { SheetClose { dismiss() } }
            .task(id: revision) {
                loading = true; failed = false
                do {
                    let page = try await source.refusedChanges(after: after)
                    guard !Task.isCancelled else { return }
                    rows = Array(page.prefix(50)); hasMore = page.count > 50
                    loading = false
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true; loading = false
                }
            }
            .onChange(of: status.value.refused) { _, _ in revision += 1 }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }

    private func title(_ change: MailChange) -> String {
        switch change {
        case .done: return "Archive"
        case .notDone: return "Move to Inbox"
        case .trash: return "Move to Trash"
        case .restore: return "Restore from Trash"
        case .spam: return "Mark as spam"
        case .notSpam: return "Mark as not spam"
        case .read(let value): return value ? "Mark as read" : "Mark as unread"
        case .star(let value): return value ? "Star" : "Remove star"
        case .important(let value): return value ? "Mark as important" : "Remove importance"
        case .mute(let value): return value ? "Mute" : "Unmute"
        case .label: return "Change labels"
        case .move: return "Move"
        case .snooze: return "Snooze"
        case .unsnooze: return "Unsnooze"
        }
    }
}

private struct MailScreen: View {
    let session: MailSession
    @ObservedObject private var navigation: MailNavigation
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @Environment(\.showsWorkspaceChat) private var showsWorkspaceChat

    @State private var detailsSheet: MailReaderModel?
    @State private var onScreen = false
    @State private var screenID = UUID()
    @Environment(\.scenePhase) private var scenePhase

    init(session: MailSession) {
        self.session = session
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        GeometryReader { proxy in
            let arrangement = MailArrangement.choose(width: proxy.size.width,
                                                     wantsPane: navigation.showsPane,
                                                     wantsDetails: navigation.showsDetails && !bottomBarShell && !showsWorkspaceChat,
                                                     controlColumn: !(bottomBarShell || wideShell))
            ZStack {
                MailColumns(session: session, arrangement: arrangement, scope: navigation.scope)
                    .accessibilityHidden(navigation.reader != nil)
                if let reader = navigation.reader {
                    #if os(iOS)
                    MailConversationScreen(session: session, reader: reader,
                                           inlineComposer: !arrangement.isCompact)
                        .background(Color.mailBackground)
                        .modifier(MailEdgeBack(session: session))
                    #else
                    MailConversationScreen(session: session, reader: reader,
                                           inlineComposer: !arrangement.isCompact)
                        .id(reader.id)
                        .background(Color.mailBackground)
                    #endif
                }
            }
            .environment(\.mailSession, session)
            .onChange(of: arrangement.showsPane, initial: true) { _, shows in
                session.setPaneVisible(shows)
            }
            .onChange(of: navigation.detailsAsks) { _, _ in
                let placement = arrangement.detailsPlacement(besidePage: !bottomBarShell,
                                                             readerFullWidth: navigation.reader != nil)
                switch placement {
                case .column:
                    if navigation.detailsAskToggles { session.toggleDetails() }
                    else if !navigation.showsDetails { session.toggleDetails() }
                case .sheet:
                    detailsSheet = navigation.reader ?? session.pane.reader
                }
            }
            .sheet(isPresented: sheetBinding(for: arrangement)) {
                if let composer = navigation.composer {
                    MailComposerSheet(session: session, model: composer)
                }
            }
        }
        .background(Color.mailBackground)
        .sheet(isPresented: Binding(get: { detailsSheet != nil }, set: { if !$0 { detailsSheet = nil } })) {
            if let reader = detailsSheet { MailDetailsSheet(reader: reader) }
        }
        .modifier(MailSnoozeSheetHost(session: session, navigation: navigation))
        .modifier(MailSenderBlockHost(session: session, navigation: navigation))
        .onAppear {
            onScreen = true
            session.enter(screen: screenID)
            session.finishLaunch()
        }
        .onDisappear { onScreen = false; session.leave(screen: screenID) }
        #if os(iOS)
        .onChange(of: scenePhase) { _, phase in
            guard onScreen else { return }
            if phase == .background { session.leave(screen: screenID) } else if phase == .active { session.enter(screen: screenID) }
        }
        #endif
    }

    private func sheetBinding(for arrangement: MailArrangement) -> Binding<Bool> {
        let needsSheet: Bool
        if bottomBarShell || wideShell {
            needsSheet = false
        } else if let composer = navigation.composer {
            needsSheet = composer.host == nil ? !arrangement.showsPane : arrangement.isCompact
        } else {
            needsSheet = false
        }
        return Binding(get: { needsSheet }, set: { shown in
            if !shown { session.closeComposer() }
        })
    }
}

private struct MailColumns: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell

    var body: some View {
        VStack(spacing: 0) {
            if session.isSample && !bottomBarShell && !wideShell { MailSampleNote(); MailDivider(axis: .horizontal) }
            #if os(iOS)
            if bottomBarShell && arrangement.showsPane { MailShellTopRow(session: session, scope: scope) }
            #endif
            HStack(spacing: 0) {
                if arrangement.showsControl {
                    MailControlColumn(session: session, places: session.places, navigation: session.navigation)
                        .frame(width: MailArrangement.controlWidth)
                    MailDivider(axis: .vertical)
                }
                listColumn
                if arrangement.showsPane {
                    MailDivider(axis: .vertical)
                    MailReadingPane(session: session, pane: session.pane, navigation: session.navigation,
                                    arrangement: arrangement)
                        .frame(maxWidth: .infinity)
                    if arrangement.showsDetails {
                        MailDivider(axis: .vertical)
                        MailDetailsColumn(pane: session.pane)
                            .frame(width: MailArrangement.detailsWidth)
                    }
                }
            }
        }
    }

    @ViewBuilder private var listColumn: some View {
        let column = MailListColumn(session: session, arrangement: arrangement, scope: scope)
        if arrangement.showsPane {
            column.frame(width: MailArrangement.listWidth)
        } else {
            column.frame(maxWidth: .infinity)
        }
    }
}

private struct MailSampleNote: View {
    var body: some View {
        Text("Sample mail \u{2014} not connected to Gmail yet. Changes reset when Banana relaunches, except scheduled messages.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DS.Space.l)
            .padding(.vertical, DS.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier(MailID.sampleNote)
    }
}

struct MailDivider: View {
    let axis: Axis

    var body: some View {
        switch axis {
        case .horizontal: DS.Palette.separator.frame(height: 1)
        case .vertical: DS.Palette.separator.frame(width: 1)
        }
    }
}

extension Color {
    static var mailBackground: Color {
        #if os(iOS)
        Color(.systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

#endif
