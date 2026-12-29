#if !BANANA_PUBLIC
import SwiftUI
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import GameController
#endif

struct MailSection: View {
    @ObservedObject private var application = MailApplication.shared
    @Environment(\.wideShell) private var wideShell
    #if os(iOS)
    @Environment(\.verticalBarShell) private var verticalBarShell
    #endif
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @ObservedObject private var inboxController = MessagesInboxController.shared
    @State private var refreshScope: MailScope?
    #if os(iOS)
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sectionInFront) private var sectionInFront

    private struct InboxRequest: Equatable {
        let mode: MessagesInboxRefresh
        let unreadOnly: Bool
    }

    private var inboxRequest: InboxRequest? {
        let mode = MessagesInboxRefresh.mode(
            active: scenePhase == .active, visible: sectionInFront, enabled: featureAccess.whatsAppAvailable,
            scope: inboxController.accountScope, direct: mobileWhatsApp.hasSavedSession,
            paired: mobileWhatsApp.isPairedToMac
        )
        return mode.map { InboxRequest(mode: $0, unreadOnly: wantsWhatsAppUnreadRefresh) }
    }

    #endif
    private var wantsWhatsAppUnreadRefresh: Bool {
        guard featureAccess.whatsAppAvailable else { return false }
        guard let scope = refreshScope ?? application.session?.navigation.scope else { return false }
        return inboxController.filter(for: scope).hidesReadWhatsApp(scopeHasUnread: scope.filters.contains(.unread))
            && inboxController.accountScope != .email
    }
    #endif

    var body: some View {
        let _ = RenderStats.note("MailSection")
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        let request = inboxRequest
        #endif
        Group {
            if let session = application.session {
                VStack(spacing: 0) {
                    #if os(iOS)
                    if wideShell { MailWideTopRow(session: session, navigation: session.navigation) }
                    #endif
                    if let source = session.source.liveMailSource {
                        MailConnectionBar(source: source, session: session)
                    }
                    MailScreen(session: session)
                        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                        .onReceive(session.navigation.$scope) { refreshScope = $0 }
                        #endif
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
        #if os(iOS)
        .pageNavigationTitle(AppSection.mail.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(verticalBarShell ? .automatic : .hidden, for: .navigationBar)
        #endif
        .task { application.start() }
        .modifier(GooglePermissionUpgradePrompt())
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .sheet(isPresented: Binding(get: { featureAccess.whatsAppAvailable && mobileWhatsApp.setup },
                                    set: { mobileWhatsApp.setup = $0 })) {
            MobileWhatsAppSetup()
        }
        .task(id: request) {
            guard let request else { return }
            if request.mode == .relay { mobileWhatsApp.startHubSync() }
            while !Task.isCancelled {
                try? await mobileWhatsApp.refresh(unread: request.unreadOnly, limit: 50, polling: true)
                do { try await Task.sleep(for: request.mode.interval, tolerance: .milliseconds(300)) } catch { return }
            }
        }
        #elseif os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .modifier(MailSectionMacWhatsAppBridge(enabled: featureAccess.whatsAppAvailable,
                                              unreadOnly: wantsWhatsAppUnreadRefresh))
        #endif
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
            if let session = application.session { MailActionsMenu(session: session) }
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
    @ObservedObject var backfill = MessagesBackfill.shared

    var body: some View {
        let live = source.liveMailSource
        let isOnline = live != nil ? NetworkMonitor.shared.isOnline : source.status.value.isOnline
        ForEach(accounts, id: \.id) { account in
            Section(account.id) {
                if account.state != .connected {
                    if let live {
                        Button("Connect") { MailAccountActions.shared.allow(account.id, source: live) }
                    }
                } else {
                    Text(MailAccountStatus.checked(account))
                    if let text = MailAccountStatus.detail(account, isOnline: isOnline) { Text(text) }
                    #if os(macOS) && BANANA_AI
                    if live != nil { MailOvernightDraftToggle(account: account.id) }
                    #endif
                }
            }
        }
        if let line = backfill.line {
            Section("WhatsApp") { Text(line) }
        }
        if let live {
            #if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            MessagesAddAccountMenu(source: live)
            #elseif os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            MobileMessagesAddAccountMenu(source: live)
            #else
            Button("Add account") { MailAccountActions.shared.add(source: live) }
            #endif
            Button("Check mail") { live.checkNow() }
        }
    }
}

#if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
private struct MobileMessagesAddAccountMenu: View {
    let source: MailLiveSource
    @ObservedObject private var account = MobileWhatsApp.shared
    @ObservedObject private var featureAccess = FeatureAccessStore.shared

    var body: some View {
        if featureAccess.whatsAppAvailable {
            Menu("Add account") {
                Button("Google") { MailAccountActions.shared.add(source: source) }
                Button("WhatsApp") { account.setup = true }
            }
        } else {
            Button("Add account") { MailAccountActions.shared.add(source: source) }
        }
    }
}
#endif

#if os(macOS) && BANANA_AI
private struct MailOvernightDraftToggle: View {
    let account: String
    @ObservedObject private var drafts = MailOvernightDraftScheduler.shared
    var body: some View {
        Toggle("Prepare reply drafts overnight", isOn: Binding(
            get: { drafts.isEnabled(for: account) },
            set: { drafts.setEnabled($0, account: account) }))
            .help("Prepare replies for review between 10 p.m. and 6 a.m. while Banana is running on this Mac and sync them to Gmail.")
    }
}

private struct MailOvernightRunNotice: View {
    let source: MailLiveSource
    let session: MailSession
    let accounts: [MailAccount]
    @ObservedObject var navigation: MailNavigation
    @ObservedObject private var drafts = MailOvernightDraftScheduler.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var reviews: [MailOvernightReview] = []
    @State private var revision = 0
    @State private var failed = false
    @State private var showing = false
    @State private var opening: MailOvernightReview?

    private struct Request: Equatable {
        let source: ObjectIdentifier
        let scope: String?
        let accounts: [String]
        let revision: Int
    }

    var body: some View {
        let enabled = MailHeaderStatus.scopedAccounts(from: accounts, scope: navigation.scope)
            .filter { $0.state == .connected && drafts.isEnabled(for: $0.id) }.map(\.id)
        let request = Request(source: ObjectIdentifier(source), scope: source.draftContext, accounts: enabled, revision: revision)
        let current = reviews.filter { enabled.contains($0.id.account) && $0.record.scope == request.scope }
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if let first = current.first {
                let count = current.filter { $0.kind == .questions }.count
                HStack(spacing: DS.Space.s) {
                    Button {
                        if current.count == 1 { opening = first } else { showing = true }
                    } label: {
                        Label(MailOvernightReview.actionTitle(replies: count, notes: current.count - count),
                              systemImage: count == 0 ? "note.text" : "questionmark.bubble")
                    }
                    .disabled(opening != nil)
                    .accessibilityIdentifier(MailID.overnightReview)
                    .popover(isPresented: $showing) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: DS.Space.s) {
                                section("Needs your answer", items: current.filter { $0.kind == .questions })
                                section("Notes", items: current.filter { $0.kind == .note })
                            }
                            .padding()
                        }
                        .frame(width: 400, height: 360)
                    }
                    if opening != nil { ProgressView().controlSize(.small) }
                    if current.count == 1 {
                        Text(first.preview).lineLimit(1).foregroundStyle(.secondary).help(first.title)
                    } else if count > 0, count < current.count {
                        Text(current.count - count == 1 ? "1 note" : "\(current.count - count) notes").foregroundStyle(.secondary)
                    }
                }
            }
            if failed {
                Button("Couldn’t load overnight replies. Retry") { revision &+= 1 }
            }
            status
        }
        .task(id: request) {
            do {
                let loaded = try await MailOvernightReview.pending(in: source, accounts: enabled)
                try Task.checkCancellation()
                reviews = loaded
                failed = false
                if loaded.isEmpty { showing = false }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .onReceive(source.overnightReviewChanges) { changed in
            if let changed, !reviews.contains(where: { changed.contains($0.id) }) { return }
            revision &+= 1
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { revision &+= 1 }
        }
        .task(id: opening) {
            guard let item = opening else { return }
            await session.openOvernightReview(item)
            opening = nil
        }
    }

    @ViewBuilder private func section(_ title: String, items: [MailOvernightReview]) -> some View {
        if !items.isEmpty {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(items) { item in
                Button {
                    showing = false
                    opening = item
                } label: {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        Text(item.title).fontWeight(.medium).lineLimit(1)
                        Text(item.preview).lineLimit(3)
                        Text(item.id.account).font(.caption).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(MailID.overnightReviewItem)
                Divider()
            }
        }
    }

    @ViewBuilder private var status: some View {
        if let summary = drafts.visibleRunSummary, let text = summary.deliveryStatusText {
            HStack(spacing: DS.Space.s) {
                Image(systemName: summary.hasFailures ? "exclamationmark.triangle.fill" : "sparkles")
                    .foregroundStyle(summary.hasFailures ? DS.Palette.warning : DS.Palette.accent)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.caption)
                    .foregroundStyle(summary.hasFailures ? .primary : .secondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button { drafts.dismissRunSummary() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss overnight status")
                .accessibilityIdentifier(MailID.overnightRunDismiss)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(MailID.overnightRunStatus)
        }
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
                #if os(macOS) && BANANA_AI
                MailOvernightRunNotice(source: source, session: session, accounts: accounts, navigation: session.navigation)
                #endif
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
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.showsWorkspaceChat) private var showsWorkspaceChat
    #if os(iOS)
    @Environment(\.sectionInFront) private var sectionInFront
    #endif

    @State private var detailsSheet: MailReaderModel?
    @State private var invitationDay: MailInvitationDay?
    @State private var composerHost: MailConversationID?
    @State private var onScreen = false
    @State private var screenID = UUID()
    @Environment(\.scenePhase) private var scenePhase
    #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    #endif
    #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @ObservedObject private var mobileWhatsApp = MobileWhatsApp.shared
    @State private var contactCard: EntityCardRequest?
    @State private var whatsAppAnchor: String?
    @FocusState private var keyboardFocused: Bool
    @State private var hardwareKeyboard = Self.hardwareKeyboardAttached

    private static var hardwareKeyboardAttached: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--no-hardware-keyboard") { return false }
        #endif
        return GCKeyboard.coalesced != nil
    }

    private func takeKeyFocus(inFront: Bool) {
        if MailKeyFocus.takes(inFront: inFront, typing: UIResponder.isTyping, hardwareKeyboard: hardwareKeyboard) {
            keyboardFocused = true
        }
    }

    private func handleMailKey(_ press: KeyPress) -> KeyPress.Result {
        guard sectionInFront, scenePhase == .active, navigation.composer == nil, !UIResponder.isTyping else { return .ignored }
        if press.modifiers == .command, press.characters == "[" {
            guard session.canGoBack else { return .ignored }
            session.goBack()
            return .handled
        }
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        let key: MailKey
        switch press.key {
        case .upArrow: key = .up
        case .downArrow: key = .down
        case .leftArrow: key = .left
        case .rightArrow: key = .right
        case .return: key = .returnKey
        case .escape: key = .escape
        default:
            let text = press.characters.lowercased()
            guard text.count == 1, let character = text.first else { return .ignored }
            key = .character(character)
        }
        return session.handle(key, shift: press.modifiers.contains(.shift), isRepeat: press.phase == .repeat) ? .handled : .ignored
    }
    #endif

    init(session: MailSession) {
        self.session = session
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        GeometryReader { proxy in
            #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            let sidebar = !wideShell && (!bottomBarShell || (featureAccess.whatsAppAvailable && proxy.size.width >= 960))
            #else
            let sidebar = !(bottomBarShell || wideShell)
            #endif
            let arrangement = MailArrangement.choose(width: proxy.size.width,
                                                     wantsPane: navigation.showsPane,
                                                     wantsDetails: navigation.showsDetails && !bottomBarShell && !showsWorkspaceChat,
                                                     controlColumn: sidebar,
                                                     accessibilityText: textSize.isAccessibilitySize)
            let canInspectDay = arrangement.detailsPlacement(besidePage: !showsWorkspaceChat,
                                                            readerFullWidth: navigation.open != nil) == .column
            ZStack {
                MailColumns(session: session, arrangement: arrangement, scope: navigation.scope,
                            invitationDay: $invitationDay)
                    .environment(\.mailDayInspector, canInspectDay ? $invitationDay : nil)
                    .accessibilityHidden(navigation.open != nil)
                    .allowsHitTesting(navigation.open == nil)
                #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
                if featureAccess.whatsAppAvailable, let whatsAppID = navigation.openWhatsApp {
                    MailWhatsAppConversationScreen(session: session, id: whatsAppID, anchor: whatsAppAnchorBinding)
                        .id(whatsAppID)
                        .background(Color.mailBackground)
                        #if os(iOS)
                        .onAppear { ShellChrome.shared.setMailChat(open: true) }
                        .onDisappear { ShellChrome.shared.setMailChat(open: false) }
                        #endif
                } else if let reader = navigation.reader {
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
                #else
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
                #endif
            }
            #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
            .environment(\.openEntityCard) { contactCard = $0 }
            .background {
                Color.clear
                    .sheet(item: $contactCard) { request in
                        MobileEntityCard(reference: request.reference, email: request.email, showDetails: request.showDetails, chatOnScreen: request.chatOnScreen)
                    }
            }
            #endif
            .environment(\.mailSession, session)
            .onChange(of: arrangement.showsPane, initial: true) { _, shows in
                session.resizeReadingPane(visible: shows)
            }
            .onReceive(session.pane.$reader) { reader in
                if let invitationDay, invitationDay.conversation != reader?.id { self.invitationDay = nil }
            }
            .onChange(of: canInspectDay) { _, available in
                if !available { invitationDay = nil }
            }
            .onChange(of: navigation.detailsAsks) { _, _ in
                invitationDay = nil
                let placement = arrangement.detailsPlacement(besidePage: !bottomBarShell,
                                                             readerFullWidth: navigation.open != nil)
                switch placement {
                case .column:
                    if navigation.detailsAskToggles { session.toggleDetails() }
                    else if !navigation.showsDetails { session.toggleDetails() }
                case .sheet:
                    detailsSheet = navigation.reader ?? session.pane.reader
                }
            }
            .background {
                if let composer = navigation.composer {
                    MailComposerHostObserver(composer: composer, host: $composerHost)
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
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .focusable(hardwareKeyboard)
        .focusEffectDisabled()
        .focused($keyboardFocused)
        .onKeyPress(phases: [.down, .repeat], action: handleMailKey)
        .onChange(of: sectionInFront, initial: true) { _, visible in
            takeKeyFocus(inFront: visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            hardwareKeyboard = Self.hardwareKeyboardAttached
            takeKeyFocus(inFront: sectionInFront)
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            hardwareKeyboard = Self.hardwareKeyboardAttached
            if !hardwareKeyboard { keyboardFocused = false }
        }
        #endif
        .onAppear {
            onScreen = true
            #if os(iOS)
            if sectionInFront && scenePhase != .background {
                session.enter(screen: screenID)
            }
            #else
            session.enter(screen: screenID)
            #endif
            session.finishLaunch()
        }
        .onDisappear { onScreen = false; session.leave(screen: screenID) }
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .onChange(of: featureAccess.whatsAppAvailable) { _, allowed in
            if !allowed, navigation.openWhatsApp != nil {
                session.close()
            }
        }
        #endif
        #if os(iOS)
        .onChange(of: sectionInFront) { _, inFront in
            guard onScreen else { return }
            if inFront && scenePhase != .background {
                if !session.enter(screen: screenID) { session.source.checkNow() }
            } else if !inFront {
                session.leave(screen: screenID)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard onScreen else { return }
            if phase == .background {
                session.leave(screen: screenID)
            } else if phase == .active && sectionInFront {
                if !session.enter(screen: screenID) { session.source.checkNow() }
            }
        }
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        .task(id: mobileWhatsApp.destination) {
            guard let destination = mobileWhatsApp.destination else { return }
            switch destination {
            case let .chat(chat, message):
                guard featureAccess.whatsAppAvailable else {
                    mobileWhatsApp.destination = nil
                    return
                }
                whatsAppAnchor = message
                let owner = mobileWhatsApp.ownerAccount ?? "mobile"
                session.send(.openExternal(.whatsApp(account: owner, chat: chat.id)))
            case let .mail(id):
                session.openFromPush(id)
            case let .mailResults(words):
                let expression = LiveFilterParser.parse(words, scope: "mail").searchExpression
                session.search(MailScope(place: .search(expression)), emailOnly: true)
            }
            mobileWhatsApp.destination = nil
        }
        #endif
        #elseif os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard onScreen else { return }
            if !session.enter(screen: screenID) { session.source.checkNow() }
        }
        #endif
    }

    #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    private var whatsAppAnchorBinding: Binding<String?> { $whatsAppAnchor }
    #else
    private var whatsAppAnchorBinding: Binding<String?> { .constant(nil) }
    #endif

    private func sheetBinding(for arrangement: MailArrangement) -> Binding<Bool> {
        let _ = composerHost
        let needsSheet: Bool
        if bottomBarShell || wideShell {
            needsSheet = false
        } else if let composer = navigation.composer {
            needsSheet = composer.host == nil ? !arrangement.showsPane : arrangement.isCompact
        } else {
            needsSheet = false
        }
        let current = navigation.composer
        return Binding(get: { needsSheet }, set: { shown in
            if !shown, needsSheet, navigation.composer === current { session.requestCloseComposer() }
        })
    }
}

private struct MailComposerHostObserver: View {
    @ObservedObject var composer: MailComposerModel
    @Binding var host: MailConversationID?

    var body: some View {
        Color.clear
            .onChange(of: composer.host, initial: true) { _, value in host = value }
    }
}

private struct MailColumns: View {
    let session: MailSession
    let arrangement: MailArrangement
    let scope: MailScope
    @Binding var invitationDay: MailInvitationDay?
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @Environment(\.verticalBarShell) private var verticalBarShell

    var body: some View {
        VStack(spacing: 0) {
            if session.isSample && !bottomBarShell && !wideShell { MailSampleNote(); MailDivider(axis: .horizontal) }
            #if os(iOS)
            if bottomBarShell && arrangement.showsPane && !verticalBarShell { MailShellTopRow(session: session, scope: scope) }
            #endif
            HStack(spacing: 0) {
                if arrangement.showsControl {
                    MailControlColumn(session: session, places: session.places, navigation: session.navigation)
                        .frame(width: MailArrangement.controlWidth)
                        .overlay(alignment: .trailing) { MailDivider(axis: .vertical) }
                }
                listColumn
                    .overlay(alignment: .trailing) {
                        if arrangement.showsPane { MailDivider(axis: .vertical) }
                    }
                if arrangement.showsPane {
                    MailReadingPane(session: session, pane: session.pane, navigation: session.navigation,
                                    arrangement: arrangement)
                        .frame(maxWidth: .infinity)
                    if let day = invitationDay, arrangement.canShowDetails {
                        MailInviteAvailability(invitation: day) { invitationDay = nil }
                            .id(day.id)
                            .frame(width: MailArrangement.detailsWidth)
                            .overlay(alignment: .leading) { MailDivider(axis: .vertical) }
                    } else if arrangement.showsDetails {
                        MailDetailsColumn(pane: session.pane)
                            .frame(width: MailArrangement.detailsWidth)
                            .overlay(alignment: .leading) { MailDivider(axis: .vertical) }
                    }
                }
            }
        }
    }

    private var listColumn: some View {
        MailListColumn(session: session, arrangement: arrangement, scope: scope)
            .frame(maxWidth: arrangement.showsPane ? MailArrangement.listWidth : .infinity)
            .frame(width: arrangement.showsPane ? MailArrangement.listWidth : nil)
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

#if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
extension MailSession {
    func whatsAppChat(for id: MailConversationID) -> WhatsAppChat {
        #if os(iOS)
        let account = MobileWhatsApp.shared
        #elseif os(macOS)
        let account = MacWhatsAppAccount.shared
        #endif
        let jid = id.whatsAppChatJID ?? id.thread
        #if os(iOS)
        if let found = account.chats.first(where: { $0.id == jid }) ?? account.startedChat(jid, owner: id.whatsAppOwner) { return found }
        #elseif os(macOS)
        if let found = account.chats.first(where: { $0.id == jid })
            ?? account.unreadChats.first(where: { $0.id == jid })
            ?? account.draftChats[jid] {
            return found
        }
        #endif
        let row = model.rows.first(where: { $0.id == id })
        return WhatsAppChat(
            jid: jid,
            name: row?.subject ?? jid,
            kind: jid.hasSuffix("@g.us") ? "group" : "dm",
            last_message_ts: row?.date ?? Date(),
            archived: row?.inInbox == false,
            unread: row?.isUnread ?? false
        )
    }
}

struct MailWhatsAppConversationScreen: View {
    let session: MailSession
    let id: MailConversationID
    @Binding var anchor: String?
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.verticalBarShell) private var verticalBarShell

    #if os(iOS)
    @ObservedObject private var account = MobileWhatsApp.shared
    #elseif os(macOS)
    @ObservedObject private var account = MacWhatsAppAccount.shared
    #endif

    private var chat: WhatsAppChat { session.whatsAppChat(for: id) }

    private var chatTitle: String {
        #if os(iOS) || os(macOS)
        account.names.title(chat)
        #else
        chat.name
        #endif
    }

    @ViewBuilder private var titleView: some View {
        #if os(iOS)
        let jid = account.names.key(chat.id)
        let label = HStack(spacing: DS.Space.s) {
            MobileWhatsAppPortrait(jid: jid, size: DS.Row.iconTile) {
                Monogram(initial: MailFace.initial(name: chatTitle, address: jid), hue: MailFace.hue(jid), size: DS.Row.iconTile)
            }
            .accessibilityHidden(true)
            Text(chatTitle).font(.headline).lineLimit(1)
        }
        if let ref = EntityReference.whatsAppChat(jid, name: chatTitle) {
            EntityNameButton(reference: ref) { label }
                .environment(\.whatsAppChatOnScreen, chat.id)
        } else {
            label
        }
        #else
        Text(chatTitle).font(.headline).lineLimit(1)
        #endif
    }

    @ViewBuilder private var menuItems: some View {
        Button(chat.unread ? "Mark read" : "Mark unread") { session.act(.toggleRead, on: id) }
            .disabled(!session.canPerform(.toggleRead, on: id))
        let archive: MailAction = chat.archived ? .notDone : .done
        Button(chat.archived ? "Unarchive" : "Archive") { session.act(archive, on: id) }
            .disabled(!session.canPerform(archive, on: id))
        Button("Snooze") { session.askToSnooze(id) }
    }

    private var headerRow: some View {
        HStack(spacing: DS.Space.s) {
            Button { session.close() } label: {
                Label(MailPlacesModel.title(of: session.scope), systemImage: "chevron.backward")
                    .lineLimit(1)
                    .frame(minHeight: DS.Row.minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier(MailID.back)
            Spacer(minLength: 0)
            titleView
            Spacer(minLength: 0)
            PageMenu { menuItems } label: {
                Image(systemName: "ellipsis")
                    .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("More")
        }
        .padding(.horizontal, DS.Space.m)
        .frame(minHeight: DS.Mail.header)
    }

    #if os(iOS)
    private var barRow: some View {
        Color.clear.frame(height: 0).toolbar {
            ToolbarItem(placement: .principal) { titleView }
                .horizontalBarOnly()
            ToolbarItem(placement: .topBarTrailing) {
                Button { session.close() } label: {
                    Label(MailPlacesModel.title(of: session.scope), systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                }
                .accessibilityIdentifier(MailID.back)
            }
            .sideBarRole(.back)
            ToolbarItem(placement: .topBarTrailing) {
                PageMenu { menuItems } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("More")
            }
            .sideBarRole(.other)
        }
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if bottomBarShell && verticalBarShell { barRow } else { headerRow }
            #else
            headerRow
            #endif
            if !bottomBarShell { MailDivider(axis: .horizontal) }
            #if os(iOS)
            MobileWhatsAppReader(owner: id.whatsAppOwner ?? "", chat: chat, anchor: $anchor, replyRequests: session.whatsAppReplyRequests(for: id), onReading: { session.noteConversationBeingRead(id) }, onMarkRead: { session.noteConversationRead(id) })
                .id(id)
            #elseif os(macOS)
            WhatsAppConversationView(account: account, accountID: id.whatsAppOwner ?? account.accountID ?? "", chat: chat, replyRequests: session.whatsAppReplyRequests(for: id), onReading: { session.noteConversationBeingRead(id) }, onMarkRead: { session.noteConversationRead(id) })
                .id(id)
                .onAppear { account.selected = chat }
                .onChange(of: id) { _, _ in account.selected = chat }
                .onDisappear { if account.selected?.id == chat.id { account.selected = nil } }
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.conversation)
    }
}
#endif

extension Color {
    static var mailBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
@MainActor
private struct MailSectionMacWhatsAppBridge: ViewModifier {
    let enabled: Bool
    let unreadOnly: Bool

    private struct Projection: Equatable {
        let accountID: String?
        let listLimit: Int
        let readRevision: Int
        let portraitSessionID: String?

        @MainActor
        static func current() -> Projection {
            let account = MacWhatsAppAccount.shared
            return Projection(
                accountID: account.accountID,
                listLimit: account.listLimit,
                readRevision: account.readRevision,
                portraitSessionID: account.portraitSessionID
            )
        }
    }

    @State private var projection = Projection.current()

    func body(content: Content) -> some View {
        content
            .environment(\.whatsAppDirectory, enabled ? MacWhatsAppAccount.shared : nil)
            .environment(\.whatsAppPhotoSession, enabled ? projection.portraitSessionID : nil)
            .onReceive(MacWhatsAppAccount.shared.objectWillChange) { _ in
                Task { @MainActor in
                    let next = Projection.current()
                    if next != projection { projection = next }
                }
            }
            .task(id: enabled) {
                if enabled { MacWhatsAppAccount.shared.resume() }
            }
            .task(id: "\(enabled)-\(projection.accountID ?? "")-\(projection.listLimit)-\(unreadOnly)-\(projection.readRevision)") {
                guard enabled, let id = projection.accountID else { return }
                var first = true
                while !Task.isCancelled {
                    await MacWhatsAppAccount.shared.refresh(account: id, force: first, unreadOnly: unreadOnly)
                    first = false
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                }
            }
    }
}
#endif

#endif
