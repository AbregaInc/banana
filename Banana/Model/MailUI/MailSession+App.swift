#if !BANANA_PUBLIC
import Combine
import Foundation

extension MailSession {

    @MainActor private static var made: MailSession? {
        didSet { if let made { watchInboxForBadge(made) } }
    }
    @MainActor private static var inboxBadgeWatch: MailObservation?
    @MainActor private static var whatsAppAccessWatch: AnyCancellable?

    @MainActor private static func watchInboxForBadge(_ session: MailSession) {
        inboxBadgeWatch = session.source.observePlaces { places in
            ActionBadges.shared.setMailInbox(places.mailboxCounts[.inbox]?.unread.value ?? 0)
        }
    }

    @MainActor private static func watchWhatsAppAccess(_ source: MessagesCompositeSource) {
        whatsAppAccessWatch = FeatureAccessStore.shared.$whatsAppAvailable
            .removeDuplicates()
            .dropFirst()
            .sink { _ in
                source.noteAccessChanged()
            }
    }
    @MainActor private static var launched = false

    @MainActor static var shared: MailSession? {
        if let made { return made }
        #if DEBUG && targetEnvironment(simulator)
        if MailRemovalReviewFixture.enabled { return nil }
        #endif
        #if DEBUG || MAIL_FIXTURES
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--stress-days") || arguments.contains("--mail") ||
              arguments.contains("--mail-fresh") || arguments.contains("--mail-fixtures") else { return nil }
        #if DEBUG
        let kept: UserDefaults? = ProcessInfo.processInfo.arguments.contains("--mail-fresh") ? nil : .standard
        #else
        let kept: UserDefaults? = .standard
        #endif
        #if DEBUG && (targetEnvironment(simulator) || os(macOS) || STRESS_DEVICE_AUDIT)
        let source: MailFixtureSource
        if ScaleStress.days != nil {
            let samples = MailFixtureConversations.stress(days: ScaleStress.mailDays,
                includesLongMessage: arguments.contains("--stress-mail-long-body"))
            source = MailFixtureSource(samples: samples, defaults: nil)
        } else {
            var delay: Duration?
            if let index = arguments.firstIndex(of: "--mail-gmail-delay"), arguments.indices.contains(index + 1),
               let seconds = Double(arguments[index + 1]) { delay = .milliseconds(Int(seconds * 1000)) }
            source = MailFixtureSource(defaults: kept, gmailDelay: delay)
        }
        #else
        let source = MailFixtureSource(defaults: kept)
        #endif
        var toastID: UUID?
        var windowRows = MailTuning.listCap
        #if DEBUG
        if let index = arguments.firstIndex(of: "--mail-window-rows"), arguments.indices.contains(index + 1),
           let rows = Int(arguments[index + 1]) { windowRows = rows }
        #endif
        let sessionSource: MailSource
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        #if os(iOS)
        let whatsAppFeed: MessagesChatFeed? = MobileWhatsApp.shared
        #elseif os(macOS)
        let whatsAppFeed: MessagesChatFeed? = MacWhatsAppAccount.shared
        #else
        let whatsAppFeed: MessagesChatFeed? = nil
        #endif
        let compositeSource = MessagesCompositeSource(
            email: source,
            controller: .shared,
            whatsApp: whatsAppFeed,
            whatsAppEnabled: { FeatureAccessStore.shared.whatsAppAvailable },
            sortKeyScale: 1,
            now: { source.now }
        )
        watchWhatsAppAccess(compositeSource)
        sessionSource = compositeSource
        #else
        sessionSource = source
        #endif
        let session = MailSession(source: sessionSource, now: source.now, deviceName: DeviceRole.current.name,
                                  defaults: .standard, isSample: true, windowRows: windowRows,
                                  allowsComposing: !arguments.contains("--mail-read-only"),
                                  dismissToast: { if let toastID { ToastCenter.shared.dismiss(ifMatching: toastID) } }) { toast, undo in
            ToastCenter.shared.present(toast.text, actionTitle: toast.action?.title ?? "",
                                       window: toast.lasts.map { .seconds($0) },
                                       action: toast.action == nil ? nil : undo)
            toastID = ToastCenter.shared.toast?.id
        }
        made = session
        return session
        #else
        return nil
        #endif
    }

    @MainActor static func installLive(_ source: MailLiveSource) -> MailSession {
        if let made { return made }
        var toastID: UUID?
        let sessionSource: MailSource
        #if BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        #if os(iOS)
        let whatsAppFeed: MessagesChatFeed? = MobileWhatsApp.shared
        #elseif os(macOS)
        let whatsAppFeed: MessagesChatFeed? = MacWhatsAppAccount.shared
        #else
        let whatsAppFeed: MessagesChatFeed? = nil
        #endif
        let compositeSource = MessagesCompositeSource(
            email: source,
            controller: .shared,
            whatsApp: whatsAppFeed,
            whatsAppEnabled: { FeatureAccessStore.shared.whatsAppAvailable },
            sortKeyScale: 1_000
        )
        watchWhatsAppAccess(compositeSource)
        sessionSource = compositeSource
        #else
        let whatsAppFeed: MessagesChatFeed? = nil
        sessionSource = source
        #endif
        let session = MailSession(source: sessionSource, now: Date(), deviceName: DeviceRole.current.name,
                                  defaults: .standard, allowsChanges: true, allowsComposing: true,
                                  supportsAction: { $0.isIntegratedGmailAction },
                                  allowsTarget: { [weak source, weak whatsAppFeed] target in
                                      switch target {
                                      case .reading(let rows):
                                          let emailRows = rows.filter { !$0.id.isWhatsApp }
                                          let hasWA = rows.contains { $0.id.isWhatsApp }
                                          let emailOK = emailRows.isEmpty || (source?.permitsChanges(to: .reading(emailRows)) ?? false)
                                          let waOK = !hasWA || (FeatureAccessStore.shared.whatsAppAvailable && whatsAppFeed?.isLinked == true)
                                          return emailOK && waOK
                                      case .conversations(let ids):
                                          let emailIDs = ids.filter { !$0.isWhatsApp }
                                          let hasWA = ids.contains { $0.isWhatsApp }
                                          let emailOK = emailIDs.isEmpty || (source?.permitsChanges(to: .conversations(emailIDs)) ?? false)
                                          let waOK = !hasWA || (FeatureAccessStore.shared.whatsAppAvailable && whatsAppFeed?.isLinked == true)
                                          return emailOK && waOK
                                      case .message(let msg):
                                          if msg.account.hasPrefix(MailConversationID.whatsAppAccountPrefix) { return false }
                                          return source?.permitsChanges(to: target) ?? false
                                      case .scope:
                                          return source?.permitsChanges(to: target) ?? false
                                      }
                                  },
                                  dismissToast: { if let toastID { ToastCenter.shared.dismiss(ifMatching: toastID) } }) { toast, undo in
            ToastCenter.shared.present(toast.text, actionTitle: toast.action?.title ?? "",
                window: toast.lasts.map { .seconds($0) }, action: toast.action == nil ? nil : undo)
            toastID = ToastCenter.shared.toast?.id
        }
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        session.refreshWhatsApp = { [weak session] in await Self.refreshMobileWhatsApp(scope: session?.navigation.scope) }
        #endif
        made = session
        return session
    }

    #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
    @MainActor private static func refreshMobileWhatsApp(scope: MailScope?) async -> MailRefreshReport.Part {
        let access = FeatureAccessStore.shared, inbox = MessagesInboxController.shared, whatsApp = MobileWhatsApp.shared
        guard MessagesInboxRefresh.mode(active: true, visible: true, enabled: access.whatsAppAvailable,
                                        scope: inbox.accountScope, direct: whatsApp.hasSavedSession,
                                        paired: whatsApp.isPairedToMac) != nil else { return .off }
        let unreadOnly = scope.map {
            inbox.filter(for: $0).hidesReadWhatsApp(scopeHasUnread: $0.filters.contains(.unread))
        } ?? false
        do {
            try await whatsApp.refresh(unread: unreadOnly, limit: 50)
            return .done
        } catch {
            return .failed
        }
    }
    #endif

    @MainActor static var existing: MailSession? { made }

    func finishLaunch() {
        guard !Self.launched else { return }
        Self.launched = true
        if navigation.open == nil,
           MailApplication.shared.pendingPushOpen == nil,
           let text = ShellNavigation.shared.state.mail?.open, let id = MailConversationID(text: text) {
            restoreOpen(id)
        }
        #if DEBUG
        applyLaunchRoute(ProcessInfo.processInfo.arguments)
        #endif
    }

    #if DEBUG
    private func applyLaunchRoute(_ arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        func conversation(_ key: String) -> MailConversationID {
            MailConversationID(account: MailFixtureConversations.account, thread: key)
        }
        if value(after: "--mail-pane") == "off" { navigation.setPane(false, persist: false) }
        if value(after: "--mail-details") == "off" { navigation.setDetails(false, persist: false) }
        if let name = value(after: "--mail-place"),
           let mailbox = MailPlacesModel.all.first(where: { $0.title.lowercased() == name })?.mailbox {
            show(mailbox)
        }
        if let text = value(after: "--mail-search") { switchTo(MailScope(place: .search(text))) }
        if let key = value(after: "--mail-cursor") { send(.place(conversation(key))) }
        if let key = value(after: "--mail-open") { send(.open(conversation(key))) }
        #if os(iOS) && BANANA_FEATURE_WHATSAPP && BANANA_UNRELEASED
        if let chatJID = value(after: "--messages-open-chat"), let message = value(after: "--messages-open-message") {
            MobileWhatsApp.shared.destination = .chat(WhatsAppChat(jid: chatJID, name: "", kind: chatJID.hasSuffix("@g.us") ? "group" : "dm",
                                                                   last_message_ts: .distantPast, archived: false, unread: false), message)
        } else if let chatJID = value(after: "--messages-open-chat") {
            let owner = MobileWhatsApp.shared.ownerAccount ?? "mobile"
            let targetID = MailConversationID.whatsApp(account: owner, chat: chatJID)
            send(.openExternal(targetID))
        }
        #endif
        guard let state = value(after: "--mail-state") else { return }
        switch state {
        case "done":
            ToastCenter.window = .seconds(120)
            send(.act(.done, on: nil))
        case "reply", "reply-all", "forward", "sent", "draft":
            guard let target = model.open?.id ?? model.cursor else { return }
            Task { @MainActor in await self.writeForPicture(state, in: target) }
        case "new":
            Task { @MainActor in await self.writeNewForPicture() }
        case _ where MailAIPicture.named(state) != nil:
            guard let target = model.open?.id ?? model.cursor, let picture = MailAIPicture.named(state) else { return }
            Task { @MainActor in
                self.begin(.reply(target), requestFocus: false)
                guard let composer = self.composer else { return }
                await composer.waitForDraft()
                if case .draft(let text) = picture.run.outcome { composer.body = text }
                composer.aiPicture = picture
            }
        default:
            if applyAttachRoute(state) { break }
            _ = startPicture(state, target: model.open?.id ?? model.cursor)
        }
    }

    private func writeForPicture(_ state: String, in target: MailConversationID) async {
        let start: MailComposeStart
        switch state {
        case "reply-all": start = .replyAll(target)
        case "forward": start = .forward(target)
        default: start = .reply(target)
        }
        begin(start, requestFocus: false)
        guard let composer else { return }
        await composer.waitForDraft()
        composer.body = "Thanks \u{2014} I\u{2019}ll look at it tonight."
        if state == "forward" { composer.accept(MailFixtureConversations.jane) }
        switch state {
        case "sent": sendComposer()
        case "draft": closeComposer()
        default: break
        }
    }

    private func writeNewForPicture() async {
        compose(requestFocus: false)
        guard let composer else { return }
        await composer.waitForDraft()
        composer.toText = "sa"
        await composer.waitForSuggestions()
    }
    #endif

    @MainActor static func noteBackgrounding() {
        guard let session = existing else { return }
        session.flushComposer()
        let state = ShellNavigation.shared.state.mail
        let open = session.openConversation?.text
        guard state?.open != open else { return }
        ShellNavigation.shared.state.mail = open.map { MailShellState(open: $0) }
    }
}

#endif
