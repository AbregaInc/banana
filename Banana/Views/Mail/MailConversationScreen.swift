#if !BANANA_PUBLIC
import SwiftUI

struct MailConversationScreen: View {
    let session: MailSession
    @ObservedObject var reader: MailReaderModel
    let inlineComposer: Bool
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.wideShell) private var wideShell
    @ObservedObject private var navigation: MailNavigation

    init(session: MailSession, reader: MailReaderModel, inlineComposer: Bool) {
        self.session = session
        self.reader = reader
        self.inlineComposer = inlineComposer
        _navigation = ObservedObject(wrappedValue: session.navigation)
    }

    var body: some View {
        VStack(spacing: 0) {
            MailConversationHeader(session: session, open: reader.id)
            if !bottomBarShell && !wideShell { MailDivider(axis: .horizontal) }
            if wideShell, let composer = navigation.composer {
                MailConversationWithComposer(session: session, reader: reader, navigation: navigation,
                                             composer: composer, inlineComposer: inlineComposer)
            } else {
                conversation
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(MailID.conversation)
    }

    @ViewBuilder private var conversation: some View {
        #if os(iOS)
        if navigation.composer != nil {
            MailConversationContent(session: session, reader: reader, inlineComposer: inlineComposer)
                .id(reader.id)
        } else {
            MailConversationPager(session: session, reader: reader, feed: session.feed,
                                  inlineComposer: inlineComposer)
                .id(navigation.pagerEpoch)
                .modifier(SideBarEdgeClip())
        }
        #else
        MailConversationContent(session: session, reader: reader, inlineComposer: inlineComposer)
        #endif
    }
}

private struct MailConversationWithComposer: View {
    let session: MailSession
    @ObservedObject var reader: MailReaderModel
    @ObservedObject var navigation: MailNavigation
    @ObservedObject var composer: MailComposerModel
    let inlineComposer: Bool

    var body: some View {
        if composer.answers == reader.id {
            if navigation.dock?.mode != .full { conversation }
            Group {
                if navigation.dock?.isFolded == true {
                    MailComposerFoldedField(session: session, model: composer)
                } else {
                    MailComposerBox(session: session, model: composer, navigation: navigation)
                }
            }
            .id(ObjectIdentifier(composer))
            .padding(.horizontal, DS.Space.m)
            .padding(.bottom, DS.Space.m)
        } else {
            conversation
        }
    }

    @ViewBuilder private var conversation: some View {
        #if os(iOS)
        MailConversationContent(session: session, reader: reader, inlineComposer: inlineComposer)
            .id(reader.id)
        #else
        MailConversationContent(session: session, reader: reader, inlineComposer: inlineComposer)
        #endif
    }
}

private struct MailUnsubscribeButton: View {
    let source: any MailSource
    let conversation: MailConversationID
    let url: URL
    let host: String
    @State private var confirming = false
    @State private var sending = false
    @State private var result: MailUnsubscribeResult?

    var body: some View {
        VStack(alignment: .trailing, spacing: DS.Space.xs) {
            if case .asked = result {
                Label("Asked \(host) to unsubscribe you", systemImage: "checkmark.circle")
            } else {
                Button { confirming = true } label: {
                    Label("Unsubscribe…", systemImage: "envelope.badge.minus")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: DS.Row.minHeight, minHeight: DS.Row.minHeight)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("mail.unsubscribe")
                .disabled(sending)
                .confirmationDialog("Unsubscribe from this mailing list?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Unsubscribe") {
                        sending = true
                        result = nil
                        Task {
                            result = await source.unsubscribe(conversation, expected: url)
                            sending = false
                        }
                    }
                } message: {
                    Text("Banana will send the request to \(host).")
                }
                if sending { ProgressView("Sending request…") }
                if result == .failed { Text("Couldn’t confirm the unsubscribe request.").foregroundStyle(.secondary) }
                if result == .unavailable { Text("This unsubscribe request is unavailable.").foregroundStyle(.secondary) }
            }
        }
    }
}

struct MailConversationContent: View {
    @StateObject private var htmlSlots = MailHTMLSlots()
    private static let replySlot = "mail.conversation.replySlot"

    let session: MailSession
    @ObservedObject var reader: MailReaderModel
    let inlineComposer: Bool
    var titleMenu = false
    var isShown = true
    @State private var position: ScrollPosition
    @ObservedObject private var navigation: MailNavigation
    @State private var finding = false
    @State private var match: MailMessageID?
    @State private var matchedQuote = false
    @State private var beforeFind: MailReadingPlace?
    @State private var focusBeforeFind: MailMessageID?
    @State private var movedToReply: MailMessageID?
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(session: MailSession, reader: MailReaderModel, inlineComposer: Bool, titleMenu: Bool = false,
         isShown: Bool = true) {
        self.session = session
        self.reader = reader
        self.inlineComposer = inlineComposer
        self.titleMenu = titleMenu
        self.isShown = isShown
        _navigation = ObservedObject(wrappedValue: session.navigation)
        if reader.scrollOffset > 0 {
            _position = State(initialValue: ScrollPosition(y: reader.scrollOffset))
        } else {
            _position = State(initialValue: ScrollPosition(edge: .top))
        }
    }

    @ScaledMetric(relativeTo: .title3) private var titleRoom: CGFloat = 160

    private var conversationTitle: some View {
        Text(reader.title)
            .font(.title3.weight(.semibold))
            .textSelection(.enabled)
            .accessibilityIdentifier(MailID.conversationTitle)
    }

    @ViewBuilder private var titleActions: some View {
        if reader.isLongThread && !finding && isShown {
            Button {
                beforeFind = reader.place
                focusBeforeFind = reader.focusedMessage
                finding = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .mailSymbolTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Find in conversation")
            .accessibilityIdentifier("mail.thread.find")
        }
        if case .oneClick(let url) = reader.conversation?.unsubscribe, let host = url.host {
            MailUnsubscribeButton(source: session.source, conversation: reader.id, url: url, host: host)
                .id(url)
        } else if case .openPage(let url) = reader.conversation?.unsubscribe {
            Link(destination: url) {
                Label("Unsubscribe…", systemImage: "envelope.badge.minus")
                    .labelStyle(.iconOnly)
                    .mailSymbolTarget()
            }
            .accessibilityIdentifier("mail.unsubscribe")
        }
        if titleMenu {
            MailPaneTitleActions(session: session)
            MailPaneMoreMenu(session: session)
        }
    }

    var body: some View {
        let threadID = reader.id
        VStack(spacing: 0) {
            #if BANANA_AI
            if isShown {
                MailOvernightThreadBanner(
                    session: session,
                    conversation: reader.id,
                    isComposerOpen: navigation.composer?.answers == reader.id
                )
            }
            #endif
            ScrollViewReader { proxy in
            ScrollView {
                if reader.isWaitingForContent {
                    ProgressView("Loading message…")
                        .frame(maxWidth: .infinity)
                        .padding(DS.Space.xl)
                        .accessibilityIdentifier("mail.conversation.loading")
                } else if reader.conversation != nil {
                    VStack(alignment: .leading, spacing: DS.Space.m) {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                                conversationTitle
                                    .frame(minWidth: titleRoom, idealWidth: titleRoom, maxWidth: .infinity, alignment: .leading)
                                titleActions
                            }
                            VStack(alignment: .trailing, spacing: DS.Space.xs) {
                                HStack(spacing: DS.Space.s) { titleActions }
                                conversationTitle
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.bottom, DS.Space.xs)
                        if let code = reader.verificationCode {
                            MailVerificationCodeCard(code: code)
                        }
                        if let invite = reader.conversation?.invite,
                           invite.method == .request || invite.method == .counter || (invite.method == .reply && invite.proposedStart != nil) {
                            MailInviteCard(conversation: reader.id, sample: session.isSample, invite: invite,
                                           me: Set((reader.conversation?.messages ?? []).flatMap { $0.to + $0.cc }
                                               .filter(\.isMe).map(\.address)),
                                           calendar: session.isSample ? .sample : .live)
                        }
                        if let conversation = reader.conversation {
                            MailThreadBookingBanner(conversation: conversation, isSample: session.isSample)
                                .task(id: reader.id) {
                                    guard !session.isSample else { return }
                                    await BookingCenter.shared.refreshUpcoming()
                                }
                        }
                        MailReplySlot(session: session, navigation: session.navigation,
                                      conversation: reader.id, draft: reader.conversation?.draft,
                                      preview: reader.conversation?.draftPreview,
                                      inline: inlineComposer) {
                            proxy.scrollTo(Self.replySlot, anchor: .top)
                        }
                        .id(Self.replySlot)
                        LazyVStack(alignment: .leading, spacing: DS.Space.m) {
                            ForEach(reader.messages) { message in
                                messageRow(message)
                                    .id(message.id)
                                    .onGeometryChange(for: CGRect.self) { geometry in
                                        geometry.frame(in: .named(threadID))
                                    } action: { frame in
                                        if isShown { reader.measure(frame, message: message.id) }
                                    }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Space.l)
                    .coordinateSpace(name: reader.id)
                } else if reader.remoteLoadState == .failed {
                    VStack(spacing: DS.Space.s) {
                        Text("Couldn’t load this conversation.")
                            .foregroundStyle(.secondary)
                        Button("Retry") { reader.retryRemote() }
                            .accessibilityIdentifier("mail.conversation.retry")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(DS.Space.xl)
                } else if !reader.isLoading {
                    Text("This conversation is no longer here.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(DS.Space.xl)
                }
            }
            .scrollPosition($position)
            .safeAreaInset(edge: .top, spacing: 0) {
                if finding, isShown {
                    MailFindInThread(reader: reader) { id, quoted in
                        matchedQuote = quoted
                        match = id
                        if let id, let index = reader.messages.firstIndex(where: { $0.id == id }) {
                            stepMessage(to: index, proxy: proxy, expand: false)
                        }
                    } close: {
                        finding = false
                        match = nil
                        reader.focusedMessage = focusBeforeFind
                        if let beforeFind { restore(beforeFind, using: proxy) }
                        beforeFind = nil
                        focusBeforeFind = nil
                    }
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                max(0, $0.contentOffset.y + $0.contentInsets.top).rounded()
            } action: { _, offset in
                if isShown { reader.scrollOffset = offset }
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                ($0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom).rounded()
            } action: { _, height in
                if isShown { reader.visibleHeight = height }
                showAnswered(proxy)
            }
            .onAppear {
                if isShown, let place = reader.resumeAfterResize {
                    reader.resumeAfterResize = nil
                    DispatchQueue.main.async { restore(place, using: proxy) }
                }
                DispatchQueue.main.async { showAnswered(proxy) }
            }
            .onChange(of: navigation.composer?.answers) { _, _ in showAnswered(proxy) }
            .background {
                if let composer = session.navigation.composer {
                    MailConversationAnswerObserver(composer: composer, navigation: session.navigation,
                                                   readerID: reader.id) { showAnswered(proxy) }
                }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting, answering { reader.movedWhileAnswering = true }
            }
            #if os(iOS)
            .scrollDismissesKeyboard(navigation.dock?.isFolded == false ? .never : (bottomBarShell ? .interactively : .automatic))
            #endif
            .shellBottomBarClearance()
            .overlay(alignment: .bottomTrailing) {
                if !bottomBarShell, let steps {
                    MailThreadStepControl(position: steps) { stepMessage(to: $0, proxy: proxy) }
                        .padding([.trailing, .bottom], DS.Space.m)
                }
            }
            .onChange(of: MailThreadStepsShown(owner: reader.id, position: bottomBarShell && isShown ? steps : nil),
                      initial: true) { _, shown in
                MailThreadStepsState.shared.show(shown) { stepMessage(to: $0, proxy: proxy) }
            }
            .onDisappear { MailThreadStepsState.shared.clear(reader.id) }
            }
        }
        .onAppear { publishActiveEmail() }
        .onChange(of: reader.id) { _, _ in
            finding = false
            match = nil
            beforeFind = nil
            focusBeforeFind = nil
            movedToReply = nil
            publishActiveEmail()
        }
        .onChange(of: reader.title) { _, _ in publishActiveEmail() }
        .onDisappear {
            if PageChrome.shared.activeEmail?.conversationID == reader.id.text {
                PageChrome.shared.activeEmail = nil
            }
        }
        .environmentObject(htmlSlots)
        .modifier(MailAttachmentPreviewHost(opener: reader.opener))
        .modifier(ProvidesMailReport(reader: reader, source: session.source, active: isShown))
    }

    private func publishActiveEmail() {
        guard isShown, !session.isSample else { return }
        let subject = reader.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let sender = reader.senderToBlock?.sender ?? reader.messages.first?.sender ?? ""
        PageChrome.shared.activeEmail = PageChrome.ActiveEmailContext(
            conversationID: reader.id.text,
            subject: subject.isEmpty ? "Email thread" : subject,
            sender: sender,
            account: reader.id.account
        )
    }

    private var replyingTo: MailMessageID? {
        guard let composer = session.navigation.composer, composer.answers == reader.id else { return nil }
        return composer.replyToMessage
    }

    private func messageRow(_ message: MailMessageDisplay) -> some View {
        let foldable = reader.canFold(message, replyingTo: replyingTo, match: match)
        let collapsed = foldable && !reader.expanded.contains(message.id)
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            if message.id != reader.messages.first?.id { MailDivider(axis: .horizontal) }
            if collapsed {
                MailFoldedMessage(message: message) {
                    reader.setExpanded(true, for: message.id)
                    reader.focusedMessage = message.id
                }
            } else {
                MailMessageCard(message: message, text: reader.displayedBody(message.id), styled: reader.styled[message.id],
                                timeNotes: reader.timeNotes[message.id] ?? [:], opener: reader.opener,
                                layout: reader.bodyLayout(message.id),
                                toggleLayout: { reader.toggleBodyLayout(message.id) },
                                load: { reader.fetchBody(message.id) },
                                reply: { style in
                                    if reader.returnAfterReply == nil { reader.returnAfterReply = reader.place }
                                    if reader.isLongThread { reader.setExpanded(true, for: message.id) }
                                    session.reply(style, to: message.id, in: reader.id)
                                },
                                carriesSenderActions: message.id == reader.senderActionsMessageID,
                                revealsQuote: matchedQuote && message.id == match)
                if foldable {
                    Button { reader.setExpanded(false, for: message.id) } label: {
                        Label("Collapse message", systemImage: "chevron.up")
                            .font(.footnote)
                            .frame(minHeight: DS.Mail.controlTarget)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("mail.message.collapse." + message.id.message)
                }
            }
        }
        .onChange(of: isShown && !collapsed, initial: true) { _, visible in
            if visible { reader.revealBody(message.id) }
        }
    }

    private var answering: Bool {
        let navigation = session.navigation
        guard let dock = navigation.dock, !dock.isFolded, let composer = navigation.composer else { return false }
        return composer.answers == reader.id
    }

    private func restore(_ place: MailReadingPlace, using proxy: ScrollViewProxy) {
        if let message = place.message, reader.messages.contains(where: { $0.id == message }) {
            proxy.scrollTo(message, anchor: UnitPoint(x: 0.5, y: place.progress))
        } else {
            position.scrollTo(y: place.offset)
        }
    }

    private func showAnswered(_ proxy: ScrollViewProxy) {
        guard isShown, !finding else { return }
        guard answering else {
            reader.movedWhileAnswering = false
            movedToReply = nil
            if let place = reader.returnAfterReply, session.navigation.composer?.answers != reader.id {
                reader.returnAfterReply = nil
                restore(place, using: proxy)
            }
            return
        }
        guard !reader.movedWhileAnswering, let target = replyingTo ?? reader.messages.first?.id else { return }
        movedToReply = target
        reader.revealBody(target)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { proxy.scrollTo(target, anchor: .top) }
    }

    private var steps: MailThreadSteps.Position? {
        let current = movedToReply ?? reader.focusedMessage
        let index = current.flatMap { id in reader.messages.firstIndex { $0.id == id } } ?? 0
        return MailThreadSteps.position(focused: index, messages: reader.messages.count)
    }

    private func stepMessage(to index: Int, proxy: ScrollViewProxy, expand: Bool = true) {
        guard reader.messages.indices.contains(index) else { return }
        if answering { reader.movedWhileAnswering = true }
        let target = reader.messages[index].id
        movedToReply = nil
        reader.focusedMessage = target
        if expand, reader.isLongThread { reader.setExpanded(true, for: target) }
        reader.revealBody(target)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            proxy.scrollTo(target, anchor: .top)
        }
    }
}

private struct MailMessageSender: View {
    let message: MailMessageDisplay

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            Text(message.sender)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if message.isSenderUnverified {
                Text("Unverified")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(DS.Palette.warning)
                    .padding(.horizontal, DS.Space.s)
                    .padding(.vertical, DS.Space.hair)
                    .background(DS.Palette.warning.opacity(DS.Tint.soft), in: Capsule())
                    .accessibilityIdentifier("mail.sender.unverified." + message.id.message)
            }
        }
    }
}

private struct MailMessageDate: View {
    let text: String
    let spoken: String

    var body: some View {
        Text(text)
            .font(.caption).foregroundStyle(DS.Palette.quietText).monospacedDigit()
            .accessibilityLabel(spoken)
    }
}

private struct MailFoldedMessage: View {
    let message: MailMessageDisplay
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                            MailMessageSender(message: message)
                            Spacer(minLength: 0)
                            metadata
                        }
                        VStack(alignment: .leading, spacing: DS.Space.hair) {
                            MailMessageSender(message: message)
                            metadata
                        }
                    }
                    if !message.firstLine.isEmpty {
                        Text(message.firstLine).lineLimit(1).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: DS.Row.minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Expand message")
        .accessibilityIdentifier("mail.message.expand." + message.id.message)
    }

    private var metadata: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            if !message.files.isEmpty {
                Label("\(message.files.count)", systemImage: "paperclip")
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    .accessibilityLabel(message.files.count == 1 ? "1 attachment" : "\(message.files.count) attachments")
            }
            MailMessageDate(text: message.shortDate, spoken: message.date)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
    }
}

private struct MailFindInThread: View {
    @ObservedObject var reader: MailReaderModel
    let show: (MailMessageID?, Bool) -> Void
    let close: () -> Void
    @State private var query = ""
    @State private var result = MailReaderModel.Matches()
    @State private var searched: Search?
    @State private var index = 0
    @Environment(\.dynamicTypeSize) private var textSize
    @FocusState private var focused: Bool

    private struct Search: Equatable {
        let query: String
        let revision: Int
    }

    var body: some View {
        let key = Search(query: query.trimmingCharacters(in: .whitespacesAndNewlines), revision: reader.findRevision)
        let searching = searched != key
        let canStep = !searching && result.ids.count > 1
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.xs) {
                TextField("Find in conversation", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { if !searching { step(1) } }
                    .accessibilityLabel("Find in conversation")
                    .accessibilityIdentifier("mail.thread.query")
                if canStep && !textSize.isAccessibilitySize { arrows }
                control("Close find", "xmark", action: close)
                    .accessibilityIdentifier("mail.thread.closeFind")
            }
            if !key.query.isEmpty {
                HStack(spacing: DS.Space.xs) {
                    Text(searching ? "Searching…" : result.status(at: index))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mail.thread.matches")
                    if canStep && textSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                        arrows
                    }
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
        .padding(.bottom, DS.Space.xs)
        .background(.bar)
        .onAppear { focused = true }
        .onKeyPress(.escape) { close(); return .handled }
        .task(id: key) {
            let matches = await reader.find(key.query)
            guard !Task.isCancelled else { return }
            let previous = searched?.query == key.query && result.ids.indices.contains(index) ? result.ids[index] : nil
            let previousQuote = previous.map { result.quotes.contains($0) }
            searched = key
            result = matches
            index = previous.flatMap { matches.ids.firstIndex(of: $0) } ?? 0
            if let previous, matches.ids.indices.contains(index), matches.ids[index] == previous,
               previousQuote == matches.quotes.contains(previous) { return }
            present()
        }
    }

    @ViewBuilder private var arrows: some View {
        control("Previous matching message", "chevron.up") { step(-1) }
            .accessibilityIdentifier("mail.thread.previousMatch")
        control("Next matching message", "chevron.down") { step(1) }
            .accessibilityIdentifier("mail.thread.nextMatch")
    }

    private func step(_ delta: Int) {
        let count = result.ids.count
        guard count > 0 else { return }
        index = (index + count + delta) % count
        present()
    }

    private func present() {
        guard result.ids.indices.contains(index) else { show(nil, false); return }
        let id = result.ids[index]
        show(id, result.quotes.contains(id))
    }

    private func control(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .mailSymbolTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

private struct MailConversationAnswerObserver: View {
    @ObservedObject var composer: MailComposerModel
    @ObservedObject var navigation: MailNavigation
    let readerID: MailConversationID
    let onChange: () -> Void

    private var answering: Bool {
        guard let dock = navigation.dock, !dock.isFolded else { return false }
        return composer.answers == readerID
    }

    var body: some View {
        Color.clear
            .onChange(of: answering) { _, _ in onChange() }
            .onChange(of: composer.replyToMessage) { _, _ in onChange() }
    }
}

struct MailReplyMenu: View {
    let session: MailSession
    @AppStorage(AppSettings.mailDefaultReplyAllKey) private var defaultReplyAll = true

    private var defaultStyle: MailReplyStyle {
        defaultReplyAll ? .replyAll : .reply
    }

    private var symbol: String {
        defaultReplyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left"
    }

    var body: some View {
        Menu {
            Button("Reply") { session.reply(.reply) }
            Button("Reply to all") { session.reply(.replyAll) }
            Button("Forward") { session.reply(.forward) }
        } label: {
            Image(systemName: symbol)
                .foregroundStyle(.primary)
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
        } primaryAction: {
            session.reply(defaultStyle)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.primary)
        .fixedSize()
        .disabled(!session.allowsComposing)
        .accessibilityLabel(defaultReplyAll ? "Reply to all" : "Reply")
        .accessibilityIdentifier(MailID.replyMenu)
        .help(defaultReplyAll
              ? "Reply to all (click or Return); hold for Reply or Forward"
              : "Reply (click or R); hold for Reply to all or Forward")
    }
}

struct MailThreadStepsShown: Equatable {
    let owner: MailConversationID
    let position: MailThreadSteps.Position?
}

@MainActor
final class MailThreadStepsState: ObservableObject {
    static let shared = MailThreadStepsState()

    @Published private(set) var position: MailThreadSteps.Position?
    private var owner: MailConversationID?
    private var move: ((Int) -> Void)?

    func show(_ shown: MailThreadStepsShown, move: @escaping (Int) -> Void) {
        if shown.position == nil {
            clear(shown.owner)
            return
        }
        owner = shown.owner
        self.move = move
        if position != shown.position { position = shown.position }
    }

    func clear(_ owner: MailConversationID) {
        guard self.owner == owner else { return }
        self.owner = nil
        move = nil
        if position != nil { position = nil }
    }

    func step(to index: Int) { move?(index) }
}

struct MailThreadStepSlot: View {
    var height: CGFloat? = nil
    @ObservedObject private var state = MailThreadStepsState.shared

    var body: some View {
        if let position = state.position {
            ViewThatFits(in: .horizontal) {
                MailThreadStepControl(position: position, height: height) { state.step(to: $0) }
                MailThreadStepControl(position: position, height: height, showsCount: false) { state.step(to: $0) }
            }
        }
    }
}

struct MailThreadStepControl: View {
    let position: MailThreadSteps.Position
    var height: CGFloat? = nil
    var showsCount = true
    let step: (Int) -> Void

    private var target: CGFloat {
        #if os(macOS)
        32
        #else
        DS.Row.minHeight
        #endif
    }

    var body: some View {
        let spoken = "Message \(position.current + 1) of \(position.count)"
        HStack(spacing: 2) {
            if showsCount {
                Text("\(position.current + 1)/\(position.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(DS.Palette.quietText)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, DS.Space.s)
                    .accessibilityLabel(spoken)
                    .accessibilityIdentifier("mail.thread.position")
            }
            button("chevron.up", "Previous message", "mail.thread.newer", to: position.newer)
            button("chevron.down", "Next message", "mail.thread.older", to: position.older)
        }
        .buttonStyle(.borderless)
        .tint(.primary)
        .padding(.horizontal, DS.Space.xs)
        .frame(minHeight: height)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mail.thread.stepper")
        .accessibilityValue(showsCount ? "" : spoken)
    }

    private func button(_ symbol: String, _ label: String, _ identifier: String, to index: Int?) -> some View {
        Button {
            if let index { step(index) }
        } label: {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .frame(width: target, height: target)
                .contentShape(Rectangle())
        }
        .disabled(index == nil)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

private struct MailConversationHeader: View {
    let session: MailSession
    let open: MailConversationID
    @ObservedObject private var commands: MailCommandState
    @AppStorage(AppSettings.mailDefaultReplyAllKey) private var defaultReplyAll = true
    @Environment(\.bottomBarShell) private var bottomBarShell
    @Environment(\.verticalBarShell) private var verticalBarShell

    init(session: MailSession, open: MailConversationID) {
        self.session = session
        self.open = open
        _commands = ObservedObject(wrappedValue: session.commands)
    }

    var body: some View {
        #if os(iOS)
        if bottomBarShell && verticalBarShell { barRow } else if bottomBarShell { shellRow } else { classicRow }
        #else
        if bottomBarShell { shellRow } else { classicRow }
        #endif
    }

    #if os(iOS)
    private var barRow: some View {
        let state = commands.snapshot
        return Color.clear.frame(height: 0).toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { session.close() } label: {
                    Label(MailPlacesModel.title(of: state.scope), systemImage: "chevron.backward")
                        .labelStyle(.iconOnly)
                }
                .accessibilityIdentifier(MailID.back)
            }
            .sideBarRole(.back)
            ToolbarItem(placement: .topBarTrailing) {
                Button { session.act(.done) } label: { Image(systemName: "archivebox") }
                    .disabled(!state.canArchive)
                    .accessibilityLabel("Archive")
                    .accessibilityIdentifier("mail.reader.archive")
            }
            .sideBarRole(.other)
            ToolbarItem(placement: .topBarTrailing) {
                Button { session.reply(defaultReplyAll ? .replyAll : .reply) } label: {
                    Image(systemName: defaultReplyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
                }
                .disabled(!session.allowsComposing)
                .accessibilityLabel(defaultReplyAll ? "Reply to all" : "Reply")
                .accessibilityIdentifier("mail.reader.reply")
            }
            .sideBarRole(.other)
        }
        .sideBarOverflowMenu { shellMenuItems(state) }
    }
    #endif

    @ViewBuilder private func shellMenuItems(_ state: MailCommandState.Snapshot) -> some View {
        Section {
            Button { session.step(.newer) } label: { Label("Newer", systemImage: "chevron.up") }
                .disabled(!state.canStepNewer)
                .accessibilityIdentifier(MailID.newer)
            Button { session.step(.older) } label: { Label("Older", systemImage: "chevron.down") }
                .disabled(!state.canStepOlder)
                .accessibilityIdentifier(MailID.older)
        }
        MailMessageMenuItems(session: session)
        Section {
            Button { session.act(.toggleStar) } label: { Label(state.star.title, systemImage: state.star.icon) }
                .disabled(!state.canToggleStar)
                .accessibilityIdentifier(MailID.star)
            Button { session.act(.toggleRead) } label: { Label("Mark unread", systemImage: "envelope.badge") }
                .disabled(!state.canToggleRead)
                .accessibilityIdentifier(MailID.unread)
            Button { session.act(.done) } label: { Label("Archive", systemImage: "archivebox") }
                .disabled(!state.canArchive)
                .accessibilityIdentifier(MailID.done)
            MailSnoozeMenu(session: session)
            MailTrashItem(session: session)
        }
        MailDiscardDraftItem(session: session)
        Button { session.askForDetails(toggles: true) } label: { Label("Details", systemImage: "info.circle") }
            .accessibilityIdentifier("mail.more.details")
    }

    private var shellRow: some View {
        let state = commands.snapshot
        return HStack(spacing: 0) {
            Button { session.close() } label: {
                Label(MailPlacesModel.title(of: state.scope), systemImage: "chevron.backward")
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .padding(.horizontal, DS.Space.m)
                    .frame(minHeight: DS.Row.minHeight)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityIdentifier(MailID.back)
            Spacer(minLength: DS.Space.s)
            if MailThreadSteps.place(bottomBar: bottomBarShell, bottomRowCarriesPages: !verticalBarShell) == .topRow {
                MailThreadStepSlot().padding(.trailing, DS.Space.s)
            }
            PageMenu {
                shellMenuItems(state)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: DS.Row.minHeight, height: DS.Row.minHeight)
                    .contentShape(Circle())
            }
            .menuOrder(.fixed)
            .menuIndicator(.hidden)
            .tint(.primary)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("More")
            .accessibilityIdentifier("mail.reader.more")
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, DS.Space.xs)
    }

    private var classicRow: some View {
        let state = commands.snapshot
        return HStack(spacing: 0) {
            Button { session.close() } label: {
                Label(MailPlacesModel.title(of: state.scope), systemImage: "chevron.backward")
                    .lineLimit(1)
            }
            .accessibilityIdentifier(MailID.back)
            .help("Back (Esc)")
            Spacer(minLength: DS.Space.s)
            classicButtons(state)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, DS.Space.l)
        .frame(height: DS.Mail.header)
    }

    private func classicButtons(_ state: MailCommandState.Snapshot) -> some View {
        HStack(spacing: 0) {
            button("chevron.up", "Newer (K)", MailID.newer, enabled: state.canStepNewer) {
                session.step(.newer)
            }
            button("chevron.down", "Older (J)", MailID.older, enabled: state.canStepOlder) {
                session.step(.older)
            }
            MailReplyMenu(session: session)
            button("archivebox", "Archive (E)", MailID.done, enabled: state.canArchive) { session.act(.done) }
            MailPaneMoreMenu(session: session)
            button("envelope.badge", "Mark unread (U)", MailID.unread, enabled: state.canToggleRead) { session.act(.toggleRead) }
        }
    }

    private func button(_ symbol: String, _ label: String, _ identifier: String, enabled: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: DS.Row.minHeight, height: DS.Mail.header)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .help(label)
    }
}

private enum MailHeaderDatePlace { case senderLineFull, senderLineShort, underSender }

private extension VerticalAlignment {
    enum SenderLine: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    static let senderLine = VerticalAlignment(SenderLine.self)
}

#if BANANA_UNRELEASED && (os(macOS) || (os(iOS) && BANANA_FEATURE_WHATSAPP))
private struct MailRecipientScroller<Names: View>: View {
    private let names: Names
    @Environment(\.layoutDirection) private var direction
    @State private var fade = MailOverflowFade.Edges(leading: false, trailing: true)

    init(@ViewBuilder names: () -> Names) {
        self.names = names()
    }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 4) { names }
                .frame(minHeight: DS.Space.l, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: MailOverflowFade.Edges.self) {
            MailOverflowFade.edges(offset: $0.contentOffset.x + $0.contentInsets.leading,
                                   content: $0.contentSize.width, viewport: $0.containerSize.width,
                                   rightToLeft: direction == .rightToLeft)
        } action: { _, edges in
            fade = edges
        }
        .mask {
            let left = direction == .rightToLeft ? fade.trailing : fade.leading
            let right = direction == .rightToLeft ? fade.leading : fade.trailing
            HStack(spacing: 0) {
                LinearGradient(colors: [left ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: DS.Space.xl)
                Color.black
                LinearGradient(colors: [.black, right ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: DS.Space.xl)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .accessibilityIdentifier("mail.recipients.scroller")
    }
}
#endif

struct MailMessageCard: View {

    let message: MailMessageDisplay
    let text: MailBody?
    var styled: [AttributedString?]? = nil
    var timeNotes: [Int: [MailReaderTime.Note]] = [:]
    let opener: MailAttachmentOpener
    var layout: MailBodyLayout? = nil
    var toggleLayout: () -> Void = {}

    var load: () -> Void = {}
    var reply: ((MailReplyStyle) -> Void)? = nil
    var carriesSenderActions = false
    var revealsQuote = false
    @Environment(\.mailSession) private var session

    private var canReply: Bool {
        message.canReply && reply != nil && session?.allowsComposing == true
    }

    private var actions: [MailMessageAction] {
        guard session != nil else { return [] }
        return MailMessageAction.row(.init(
            canReply: canReply, hasOriginal: layout != nil, carriesSenderActions: carriesSenderActions,
            canBlockSender: !message.senderIsMe && session?.source.supportsSenderBlocking == true
                && MailSenderPolicyTarget.isValid(message.senderAddress)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .top, spacing: DS.Space.s) {
                #if BANANA_UNRELEASED && (os(macOS) || (os(iOS) && BANANA_FEATURE_WHATSAPP))
                EntityNameButton(reference: senderReference, email: composeContact, showDetails: { session?.askForDetails(toggles: false) }) {
                    MailFaceView(face: message.face, size: DS.Mail.face).contentShape(Rectangle())
                }
                .accessibilityLabel(message.sender)
                .accessibilityIdentifier("mail.avatar." + message.id.message)
                #else
                MailFaceView(face: message.face, size: DS.Mail.face)
                #endif
                header
            }
            if let delivery = message.deliveryText {
                HStack(spacing: DS.Space.s) {
                    if message.deliveryIsWorking { ProgressView().controlSize(.small) }
                    Text(delivery).font(.caption).foregroundStyle(DS.Palette.quietText)
                }
                .accessibilityIdentifier("mail.message.delivery." + message.id.message)
            }
            if let note = message.sampleNote {
                MailSampleChip(text: note)
            }
            if let scheduled = message.scheduled {
                MailScheduledBanner(scheduled: scheduled)
            }
            if !message.files.isEmpty {
                MailReceivedAttachments(files: message.files, opener: opener)
            }
            content.modifier(MailReaderAddressActions())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(alignment: .senderLine, spacing: DS.Space.s) {
            ViewThatFits(in: .horizontal) {
                headerLines(.senderLineFull)
                headerLines(.senderLineShort)
                headerLines(.underSender)
            }
            if !actions.isEmpty {
                let overflow = actions.filter { $0 != .reply && $0 != .showOriginal }
                HStack(spacing: DS.Space.hair) {
                    if actions.contains(.showOriginal), let layout {
                        MailMessageOriginalButton(
                            messageID: message.id.message,
                            showsOriginal: layout == .original,
                            toggle: toggleLayout
                        )
                    }
                    if actions.contains(.reply), let reply {
                        MailMessageReplyMenu(messageID: message.id.message, reply: reply)
                    }
                    if !overflow.isEmpty {
                        Menu {
                            if overflow.contains(.blockSender), let session {
                                ForEach(MailSenderPolicyTarget.orderedBlockTargets(for: message.senderAddress), id: \.self) { target in
                                    MailBlockSenderItem(session: session, message: message, sender: target)
                                }
                            }
                            if overflow.contains(.reportSpam), let session {
                                let state = session.commands.snapshot
                                let spam = MailSpamCommand(inSpam: state.scope.place == .mailbox(.spam))
                                Button(role: .destructive) {
                                    session.act(spam.action)
                                } label: {
                                    Label(spam.title, systemImage: spam.icon)
                                }
                                .disabled(!state.canSpam)
                                .accessibilityIdentifier(spam.quickIdentifier)
                            }
                        } label: {
                            MailMessageHeaderActionLabel(symbol: "ellipsis", hovering: false)
                        }
                        #if os(macOS)
                        .menuStyle(.borderlessButton)
                        #endif
                        .menuIndicator(.hidden)
                        .tint(.primary)
                        .fixedSize()
                        .accessibilityLabel("More message actions")
                    }
                }
                .alignmentGuide(.senderLine) { $0[VerticalAlignment.center] }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("mail.message.actions." + message.id.message)
            }
        }
    }

    @ViewBuilder private func actionControl(_ action: MailMessageAction) -> some View {
        switch action {
        case .reply:
            if let reply { MailMessageReplyMenu(messageID: message.id.message, reply: reply) }
        case .showOriginal:
            if let layout {
                MailMessageOriginalButton(messageID: message.id.message, showsOriginal: layout == .original,
                                          toggle: toggleLayout)
            }
        case .blockSender:
            if let session {
                MailQuickBlockButton(session: session, message: message)
                    .id(message.id.account + "\0" + message.senderAddress.lowercased())
            }
        case .reportSpam:
            if let session { MailQuickSpamButton(session: session) }
        }
    }

    private func headerLines(_ place: MailHeaderDatePlace) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.hair) {
            HStack(alignment: .firstTextBaseline) {
                senderControl
                if place != .underSender {
                    Spacer(minLength: DS.Space.s)
                    dateLabel(place == .senderLineFull ? message.date : message.shortDate)
                }
            }
            .alignmentGuide(.senderLine) { $0[VerticalAlignment.center] }
            .zIndex(1)
            if place == .underSender {
                ViewThatFits(in: .horizontal) {
                    dateLabel(message.date)
                    dateLabel(message.shortDate)
                }
            }
            recipientLine
                .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dateLabel(_ text: String) -> some View {
        MailMessageDate(text: text, spoken: message.date)
            .lineLimit(1)
            .fixedSize()
            .textSelection(.enabled)
            .accessibilityIdentifier("mail.message.date." + message.id.message)
    }

    @ViewBuilder private var senderControl: some View {
        #if BANANA_UNRELEASED && (os(macOS) || (os(iOS) && BANANA_FEATURE_WHATSAPP))
        EntityNameButton(reference: senderReference, email: composeContact, showDetails: { session?.askForDetails(toggles: false) }) {
            MailMessageSender(message: message)
        }
        .accessibilityIdentifier("mail.sender." + message.id.message)
        .contextMenu {
            Button("Message details") { session?.askForDetails(toggles: false) }
            if MailAddressRules.isValid(message.senderAddress) {
                Button("Copy address") { MailReaderAddressActions.copy(message.senderAddress) }
            }
        }
        #else
        Menu {
            Button("Message details") { session?.askForDetails(toggles: false) }
            if MailAddressRules.isValid(message.senderAddress) {
                Button("Copy address") { MailReaderAddressActions.copy(message.senderAddress) }
            }
        } label: {
            MailMessageSender(message: message)
                .contentShape(Rectangle())
        } primaryAction: {
            session?.askForDetails(toggles: false)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.primary)
        .zIndex(1)
        .disabled(session == nil)
        .accessibilityLabel(message.sender)
        .accessibilityHint("Shows the details")
        .accessibilityIdentifier("mail.sender." + message.id.message)
        #endif
    }

    @ViewBuilder private var recipientLine: some View {
        #if BANANA_UNRELEASED && (os(macOS) || (os(iOS) && BANANA_FEATURE_WHATSAPP))
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                recipientNames(message.to, role: "To")
                recipientNames(message.cc, role: "Cc")
            }
            .frame(minHeight: DS.Space.l, alignment: .leading)
            MailRecipientScroller {
                recipientNames(message.to, role: "To")
                recipientNames(message.cc, role: "Cc")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { session?.askForDetails(toggles: false) }
        .font(.caption).foregroundStyle(DS.Palette.quietText)
        #else
        Text(message.recipients)
            .font(.caption).foregroundStyle(DS.Palette.quietText).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { session?.askForDetails(toggles: false) }
            .accessibilityIdentifier("mail.message.recipients." + message.id.message)
        #endif
    }

    #if BANANA_UNRELEASED && (os(macOS) || (os(iOS) && BANANA_FEATURE_WHATSAPP))
    private var senderReference: EntityReference {
        .init(endpoint: .email(message.senderAddress), name: message.sender,
              context: message.isSenderUnverified ? "Unverified sender" : "From", allowsMatching: !message.isSenderUnverified)
    }

    @ViewBuilder private func recipientNames(_ people: [MailPerson], role: String) -> some View {
        if !people.isEmpty {
            Button {
                session?.askForDetails(toggles: false)
            } label: {
                Text(verbatim: role)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(Array(people.enumerated()), id: \.offset) { index, person in
                let name = person.name ?? person.address
                let suffix = index < people.count - 1 ? "," : ""
                if person.isMe {
                    Button {
                        session?.askForDetails(toggles: false)
                    } label: {
                        Text(verbatim: "me" + suffix)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    EntityNameButton(reference: .init(endpoint: .email(person.address), name: name, context: role),
                                     email: composeContact, showDetails: { session?.askForDetails(toggles: false) }) {
                        Text(verbatim: name + suffix)
                    }
                }
            }
        }
    }

    private func composeContact(_ address: String) {
        guard let session, MailAddressRules.isValid(address) else { return }
        guard session.allowsComposing else { session.explainComposingUnavailable(); return }
        session.requestCloseComposer()
        guard session.composer == nil else { return }
        session.begin(.new, from: message.id.account,
                      recipient: MailPerson(name: nil, address: address, isMe: false, isKnown: false, fromTheirMail: false))
    }
    #endif

    private var pictureContext: MailPictureContext {
        let source = session?.source, id = message.id
        return MailPictureContext(account: id.account) { part in
            let safe = part.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@.-_+=")))
            guard let safe, let url = URL(string: "cid:" + safe), let source else { return nil }
            return await source.resource(url, for: id, presentation: .onScreen)?.data
        }
    }

    @ViewBuilder private var content: some View {
        switch text {
        case .text(let content, let quoteStart, _)?:
            if layout == .original, let session {
                MailOriginalBody(id: message.id, source: session.source) {
                    MailTextView(text: content, styled: styled, foldFrom: revealsQuote ? nil : quoteStart, timeNotes: timeNotes)
                        .environment(\.mailPictureContext, pictureContext)
                }
            } else {
                MailTextView(text: content, styled: styled, foldFrom: revealsQuote ? nil : quoteStart,
                             foldEntireTail: MailOutgoingDraft.draftID(message.id) != nil, timeNotes: timeNotes)
                    .environment(\.mailPictureContext, pictureContext)
            }
        case .designed(_, _, _, let plain, _)?:
            if layout == .original, let session {
                MailOriginalBody(id: message.id, source: session.source) {
                    MailTextView(text: plain, styled: styled, timeNotes: timeNotes)
                }
            } else { MailTextView(text: plain, styled: styled, timeNotes: timeNotes) }
        case .notOnDevice?, nil:
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text(message.firstLine).font(.body).foregroundStyle(.secondary)
                Button("Retry loading", action: load)
                    .accessibilityIdentifier("mail.body.load." + message.id.message)
            }
        }
    }
}

struct MailMessageHeaderActionLabel: View {
    let symbol: String
    let hovering: Bool
    var selected = false

    private var target: CGFloat {
        #if os(macOS)
        DS.Row.iconTile
        #else
        DS.Row.minHeight
        #endif
    }

    private var fill: Color {
        if selected { return DS.Palette.accent.opacity(DS.Tint.soft) }
        return hovering ? Color.primary.opacity(DS.Tint.subtle) : Color.clear
    }

    var body: some View {
        Image(systemName: symbol)
            .symbolVariant(selected ? .fill : .none)
            #if os(macOS)
            .foregroundStyle(selected ? DS.Palette.accent : hovering ? Color.primary : Color.secondary)
            .frame(width: target, height: target)
            .background(fill, in: RoundedRectangle(cornerRadius: DS.Radius.chip, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.chip, style: .continuous))
            #else
            .foregroundStyle(selected ? DS.Palette.accent : DS.Palette.quietText)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(width: DS.Row.iconTile, height: DS.Row.iconTile)
            .background(fill, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .frame(width: target, height: target)
            .contentShape(Rectangle())
            #endif
    }
}

private struct MailMessageOriginalButton: View {
    let messageID: String
    let showsOriginal: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            MailMessageHeaderActionLabel(symbol: "doc.richtext", hovering: hovering, selected: showsOriginal)
        }
        .buttonStyle(.borderless)
        .onHover { hovering = $0 }
        .accessibilityLabel("Show original")
        .accessibilityAddTraits(showsOriginal ? [.isToggle, .isSelected] : .isToggle)
        .accessibilityIdentifier("mail.body.original." + messageID)
        .help(showsOriginal ? "Show the simplified message" : "View the original email")
    }
}

private struct MailMessageReplyMenu: View {
    let messageID: String
    let reply: (MailReplyStyle) -> Void
    @AppStorage(AppSettings.mailDefaultReplyAllKey) private var defaultReplyAll = true
    @State private var hovering = false

    private var defaultStyle: MailReplyStyle {
        defaultReplyAll ? .replyAll : .reply
    }

    private var symbol: String {
        defaultReplyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left"
    }

    var body: some View {
        Menu {
            Button("Reply") { reply(.reply) }
            Button("Reply to all") { reply(.replyAll) }
        } label: {
            MailMessageHeaderActionLabel(symbol: symbol, hovering: hovering)
        } primaryAction: {
            reply(defaultStyle)
        }
        .onHover { hovering = $0 }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.primary)
        .fixedSize()
        .accessibilityLabel(defaultReplyAll ? "Reply to all on this message" : "Reply to this message")
        .accessibilityIdentifier("mail.message.reply." + messageID)
        .help(defaultReplyAll ? "Reply to all (hold for Reply)" : "Reply to this message (hold for Reply to all)")
    }
}

private struct MailReaderAddressActions: ViewModifier {
    private struct AddressLink {
        let address: String
        let url: URL
    }
    @Environment(\.openURL) private var openURL
    @Environment(\.mailSession) private var session
    @State private var selected: AddressLink?
    @State private var showsActions = false

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard let url = MailBodyHTML.safeLink(url) else { return .discarded }
                guard let address = MailAttributedText.mailbox(for: url) else {
                    openURL(url)
                    return .handled
                }
                selected = AddressLink(address: address, url: url)
                showsActions = true
                return .handled
            })
            .confirmationDialog(selected?.address ?? "Email address", isPresented: $showsActions,
                                titleVisibility: .visible, presenting: selected) { link in
                Button("Copy address") { Self.copy(link.address) }
                Button("Compose") {
                    if let session, let parsed = MailtoLink.parse(link.url) {
                        session.compose(mailto: parsed)
                    } else {
                        openURL(link.url)
                    }
                }
            }
    }

    static func copy(_ address: String) {
        ToastCenter.shared.notify(MailClipboard.copy(address) ? "Address copied" : "Couldn’t copy address")
    }
}

#endif
