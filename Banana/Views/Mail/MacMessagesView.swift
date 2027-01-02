#if os(macOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
import CoreImage.CIFilterBuiltins
import SwiftUI
import Combine
import UniformTypeIdentifiers
import QuickLook
import Contacts
import ContactsUI

struct MessagesAddAccountMenu: View {
    let source: MailLiveSource
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var account = MacWhatsAppAccount.shared
    @ObservedObject private var featureAccess = FeatureAccessStore.shared

    var body: some View {
        Button("Add Google Account\u{2026}") {
            MailAccountActions.shared.add(source: source)
        }
        if featureAccess.whatsAppAvailable && account.accountID == nil {
            Button("Link WhatsApp\u{2026}") {
                openWindow(id: WhatsAppSetupWindow.id)
            }
        }
    }
}

struct WhatsAppSettingsSection: View {
    var showsHistoryNotice = true
    @ObservedObject private var account = MacWhatsAppAccount.shared
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @State private var confirmDisconnect = false

    var body: some View {
        if featureAccess.whatsAppAvailable {
            Section("WhatsApp") {
                if account.accountID == nil {
                    Button("Add WhatsApp account") { openWindow(id: WhatsAppSetupWindow.id) }
                } else {
                    LabeledContent(
                        "WhatsApp account",
                        value: statusLabel
                    )
                    if account.connection == .revoked {
                        Button("Reconnect WhatsApp") { openWindow(id: WhatsAppSetupWindow.id) }
                    } else if account.connection == .failed {
                        Button("Retry WhatsApp sync") { account.startConnection() }
                    } else {
                        Toggle("Encrypted cloud sync", isOn: $settings.whatsAppCloudSyncEnabled)
                        if settings.whatsAppCloudSyncEnabled {
                            if showsHistoryNotice { CloudHistoryNotice() }
                        } else {
                            LabeledContent("Phone & iPad access", value: "Direct from Mac only")
                        }
                        if account.desktopAccessNeeded {
                            Button("Allow Desktop history import…") { account.chooseDesktopHistoryFolder() }
                        }
                    }
                    Button("Disconnect WhatsApp", role: .destructive) { confirmDisconnect = true }
                }
            }
            .confirmationDialog("Disconnect WhatsApp from this Mac?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect WhatsApp", role: .destructive) { MacWhatsAppRelayHost.shared.disconnectAccount() }
                Button("Cancel", role: .cancel) {}
            }
            .task {
                account.resume()
                MacWhatsAppRelayHost.shared.start()
            }
        }
    }

    private var statusLabel: String {
        switch account.connection {
        case .online: "Connected"
        case .offline: "Offline"
        case .revoked: "Signed out"
        case .failed: "Sync stopped"
        case .idle, .linking: "Connecting…"
        case .qr: "Waiting for scan"
        }
    }
}

struct WhatsAppSetupWindow: View {
    static let id = "whatsapp-account-setup"
    @ObservedObject private var account = MacWhatsAppAccount.shared
    @ObservedObject private var featureAccess = FeatureAccessStore.shared
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        if featureAccess.whatsAppAvailable {
            WhatsAppLinkView(account: account, retry: account.startConnection, cancel: close)
                .frame(width: 420, height: 440)
                .onAppear { account.startConnection() }
                .onChange(of: account.connection) { _, state in
                    if state == .online { close() }
                }
                .onChange(of: account.accountID) { _, id in
                    if id != nil { close() }
                }
                .onChange(of: featureAccess.whatsAppAvailable) { _, allowed in
                    if !allowed { close() }
                }
                .onDisappear {
                    if account.isPairing { account.cancelPairing(returnToInbox: false) }
                }
        } else {
            EmptyView().onAppear { close() }
        }
    }

    private func close() { dismissWindow(id: Self.id) }
}

struct WhatsAppLinkView: View {
    @ObservedObject var account: MacWhatsAppAccount

    let retry: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Link WhatsApp")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, DS.Space.xl)
            .frame(height: 48)
            Divider()
            VStack(spacing: DS.Space.l) {
                switch account.connection {
                case let .qr(code):
                    if let qr = Self.image(code) {
                        Image(decorative: qr, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 204, height: 204)
                            .padding(14)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                            }
                            .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
                    }
                    Text("Open WhatsApp on your phone, go to Linked Devices, and scan this code.")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 300)
                case .linking:
                    ProgressView()
                        .controlSize(.regular)
                    Text("Connecting to WhatsApp\u{2026}")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                default:
                    Image(systemName: "message.badge.waveform.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(DS.Palette.success)
                    VStack(spacing: DS.Space.xs) {
                        Text(account.connection == .failed ? "Couldn\u{2019}t Connect to WhatsApp" : "Connect WhatsApp on this Mac")
                            .font(.system(size: 15, weight: .semibold))
                        Text(account.connection == .failed
                             ? "Check your connection and try linking again."
                             : "Scan a QR code from WhatsApp on your phone to read and reply alongside email.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                    }
                }
            }
            .padding(DS.Space.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            MacSheetFooter {
                Button("Cancel", action: cancel)
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                if case .qr = account.connection {
                    EmptyView()
                } else if account.connection != .linking {
                    Button(account.connection == .failed ? "Try Again" : "Link WhatsApp", action: retry)
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @MainActor private static let qrContext = CIContext()
    @MainActor private static var cachedQR: (code: String, image: CGImage)?

    @MainActor private static func image(_ code: String) -> CGImage? {
        if let cached = cachedQR, cached.code == code { return cached.image }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let rendered = qrContext.createCGImage(image, from: image.extent) else { return nil }
        cachedQR = (code, rendered)
        return rendered
    }
}

private struct WhatsAppMacSheet<Content: View, Footer: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DS.Space.xl)
                .frame(height: 48)
            Divider()
            VStack(alignment: .leading, spacing: 12, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Space.xl)
            MacSheetFooter { footer() }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct WhatsAppUnconfirmedBar: View {
    let actionKind: WhatsAppReply.ActionKind
    let onUnlock: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(actionKind.unconfirmedBannerMessage)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(actionKind.unlockButtonTitle, action: onUnlock)
        }
    }
}

struct WhatsAppNewPoll: View {
    let unconfirmed: Bool
    let unconfirmedActionKind: WhatsAppReply.ActionKind
    let onUnlock: () -> Void
    let submit: (String, [String], Bool) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var options = ["",""]
    @State private var multiple = false
    @State private var sending = false
    @State private var failed = false
    private var choices: [String] { options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }

    var body: some View {
        let canSend = !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && choices.count >= 2
            && Set(choices).count == choices.count
            && !failed
            && !unconfirmed
        VStack(spacing: 0) {
            HStack {
                Text("Create Poll")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, DS.Space.xl)
            .frame(height: 48)
            Divider()
            Form {
                Section("Question") {
                    ZStack(alignment: .leading) {
                        if question.isEmpty {
                            Text("Ask a question")
                                .foregroundStyle(Color(nsColor: .placeholderTextColor))
                                .allowsHitTesting(false)
                        }
                        TextField("Question", text: $question, axis: .vertical)
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .lineLimit(1...4)
                    }
                }
                Section("Options") {
                    ForEach(options.indices, id: \.self) { i in
                        ZStack(alignment: .leading) {
                            if options[i].isEmpty {
                                Text("Option \(i + 1)")
                                    .foregroundStyle(Color(nsColor: .placeholderTextColor))
                                    .allowsHitTesting(false)
                            }
                            TextField("Option \(i + 1)", text: $options[i])
                                .labelsHidden()
                                .textFieldStyle(.plain)
                        }
                    }
                    if options.count < 12 {
                        Button {
                            options.append("")
                        } label: {
                            Label("Add Option", systemImage: "plus")
                        }
                        .buttonStyle(.secondarySmall)
                    }
                }
                Section {
                    Toggle("Allow multiple answers", isOn: $multiple)
                }
                if (failed || unconfirmed) && !sending {
                    Section {
                        WhatsAppUnconfirmedBar(actionKind: failed ? .poll : unconfirmedActionKind) {
                            failed = false
                            onUnlock()
                        }
                        .accessibilityIdentifier("whatsapp.mac.pollUnconfirmedBanner")
                    }
                }
            }
            .editingFormStyle()
            MacSheetFooter {
                Button("Cancel") { dismiss() }
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                Button("Send Poll") {
                    sending = true
                    Task {
                        failed = !(await submit(question.trimmingCharacters(in: .whitespacesAndNewlines), choices, multiple))
                        sending = false
                    }
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSend)
            }
        }
        .disabled(sending)
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: 420, height: 420)
    }
}

struct WhatsAppConversationView: View {
    @ObservedObject var account: MacWhatsAppAccount
    let accountID: String
    let chat: WhatsAppChat
    var marksRead = true
    var onReading: (() -> Void)? = nil
    var onMarkRead: (() -> Void)? = nil
    let onBack: (() -> Void)?
    let extraMenuItems: (() -> AnyView)?
    let inspectorActions: (() -> [WhatsAppInspectorAction])?
    let timerRequests: AnyPublisher<Void, Never>
    @State private var messages: [WhatsAppText] = []
    @State private var quotes: [String: WhatsAppInbox.Quote] = [:]
    @State private var reactions: [String: [String: String]] = [:]
    @State private var cursor: String?
    @State private var earlierPage: String?
    @State private var anchoredID: String?
    @State private var highlightedID: String?
    @State private var highlightTask: Task<Void, Never>?
    @State private var pendingAnchorScroll: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct PageRequest: Hashable { let refresh: Int; let cursor: String?; let limit: Int?; var retry: Int = 0; var anchor: String? = nil }
    @State private var threadLoad = WhatsAppThreadLoadState()
    @State private var historyRetryTrigger = 0
    @State private var unlockAfterRefresh: WhatsAppReply.ActionKind?
    @State private var newerRecords: [WhatsAppText] = []
    @State private var pageRecords: [WhatsAppText] = []
    private static let bottomAnchor = "__latest_anchor__"
    private static let content = "whatsapp.conversation.content"
    private static let historyPage = 50
    private struct ScrollMetrics: Equatable {
        let bottomGap: CGFloat
        let topInsetOffset: CGFloat
        let contentHeight: CGFloat
        var visibleHeight: CGFloat = 0
    }
    private final class UnreadLayout {
        var bandTop: CGFloat?
    }
    @State private var userScrolling = false
    @Environment(\.controlActiveState) private var windowActivity
    @State private var atLatest = false
    @State private var pinnedToLatest = true
    @State private var bottomPinAttempts = 0
    @State private var scrollToLatestTrigger = 0
    @State private var prependAnchor: String?
    @State private var lastScrollMetrics = ScrollMetrics(bottomGap: 0, topInsetOffset: 0, contentHeight: 0)
    @State private var unread: WhatsAppInbox.UnreadDivider?
    @State private var unreadPending = true
    @State private var holdsUnread = false
    @State private var unreadFits: Bool?
    @State private var unreadLayout = UnreadLayout()
    @State private var historyLimit: Int?
    private var defersReadForBand: Bool { unreadPending || unread?.settled == false || (holdsUnread && unreadFits != true) }
    private var readBoundary: String? {
        guard marksRead, windowActivity == .key, atLatest, earlierPage == nil, anchoredID == nil, sheet == nil, !defersReadForBand,
              account.selected?.id == chat.id,
              account.chats.contains(where: { $0.id == chat.id && $0.unread }) ||
                account.unreadChats.contains(where: { $0.id == chat.id && $0.unread }) else { return nil }
        return messages.last(where: \.isInboundReadBoundary)?.id
    }
    private var recoveryNotices: [WhatsAppRecovery.Notice] {
        account.recovery.notices.filter { account.names.key($0.chat) == account.names.key(chat.id) }
    }
    @State private var notice: String?
    @State private var items: [WhatsAppInbox.ChatItem] = []
    private enum ChatRow: Identifiable {
        case message(WhatsAppInbox.ChatItem)
        case unread(WhatsAppInbox.UnreadBand, day: Date?)
        case waiting(WhatsAppRecovery.Notice)
        case pending(WhatsAppPendingMessage)

        var id: String {
            switch self {
            case let .message(message): message.id
            case .unread: WhatsAppInbox.UnreadBand.identifier
            case let .waiting(notice): notice.id
            case let .pending(pending): pending.id
            }
        }
    }

    private var chatRows: [ChatRow] {
        let band = unread?.band
        var rows: [ChatRow] = []
        for (index, original) in items.enumerated() {
            var item = original
            if let band, band.item == item.id {
                item.startsSenderRun = true
                rows.append(.unread(band, day: item.startsDay ? item.message.Timestamp : nil))
            }
            let next = index + 1
            if let band, next < items.count, items[next].id == band.item {
                item.endsSenderRun = true
            }
            rows.append(.message(item))
        }
        if earlierPage == nil {
            let seenMessages = Set(messages.map(\.id))
            if !recoveryNotices.isEmpty {
                var seen = seenMessages
                rows += recoveryNotices.filter { seen.insert($0.id).inserted }.map(ChatRow.waiting)
            }
            rows += WhatsAppOutbox.unechoed(account.pendingMessages(in: chat.id, account: accountID), in: messages, names: account.names)
                .map(ChatRow.pending)
        }
        return rows
    }

    private enum ComposeSheet: String, Identifiable { case poll, edit, voice, voters, reactions, original, forward, contact, addOption, timer, inspector; var id: Self { self } }
    @State private var sheet: ComposeSheet?
    @State private var memberIDs: [String] = []
    @State private var rosterLoaded = false
    @State private var showsMentions = false
    @State private var memberCount: Int?
    @State private var confirmingEditDiscard = false

    @State private var sharedContact: CNContact?
    @State private var importError: String?
    @State private var destination: String?
    @State private var forwardSearch = ""
    @State private var timerSeconds: Int?
    @State private var newOption = ""
    @State private var confirmJoin = false
    @State private var confirmDelete = false
    @State private var originalID = ""
    @State private var originalError = false
    @State private var target: WhatsAppText?
    @State private var editText = ""
    @State private var editFocused = false
    @State private var editFocusRequest = 0
    @State private var savingEdit = false
    @State private var choosingFile = false
    @State private var albumURLs: [URL] = []
    @State private var albumSelection: URL?
    @State private var albumLoad: Task<Void,Never>?
    @State private var privateReply: WhatsAppPrivateReplyContext?
    private var mentionParticipants: [(id: String, name: String)] {
        guard showsMentions else { return [] }
        let ids = memberIDs.isEmpty
            ? Set(messages.map { account.names.key($0.SenderJID) }.filter(WhatsAppMention.isValidJID)).sorted()
            : memberIDs
        return ids.map { ($0, displayName($0)) }
    }

    private var sending: Bool { account.sendingThreads.contains(accountID + ":" + chat.id) }
    @State private var drafting = false
    @StateObject private var draftHolder: MacWhatsAppDraftHolder
    private var draftController: MacWhatsAppDraftController { draftHolder.controller }
    @AppStorage private var unconfirmed: Bool
    @AppStorage private var unconfirmedActionRaw: String
    private var unconfirmedActionKind: WhatsAppReply.ActionKind {
        WhatsAppReply.actionKind(from: unconfirmedActionRaw)
    }

    let replyRequests: AnyPublisher<Void, Never>

    init(account: MacWhatsAppAccount, accountID: String, chat: WhatsAppChat, replyRequests: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(), marksRead: Bool = true, onReading: (() -> Void)? = nil, onMarkRead: (() -> Void)? = nil, onBack: (() -> Void)? = nil, extraMenuItems: (() -> AnyView)? = nil, inspectorActions: (() -> [WhatsAppInspectorAction])? = nil, timerRequests: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()) {
        self.account = account
        self.accountID = accountID
        self.chat = chat
        self.replyRequests = replyRequests
        self.marksRead = marksRead
        self.onReading = onReading
        self.onMarkRead = onMarkRead
        self.onBack = onBack
        self.extraMenuItems = extraMenuItems
        self.inspectorActions = inspectorActions
        self.timerRequests = timerRequests
        let reply = WhatsAppReply(account: accountID, jid: chat.id)
        _draftHolder = StateObject(wrappedValue: MacWhatsAppDraftHolder(draftKey: reply.draftKey))
        _unconfirmed = AppStorage(wrappedValue: false, reply.pendingKey)
        _unconfirmedActionRaw = AppStorage(wrappedValue: "", reply.pendingActionKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.backward").frame(width: 24, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("mail.conversation.back")
                }
                let title = account.names.title(chat)
                let jid = account.names.key(chat.jid)
                let header = HStack(spacing: 7) {
                    WhatsAppProfilePhoto(jid: jid) {
                        Image(systemName: chat.kind == "group" ? "person.2.circle.fill" : "person.crop.circle.fill")
                            .resizable().foregroundStyle(.secondary)
                    }.frame(width: 32, height: 32).clipShape(Circle()).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title).font(.headline).lineLimit(1)
                        WhatsAppActivityLabel(activity: account.activity, online: account.connection == .online, memberCount: memberCount)
                    }
                }
                Button { sheet = .inspector } label: { header }
                    .buttonStyle(.plain)
                    .accessibilityHint("Show chat info")
                    .accessibilityIdentifier("mail.whatsApp.chatInfo")
                Spacer()
                PageMenu {
                    if let extraMenuItems {
                        extraMenuItems()
                        Divider()
                    }
                    Button("Open WhatsApp for calls…") { openNativeChat() }
                    Button("Disappearing messages…") { timerSeconds = nil; sheet = .timer }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Conversation actions")
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if let cursor {
                                Button("Earlier messages") { loadEarlier(cursor) }
                                    .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(chatRows) { row in
                                VStack(alignment: .leading, spacing: 0) {
                                    switch row {
                                    case let .waiting(notice):
                                        WhatsAppRecoveryLabel(notice: notice, online: account.connection == .online)
                                            .padding(.vertical, 14)
                                    case let .unread(band, day):
                                        unreadRow(band, day: day, proxy: proxy)
                                    case let .message(item):
                                        messageRow(item, proxy: proxy)
                                    case let .pending(pending):
                                        pendingRow(pending, proxy: proxy).padding(.top, WhatsAppTheme.turnSpacing)
                                    }
                                }
                                .id(row.id)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                        if earlierPage == nil && anchoredID == nil {
                            Color.clear.frame(height: 1).id(Self.bottomAnchor)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    .coordinateSpace(.named(Self.content))
                }
                .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
                    ScrollMetrics(
                        bottomGap: max(0, geo.contentSize.height - geo.visibleRect.maxY),
                        topInsetOffset: geo.contentOffset.y + geo.contentInsets.top,
                        contentHeight: geo.contentSize.height,
                        visibleHeight: geo.containerSize.height
                    )
                } action: { previous, metrics in
                    lastScrollMetrics = metrics
                    let nearBottom = metrics.bottomGap <= 8
                    atLatest = nearBottom
                    measureUnreadRun()
                    if userScrolling {
                        pinnedToLatest = nearBottom && earlierPage == nil && anchoredID == nil
                        if nearBottom && earlierPage == nil && anchoredID == nil {
                            bottomPinAttempts = 0
                        }
                        if metrics.topInsetOffset <= 24, anchoredID == nil, let cursor {
                            loadEarlier(cursor)
                        }
                    } else if pinnedToLatest && earlierPage == nil && anchoredID == nil {
                        if holdsUnreadAbove {
                            if metrics.contentHeight != previous.contentHeight || bottomPinAttempts < 6 {
                                bottomPinAttempts += 1
                                DispatchQueue.main.async {
                                    guard pinnedToLatest && !userScrolling && earlierPage == nil else { return }
                                    follow(proxy)
                                }
                            }
                        } else if nearBottom {
                            bottomPinAttempts = 0
                        } else if metrics.contentHeight > 0 && bottomPinAttempts < 6 {
                            bottomPinAttempts += 1
                            DispatchQueue.main.async {
                                guard pinnedToLatest && !userScrolling && earlierPage == nil else { return }
                                scrollToBottom(proxy)
                            }
                        }
                    }
                }
                .onScrollPhaseChange { _, phase in
                    userScrolling = phase == .interacting || phase == .decelerating
                    if userScrolling && holdsUnread { holdsUnread = false }
                    if !userScrolling {
                        let nearBottom = lastScrollMetrics.bottomGap <= 8
                        atLatest = nearBottom
                        if !nearBottom && earlierPage == nil && !holdsUnread {
                            pinnedToLatest = false
                        }
                    }
                }
                .overlay {
                    if chatRows.isEmpty {
                        if threadLoad.isInitialLoading {
                            ProgressView("Loading conversation\u{2026}")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .accessibilityIdentifier("whatsapp.mac.loading")
                        } else if let errorMessage = threadLoad.initialFailureMessage {
                            VStack(spacing: 12) {
                                Text(errorMessage)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                HStack(spacing: 10) {
                                    Button("Retry") { retryHistoryLoad() }
                                        .buttonStyle(.borderedProminent)
                                        .accessibilityIdentifier("whatsapp.mac.historyError.retry")
                                    Button("Dismiss") { threadLoad.dismissError(hasExistingMessages: !messages.isEmpty) }
                                        .accessibilityIdentifier("whatsapp.mac.historyError.dismiss")
                                }
                            }
                            .padding()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityIdentifier("whatsapp.mac.historyError")
                        } else if threadLoad.isEmpty {
                            Text("No messages yet")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .accessibilityIdentifier("whatsapp.mac.empty")
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if earlierPage != nil || anchoredID != nil || ((!pinnedToLatest || holdsUnread) && !atLatest && !chatRows.isEmpty) {
                        WhatsAppScrollToLatestButton {
                            jumpToLatest()
                            scrollToBottom(proxy)
                        }
                        .padding(.trailing, 14)
                        .padding(.bottom, 12)
                    }
                }
                .onChange(of: chatRows.map(\.id)) { oldIDs, newIDs in
                    if let targetID = pendingAnchorScroll,
                       let match = items.first(where: { $0.contains(messageID: targetID) }) {
                        pendingAnchorScroll = nil
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                            proxy.scrollTo(match.id, anchor: .center)
                        }
                        pulseHighlight(match.id)
                    } else if earlierPage == nil && anchoredID == nil {
                        if pinnedToLatest && !newIDs.isEmpty {
                            bottomPinAttempts = 0
                            follow(proxy)
                            DispatchQueue.main.async {
                                guard pinnedToLatest && !userScrolling && earlierPage == nil && anchoredID == nil else { return }
                                follow(proxy)
                            }
                        }
                    } else if let anchor = prependAnchor, oldIDs != newIDs, newIDs.contains(anchor) {
                        prependAnchor = nil
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                }
                .onDisappear { highlightTask?.cancel() }
                .onChange(of: unreadFits) { _, _ in
                    guard pinnedToLatest && !userScrolling && earlierPage == nil else { return }
                    bottomPinAttempts = 0
                    follow(proxy)
                }
                .onChange(of: scrollToLatestTrigger) { _, _ in
                    scrollToBottom(proxy)
                    DispatchQueue.main.async {
                        guard pinnedToLatest && !userScrolling && earlierPage == nil else { return }
                        scrollToBottom(proxy)
                    }
                }
                .defaultScrollAnchor(.bottom)
                .defaultScrollAnchor(.top, for: .alignment)
                .defaultScrollAnchor(holdsUnreadAbove ? .top : .bottom, for: .sizeChanges)
            }
            VStack(alignment: .leading, spacing: 10) {
                if let historyError = threadLoad.refreshError {
                    HStack(spacing: 10) {
                        Text(historyError)
                            .font(.callout)
                            .foregroundStyle(.red)
                        Spacer(minLength: 8)
                        Button("Retry") { retryHistoryLoad() }
                            .accessibilityIdentifier("whatsapp.mac.historyError.retry")
                        Button("Dismiss") { threadLoad.dismissError(hasExistingMessages: !messages.isEmpty) }
                            .accessibilityIdentifier("whatsapp.mac.historyError.dismiss")
                    }
                    .accessibilityIdentifier("whatsapp.mac.historyError")
                }
                if let notice { Text(notice).font(.callout) }
                if unconfirmed && !sending {
                    WhatsAppUnconfirmedBar(actionKind: unconfirmedActionKind, onUnlock: unlockUnconfirmedAction)
                        .accessibilityIdentifier("whatsapp.mac.unconfirmedBanner")
                }
                MacWhatsAppComposer(
                    controller: draftController,
                    isGroup: chat.kind == "group",
                    online: account.connection == .online,
                    sending: sending,
                    unconfirmed: unconfirmed,
                    drafting: drafting,
                    onTriggerMention: { showsMentions = true },
                    onSend: { sendDraft() },
                    onAttachmentBlockedByMentions: { notice = "Remove @mentions before attaching a file." },
                    privateReply: privateReply,
                    onCancelPrivateReply: { privateReply = nil },
                    mentionCandidates: mentionParticipants,
                    mentionsLoading: !rosterLoaded,
                    showsMentions: showsMentions,
                    onDismissMentions: { showsMentions = false }
                ) { controller in
                    Button("Draft reply") { drafting = true; Task { await suggest() } }
                        .disabled(drafting || !controller.text.isEmpty || messages.isEmpty)
                    Divider()
                    Button("Attach file…") { choosingFile = true }.disabled(!controller.mentions.isEmpty)
                    if chat.kind == "group", controller.attachment == nil {
                        Button("Mention participant…") {
                            if showsMentions { controller.requestFocus() }
                            else { controller.beginMention() }
                            showsMentions = true
                        }
                    }
                    Button("Record voice message…") { sheet = .voice }
                    Button("Create poll…") { sheet = .poll }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .frame(minWidth: 260)
        .task {
            guard chat.kind == "group" else { return }
            let roster = await account.roster(in: chat.id, account: accountID)
            guard !Task.isCancelled else { return }
            let canonical = Set(roster.map { account.names.key($0) }.filter(WhatsAppMention.isValidJID))
            memberCount = canonical.isEmpty ? nil : canonical.count
            memberIDs = canonical.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
            rosterLoaded = true
        }
        .modifier(ProvidesConversationReport(page: .mail) {
            ReportedConversation(service: "whatsapp", kind: chat.kind, transport: "connector", online: account.connection == .online,
                                 messageIDs: messages.map(\.id), waiting: account.reportedWaiting(in: chat.id, account: accountID))
        })
        .quickLookPreview($albumSelection, in: albumURLs)
        .onReceive(replyRequests) { draftController.requestFocus() }
        .onAppear {
            draftController.setPresenceHandler { [weak account = account] hasText in
                account?.recordDraft(chat, account: accountID, hasText: hasText)
            }
        }
        .onDisappear {
            albumLoad?.cancel()
            draftController.flush()
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { result in
            if case let .success(url) = result { draftController.setAttachment(url) }
        }
        .onReceive(timerRequests) {
            timerSeconds = nil
            sheet = .timer
        }
        .sheet(item: $sheet) { selection in
            VStack(alignment: .leading, spacing: 0) {
                if unconfirmed && !sending && selection != .poll && selection != .voice {
                    WhatsAppUnconfirmedBar(actionKind: unconfirmedActionKind, onUnlock: unlockUnconfirmedAction)
                        .padding([.top, .horizontal])
                        .accessibilityIdentifier("whatsapp.mac.sheetUnconfirmedBanner")
                }
                sheetContent(selection)
            }
        }
        .confirmationDialog("Join this WhatsApp group?",isPresented: $confirmJoin) {
            Button("Join group") {
                guard let target else { return }
                Task { if await perform(.respond(chat: chat.id,message: target.id,action: .joinInvite,value: "")) { notice = "Joined group." } }
            }
            Button("Cancel",role: .cancel) {}
        }
        .confirmationDialog("Delete this message for everyone?",isPresented: $confirmDelete) {
            Button("Delete for everyone",role: .destructive) {
                guard let target else { return }
                Task { _ = await perform(.revoke(chat: target.ChatJID,message: target.id)) }
            }
            Button("Cancel",role: .cancel) {}
        }
        .onChange(of: account.searchDestination, initial: true) { _, destination in
            guard let destination, destination.account == accountID, destination.chat == chat.id else { return }
            originalID = destination.message
            target = nil
            originalError = false
            sheet = .original
            account.searchDestination = nil
        }
        .onChange(of: account.pendingPrivateReply?.chatJID, initial: true) { _, pendingChat in
            guard let pending = account.pendingPrivateReply,
                  pendingChat == account.names.key(chat.jid) else { return }
            privateReply = pending.context
            account.pendingPrivateReply = nil
            draftController.requestFocus()
        }
        .task(id: readBoundary) {
            guard let boundary = readBoundary else { return }
            onReading?()
            if account.recordRead(chat: chat.id, through: boundary, account: accountID) != nil { onMarkRead?() }
        }
        .task(id: PageRequest(refresh: account.refreshID, cursor: earlierPage, limit: historyLimit, retry: historyRetryTrigger, anchor: anchoredID)) {
            let checking = unlockAfterRefresh
            await load(page: earlierPage, anchor: anchoredID, checking: checking)
        }
    }

    @ViewBuilder private func sheetContent(_ selection: ComposeSheet) -> some View {
        switch selection {
        case .poll:
            WhatsAppNewPoll(
                unconfirmed: unconfirmed,
                unconfirmedActionKind: unconfirmedActionKind,
                onUnlock: unlockUnconfirmedAction
            ) { question, options, multiple in
                let ok = await perform(.createPoll(chat: chat.id,question: question,options: options,multiple: multiple))
                if ok { sheet = nil }
                return ok
            }
        case .inspector:
            VStack(spacing: 0) {
                Text("Chat Info")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DS.Space.xl)
                    .frame(height: 48)
                Divider()
                WhatsAppChatInspector(chat: chat, names: account.names, online: account.connection == .online,
                                      members: memberIDs, messages: messages, actions: inspectorActions ?? { [] },
                                      onTimer: { timerSeconds = nil; sheet = .timer },
                                      photo: { message in
                                          AnyView(MacWhatsAppPhoto(load: { recover in
                                              try await account.inlineMedia(message, account: accountID, recover: recover)
                                          }, tile: true, squareSide: WhatsAppChatInspector.macPhotoSize))
                                      },
                                      onOpenChat: { sheet = nil; openNativeChat() })
                MacSheetFooter { sheetDone() }
            }
            .frame(width: 440, height: 540)
        case .timer:
            WhatsAppMacSheet(title: "Disappearing messages") {
                Picker("Duration", selection: $timerSeconds) {
                    Text("Choose a duration").tag(nil as Int?)
                    Text("Off").tag(0 as Int?)
                    Text("24 hours").tag(86400 as Int?)
                    Text("7 days").tag(604800 as Int?)
                    Text("90 days").tag(7776000 as Int?)
                }
                Text("Applies to new messages in WhatsApp. Banana keeps its local archive.")
                    .font(.callout).foregroundStyle(.secondary)
            } footer: {
                sheetCancel()
                Button("Apply") {
                    guard let timerSeconds else { return }
                    Task { if await perform(.timer(chat: chat.id,seconds: timerSeconds)) { sheet = nil; notice = "WhatsApp timer updated." } }
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(timerSeconds == nil || sending || unconfirmed || account.connection != .online)
            }
            .frame(width: 320)
        case .addOption:
            WhatsAppMacSheet(title: "Add poll option") {
                if let question = target?.BananaPoll?.question { Text(question).font(.callout) }
                TextField("New option", text: $newOption)
            } footer: {
                sheetCancel()
                let option = newOption.trimmingCharacters(in: .whitespacesAndNewlines)
                Button("Add option") {
                    guard let target else { return }
                    Task {
                        if await perform(.respond(chat: chat.id,message: target.id,action: .addOption,value: option)) { sheet = nil }
                    }
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(option.isEmpty || option.count > 100 || target?.BananaPoll?.options.contains(option) == true || sending || unconfirmed)
            }
            .frame(width: 320)
        case .voice:
            WhatsAppVoiceNote { file in await perform(.voice(chat: chat.id,file: file)) }
        case .edit:
            WhatsAppMacSheet(title: "Edit message") {
                MacWhatsAppEditorSurface(isFocused: editFocused) {
                    MacWhatsAppTextEditor(
                        text: $editText,
                        placeholder: "Message",
                        minLines: 3,
                        maxLines: 10,
                        isDisabled: sending || unconfirmed || savingEdit,
                        isFocused: $editFocused,
                        focusRequest: editFocusRequest,
                        accessibilityLabel: "Edit message",
                        accessibilityIdentifier: "mail.whatsApp.editMessage",
                        onSubmit: submitEdit,
                        onCancel: cancelEdit
                    )
                }
            } footer: {
                if savingEdit { ProgressView().controlSize(.small) }
                Button("Cancel", action: cancelEdit)
                    .buttonStyle(.secondary)
                    .keyboardShortcut(.cancelAction)
                    .disabled(savingEdit)
                Button("Save", action: submitEdit)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSaveEdit)
            }
            .frame(width: 420)
            .unsavedDraftGuard(hasUnsavedChanges: hasUnsavedEdit || savingEdit, isConfirmingDiscard: $confirmingEditDiscard) { sheet = nil }
            .onAppear {
                savingEdit = false
                editFocusRequest += 1
            }
        case .forward:
            WhatsAppMacSheet(title: "Forward message") {
                if let target {
                    WhatsAppQuoteCard(
                        author: target.FromMe ? "You" : displayName(target.SenderJID),
                        excerpt: target.content ?? target.body,
                        fromMe: false,
                        accentKey: target.SenderJID,
                        fillsWidth: true
                    )
                }
                TextField("Search conversations", text: $forwardSearch)
                List(selection: $destination) {
                    ForEach(account.chats.filter { forwardSearch.isEmpty || account.names.title($0).localizedCaseInsensitiveContains(forwardSearch) }) { candidate in
                        HStack(spacing: 8) {
                            WhatsAppProfilePhoto(jid: account.names.key(candidate.jid)) {
                                Image(systemName: candidate.kind == "group" ? "person.2.circle.fill" : "person.crop.circle.fill")
                                    .resizable().foregroundStyle(.secondary)
                            }
                            .frame(width: 24, height: 24).clipShape(Circle()).accessibilityHidden(true)
                            Text(account.names.title(candidate)).lineLimit(1)
                        }
                        .tag(candidate.id)
                    }
                }
            } footer: {
                sheetCancel()
                Button("Forward") {
                    guard let target, let destination else { return }
                    Task {
                        if await perform(.forward(chat: target.ChatJID,message: target.id,to: destination)) { sheet = nil }
                    }
                }
                .buttonStyle(.primary)
                .keyboardShortcut(.defaultAction)
                .disabled(destination == nil || sending || unconfirmed || account.connection != .online)
            }
            .frame(width: 360, height: 400)
        case .contact:
            WhatsAppMacSheet(title: "Contact") {
                if let sharedContact {
                    WhatsAppContactPreview(contact: sharedContact)
                        .frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
                    if let importError { Text(importError).font(.caption) }
                } else {
                    Text("Contact card unavailable")
                }
            } footer: {
                if let sharedContact {
                    sheetCancel()
                    Button("Add to Contacts") { Task { await importContact(sharedContact) } }
                        .buttonStyle(.primary)
                        .keyboardShortcut(.defaultAction)
                } else {
                    sheetDone()
                }
            }
            .frame(width: 340)
        case .original:
            WhatsAppMacSheet(title: "Original message") {
                if let target { ScrollView { bubble(target) }.frame(maxHeight: 420) }
                else if originalError { Text("Original message unavailable") }
                else { ProgressView() }
            } footer: {
                sheetDone()
            }
            .frame(width: 360)
            .task(id: PageRequest(refresh: account.refreshID, cursor: originalID, limit: nil)) {
                do {
                    let data = try await account.read(.context(chat: chat.id, message: originalID), account: accountID)
                    let records = try WhatsAppInbox.messages(data, in: chat.id, names: account.names)
                    guard let poll = records.first(where: { $0.id == originalID && !$0.DeletedForMe }) else {
                        throw WhatsAppInbox.Failure.invalidResponse
                    }
                    if !Task.isCancelled { originalError = false; target = poll }
                } catch { if !Task.isCancelled { target = nil; originalError = true } }
            }
        case .voters, .reactions:
            WhatsAppMacSheet(title: selection == .voters ? "Poll results" : "Reactions") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if let target, selection == .voters, let poll = target.BananaPoll {
                            ForEach(poll.options,id: \.self) { option in
                                Text(option).bold()
                                let voters = poll.ballots.keys.filter { poll.ballots[$0]?.contains(option) == true }.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
                                if voters.isEmpty { Text("No votes").font(.caption).foregroundStyle(.secondary) }
                                ForEach(voters,id: \.self) { Text(displayName($0)) }
                            }
                        } else if let target {
                            ForEach((reactions[target.id] ?? [:]).filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }, id: \.key) { row in
                                Text(row.value + "  " + displayName(row.key))
                            }
                        }
                    }.frame(maxWidth: .infinity,alignment: .leading)
                }.frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
            } footer: {
                sheetDone()
            }
            .frame(width: 300)
        }
    }

    private func sheetCancel() -> some View {
        Button("Cancel") { sheet = nil }
            .buttonStyle(.secondary)
            .keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private func sheetDone() -> some View {
        Button("Done") { sheet = nil }
            .buttonStyle(.primary)
            .keyboardShortcut(.defaultAction)
        Button("Close") { sheet = nil }
            .keyboardShortcut(.cancelAction)
            .hidden()
            .accessibilityHidden(true)
            .frame(width: 0, height: 0)
    }

    private var hasUnsavedEdit: Bool {
        editText != (target?.Text ?? "")
    }

    private func cancelEdit() {
        guard !savingEdit else { return }
        if hasUnsavedEdit { confirmingEditDiscard = true }
        else { sheet = nil }
    }

    private func importContact(_ contact: CNContact) async {
        let store = CNContactStore()
        do {
            guard try await store.requestAccess(for: .contacts) else {
                importError = "Allow Contacts access in System Settings."
                return
            }
            guard let mutable = contact.mutableCopy() as? CNMutableContact else {
                importError = "Couldn’t add to Contacts."
                return
            }
            let request = CNSaveRequest()
            request.add(mutable, toContainerWithIdentifier: nil)
            try store.execute(request)
            sheet = nil
        } catch {
            importError = "Couldn’t add to Contacts."
        }
    }

    @ViewBuilder
    private func messageRow(_ item: WhatsAppInbox.ChatItem, proxy: ScrollViewProxy) -> some View {
        if let date = dayHeader(item) {
            WhatsAppDayHeader(date: date)
        }
        if let notice = item.message.BananaNotice {
            Group {
                if let id = item.message.BananaPollTarget {
                    MacPollUpdateNotice(description: notice) {
                        originalID = id; target = nil; originalError = false; sheet = .original
                    }
                } else if item.message.PayloadKind == "desktopUnavailable" {
                    WhatsAppSystemNoticePill(text: notice) { openNativeChat() }
                } else {
                    WhatsAppSystemNoticePill(text: notice)
                }
            }
            .padding(.vertical, 10)
        } else if item.photos.isEmpty {
            bubble(item.message, showsSender: item.startsSenderRun, startsSenderRun: item.startsSenderRun, endsSenderRun: item.endsSenderRun,
                   highlighted: highlightedID == item.id, onJumpToQuote: { jumpToQuoted($0, proxy: proxy) })
                .padding(.top, item.startsSenderRun ? WhatsAppTheme.turnSpacing : WhatsAppTheme.runSpacing)
        } else {
            bubble(item.message, showsSender: item.startsSenderRun, startsSenderRun: item.startsSenderRun, endsSenderRun: item.endsSenderRun,
                   highlighted: highlightedID == item.id,
                   omitReactions: item.photos.first?.id == item.message.id,
                   onJumpToQuote: { jumpToQuoted($0, proxy: proxy) },
                   album: AnyView(
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3, alignment: .topLeading), count: 2), alignment: .leading, spacing: 3) {
                    ForEach(item.photos) { photo in bubble(photo, tile: true) }
                }
                .environment(\.openWhatsAppAlbum) { file in
                    albumLoad?.cancel()
                    albumURLs = [file]
                    albumSelection = file
                    albumLoad = Task {
                        var urls = [URL]()
                        for photo in item.photos {
                            guard !Task.isCancelled else { return }
                            if let url = try? await account.inlineMedia(photo,account: accountID,recover: false) { urls.append(url) }
                        }
                        if !Task.isCancelled, albumSelection != nil, urls.contains(file) { albumURLs = urls }
                    }
                }.frame(idealWidth: 320, maxWidth: 320)
            ))
            .padding(.top, item.startsSenderRun ? WhatsAppTheme.turnSpacing : WhatsAppTheme.runSpacing)
        }
    }

    @ViewBuilder
    private func pendingRow(_ pending: WhatsAppPendingMessage, proxy: ScrollViewProxy) -> some View {
        let outgoing = pending.asWhatsAppText(senderJID: account.names.linkedJID ?? "")
        MacMessageBubble(
            message: outgoing,
            sender: "You",
            showsSender: false,
            showsTime: true,
            quote: pending.quote,
            reactions: [:],
            canReact: false,
            online: account.connection == .online,
            statusFooter: AnyView(
                WhatsAppPendingFooter(
                    pending: pending,
                    onRetry: { account.retryPending(id: pending.id) },
                    onCheck: {
                        jumpToLatest()
                        Task { await load(page: nil) }
                    },
                    onDismiss: { account.dismissPending(id: pending.id) }
                )
            ),
            loadMedia: { _ in
                guard let path = pending.attachmentPath else { throw WhatsAppInbox.Failure.invalidResponse }
                return URL(filePath: path)
            },
            onJumpToQuote: { jumpToQuoted($0, proxy: proxy) }
        ) { _ in }
    }

    private func dayHeader(_ item: WhatsAppInbox.ChatItem) -> Date? {
        guard item.startsDay, item.id != unread?.band?.item else { return nil }
        return item.message.Timestamp
    }

    @ViewBuilder
    private func unreadRow(_ band: WhatsAppInbox.UnreadBand, day: Date?, proxy: ScrollViewProxy) -> some View {
        if let day {
            WhatsAppDayHeader(date: day)
        }
        WhatsAppUnreadBand(band: band)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.content)).minY } action: { top in
                unreadLayout.bandTop = top
                measureUnreadRun()
                guard holdsUnreadAbove && !userScrolling && earlierPage == nil else { return }
                DispatchQueue.main.async { follow(proxy) }
            }
    }

    private var holdsUnreadAbove: Bool { holdsUnread && unreadFits != true }

    private func measureUnreadRun() {
        guard holdsUnread, let top = unreadLayout.bandTop else { return }
        let fits = WhatsAppInbox.UnreadBand.runFits(bandTop: top, contentHeight: lastScrollMetrics.contentHeight,
                                                    visibleHeight: lastScrollMetrics.visibleHeight)
        if unreadFits != fits { unreadFits = fits }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        if holdsUnreadAbove && earlierPage == nil {
            proxy.scrollTo(WhatsAppInbox.UnreadBand.identifier, anchor: UnitPoint(x: 0.5, y: WhatsAppInbox.UnreadBand.contextAbove))
        } else {
            scrollToBottom(proxy)
        }
    }

    private func placeUnreadBand(hasEarlier: Bool) {
        if unreadPending {
            unreadPending = false
            let opened = account.chats.first { $0.id == chat.id } ?? account.unreadChats.first { $0.id == chat.id } ?? chat
            unread = account.unreadDivider(for: opened)
        }
        guard var divider = unread, !divider.settled else { return }
        let limit = historyLimit ?? Self.historyPage
        let step = divider.place(in: items, hasEarlier: hasEarlier, canGrow: limit < WhatsAppInbox.UnreadDivider.longestPage)
        unread = divider
        if step == .earlier { historyLimit = WhatsAppInbox.UnreadDivider.grown(limit) }
        else if divider.band != nil && pinnedToLatest { holdsUnread = true }
    }

    private func jumpToQuoted(_ targetID: String, proxy: ScrollViewProxy) {
        if let match = items.first(where: { $0.contains(messageID: targetID) }) {
            pinnedToLatest = false
            holdsUnread = false
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                proxy.scrollTo(match.id, anchor: .center)
            }
            pulseHighlight(match.id)
        } else {
            pinnedToLatest = false
            holdsUnread = false
            newerRecords = []
            cursor = nil
            earlierPage = nil
            pendingAnchorScroll = targetID
            anchoredID = targetID
        }
    }

    private func pulseHighlight(_ id: String) {
        highlightTask?.cancel()
        highlightedID = id
        highlightTask = Task {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                if highlightedID == id { highlightedID = nil }
            }
        }
    }

    private func jumpToLatest() {
        holdsUnread = false
        pinnedToLatest = true
        bottomPinAttempts = 0
        prependAnchor = nil
        pendingAnchorScroll = nil
        if earlierPage != nil || anchoredID != nil {
            newerRecords = []
            cursor = nil
            earlierPage = nil
            anchoredID = nil
        }
        scrollToLatestTrigger += 1
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        if earlierPage == nil {
            proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
        } else if let latest = chatRows.last?.id {
            proxy.scrollTo(latest, anchor: .bottom)
        }
    }

    private func loadEarlier(_ next: String) {
        guard next == cursor, next != earlierPage else { return }
        prependAnchor = chatRows.first?.id
        pinnedToLatest = false
        newerRecords.append(contentsOf: pageRecords)
        cursor = nil
        earlierPage = next
    }

    private func retryHistoryLoad() {
        let hadEarlierFailure = earlierPage != nil && threadLoad.refreshError != nil
        threadLoad.retry(hasExistingMessages: !messages.isEmpty)
        if hadEarlierFailure {
            jumpToLatest()
        }
        historyRetryTrigger += 1
    }

    private func unlockUnconfirmedAction() {
        unlockAfterRefresh = unconfirmedActionKind
        jumpToLatest()
        historyRetryTrigger += 1
    }

    private func load(page: String? = nil, anchor: String? = nil, checking: WhatsAppReply.ActionKind? = nil) async {
        let kind: WhatsAppThreadLoadState.LoadKind = page != nil ? .earlierPage : (threadLoad.hasLoadedHistory ? .refresh : .initial)
        threadLoad.beginLoad(hasExistingMessages: !messages.isEmpty)
        do {
            let action: WhatsAppAction = if let anchor {
                .context(chat: chat.id, message: anchor, before: 25, after: 25)
            } else if let page {
                .earlier(chat.id, page)
            } else {
                .history(chat.id, limit: historyLimit)
            }
            let data = try await account.read(action, account: accountID)
            let records = try WhatsAppInbox.records(data)
            await account.resolveNames(WhatsAppInbox.identities(records), account: accountID)
            guard account.accountID == accountID, !Task.isCancelled else { return }
            account.rememberHistory(records)
            guard page == earlierPage, anchor == anchoredID else { return }
            let next = anchor == nil ? try WhatsAppInbox.cursor(data) : nil
            let combined = anchor == nil ? (newerRecords + records) : records
            let history = WhatsAppInbox.timeline(records: combined, cursor: next, in: chat.id, names: account.names)
            pageRecords = records
            guard !Task.isCancelled else { return }
            cursor = history.cursor
            if quotes != history.quotes { quotes = history.quotes }
            if reactions != history.reactions { reactions = history.reactions }
            notice = nil
            if messages != history.messages { messages = history.messages }
            let grouped = WhatsAppInbox.chatItems(history.messages, names: account.names)
            if items != grouped { items = grouped }
            threadLoad.finishLoad(hasMessages: !history.messages.isEmpty)
            if let anchor, !grouped.contains(where: { $0.contains(messageID: anchor) }) {
                pendingAnchorScroll = nil
                anchoredID = nil
                notice = "Original message unavailable."
                return
            }
            if page == nil && anchor == nil { placeUnreadBand(hasEarlier: history.cursor != nil) }
            if page == nil && anchor == nil {
                account.reconcileOutbox(with: history.messages, in: chat.id, account: accountID)
                account.reconcileReactions(history.reactions, in: chat.id, account: accountID)
                if let checking, unlockAfterRefresh == checking {
                    unlockAfterRefresh = nil
                    let reply = WhatsAppReply(account: accountID, jid: chat.id)
                    reply.clearCheckedAction(checking)
                }
            }
        } catch {
            if !Task.isCancelled && page == earlierPage && anchor == anchoredID {
                if anchor != nil {
                    pendingAnchorScroll = nil
                    anchoredID = nil
                    notice = "Original message unavailable."
                    return
                }
                if checking != nil { unlockAfterRefresh = nil }
                threadLoad.failLoad(error, kind: kind, hasExistingMessages: !messages.isEmpty, isCancelled: Task.isCancelled)
            }
        }
    }

    private func bubble(_ message: WhatsAppText, tile: Bool = false, showsSender: Bool = true, startsSenderRun: Bool = true, endsSenderRun: Bool = true,
                        highlighted: Bool = false, omitReactions: Bool = false, onJumpToQuote: ((String) -> Void)? = nil, album: AnyView? = nil) -> MacMessageBubble {
        let sender = message.FromMe ? "You" : (chat.kind == "dm" ? account.names.person(chat.jid, suggested: WhatsAppNames.human(chat.name) ?? message.SenderName) : account.names.person(message.SenderJID, suggested: message.SenderName))
        let participant = message.FromMe ? account.names.linkedJID : (chat.kind == "dm" ? chat.jid : message.SenderJID)
        let reference = participant.flatMap { EntityReference.whatsAppParticipant(account.names.key($0), name: sender) }
        let pendingReaction = omitReactions ? nil : account.pendingReaction(to: message.id, in: chat.id, account: accountID)
        var shownReactions = omitReactions ? [:] : (reactions[message.id] ?? [:])
        if let pendingReaction { shownReactions[WhatsAppReactionSummary.mine] = pendingReaction.emoji }
        return MacMessageBubble(message: message, sender: sender, senderReference: reference, showsSender: showsSender && !message.FromMe && chat.kind == "group", startsSenderRun: startsSenderRun, endsSenderRun: endsSenderRun, isGroup: chat.kind == "group",
            quote: quotes[message.id], reactions: shownReactions,
            canReact: message.canInteract && account.connection == .online && (reactionSender(message) != nil),
            recoveryLabel: recoveryNotices.first { $0.id == message.id }, online: account.connection == .online,
            actions: AnyView(actions(for: message,sender: sender)), controls: AnyView(controls(for: message)),
            ballot: message.BananaPoll.map { poll in
                AnyView(MacPollView(poll: poll, mine: poll.selection(names: account.names), online: account.connection == .online,
                                    ballotKey: "whatsApp.pendingVote." + accountID + ":" + message.ChatJID + ":" + message.id) { options in
                    onReading?()
                    let result = try await account.read(.vote(chat: message.ChatJID, poll: message.id, options: options), account: accountID)
                    await account.resolveReceiptIdentity(result, target: message.ChatJID, account: accountID)
                    guard try WhatsAppInbox.acceptedVote(result, in: message.ChatJID, target: message.id, options: options, names: account.names) else {
                        throw WhatsAppInbox.Failure.invalidResponse
                    }
                    if sheet == .original, originalID == message.id {
                        let data = try await account.read(.context(chat: chat.id, message: originalID), account: accountID)
                        target = try WhatsAppInbox.messages(data, in: chat.id, names: account.names).first { $0.id == originalID }
                    }
                    await load(page: earlierPage, anchor: anchoredID)
                })
            }, album: album, tile: tile, loadMedia: { try await account.inlineMedia(message, account: accountID, recover: $0) },
            pendingReaction: pendingReaction, reactorName: displayName,
            onReply: message.canInteract ? { reply(to: message, sender: sender) } : nil,
            onJumpToQuote: onJumpToQuote,
            highlighted: highlighted,
            onRetryReaction: { if let pendingReaction { account.retryReaction(id: pendingReaction.id) } },
            onDismissReaction: { if let pendingReaction { account.dismissReaction(id: pendingReaction.id) } }) { emoji in
                react(emoji, to: message)
            }
    }

    private func openNativeChat() {
        let jid = account.names.key(chat.jid)
        WhatsAppDesktopLauncher.openNativeChat(jid: jid) { outcome in
            Task { @MainActor in
                switch outcome {
                case .unavailable:
                    notice = "WhatsApp for Mac is unavailable."
                case .openedChat:
                    break
                case .openedApp:
                    notice = "Choose this conversation in WhatsApp to call."
                case .failedChat:
                    notice = "Couldn’t open this conversation in WhatsApp."
                case .failedApp:
                    notice = "Couldn’t open WhatsApp."
                }
            }
        }
    }

    private func displayName(_ jid: String) -> String {
        jid == "me" || account.names.key(jid) == account.names.linkedJID ? "You" : account.names.person(jid,suggested: "")
    }

    private var canSaveEdit: Bool {
        !savingEdit && !sending && !unconfirmed && account.connection == .online &&
            !editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            editText != target?.Text
    }

    private func submitEdit() {
        guard canSaveEdit, let target else { return }
        savingEdit = true
        let updated = editText
        Task {
            defer { savingEdit = false }
            if await perform(.edit(chat: target.ChatJID, message: target.id, text: updated)) {
                sheet = nil
            }
        }
    }

    private func sendDraft() {
        let rawText = draftController.text
        let text = privateReply.map { $0.formattedOutgoingText(rawText) } ?? rawText
        let attachment = draftController.attachment
        let mentions = draftController.mentions
        let canSend = account.connection == .online && !sending && !unconfirmed &&
            (attachment != nil || !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        guard canSend else { return }
        jumpToLatest()
        let (outgoing, mentionJIDs) = WhatsAppMention.outgoing(text, mentions: mentions)
        var stagedURL: URL?
        var attachmentName: String?
        if let attachment {
            let scoped = attachment.startAccessingSecurityScopedResource()
            defer { if scoped { attachment.stopAccessingSecurityScopedResource() } }
            let dir = FileManager.default.temporaryDirectory
                .appending(path: "whatsapp-outbox", directoryHint: .isDirectory)
                .appending(path: UUID().uuidString.lowercased(), directoryHint: .isDirectory)
            let dest = dir.appending(path: attachment.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: attachment, to: dest)
                stagedURL = dest
                attachmentName = attachment.lastPathComponent
            } catch {
                notice = "Couldn’t read the selected file."
                return
            }
        }
        guard account.enqueueSend(
            text: text,
            wireText: outgoing,
            to: chat,
            account: accountID,
            quoteID: privateReply == nil ? draftController.quoteID : "",
            quoteSender: privateReply == nil ? draftController.quoteSender : "",
            quoteAuthor: privateReply == nil && !draftController.quoteName.isEmpty ? draftController.quoteName : nil,
            quoteExcerpt: privateReply == nil && !draftController.quotePreview.isEmpty ? draftController.quotePreview : nil,
            attachmentPath: stagedURL?.path(percentEncoded: false),
            attachmentName: attachmentName,
            mentionJIDs: mentionJIDs,
            mentions: mentions
        ) != nil else {
            if let stagedURL {
                try? FileManager.default.removeItem(at: stagedURL)
                try? FileManager.default.removeItem(at: stagedURL.deletingLastPathComponent())
            }
            return
        }
        onReading?()
        privateReply = nil
        showsMentions = false
        draftController.clearAfterSend()
        let pasteRoot = FileManager.default.temporaryDirectory
            .appending(path: "whatsapp-paste", directoryHint: .isDirectory).path(percentEncoded: false)
        if let attachment, attachment.path(percentEncoded: false).hasPrefix(pasteRoot) {
            try? FileManager.default.removeItem(at: attachment.deletingLastPathComponent())
        }
    }

    private func perform(_ action: WhatsAppAction) async -> Bool {
        switch action {
        case .createPoll, .voice:
            jumpToLatest()
        default: break
        }
        onReading?()
        return await account.perform(action, in: chat.id, account: accountID)
    }

    private func reply(to message: WhatsAppText, sender: String) {
        privateReply = nil
        draftController.setQuote(
            id: message.id,
            sender: reactionSender(message) ?? "",
            name: sender,
            preview: message.body
        )
    }

    @ViewBuilder private func actions(for message: WhatsAppText, sender: String) -> some View {
        if message.canInteract {
            if chat.kind == "group", !message.FromMe,
               let openDM = account.openDirectChat(for: message.SenderJID) {
                Button("Reply Privately") {
                    let canonical = account.names.key(message.SenderJID)
                    let groupTitle = account.names.title(chat)
                    account.pendingPrivateReply = (
                        chatJID: canonical,
                        context: WhatsAppPrivateReplyContext(
                            groupJID: chat.jid,
                            groupName: groupTitle,
                            messageID: message.id,
                            senderJID: canonical,
                            senderName: sender,
                            excerpt: message.body
                        )
                    )
                    openDM()
                }
            }
            if message.BananaPoll == nil, message.albumTitle == nil,
               (!message.Text.isEmpty && message.MediaType.isEmpty || ["image","video","document","audio","sticker"].contains(message.MediaType)) {
                Button("Forward…") { target = message; destination = nil; forwardSearch = ""; sheet = .forward }
            }
            if message.FromMe, let timestamp = message.Timestamp, (0...1200).contains(Date.now.timeIntervalSince(timestamp)), !message.Text.isEmpty, message.MediaType.isEmpty, message.BananaPoll == nil {
                Button("Edit…") {
                    target = message
                    editText = message.Text
                    editFocusRequest += 1
                    sheet = .edit
                }
            }
            if reactions[message.id]?.values.contains(where: { !$0.isEmpty }) == true {
                Button("View reactions") { target = message; sheet = .reactions }
            }
            if message.BananaPoll != nil { Button("View votes") { target = message; sheet = .voters } }
            if message.FromMe {
                Divider()
                Button("Delete for everyone…",role: .destructive) { target = message; confirmDelete = true }
                    .disabled(sending || unconfirmed || account.connection != .online)
            }
        }
    }

    @ViewBuilder private func controls(for message: WhatsAppText) -> some View {
        if let poll = message.BananaPoll {
            VStack(alignment: .leading, spacing: 6) {
                Divider()
                HStack(spacing: 8) {
                    Button("View votes") { target = message; sheet = .voters }
                    if message.canInteract, poll.options.count < 12,
                       message.Buttons?.contains(where: { $0.type == "add_option" }) == true {
                        Button("Add option…") { target = message; newOption = ""; sheet = .addOption }
                            .disabled(sending || unconfirmed || account.connection != .online)
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
                .lineLimit(1)
            }
        }
        if message.canInteract {
            ForEach(Array((message.Buttons ?? []).enumerated()),id: \.offset) { _, choice in
                if choice.type == "event_response" {
                    Menu("Respond") {
                        ForEach(["GOING","MAYBE","NOT_GOING"],id: \.self) { value in
                            let label = value == "GOING" ? "Going" : value == "MAYBE" ? "Maybe" : "Not going"
                            Button(label) {
                                Task {
                                    if await perform(.respond(chat: chat.id,message: message.id,action: .eventResponse,value: value)) {
                                        notice = "Response sent · " + label
                                    }
                                }
                            }
                        }
                    }.fixedSize().disabled(sending || unconfirmed || account.connection != .online)
                } else if choice.type == "join_invite", let expiry = choice.id?.split(separator: " ").last.flatMap({ Double($0) }),
                          expiry > Date.now.timeIntervalSince1970 {
                    Button("Join group…") { target = message; confirmJoin = true }
                        .disabled(sending || unconfirmed || account.connection != .online)
                } else if choice.type == "contact_card", let raw = choice.id {
                    Button(choice.display_text.isEmpty ? "View contact" : "View " + choice.display_text) {
                        sharedContact = try? CNContactVCardSerialization.contacts(with: Data(raw.utf8)).first
                        importError = nil
                        sheet = .contact
                    }
                } else if choice.type == "open_message", let id = choice.id, !id.isEmpty {
                    Button("View pinned message") { originalID = id; originalError = false; target = nil; sheet = .original }
                } else if choice.type == "event_time", let date = ISO8601DateFormatter().date(from: choice.display_text) {
                    Label(date.formatted(),systemImage: "calendar").font(.callout)
                } else if choice.type == "invite_expiry", let seconds = Double(choice.display_text) {
                    Text("Expires " + Date(timeIntervalSince1970: seconds).formatted()).font(.caption)
                } else if let id = choice.id, !id.isEmpty, ["list_row","quick_reply"].contains(choice.type) {
                    Button(choice.display_text) { Task { _ = await perform(.select(chat: chat.id,message: message.id,type: choice.type,option: id)) } }
                        .disabled(sending || unconfirmed || account.connection != .online)
                }
            }
        }
    }

    private func reactionSender(_ message: WhatsAppText) -> String? {
        if !message.SenderJID.isEmpty && !message.SenderJID.hasSuffix("@g.us") { return message.SenderJID }
        if message.FromMe { return chat.kind == "group" ? account.names.linkedJID : "" }
        return chat.kind == "group" ? nil : chat.jid
    }

    private func react(_ emoji: String, to message: WhatsAppText) {
        guard let sender = reactionSender(message), account.connection == .online else { return }
        guard account.enqueueReaction(emoji, to: message, sender: sender, account: accountID) != nil else { return }
        onReading?()
    }

    private func suggest() async {
        defer { drafting = false }
        do {
            let data = try await account.read(.history(chat.id), account: accountID)
            let records = try WhatsAppInbox.records(data)
            await account.resolveNames(WhatsAppInbox.identities(records), account: accountID)
            guard account.accountID == accountID else { return }
            let suggestion = try await DraftContext(source: .whatsApp, thread: chat.id, data: data, names: account.names).draft()
            draftController.applySuggestion(suggestion)
        } catch { notice = "The on-device model couldn’t prepare a reply." }
    }

}
private struct WhatsAppContactPreview: View {
    let contact: CNContact

    var body: some View {
        let person = EntityContacts.model(contact)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(person.name.isEmpty ? "Shared contact" : person.name,
                      systemImage: person.kind == .organization ? "building.2" : "person.crop.circle")
                    .font(.headline)
                if !person.organization.isEmpty && person.organization != person.name { Text(person.organization) }
                ForEach(Array(person.methods.enumerated()), id: \.offset) { _, method in
                    field(method.label, value: method.endpoint.value)
                }
                ForEach(contact.urlAddresses, id: \.identifier) { address in field("Website", value: address.value as String) }
                ForEach(contact.postalAddresses, id: \.identifier) { address in
                    field("Address", value: CNPostalAddressFormatter.string(from: address.value, style: .mailingAddress))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func field(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value).textSelection(.enabled)
        }
    }
}
private struct WhatsAppActivityLabel: View {
    @ObservedObject var activity: MacWhatsAppActivity
    let online: Bool
    let memberCount: Int?

    var body: some View {
        if !online {
            Label("Offline", systemImage: "wifi.slash")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else if let text = activity.labels.values.sorted().first {
            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityLabel(activity.labels.values.sorted().joined(separator: ", "))
        } else if let memberCount {
            Text(memberCount == 1 ? "1 member" : "\(memberCount) members").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
#endif
